"""Export pipeline: layered PSD, full-canvas PNGs, JSON manifest, ZIP, preview,
sprite sheet (+ atlas JSON) and OpenRaster (.ora)."""
from __future__ import annotations

import io
import json
import re
import unicodedata
import zipfile
from typing import Iterable

import numpy as np
from PIL import Image

from .layers import Layer, composite
from .psd import write_psd

MANIFEST_VERSION = 1


def slug(name: str) -> str:
    s = unicodedata.normalize("NFKD", name).encode("ascii", "ignore").decode().lower()
    s = re.sub(r"[^a-z0-9]+", "_", s).strip("_")
    return s or "layer"


def png_bytes(rgba: np.ndarray) -> bytes:
    buf = io.BytesIO()
    Image.fromarray(rgba, "RGBA").save(buf, "PNG", optimize=False, compress_level=6)
    return buf.getvalue()


def file_names(layers: list[Layer]) -> dict[str, str]:
    names, used = {}, set()
    for i, l in enumerate(sorted(layers, key=lambda l: l.z)):
        base = f"{i:02d}_{slug(l.name)}"
        n = base
        k = 2
        while n in used:
            n = f"{base}_{k}"
            k += 1
        used.add(n)
        names[l.id] = f"layers/{n}.png"
    return names


def manifest(layers: list[Layer], size: tuple[int, int], extra: dict | None = None) -> dict:
    names = file_names(layers)
    w, h = size
    return {
        "format": "mangalayer.manifest",
        "version": MANIFEST_VERSION,
        "canvas": {"width": w, "height": h},
        "coordinate_system": "origin top-left, pixels; every PNG is full-canvas, x/y/width/height give the tight bounds",
        "side_convention": "left/right = image side (viewer perspective)",
        "layers": [l.manifest(names[l.id]) for l in sorted(layers, key=lambda l: l.z)],
        **(extra or {}),
    }


def preview_png(layers: list[Layer], size: tuple[int, int]) -> bytes:
    return png_bytes(composite([l for l in layers if l.visible], size))


def sprite_sheet(layers: list[Layer], padding: int = 2) -> tuple[bytes, dict]:
    """Tightly cropped sprites packed in rows + atlas with original offsets (for engines)."""
    items = []
    for l in sorted(layers, key=lambda l: l.z):
        if l.is_empty() or not l.visible:
            continue
        x, y, w, h = l.bbox()
        items.append((l, l.rgba[y : y + h, x : x + w], x, y))
    if not items:
        return png_bytes(np.zeros((1, 1, 4), np.uint8)), {"frames": []}
    max_w = max(1024, max(c.shape[1] for _, c, _, _ in items) + 2 * padding)
    cx = cy = row_h = 0
    places = []
    for l, c, x, y in sorted(items, key=lambda t: -t[1].shape[0]):
        h, w = c.shape[:2]
        if cx + w + padding > max_w:
            cx = 0
            cy += row_h + padding
            row_h = 0
        places.append((l, c, cx, cy, x, y))
        cx += w + padding
        row_h = max(row_h, h)
    sheet = np.zeros((cy + row_h, max_w, 4), np.uint8)
    frames = []
    for l, c, sx, sy, x, y in places:
        sheet[sy : sy + c.shape[0], sx : sx + c.shape[1]] = c
        frames.append({"id": l.id, "name": l.name, "frame": {"x": sx, "y": sy, "w": c.shape[1], "h": c.shape[0]},
                       "source": {"x": x, "y": y}, "z_order": l.z})
    return png_bytes(sheet), {"frames": frames, "size": {"w": max_w, "h": cy + row_h}}


def ora_bytes(layers: list[Layer], size: tuple[int, int]) -> bytes:
    w, h = size
    buf = io.BytesIO()
    ordered = sorted([l for l in layers if not l.is_empty()], key=lambda l: -l.z)  # ORA stack: top first
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "image/openraster", compress_type=zipfile.ZIP_STORED)
        stack = ['<?xml version="1.0" encoding="UTF-8"?>', f'<image w="{w}" h="{h}" version="0.0.5">', "<stack>"]
        for i, l in enumerate(ordered):
            x, y, bw, bh = l.bbox()
            src = f"data/{i:03d}.png"
            z.writestr(src, png_bytes(l.rgba[y : y + bh, x : x + bw]))
            name = l.name.replace("&", "&amp;").replace('"', "&quot;").replace("<", "&lt;")
            vis = "visible" if l.visible else "hidden"
            stack.append(f'<layer name="{name}" src="{src}" x="{x}" y="{y}" visibility="{vis}" opacity="1.0"/>')
        stack += ["</stack>", "</image>"]
        z.writestr("stack.xml", "\n".join(stack))
        comp = composite([l for l in layers if l.visible], size)
        z.writestr("mergedimage.png", png_bytes(comp))
        th = Image.fromarray(comp, "RGBA")
        th.thumbnail((256, 256))
        tb = io.BytesIO()
        th.save(tb, "PNG")
        z.writestr("Thumbnails/thumbnail.png", tb.getvalue())
    return buf.getvalue()


def bundle_zip(layers: list[Layer], size: tuple[int, int], extra_manifest: dict | None = None,
               include: Iterable[str] = ("png", "psd", "manifest", "preview", "sprites", "ora")) -> bytes:
    include = set(include)
    names = file_names(layers)
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        if "png" in include:
            for l in layers:
                z.writestr(names[l.id], png_bytes(l.rgba))
        if "manifest" in include:
            z.writestr("manifest.json", json.dumps(manifest(layers, size, extra_manifest), ensure_ascii=False, indent=2))
        if "psd" in include:
            z.writestr("mangalayer.psd", write_psd(layers, size))
        if "preview" in include:
            z.writestr("preview.png", preview_png(layers, size))
        if "sprites" in include:
            sheet, atlas = sprite_sheet(layers)
            z.writestr("spritesheet.png", sheet)
            z.writestr("spritesheet.json", json.dumps(atlas, ensure_ascii=False, indent=2))
        if "ora" in include:
            z.writestr("mangalayer.ora", ora_bytes(layers, size))
    return buf.getvalue()
