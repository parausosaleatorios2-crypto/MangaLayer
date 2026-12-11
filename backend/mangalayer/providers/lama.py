"""LaMa (big-lama) inpainting provider – TorchScript checkpoint.

Set MANGALAYER_LAMA_CHECKPOINT to a TorchScript `big-lama.pt` (e.g. the one published
by the lama-cleaner / IOPaint project). LaMa is Apache-2.0.
Pixels outside the allowed context are pre-filled with the classical engine so the
network never copies colours from other layers (e.g. background into a face), and
lineart continuation is re-applied afterwards.
"""
from __future__ import annotations

import os

import cv2
import numpy as np

from ..engine.inpaint import ClassicalInpainter, continue_contours
from ..engine.imaging import lineart_mask


class LamaInpainter:
    name = "lama (big-lama)"

    def __init__(self, checkpoint: str, device: str | None = None, margin: int = 96):
        import torch

        if not checkpoint or not os.path.exists(checkpoint):
            raise FileNotFoundError(f"LaMa checkpoint not found: {checkpoint!r}")
        self.torch = torch
        self.device = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.model = torch.jit.load(checkpoint, map_location=self.device).eval()
        self.margin = margin
        self.classical = ClassicalInpainter()

    @classmethod
    def from_env(cls) -> "LamaInpainter":
        return cls(os.getenv("MANGALAYER_LAMA_CHECKPOINT", ""), os.getenv("MANGALAYER_DEVICE"))

    def inpaint(self, rgb, hole, context=None, strength=1.0, preserve_lines=True, seed=0):
        hole = hole.astype(bool)
        if not hole.any():
            return rgb.copy()
        src = rgb
        if context is not None:
            outside = ~context.astype(bool) & ~hole
            if outside.any():  # hide other layers from the network
                src = self.classical.inpaint(rgb, outside, context=context, strength=1.0, preserve_lines=False, seed=1)
        H, W = hole.shape
        ys, xs = np.nonzero(hole)
        y0, y1 = max(0, ys.min() - self.margin), min(H, ys.max() + self.margin + 1)
        x0, x1 = max(0, xs.min() - self.margin), min(W, xs.max() + self.margin + 1)
        crop, m = src[y0:y1, x0:x1], hole[y0:y1, x0:x1]
        h, w = crop.shape[:2]
        ph, pw = (8 - h % 8) % 8, (8 - w % 8) % 8
        img = np.pad(crop, ((0, ph), (0, pw), (0, 0)), mode="reflect")
        mk = np.pad(m, ((0, ph), (0, pw)), mode="constant")
        t = self.torch
        with t.inference_mode():
            it = t.from_numpy(img).float().div(255).permute(2, 0, 1)[None].to(self.device)
            mt = t.from_numpy(mk.astype(np.float32))[None, None].to(self.device)
            out = self.model(it, mt)[0].permute(1, 2, 0).clamp(0, 1).mul(255).byte().cpu().numpy()[:h, :w]
        res = rgb.copy()
        a = float(np.clip(strength, 0, 1))
        reg = res[y0:y1, x0:x1].astype(np.float32)
        reg[m] = a * out[m] + (1 - a) * reg[m]
        if preserve_lines:
            lines = lineart_mask(crop) & ~m
            col = np.median(crop[lines], axis=0) if lines.any() else np.array([30, 30, 30])
            for p0, p1, th in continue_contours(lines, m):
                seg = np.zeros(m.shape, np.uint8)
                cv2.line(seg, p0, p1, 1, th)
                reg[seg.astype(bool) & m] = col
        res[y0:y1, x0:x1][m] = np.clip(reg[m] + 0.5, 0, 255).astype(np.uint8)
        return res
