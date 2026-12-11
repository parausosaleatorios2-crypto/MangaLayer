"""Job operations executed by workers. Each returns a JSON-serialisable result and writes
its files under the job directory (paths in results are relative to the project)."""
from __future__ import annotations

import base64
import io
import json
from pathlib import Path
from typing import Callable

import cv2
import numpy as np
from PIL import Image

from .engine.analyze import SemanticMap
from .engine.decompose import DecomposeOptions, decompose
from .engine.export import bundle_zip, file_names, manifest, png_bytes, preview_png
from .engine.imaging import adjust_mask, refine_edges
from .engine.layers import Layer, layer_from_mask
from .engine.planner import plan_instruction
from .engine.psd import write_psd
from .engine.segment import Prompt
from .providers import Registry

Progress = Callable[[float, str], None]
OPERATIONS = ("analyze", "decompose", "segment", "extract", "reconstruct", "instruct")

PALETTE = np.array([[0, 0, 0], [230, 25, 75], [60, 180, 75], [255, 225, 25], [0, 130, 200], [245, 130, 48],
                    [145, 30, 180], [70, 240, 240], [240, 50, 230], [210, 245, 60], [250, 190, 212], [0, 128, 128],
                    [220, 190, 255], [170, 110, 40], [255, 250, 200], [128, 0, 0], [170, 255, 195], [128, 128, 0],
                    [255, 215, 180], [0, 0, 128], [128, 128, 128], [255, 255, 255]], np.uint8)


def decode_mask(b64: str, size: tuple[int, int]) -> np.ndarray:
    raw = base64.b64decode(b64.split(",")[-1], validate=False)
    if len(raw) > 20 * 1024 * 1024:
        raise ValueError("máscara muito grande")
    im = Image.open(io.BytesIO(raw))
    if im.size != size:
        im = im.resize(size, Image.NEAREST)
    la = np.array(im.convert("LA"))
    if im.mode in ("RGBA", "LA", "PA") and la[:, :, 1].min() < 255:
        return la[:, :, 1] > 127  # transparency-encoded mask
    return la[:, :, 0] > 127  # white = selected


def _write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def _save_layers(layers: list[Layer], size, out: Path, rel: str, extra: dict) -> dict:
    names = file_names(layers)
    for l in layers:
        _write(out / names[l.id], png_bytes(l.rgba))
    man = manifest(layers, size, extra)
    for entry in man["layers"]:
        entry["url"] = f"{rel}/{entry['file']}"
    _write(out / "manifest.json", json.dumps(man, ensure_ascii=False, indent=2).encode())
    _write(out / "preview.png", preview_png(layers, size))
    return man


def semantic_png(sem: SemanticMap) -> bytes:
    W, H = sem.size
    out = np.zeros((H, W, 4), np.uint8)
    for i, p in enumerate(sem.parts.values()):
        if p.category == "background":
            continue
        out[p.mask, :3] = PALETTE[1 + i % (len(PALETTE) - 1)]
        out[p.mask, 3] = 170
    return png_bytes(out)


class Operations:
    def __init__(self, registry: Registry):
        self.reg = registry

    def run(self, op: str, rgb: np.ndarray, params: dict, out: Path, rel: str, progress: Progress, cancelled) -> dict:
        fn = getattr(self, f"op_{op}", None)
        if fn is None or op not in OPERATIONS:
            raise ValueError(f"operação desconhecida: {op}")
        return fn(rgb, params, out, rel, progress, cancelled)

    # -------------------------------------------------------------- analyze
    def op_analyze(self, rgb, params, out, rel, progress, cancelled):
        progress(0.1, "Analisando a ilustração")
        sem = self.reg.analyzer.analyze(rgb)
        _write(out / "semantic.png", semantic_png(sem))
        progress(1.0, "Concluído")
        return {"semantic": sem.summary(), "semantic_map": f"{rel}/semantic.png"}

    # -------------------------------------------------------------- decompose
    def op_decompose(self, rgb, params, out, rel, progress, cancelled):
        opts = DecomposeOptions(
            targets=params.get("targets") or ["all"],
            detail=params.get("detail", "detailed"),
            reconstruct=bool(params.get("reconstruct", True)),
            strength=float(params.get("strength", 1.0)),
            seed=int(params.get("seed", 0)),
            face_variants=bool(params.get("face_variants", True)),
            hair_strands=bool(params.get("hair_strands", False)),
        )
        res = decompose(rgb, opts, analyzer=self.reg.analyzer, inpainter=self.reg.inpainter, progress=progress, cancelled=cancelled)
        H, W = rgb.shape[:2]
        man = _save_layers(res.layers, (W, H), out, rel, {"stats": res.stats, "semantic": res.semantic.summary()})
        _write(out / "semantic.png", semantic_png(res.semantic))
        return {"manifest": man, "manifest_url": f"{rel}/manifest.json", "preview_url": f"{rel}/preview.png",
                "semantic_map": f"{rel}/semantic.png", "stats": res.stats}

    # -------------------------------------------------------------- segment (interactive)
    def _prompt_mask(self, rgb, params) -> np.ndarray:
        H, W = rgb.shape[:2]
        if params.get("mask"):
            m = decode_mask(params["mask"], (W, H))
        else:
            pts = [(float(p["x"]), float(p["y"]), int(p.get("label", 1))) for p in params.get("points", [])][:64]
            box = params.get("box")
            if params.get("text") and self.reg.detector is not None:
                dets = self.reg.detector.detect(rgb, [params["text"]])
                if dets:
                    box = max(dets, key=lambda d: d["score"])["box"]
            if not pts and box is None:
                raise ValueError("informe pontos, uma caixa, um texto ou uma máscara")
            prompt = Prompt(points=pts, box=tuple(box) if box else None, tolerance=float(params.get("tolerance", 18)),
                            include_lines=bool(params.get("include_lines", True)), expand=0,
                            multi_region=bool(params.get("multi_region", True)))
            m = self.reg.segmenter.segment(rgb, prompt)
        m = adjust_mask(m, int(params.get("expand", 0)))
        if params.get("refine", False) and m.any():
            m = refine_edges(m, rgb, 2)
        return m

    def op_segment(self, rgb, params, out, rel, progress, cancelled):
        progress(0.2, "Segmentando")
        m = self._prompt_mask(rgb, params)
        H, W = rgb.shape[:2]
        lay = layer_from_mask(rgb, m, params.get("name", "Seleção"), params.get("category", "other"), source="interactive")
        _write(out / "mask.png", png_bytes(np.dstack([np.full((H, W, 3), 255, np.uint8), (m * 255).astype(np.uint8)])))
        _write(out / "layer.png", png_bytes(lay.rgba))
        progress(1.0, "Concluído")
        x, y, w, h = lay.bbox()
        return {"mask_url": f"{rel}/mask.png", "layer_url": f"{rel}/layer.png", "bbox": [x, y, w, h], "pixels": int(m.sum()),
                "segmenter": getattr(self.reg.segmenter, "name", "?")}

    # -------------------------------------------------------------- extract = segment + clean plate
    def op_extract(self, rgb, params, out, rel, progress, cancelled):
        progress(0.1, "Selecionando o elemento")
        m = self._prompt_mask(rgb, params)
        if not m.any():
            raise ValueError("a seleção está vazia")
        H, W = rgb.shape[:2]
        name = params.get("name", "Elemento")
        obj = layer_from_mask(rgb, m, name, params.get("category", "object"), source="interactive")
        obj.z = 20
        progress(0.4, "Reconstruindo a área escondida")
        ctx = None
        if params.get("context_mask"):
            ctx = decode_mask(params["context_mask"], (W, H))
        filled = self.reg.inpainter.inpaint(rgb, m, context=ctx, strength=float(params.get("strength", 1.0)),
                                            preserve_lines=bool(params.get("preserve_lines", True)), seed=int(params.get("seed", 0)))
        plate = Layer(name=f"Imagem sem {name.lower()}", category="background", rgba=np.dstack([filled, np.full((H, W), 255, np.uint8)]),
                      z=10, reconstructed=True, reconstruction_status="reconstructed", source=getattr(self.reg.inpainter, "name", "?"))
        man = _save_layers([plate, obj], (W, H), out, rel, {"operation": "extract"})
        progress(1.0, "Concluído")
        return {"manifest": man, "manifest_url": f"{rel}/manifest.json", "preview_url": f"{rel}/preview.png"}

    # -------------------------------------------------------------- reconstruct a region of an image/layer
    def op_reconstruct(self, rgb, params, out, rel, progress, cancelled):
        H, W = rgb.shape[:2]
        src = rgb
        if params.get("image"):
            raw = base64.b64decode(params["image"].split(",")[-1])
            im = Image.open(io.BytesIO(raw)).convert("RGBA")
            if im.size != (W, H):
                raise ValueError("a imagem precisa ter o tamanho do projeto")
            arr = np.array(im)
            src = arr[:, :, :3].copy()
            ctx = arr[:, :, 3] > 0
        else:
            ctx = None
        hole = decode_mask(params["mask"], (W, H))
        if params.get("context_mask"):
            ctx = decode_mask(params["context_mask"], (W, H))
        progress(0.3, "Redesenhando")
        res = self.reg.inpainter.inpaint(src, hole, context=ctx, strength=float(params.get("strength", 1.0)),
                                         preserve_lines=bool(params.get("preserve_lines", True)), seed=int(params.get("seed", 0)))
        alpha = np.full((H, W), 255, np.uint8) if ctx is None else ((ctx | hole) * 255).astype(np.uint8)
        _write(out / "result.png", png_bytes(np.dstack([res, alpha])))
        progress(1.0, "Concluído")
        return {"result_url": f"{rel}/result.png", "pixels": int(hole.sum()), "inpainter": getattr(self.reg.inpainter, "name", "?")}

    # -------------------------------------------------------------- natural language
    def op_instruct(self, rgb, params, out, rel, progress, cancelled):
        plan = plan_instruction(str(params.get("text", ""))[:2000])
        result = {"plan": plan.to_dict()}
        if params.get("execute", False):
            dp = {"targets": plan.targets, "hair_strands": any(s.detail == "individual" for s in plan.steps)}
            dp.update({k: params[k] for k in ("strength", "seed", "detail") if k in params})
            result.update(self.op_decompose(rgb, dp, out, rel, progress, cancelled))
        else:
            progress(1.0, "Plano pronto para revisão")
        return result


def export_job(job_out: Path, fmt: str, rgb_size) -> tuple[bytes, str, str]:
    """Rebuild export files from a finished decompose/extract job directory."""
    man = json.loads((job_out / "manifest.json").read_text())
    W, H = man["canvas"]["width"], man["canvas"]["height"]
    layers = []
    for e in man["layers"]:
        rgba = np.array(Image.open(job_out / e["file"]).convert("RGBA"))
        l = Layer(name=e["name"], category=e["category"], rgba=rgba, z=e["z_order"], id=e["id"], visible=e["visible"],
                  reconstructed=e["reconstructed"], reconstruction_status=e["reconstruction_status"], parent_id=e.get("parent_id"),
                  group=e.get("group"), source=e.get("source", "auto"))
        layers.append(l)
    if fmt == "psd":
        return write_psd(layers, (W, H)), "image/vnd.adobe.photoshop", "mangalayer.psd"
    if fmt == "zip":
        return bundle_zip(layers, (W, H)), "application/zip", "mangalayer_layers.zip"
    if fmt == "ora":
        from .engine.export import ora_bytes

        return ora_bytes(layers, (W, H)), "image/openraster", "mangalayer.ora"
    if fmt == "sprites":
        from .engine.export import sprite_sheet

        sheet, atlas = sprite_sheet(layers)
        return sheet, "image/png", "spritesheet.png"
    raise ValueError("formato desconhecido")
