"""SAM 2.1 interactive segmentation provider (GPU recommended).

Requires: pip install 'sam2>=1.1' torch>=2.5.1 (see requirements-gpu.txt).
Checkpoints are Apache-2.0 and are downloaded from the Hugging Face hub
(facebook/sam2.1-hiera-*) on first use.
"""
from __future__ import annotations

import hashlib
import os

import numpy as np

from ..engine.imaging import adjust_mask, dilate, holes_of, lineart_mask
from ..engine.segment import Prompt


class Sam2Segmenter:
    name = "sam2.1"

    def __init__(self, model_id: str = "facebook/sam2.1-hiera-large", device: str | None = None):
        import torch
        from sam2.sam2_image_predictor import SAM2ImagePredictor

        self.torch = torch
        self.device = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.predictor = SAM2ImagePredictor.from_pretrained(model_id, device=self.device)
        self._key = None
        self.name = f"sam2.1 ({model_id.split('/')[-1]})"

    @classmethod
    def from_env(cls) -> "Sam2Segmenter":
        return cls(os.getenv("MANGALAYER_SAM2_MODEL", "facebook/sam2.1-hiera-large"), os.getenv("MANGALAYER_DEVICE"))

    def _set(self, rgb: np.ndarray) -> None:
        key = hashlib.sha1(rgb.tobytes()).hexdigest()
        if key != self._key:
            self.predictor.set_image(rgb)
            self._key = key

    def segment(self, rgb: np.ndarray, prompt: Prompt) -> np.ndarray:
        torch = self.torch
        pts = [(x, y) for x, y, _ in prompt.points]
        lbl = [int(l) for _, _, l in prompt.points]
        ctx = torch.autocast("cuda", dtype=torch.bfloat16) if self.device.startswith("cuda") else _Null()
        with torch.inference_mode(), ctx:
            self._set(rgb)
            masks, scores, _ = self.predictor.predict(
                point_coords=np.array(pts, np.float32) if pts else None,
                point_labels=np.array(lbl, np.int32) if lbl else None,
                box=np.array(prompt.box, np.float32) if prompt.box is not None else None,
                multimask_output=len(pts) <= 1,
            )
        m = masks[int(np.argmax(scores))] > 0.5
        if prompt.include_lines and m.any():
            lines = lineart_mask(rgb)
            m |= holes_of(m) & dilate(m, 6)
            m |= lines & dilate(m, 2)
        return adjust_mask(m, prompt.expand)


class _Null:
    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False
