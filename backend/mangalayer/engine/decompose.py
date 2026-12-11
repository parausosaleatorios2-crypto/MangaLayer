"""Decomposition orchestrator: semantic map -> ordered, reconstructed, animation-ready layers.

Steps
1. Ownership: every foreground pixel is assigned to exactly one part, front-most
   first (pupil > iris > eye > ... > clothing). Remaining outline pixels go to the
   nearest part so contours travel with the shape they bound.
2. Occlusion & ordering: z from category priors, refined with depth when the
   provider supplies it (Marigold / See-through).
3. Hidden-surface reconstruction: for each layer, the area *behind* layers in
   front of it that lies inside its own silhouette hull (and is mostly enclosed by
   it) is redrawn by the Intelligent Redraw Engine using only that layer's pixels
   as context. Background behind the character is rebuilt the same way.
4. Face variants: face without eyes / mouth / eyebrows / clean base, kept as
   hidden alternates next to the primary (feature-free) face.
"""
from __future__ import annotations

import time
from dataclasses import dataclass, field
from typing import Callable, Iterable, Optional

import cv2
import numpy as np
from scipy import ndimage

from .analyze import HeuristicAnalyzer, SemanticMap
from .imaging import dilate
from .inpaint import ClassicalInpainter, Inpainter
from .layers import Z_PRIORS, Layer, composite, layer_from_mask, psnr

# owner priority: earlier = in front when parts overlap
PRIORITY = [
    "eye_highlight", "pupil", "iris", "eyelash", "eye", "eyebrow", "mouth", "nose",
    "hair_front", "weapon", "object", "accessory", "hand", "arm", "face", "ear", "neck",
    "clothing", "hair_back", "body", "leg", "other",
]

TARGET_GROUPS = {
    "all": None,
    "face": {"eye", "iris", "pupil", "eye_highlight", "eyelash", "eyebrow", "mouth", "nose", "face"},
    "eyes": {"eye", "iris", "pupil", "eye_highlight", "eyelash"},
    "eyebrows": {"eyebrow"},
    "mouth": {"mouth"},
    "hair": {"hair_front", "hair_back"},
    "body": {"arm", "hand", "neck", "leg", "body"},
    "arms": {"arm", "hand"},
    "clothing": {"clothing"},
    "objects": {"weapon", "object", "accessory"},
}
EYE_DETAIL = {"iris", "pupil", "eye_highlight", "eyelash"}

ProgressFn = Callable[[float, str], None]


@dataclass
class DecomposeOptions:
    targets: Iterable[str] = ("all",)
    detail: str = "detailed"  # basic | detailed
    reconstruct: bool = True
    strength: float = 1.0
    seed: int = 0
    face_variants: bool = True
    background_plate: bool = True
    hair_strands: bool = False  # split hair into individual line-bounded locks


@dataclass
class DecomposeResult:
    layers: list[Layer]
    semantic: SemanticMap
    stats: dict = field(default_factory=dict)


def _wanted_categories(opts: DecomposeOptions) -> Optional[set[str]]:
    cats: set[str] = set()
    for t in opts.targets:
        g = TARGET_GROUPS.get(t, {t})
        if g is None:
            return None
        cats |= g
    return cats


def _hull(mask: np.ndarray) -> np.ndarray:
    """Convex hull of all pieces together (a shirt split in two by an arm is still one shirt)."""
    pts = cv2.findNonZero(mask.astype(np.uint8))
    out = np.zeros(mask.shape, np.uint8)
    if pts is not None and len(pts) >= 3:
        cv2.fillPoly(out, [cv2.convexHull(pts)], 1)
    return out.astype(bool)


def assign_ownership(sem: SemanticMap, wanted: Optional[set[str]], detail: str) -> list[tuple[str, str, str, np.ndarray]]:
    """Returns [(key, label, category, owned_mask)] – disjoint masks covering the foreground."""
    parts = list(sem.parts.values())
    fg = sem.foreground
    H, W = fg.shape

    def effective_cat(p):
        c = p.category
        if detail == "basic" and c in EYE_DETAIL:
            return None  # merged into the eye
        if wanted is not None and c not in wanted:
            return None
        return c

    order = {c: i for i, c in enumerate(PRIORITY)}
    selected = [p for p in parts if p.category != "background" and effective_cat(p) is not None]
    # when separating facial features we must also separate the face (to reconstruct it)
    if wanted is not None and wanted & TARGET_GROUPS["face"] and "face" in sem.parts and sem.parts["face"] not in selected:
        selected.append(sem.parts["face"])
    selected.sort(key=lambda p: order.get(p.category, len(order)))

    claimed = np.zeros((H, W), bool)
    owned: list[tuple[str, str, str, np.ndarray]] = []
    for p in selected:
        m = p.mask & fg & ~claimed
        if p.category == "face" and sem.face_region is not None:
            m = (p.mask | (sem.face_region & ~claimed & ~sem.lines)) & fg & ~claimed
        if m.sum() < 3:
            continue
        owned.append((p.key, p.label, p.category, m))
        claimed |= m
    rest = fg & ~claimed
    if rest.any() and owned:
        # outline pixels go to the FRONT-most part among the nearest ones (within 10 px):
        # the face outline belongs to the face (not the hair behind it), etc.
        dists = np.stack([ndimage.distance_transform_edt(~m) for (_, _, _, m) in owned], axis=0)
        cand = rest & sem.lines
        cand |= rest & dilate(sem.lines, 1)
        if cand.any():
            d = dists[:, cand]  # parts x pixels (owned is sorted front-first)
            dmin = d.min(axis=0)
            # tolerance grows with the local stroke width so a thick outline goes to one owner
            half = ndimage.maximum_filter(ndimage.distance_transform_edt(sem.lines), size=7)[cand]
            tol = 3 + 2 * half
            ok = (d <= dmin[None, :] + tol[None, :]) & (d <= 10 + 2 * half[None, :])
            first = np.argmax(ok, axis=0)
            has = ok.any(axis=0)
            ys, xs = np.nonzero(cand)
            for i in range(len(owned)):
                sel = has & (first == i)
                if sel.any():
                    owned[i][3][ys[sel], xs[sel]] = True
            assigned = np.zeros_like(rest)
            assigned[ys[has], xs[has]] = True
            rest &= ~assigned
    if rest.sum() >= 3:
        label = "Personagem (restante)" if wanted is not None else "Corpo"
        owned.append(("body_rest", label, "body", rest))
    return owned


def decompose(
    rgb: np.ndarray,
    opts: Optional[DecomposeOptions] = None,
    analyzer=None,
    inpainter: Optional[Inpainter] = None,
    semantic: Optional[SemanticMap] = None,
    progress: Optional[ProgressFn] = None,
    cancelled: Callable[[], bool] = lambda: False,
) -> DecomposeResult:
    opts = opts or DecomposeOptions()
    analyzer = analyzer or HeuristicAnalyzer()
    inpainter = inpainter or ClassicalInpainter()
    t0 = time.time()
    prog = progress or (lambda f, s: None)
    H, W = rgb.shape[:2]

    prog(0.05, "Analisando a ilustração")
    sem = semantic or analyzer.analyze(rgb)
    if cancelled():
        raise InterruptedError
    provided = getattr(sem, "provided_layers", None)
    if provided:
        return _from_provided(rgb, sem, provided, opts, inpainter, prog, t0)
    prog(0.25, "Separando componentes")
    wanted = _wanted_categories(opts)
    owned = assign_ownership(sem, wanted, opts.detail)
    if opts.hair_strands:
        owned = _split_strands(rgb, sem, owned)

    layers: list[Layer] = []
    by_key: dict[str, Layer] = {}
    for key, label, cat, m in owned:
        lay = layer_from_mask(rgb, m, label, cat)
        lay.source = sem.provider
        parent = sem.parts[key].parent if key in sem.parts else None
        lay.group = {
            "eye": "Olhos", "iris": "Olhos", "pupil": "Olhos", "eye_highlight": "Olhos", "eyelash": "Olhos",
            "eyebrow": "Rosto", "mouth": "Rosto", "nose": "Rosto", "face": "Rosto",
            "hair_front": "Cabelo", "hair_back": "Cabelo", "arm": "Corpo", "hand": "Corpo", "neck": "Corpo",
            "clothing": "Roupas", "weapon": "Objetos", "object": "Objetos", "accessory": "Objetos",
        }.get(cat, "Corpo")
        lay._key = key  # type: ignore[attr-defined]
        lay._parent_key = parent  # type: ignore[attr-defined]
        layers.append(lay)
        by_key[key] = lay
    for lay in layers:
        pk = getattr(lay, "_parent_key", None)
        if pk and pk in by_key:
            lay.parent_id = by_key[pk].id

    # ---- ordering (priors + optional depth refinement)
    _order(layers, sem)

    # ---- background layer
    bg_mask = ~sem.foreground
    bg = layer_from_mask(rgb, bg_mask, "Fundo", "background")
    bg.z = -1
    bg.group = "Fundo"
    stats = {"reconstructed_layers": 0, "reconstructed_pixels": 0}

    if opts.reconstruct:
        # hidden-surface reconstruction for each layer, back to front
        ordered = sorted(layers, key=lambda l: l.z)
        n = max(1, len(ordered))
        for i, lay in enumerate(ordered):
            if cancelled():
                raise InterruptedError
            prog(0.3 + 0.55 * i / n, f"Reconstruindo: {lay.name}")
            front = np.zeros((H, W), bool)
            for other in layers:
                if other.z > lay.z:
                    front |= other.alpha > 0
            own = lay.alpha > 0
            region = _hull(own)
            if lay.category == "face" and sem.face_region is not None:
                region |= sem.face_region
            hidden = region & front & ~own
            hidden = _enclosed(hidden, own)
            if hidden.sum() < 3:
                continue
            ctx = own
            filled = inpainter.inpaint(rgb, hidden, context=ctx, strength=opts.strength, seed=opts.seed,
                                       preserve_lines=lay.category not in ("face",))
            lay.rgba[hidden, :3] = filled[hidden]
            lay.rgba[hidden, 3] = 255
            lay.reconstructed = True
            lay.reconstruction_status = "reconstructed"
            stats["reconstructed_layers"] += 1
            stats["reconstructed_pixels"] += int(hidden.sum())
        if opts.background_plate and sem.foreground.any():
            prog(0.88, "Reconstruindo o fundo")
            filled = inpainter.inpaint(rgb, sem.foreground, context=bg_mask, strength=1.0, seed=opts.seed, preserve_lines=False)
            bg.rgba[sem.foreground, :3] = filled[sem.foreground]
            bg.rgba[sem.foreground, 3] = 255
            bg.reconstructed = True
            bg.reconstruction_status = "reconstructed"

    # ---- face variants (hidden alternates)
    face = next((l for l in layers if l.category == "face"), None)
    if face is not None and opts.face_variants:
        prog(0.92, "Gerando variações do rosto")
        layers.extend(_face_variants(rgb, face, layers, sem, inpainter, opts))

    all_layers = [bg] + layers
    _name_uniquely(all_layers)
    comp = composite([l for l in all_layers if l.group != "Variações do rosto"], (W, H))
    stats["composite_psnr"] = round(psnr(comp[:, :, :3], rgb), 2)
    stats["layer_count"] = len(all_layers)
    stats["seconds"] = round(time.time() - t0, 2)
    stats["provider"] = sem.provider
    stats["inpainter"] = getattr(inpainter, "name", "unknown")
    prog(1.0, "Concluído")
    return DecomposeResult(layers=all_layers, semantic=sem, stats=stats)


def _from_provided(rgb, sem, provided, opts, inpainter, prog, t0) -> DecomposeResult:
    """Layers already decomposed + inpainted by a model (See-through): keep them, add the rest."""
    H, W = rgb.shape[:2]
    layers = []
    for key, label, cat, rgba, order in provided:
        lay = Layer(name=label, category=cat, rgba=rgba.astype(np.uint8), z=(order + 1) * 10, source=sem.provider,
                    reconstructed=True, reconstruction_status="inferred")
        layers.append(lay)
    bg = layer_from_mask(rgb, ~sem.foreground, "Fundo", "background")
    bg.z = -1
    if opts.reconstruct and opts.background_plate and sem.foreground.any():
        prog(0.85, "Reconstruindo o fundo")
        filled = inpainter.inpaint(rgb, sem.foreground, context=~sem.foreground, strength=1.0, seed=opts.seed, preserve_lines=False)
        bg.rgba[sem.foreground, :3] = filled[sem.foreground]
        bg.rgba[sem.foreground, 3] = 255
        bg.reconstructed = True
        bg.reconstruction_status = "reconstructed"
    all_layers = [bg] + layers
    _name_uniquely(all_layers)
    comp = composite(all_layers, (W, H))
    stats = {"composite_psnr": round(psnr(comp[:, :, :3], rgb), 2), "layer_count": len(all_layers),
             "seconds": round(time.time() - t0, 2), "provider": sem.provider, "inpainter": getattr(inpainter, "name", "?")}
    prog(1.0, "Concluído")
    return DecomposeResult(layers=all_layers, semantic=sem, stats=stats)


def _split_strands(rgb, sem, owned):
    """Split hair layers into locks bounded by lineart (each lock = its own layer)."""
    from .imaging import flat_regions

    out = []
    for key, label, cat, m in owned:
        if cat not in ("hair_front", "hair_back"):
            out.append((key, label, cat, m))
            continue
        regs = flat_regions(rgb, sem.lines, tol=40.0, min_area=max(20, int(0.01 * m.sum())))
        ids = [r for r in np.unique(regs[m & ~sem.lines]) if r]
        if len(ids) < 2:
            out.append((key, label, cat, m))
            continue
        lab = np.zeros(m.shape, np.int32)
        for i, r in enumerate(ids):
            lab[(regs == r) & m] = i + 1
        _, (iy, ix) = ndimage.distance_transform_edt(lab == 0, return_indices=True)
        full = lab[iy, ix] * m  # strokes / specks go to the nearest lock
        for i in range(len(ids)):
            mm = full == i + 1
            if mm.sum() >= 3:
                out.append((f"{key}_{i + 1}", f"{label} – mecha {i + 1}", cat, mm))
    return out


def _enclosed(hidden: np.ndarray, own: np.ndarray, min_ratio: float = 0.3) -> np.ndarray:
    """Keep hidden components whose boundary is mostly shared with the layer itself."""
    out = np.zeros_like(hidden)
    n, cc = cv2.connectedComponents(hidden.astype(np.uint8), connectivity=8)
    ring_src = dilate(own, 1)
    for i in range(1, n):
        m = cc == i
        ring = dilate(m, 1) & ~m
        if ring.sum() == 0:
            continue
        if (ring & ring_src).sum() / ring.sum() >= min_ratio:
            out |= m
    return out


def _order(layers: list[Layer], sem: SemanticMap) -> None:
    for i, lay in enumerate(layers):
        lay.z = Z_PRIORS.get(lay.category, 45) * 10
    if sem.depth is not None:
        # Marigold-style depth: larger value = nearer. Break ties / reorder within ±5 prior steps.
        for lay in layers:
            m = lay.alpha > 0
            if m.any():
                lay.z += int(np.clip(np.median(sem.depth[m]) * 40, -40, 40))
    # stable integer ranks
    for rank, lay in enumerate(sorted(layers, key=lambda l: l.z)):
        lay.z = (rank + 1) * 10


def _face_variants(rgb, face: Layer, layers, sem, inpainter, opts) -> list[Layer]:
    """Alternate faces built from the clean base (all features removed, forehead redrawn)
    plus the original feature pixels that each variant keeps."""
    base = face.rgba
    groups = {"eyes": ("eye", "iris", "pupil", "eye_highlight", "eyelash"), "mouth": ("mouth",),
              "eyebrows": ("eyebrow",), "nose": ("nose",)}
    feats = {k: np.zeros(base.shape[:2], bool) for k in groups}
    for l in layers:
        for k, cats in groups.items():
            if l.category in cats:
                feats[k] |= l.alpha > 0

    def build(keep: list[str]) -> np.ndarray:
        v = base.copy()
        for k in keep:
            m = feats[k]
            v[m, :3] = rgb[m]
            v[m, 3] = 255
        return v

    specs = [
        ("Rosto sem olhos", ["mouth", "eyebrows", "nose"], "eyes"),
        ("Rosto sem boca", ["eyes", "eyebrows", "nose"], "mouth"),
        ("Rosto sem sobrancelhas", ["eyes", "mouth", "nose"], "eyebrows"),
    ]
    out = []
    for name, keep, removed in specs:
        if not feats[removed].any():
            continue
        out.append(Layer(name=name, category="face_clean", rgba=build(keep), z=face.z, visible=False, reconstructed=True,
                         reconstruction_status="reconstructed", group="Variações do rosto", parent_id=face.id))
    out.append(Layer(name="Base limpa do rosto", category="face_clean", rgba=base.copy(), z=face.z, visible=False,
                     reconstructed=face.reconstructed, reconstruction_status=face.reconstruction_status,
                     group="Variações do rosto", parent_id=face.id))
    out.append(Layer(name="Rosto original", category="face", rgba=build(list(groups)), z=face.z, visible=False,
                     group="Variações do rosto", parent_id=face.id, reconstruction_status="original"))
    return out


def _name_uniquely(layers: list[Layer]) -> None:
    seen: dict[str, int] = {}
    for l in layers:
        if l.name in seen:
            seen[l.name] += 1
            l.name = f"{l.name} {seen[l.name]}"
        else:
            seen[l.name] = 1
