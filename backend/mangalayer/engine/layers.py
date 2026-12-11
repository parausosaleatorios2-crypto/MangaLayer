"""Layer model shared by every engine module.

Every layer is stored at FULL canvas size (H x W x 4, uint8 RGBA) so that the
original coordinates are never lost. Tight bounding boxes are derived on demand
and written into the manifest / PSD records.
"""
from __future__ import annotations

import uuid
from dataclasses import dataclass, field
from typing import Optional

import numpy as np

# Default stacking priors (higher = closer to the viewer). The occlusion engine
# refines these with depth / overlap evidence.
Z_PRIORS: dict[str, int] = {
    "background": 0,
    "hair_back": 10,
    "body": 20,
    "leg": 22,
    "torso": 24,
    "neck": 26,
    "clothing": 30,
    "ear": 34,
    "face": 40,
    "face_clean": 40,
    "nose": 48,
    "mouth": 50,
    "eye": 50,
    "iris": 51,
    "pupil": 52,
    "eye_highlight": 53,
    "eyelash": 54,
    "eyebrow": 55,
    "hair": 60,
    "hair_front": 62,
    "arm": 70,
    "hand": 72,
    "object": 76,
    "weapon": 76,
    "accessory": 80,
    "other": 45,
}


@dataclass
class Layer:
    name: str
    category: str
    rgba: np.ndarray  # H x W x 4 uint8, full canvas
    z: int = 0
    id: str = field(default_factory=lambda: uuid.uuid4().hex[:12])
    visible: bool = True
    locked: bool = False
    reconstructed: bool = False
    reconstruction_status: str = "original"  # original | reconstructed | inferred | manual
    parent_id: Optional[str] = None
    group: Optional[str] = None
    source: str = "auto"  # auto | interactive | manual | seethrough | sam2

    def __post_init__(self) -> None:
        if self.rgba.ndim != 3 or self.rgba.shape[2] != 4 or self.rgba.dtype != np.uint8:
            raise ValueError("Layer.rgba must be HxWx4 uint8")

    @property
    def alpha(self) -> np.ndarray:
        return self.rgba[:, :, 3]

    @property
    def canvas_size(self) -> tuple[int, int]:
        h, w = self.rgba.shape[:2]
        return w, h

    def bbox(self) -> tuple[int, int, int, int]:
        """(x, y, width, height) of non-transparent pixels; (0,0,0,0) if empty."""
        ys, xs = np.nonzero(self.alpha)
        if xs.size == 0:
            return (0, 0, 0, 0)
        x0, x1, y0, y1 = int(xs.min()), int(xs.max()), int(ys.min()), int(ys.max())
        return (x0, y0, x1 - x0 + 1, y1 - y0 + 1)

    def is_empty(self) -> bool:
        return not bool(self.alpha.any())

    def manifest(self, file_name: Optional[str] = None) -> dict:
        x, y, w, h = self.bbox()
        cw, ch = self.canvas_size
        return {
            "id": self.id,
            "name": self.name,
            "category": self.category,
            "x": x,
            "y": y,
            "width": w,
            "height": h,
            "canvas_width": cw,
            "canvas_height": ch,
            "z_order": self.z,
            "visible": self.visible,
            "locked": self.locked,
            "reconstructed": self.reconstructed,
            "reconstruction_status": self.reconstruction_status,
            "parent_id": self.parent_id,
            "group": self.group,
            "source": self.source,
            "file": file_name,
        }


def layer_from_mask(image_rgb: np.ndarray, mask: np.ndarray, name: str, category: str, **kw) -> Layer:
    """Cut a layer out of the image. `mask` may be bool or float [0,1] (soft alpha)."""
    h, w = image_rgb.shape[:2]
    rgba = np.zeros((h, w, 4), np.uint8)
    rgba[:, :, :3] = image_rgb[:, :, :3]
    if mask.dtype == bool:
        a = mask.astype(np.uint8) * 255
    else:
        a = np.clip(mask * 255.0 + 0.5, 0, 255).astype(np.uint8)
    rgba[:, :, 3] = a
    rgba[a == 0, :3] = 0
    return Layer(name=name, category=category, rgba=rgba, z=Z_PRIORS.get(category, 45), **kw)


def composite(layers: list[Layer], size: tuple[int, int], background=(0, 0, 0, 0)) -> np.ndarray:
    """Porter-Duff 'over' of visible layers ordered by z (ascending). Returns RGBA uint8."""
    w, h = size
    out = np.zeros((h, w, 4), np.float32)
    out[:, :] = np.array(background, np.float32) / 255.0
    for layer in sorted(layers, key=lambda l: l.z):
        if not layer.visible:
            continue
        src = layer.rgba.astype(np.float32) / 255.0
        sa = src[:, :, 3:4]
        da = out[:, :, 3:4]
        oa = sa + da * (1 - sa)
        rgb = src[:, :, :3] * sa + out[:, :, :3] * da * (1 - sa)
        safe = np.where(oa > 1e-6, oa, 1.0)
        out[:, :, :3] = rgb / safe
        out[:, :, 3:4] = oa
    return np.clip(out * 255.0 + 0.5, 0, 255).astype(np.uint8)


def psnr(a: np.ndarray, b: np.ndarray, mask: Optional[np.ndarray] = None) -> float:
    a = a.astype(np.float64)
    b = b.astype(np.float64)
    d = (a - b) ** 2
    if mask is not None:
        d = d[mask]
    mse = float(d.mean()) if d.size else 0.0
    if mse <= 1e-10:
        return 99.0
    return 10.0 * np.log10(255.0**2 / mse)
