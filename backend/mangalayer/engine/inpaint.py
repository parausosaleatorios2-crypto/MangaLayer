"""Intelligent Redraw Engine – classical (CPU) reconstruction for illustrations.

Generic photographic inpainting smears lineart into fills and blurs cel shading.
This implementation separates the problem into three passes:

1. **Colour pass** – lineart pixels are treated as unknown so dark strokes never
   bleed into reconstructed fills. Holes are filled with a push-pull membrane
   interpolation (smooth, follows shading direction) seeded only from the
   permitted *context* region (e.g. the face, never the background).
2. **Cel snap** – the smooth fill is snapped to the palette found on the hole
   boundary, restoring hard tone edges typical of anime cel shading.
3. **Structure pass** – stroke density is propagated into the hole and
   re-thresholded so contours that cross the hole continue (hair strands,
   clothing folds). Strokes are drawn with the local line colour.

Original pixels outside the hole are never modified.
GPU providers (LaMa, diffusion) implement the same `Inpainter` protocol.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Optional, Protocol

import cv2
import numpy as np

from .imaging import dilate, lab, lineart_mask

VARIANTS = ("cel", "smooth", "telea", "ns")


class Inpainter(Protocol):
    name: str

    def inpaint(
        self,
        rgb: np.ndarray,
        hole: np.ndarray,
        context: Optional[np.ndarray] = None,
        strength: float = 1.0,
        preserve_lines: bool = True,
        seed: int = 0,
    ) -> np.ndarray: ...


def push_pull_fill(img: np.ndarray, known: np.ndarray, relax_iters: int = 60) -> np.ndarray:
    """Fill unknown pixels by pyramid push-pull + Jacobi (membrane) relaxation."""
    img = img.astype(np.float32)
    w = known.astype(np.float32)
    pyr_c = [img * w[:, :, None]]
    pyr_w = [w]
    while min(pyr_w[-1].shape) > 2:
        c = pyr_c[-1]
        ww = pyr_w[-1]
        h2, w2 = (c.shape[0] + 1) // 2, (c.shape[1] + 1) // 2
        cp = np.zeros((h2 * 2, w2 * 2, c.shape[2]), np.float32)
        wp = np.zeros((h2 * 2, w2 * 2), np.float32)
        cp[: c.shape[0], : c.shape[1]] = c
        wp[: ww.shape[0], : ww.shape[1]] = ww
        cs = cp.reshape(h2, 2, w2, 2, -1).sum(axis=(1, 3))
        ws = wp.reshape(h2, 2, w2, 2).sum(axis=(1, 3))
        norm = np.minimum(ws, 1.0)
        safe = np.where(ws > 0, ws, 1)
        pyr_c.append(cs / safe[:, :, None] * norm[:, :, None])
        pyr_w.append(norm)
    # pull
    cur = pyr_c[-1] / np.maximum(pyr_w[-1], 1e-6)[:, :, None]
    for lvl in range(len(pyr_c) - 2, -1, -1):
        c, ww = pyr_c[lvl], pyr_w[lvl]
        up = cv2.resize(cur, (c.shape[1], c.shape[0]), interpolation=cv2.INTER_LINEAR)
        if up.ndim == 2:
            up = up[:, :, None]
        safe = np.maximum(ww, 1e-6)[:, :, None]
        cur = ww[:, :, None] * (c / safe) + (1 - ww[:, :, None]) * up
    out = cur
    # membrane relaxation inside the hole only (keeps gradients continuous)
    unk = ~known
    if unk.any() and relax_iters:
        k = np.array([[0, 0.25, 0], [0.25, 0, 0.25], [0, 0.25, 0]], np.float32)
        for _ in range(relax_iters):
            sm = cv2.filter2D(out, -1, k, borderType=cv2.BORDER_REPLICATE)
            out[unk] = sm[unk]
    return out


def _boundary_palette(rgb: np.ndarray, hole: np.ndarray, context: np.ndarray, lines: np.ndarray, k: int = 4):
    ring = dilate(hole, 4) & ~hole & context & ~lines
    if ring.sum() < 8:
        ring = context & ~hole & ~lines
    if ring.sum() < 2:
        return None
    px = lab(rgb)[ring].astype(np.float32)
    k = int(max(1, min(k, len(px) // 8, 6)))
    crit = (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 30, 0.5)
    _, labels, centers = cv2.kmeans(px, k, None, crit, 3, cv2.KMEANS_PP_CENTERS)
    counts = np.bincount(labels.ravel(), minlength=k)
    keep = counts >= max(3, 0.04 * len(px))
    return centers[keep] if keep.any() else centers


@dataclass
class ClassicalInpainter:
    name: str = "mangalayer-classical"
    margin: int = 48

    def inpaint(
        self,
        rgb: np.ndarray,
        hole: np.ndarray,
        context: Optional[np.ndarray] = None,
        strength: float = 1.0,
        preserve_lines: bool = True,
        seed: int = 0,
    ) -> np.ndarray:
        hole = hole.astype(bool)
        out = rgb.copy()
        if not hole.any():
            return out
        H, W = hole.shape
        ys, xs = np.nonzero(hole)
        y0, y1 = max(0, ys.min() - self.margin), min(H, ys.max() + self.margin + 1)
        x0, x1 = max(0, xs.min() - self.margin), min(W, xs.max() + self.margin + 1)
        crop = rgb[y0:y1, x0:x1]
        h = hole[y0:y1, x0:x1]
        ctx = np.ones_like(h) if context is None else context[y0:y1, x0:x1].astype(bool) | h
        variant = VARIANTS[seed % len(VARIANTS)]

        lines = lineart_mask(crop) & ctx & ~h
        known_colour = ctx & ~h & ~dilate(lines, 1)
        if known_colour.sum() < 4:  # nothing to learn from – fall back to whole crop
            known_colour = ~h & ~lines
        if known_colour.sum() < 1:
            return out

        if variant in ("telea", "ns"):
            src = crop.copy()
            unk = (~known_colour).astype(np.uint8) * 255
            flag = cv2.INPAINT_TELEA if variant == "telea" else cv2.INPAINT_NS
            fill = cv2.inpaint(src, unk, 7, flag).astype(np.float32)
        else:
            fill = push_pull_fill(lab(crop), known_colour)
            if variant == "cel":
                pal = _boundary_palette(crop, h, ctx, lines)
                if pal is not None and len(pal) > 1:
                    d = np.linalg.norm(fill[:, :, None, :] - pal[None, None, :, :], axis=3)
                    snapped = pal[np.argmin(d, axis=2)]
                    # keep smooth luminance micro-variation, snap chroma + tone
                    fill = 0.85 * snapped + 0.15 * fill
            fill = cv2.cvtColor(np.clip(fill, 0, 255).astype(np.uint8), cv2.COLOR_LAB2RGB).astype(np.float32)

        if preserve_lines and lines.any():
            for (p0, p1, thick) in continue_contours(lines, h):
                seg = np.zeros(h.shape, np.uint8)
                cv2.line(seg, p0, p1, 1, thick)
                seg = seg.astype(bool) & h
                if seg.any():
                    fill[seg] = np.median(crop[lines], axis=0).astype(np.float32)

        a = float(np.clip(strength, 0.0, 1.0))
        region = crop.astype(np.float32)
        region[h] = a * fill[h] + (1 - a) * region[h]
        out[y0:y1, x0:x1][h] = np.clip(region[h] + 0.5, 0, 255).astype(np.uint8)
        return out


def continue_contours(lines: np.ndarray, hole: np.ndarray, max_angle: float = 25.0):
    """Pair line strokes entering the hole whose directions agree, return segments to draw.

    Each stroke touching the hole boundary gives an entry point and a direction (PCA of
    the stroke pixels near the entry). Two entries are joined when the segment between
    them is collinear (within `max_angle`) with both local directions – i.e. a contour
    that continues underneath the occluder, like a shirt outline hidden by an arm.
    """
    ring = dilate(hole, 2) & ~hole
    n, cc = cv2.connectedComponents((lines & dilate(ring, 1)).astype(np.uint8), connectivity=8)
    entries = []
    for i in range(1, n):
        comp = cc == i
        ys, xs = np.nonzero(comp & ring)
        if len(xs) < 2:
            continue
        ex, ey = float(xs.mean()), float(ys.mean())
        # local stroke pixels within 14 px of the entry point
        lys, lxs = np.nonzero(lines)
        near = (lxs - ex) ** 2 + (lys - ey) ** 2 <= 14**2
        if near.sum() < 4:
            continue
        pts = np.stack([lxs[near], lys[near]], 1).astype(np.float32)
        c = pts.mean(0)
        _, _, vt = np.linalg.svd(pts - c, full_matrices=False)
        d = vt[0]
        thick = max(1, int(round(len(xs) / max(1.0, np.ptp(xs) + np.ptp(ys) + 1) * 1.0)) or 1)
        thick = int(np.clip(round(min(np.ptp(xs) + 1, np.ptp(ys) + 1)), 1, 6))
        entries.append(((ex, ey), d, thick))
    segs = []
    used = set()
    cos_t = np.cos(np.deg2rad(max_angle))
    for i in range(len(entries)):
        best, best_score = None, cos_t
        for j in range(i + 1, len(entries)):
            if j in used or i in used:
                continue
            (p, dp, _), (q, dq, _) = entries[i], entries[j]
            v = np.array([q[0] - p[0], q[1] - p[1]], np.float32)
            L = float(np.linalg.norm(v))
            if L < 4:
                continue
            v /= L
            score = min(abs(float(v @ dp)), abs(float(v @ dq)))
            if score > best_score:
                best, best_score = j, score
        if best is not None:
            used |= {i, best}
            (p, _, t1), (q, _, t2) = entries[i], entries[best]
            segs.append(((int(round(p[0])), int(round(p[1]))), (int(round(q[0])), int(round(q[1]))), max(1, min(t1, t2))))
    return segs


def default_inpainter() -> Inpainter:
    return ClassicalInpainter()
