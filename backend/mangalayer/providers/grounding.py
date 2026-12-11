"""Grounding DINO text-guided detection (Apache-2.0) via Hugging Face transformers.

"Select the sword" -> box -> SAM 2 mask. Model: IDEA-Research/grounding-dino-tiny (default).
"""
from __future__ import annotations

import os

import numpy as np


class GroundingDinoDetector:
    name = "grounding-dino"

    def __init__(self, model_id: str = "IDEA-Research/grounding-dino-tiny", device: str | None = None):
        import torch
        from transformers import AutoModelForZeroShotObjectDetection, AutoProcessor

        self.torch = torch
        self.device = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.processor = AutoProcessor.from_pretrained(model_id)
        self.model = AutoModelForZeroShotObjectDetection.from_pretrained(model_id).to(self.device)
        self.name = f"grounding-dino ({model_id.split('/')[-1]})"

    @classmethod
    def from_env(cls) -> "GroundingDinoDetector":
        return cls(os.getenv("MANGALAYER_GDINO_MODEL", "IDEA-Research/grounding-dino-tiny"), os.getenv("MANGALAYER_DEVICE"))

    def detect(self, rgb: np.ndarray, phrases: list[str], threshold: float = 0.3) -> list[dict]:
        from PIL import Image

        img = Image.fromarray(rgb)
        text = ". ".join(p.strip().lower() for p in phrases if p.strip()) + "."
        inputs = self.processor(images=img, text=text, return_tensors="pt").to(self.device)
        with self.torch.inference_mode():
            outputs = self.model(**inputs)
        kw = dict(target_sizes=[img.size[::-1]])
        try:
            res = self.processor.post_process_grounded_object_detection(outputs, inputs.input_ids, threshold=threshold, text_threshold=0.25, **kw)[0]
        except TypeError:  # older transformers
            res = self.processor.post_process_grounded_object_detection(outputs, inputs.input_ids, box_threshold=threshold, text_threshold=0.25, **kw)[0]
        labels = res.get("text_labels", res.get("labels"))
        return [
            {"label": str(l), "score": float(s), "box": [float(v) for v in b]}
            for l, s, b in zip(labels, res["scores"].tolist(), res["boxes"].tolist())
        ]
