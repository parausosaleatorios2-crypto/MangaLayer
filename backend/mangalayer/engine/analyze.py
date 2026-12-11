"""Visual Understanding Engine (CPU heuristic parser).

Produces a semantic map of an anime / manga character: background, face,
eyes (with iris / pupil / highlight / lashes), eyebrows, mouth, nose, hair
(front / back), neck, arms, clothing clusters and held objects.

It exploits properties of cel-shaded illustration (flat fills, closed lineart,
skin holes where facial features are drawn). It is deterministic, needs no
GPU and is the fallback when See-through / SAM 2 are not installed. GPU
providers return the same `SemanticMap`, so the rest of the pipeline does not
care which one produced it.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Optional

import cv2
import numpy as np

from .imaging import border_background_mask, components, dilate, erode, holes_of, lab, lineart_mask

LABELS_PT = {
    "background": "Fundo",
    "face": "Rosto",
    "eye_left": "Olho esquerdo",
    "eye_right": "Olho direito",
    "iris_left": "Íris esquerda",
    "iris_right": "Íris direita",
    "pupil_left": "Pupila esquerda",
    "pupil_right": "Pupila direita",
    "highlight_left": "Brilho do olho esquerdo",
    "highlight_right": "Brilho do olho direito",
    "eyelash_left": "Cílios esquerdos",
    "eyelash_right": "Cílios direitos",
    "eyebrow_left": "Sobrancelha esquerda",
    "eyebrow_right": "Sobrancelha direita",
    "mouth": "Boca",
    "nose": "Nariz",
    "hair_front": "Cabelo da frente (franja)",
    "hair_back": "Cabelo de trás",
    "neck": "Pescoço",
    "body": "Corpo",
}

CATEGORY = {
    "background": "background",
    "face": "face",
    "eye": "eye",
    "iris": "iris",
    "pupil": "pupil",
    "highlight": "eye_highlight",
    "eyelash": "eyelash",
    "eyebrow": "eyebrow",
    "mouth": "mouth",
    "nose": "nose",
    "hair_front": "hair_front",
    "hair_back": "hair_back",
    "neck": "neck",
    "arm": "arm",
    "hand": "hand",
    "clothing": "clothing",
    "object": "object",
    "body": "body",
}


def category_of(key: str) -> str:
    base = key.split("_")[0] if not key.startswith("hair_") else key
    return CATEGORY.get(base, CATEGORY.get(key, "other"))


@dataclass
class Part:
    key: str
    mask: np.ndarray
    category: str
    label: str
    confidence: float = 0.5
    parent: Optional[str] = None


@dataclass
class SemanticMap:
    size: tuple[int, int]
    foreground: np.ndarray
    lines: np.ndarray
    parts: dict[str, Part] = field(default_factory=dict)
    depth: Optional[np.ndarray] = None
    face_region: Optional[np.ndarray] = None  # estimated full face area incl. occluded forehead
    provider: str = "mangalayer-heuristic"
    notes: list[str] = field(default_factory=list)

    def add(self, key, mask, confidence=0.5, parent=None, label=None, category=None):
        mask = mask.astype(bool)
        if mask.sum() < 3:
            return
        self.parts[key] = Part(
            key=key,
            mask=mask,
            category=category or category_of(key),
            label=label or LABELS_PT.get(key, key.replace("_", " ").capitalize()),
            confidence=confidence,
            parent=parent,
        )

    def summary(self) -> dict:
        return {
            "provider": self.provider,
            "width": self.size[0],
            "height": self.size[1],
            "parts": [
                {
                    "key": p.key,
                    "label": p.label,
                    "category": p.category,
                    "pixels": int(p.mask.sum()),
                    "confidence": round(p.confidence, 2),
                    "parent": p.parent,
                    "bbox": _bbox(p.mask),
                }
                for p in self.parts.values()
            ],
            "notes": self.notes,
        }


def _bbox(m: np.ndarray):
    ys, xs = np.nonzero(m)
    if xs.size == 0:
        return [0, 0, 0, 0]
    return [int(xs.min()), int(ys.min()), int(xs.max() - xs.min() + 1), int(ys.max() - ys.min() + 1)]


def skin_mask(rgb: np.ndarray) -> np.ndarray:
    hsv = cv2.cvtColor(rgb, cv2.COLOR_RGB2HSV).astype(np.int32)
    h, s, v = hsv[:, :, 0], hsv[:, :, 1], hsv[:, :, 2]
    warm = (h <= 22) | (h >= 172)
    return warm & (s >= 12) & (s <= 150) & (v >= 140)


class HeuristicAnalyzer:
    name = "mangalayer-heuristic"

    def analyze(self, rgb: np.ndarray) -> SemanticMap:
        H, W = rgb.shape[:2]
        lines = lineart_mask(rgb)
        bg = border_background_mask(rgb)
        fg = ~bg
        # keep meaningful foreground blobs only
        comps = components(fg, min_area=max(16, int(0.0005 * H * W)))
        fgc = np.zeros_like(fg)
        for c in comps:
            fgc |= c["mask"]
        fg = fgc
        sem = SemanticMap(size=(W, H), foreground=fg, lines=lines)
        sem.add("background", ~fg, confidence=0.9)
        if not fg.any():
            sem.notes.append("Nenhum personagem detectado em primeiro plano.")
            return sem

        L = lab(rgb)
        skin = skin_mask(rgb) & fg & ~lines
        skin = cv2.morphologyEx(skin.astype(np.uint8), cv2.MORPH_OPEN, np.ones((2, 2), np.uint8)).astype(bool)
        skin_comps = components(skin, min_area=max(20, int(0.002 * fg.sum())))
        fg_ys = np.nonzero(fg)[0]
        fg_top, fg_bot = fg_ys.min(), fg_ys.max()

        # ---- face: skin component with enclosed holes (eyes/mouth), biased to the top
        best, best_score = None, 0.0
        for c in skin_comps:
            hol = holes_of(c["mask"])
            hcs = components(hol, min_area=max(6, int(0.004 * c["area"])))
            rel_y = (c["centroid"][1] - fg_top) / max(1, fg_bot - fg_top)
            score = c["area"] * (1 + min(len(hcs), 4)) * (1.6 - rel_y)
            if score > best_score:
                best, best_score = c, score
        face_skin = best["mask"] if best else None
        used = np.zeros_like(fg)

        if face_skin is not None:
            face_holes = holes_of(face_skin)
            face_area = face_skin | face_holes
            # estimate full face area (forehead may be hidden under bangs) with an ellipse fit
            cnts, _ = cv2.findContours(face_area.astype(np.uint8), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
            face_region = face_area.copy()
            if cnts:
                # anime faces: width is reliable, the forehead is often hidden by bangs.
                # Model the full face as an ellipse anchored at the chin with height ~1.15 x width.
                fx0, fy0, fw0, fh0 = _bbox(face_area)
                full_h = max(fh0, int(1.15 * fw0))
                cx = fx0 + fw0 / 2.0
                cy = fy0 + fh0 - full_h / 2.0
                ell = np.zeros((H, W), np.uint8)
                cv2.ellipse(ell, (int(round(cx)), int(round(cy))), (int(fw0 / 2), int(full_h / 2)), 0, 0, 360, 1, -1)
                face_region = (ell.astype(bool) & fg) | face_area
            sem.face_region = face_region
            fx, fy, fw, fh = _bbox(face_area)
            self._face_features(sem, rgb, L, lines, face_skin, face_holes, (fx, fy, fw, fh))
            sem.add("face", face_area, confidence=0.75)
            used |= face_region
        else:
            sem.notes.append("Rosto não encontrado pela análise heurística; use seleção por toque.")

        # ---- hair: dominant non-skin colour hugging the top of the face
        if face_skin is not None:
            fx, fy, fw, fh = _bbox(sem.face_region if sem.face_region is not None else face_skin)
            band = np.zeros_like(fg)
            band[max(0, fy - int(0.35 * fh)) : fy + int(0.25 * fh), max(0, fx - int(0.1 * fw)) : fx + int(1.1 * fw)] = True
            cand = band & fg & ~skin & ~lines & ~self._feature_union(sem)
            if cand.sum() > 20:
                px = L[cand][:, 1:].astype(np.float32)
                # hair is usually 2 tones (light + shade): cluster chroma, keep significant clusters
                kk = 2 if len(px) >= 40 else 1
                crit = (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 20, 0.5)
                _, ids, cents = cv2.kmeans(px, kk, None, crit, 3, cv2.KMEANS_PP_CENTERS)
                cnt = np.bincount(ids.ravel(), minlength=kk)
                cents = [cents[i] for i in range(kk) if cnt[i] >= 0.15 * len(px)]
                hair_col = np.zeros_like(fg)
                for c0 in cents:
                    hair_col |= np.linalg.norm(L[:, :, 1:] - c0, axis=2) < 14
                hair_col &= fg & ~skin & ~self._feature_union(sem)
                seed = hair_col & band
                n, cc = cv2.connectedComponents(hair_col.astype(np.uint8), connectivity=8)
                ids = set(np.unique(cc[seed])) - {0}
                hair = np.isin(cc, list(ids)) & fg if ids else np.zeros_like(fg)
                hair &= ~skin
                # absorb strand lines enclosed by / hugging hair
                fr0 = sem.face_region if sem.face_region is not None else np.zeros_like(fg)
                hair |= holes_of(hair) & ~skin & fg & ~self._feature_union(sem) & ~fr0
                hair |= lines & dilate(hair & ~lines, 1) & ~dilate(face_skin, 1)
                hair &= ~self._feature_union(sem)
                if hair.sum() > 30:
                    fr = sem.face_region if sem.face_region is not None else face_skin
                    # split hair into line-bounded regions; regions lying over the face are bangs
                    from .imaging import flat_regions
                    regs = flat_regions(rgb, lines, tol=12.0)
                    front = np.zeros_like(hair)
                    for rid in np.unique(regs[hair & ~lines]):
                        if rid == 0:
                            continue
                        r = (regs == rid) & hair
                        if r.sum() and (r & dilate(fr, 3)).sum() / r.sum() > 0.12:
                            front |= r
                    front |= lines & hair & dilate(front, 1) & ~dilate(hair & ~lines & ~front, 0)
                    front |= holes_of(front) & hair
                    back = hair & ~front
                    if front.any():
                        sem.add("hair_front", front, confidence=0.6)
                    if back.any():
                        sem.add("hair_back", back, confidence=0.55)
                    used |= hair

            # neck: skin below face, horizontally centred
            for c in skin_comps:
                if face_skin is not None and c["mask"] is face_skin:
                    continue
                cx, cy = c["centroid"]
                if fy + fh * 0.7 < cy < fy + fh * 1.6 and fx < cx < fx + fw and c["bbox"][2] < fw * 0.8:
                    sem.add("neck", c["mask"] | (lines & dilate(c["mask"], 1)), confidence=0.5)
                    used |= c["mask"]
                    break

        # ---- arms / hands: remaining skin components, elongated or away from the head
        k = 1
        for c in skin_comps:
            if used[c["mask"]].mean() > 0.5:
                continue
            m = c["mask"]
            cnts, _ = cv2.findContours(m.astype(np.uint8), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
            if not cnts:
                continue
            (_, _), (rw, rh), _ = cv2.minAreaRect(max(cnts, key=cv2.contourArea))
            elong = max(rw, rh) / max(1.0, min(rw, rh))
            cat = "arm" if elong >= 1.8 else "hand"
            key = f"{cat}_{k}"
            sem.add(key, m | holes_of(m) | (lines & dilate(m, 1)), confidence=0.45,
                    label=("Braço " if cat == "arm" else "Mão ") + str(k), category=cat)
            used |= m
            k += 1

        # ---- objects (weapons): long, thin, low-saturation components
        rest = fg & ~used & ~self._all_parts(sem)
        hsv = cv2.cvtColor(rgb, cv2.COLOR_RGB2HSV)
        grey = (hsv[:, :, 1] < 40) & (hsv[:, :, 2] > 90) & rest & ~lines
        k = 1
        for c in components(grey, min_area=max(20, int(0.002 * fg.sum()))):
            cnts, _ = cv2.findContours(c["mask"].astype(np.uint8), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
            (_, _), (rw, rh), _ = cv2.minAreaRect(max(cnts, key=cv2.contourArea))
            if max(rw, rh) / max(1.0, min(rw, rh)) >= 4.0:
                m = c["mask"] | (lines & dilate(c["mask"], 1) & rest)
                sem.add(f"object_{k}", m, confidence=0.4, label=f"Objeto {k} (arma/acessório)", category="weapon")
                used |= m
                k += 1

        # ---- clothing: cluster remaining foreground colours
        rest = fg & ~used & ~self._all_parts(sem)
        rest_fill = rest & ~lines
        if rest_fill.sum() > 50:
            px = L[rest_fill].astype(np.float32)
            kk = int(min(4, max(1, rest_fill.sum() // 400)))
            crit = (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 30, 0.5)
            _, lab_ids, centers = cv2.kmeans(px, kk, None, crit, 3, cv2.KMEANS_PP_CENTERS)
            full = np.zeros(rest.shape, np.int32)
            full[rest_fill] = lab_ids.ravel() + 1
            n = 1
            for i in range(1, kk + 1):
                m = full == i
                if m.sum() < max(60, 0.03 * rest_fill.sum()):
                    continue
                m = cv2.morphologyEx(m.astype(np.uint8), cv2.MORPH_CLOSE, np.ones((3, 3), np.uint8)).astype(bool) & rest
                sem.add(f"clothing_{n}", m, confidence=0.4, label=f"Roupa {n}", category="clothing")
                n += 1
        sem.notes.append("Análise heurística (CPU). Para 23 camadas semânticas use o provedor See-through na GPU.")
        return sem

    # ------------------------------------------------------------------ helpers
    @staticmethod
    def _feature_union(sem: SemanticMap) -> np.ndarray:
        m = np.zeros(sem.foreground.shape, bool)
        for k, p in sem.parts.items():
            if p.category in ("eye", "iris", "pupil", "eye_highlight", "eyelash", "eyebrow", "mouth", "nose"):
                m |= p.mask
        return m

    @staticmethod
    def _all_parts(sem: SemanticMap) -> np.ndarray:
        m = np.zeros(sem.foreground.shape, bool)
        for k, p in sem.parts.items():
            if p.category != "background":
                m |= p.mask
        return m

    def _face_features(self, sem, rgb, L, lines, face_skin, face_holes, fbox):
        fx, fy, fw, fh = fbox
        face_area = face_skin | face_holes
        hcs = components(face_holes, min_area=max(6, int(0.003 * face_area.sum())))
        eyes = []
        for c in hcs:
            cx, cy = c["centroid"]
            rel = (cy - fy) / max(1, fh)
            bw, bh = c["bbox"][2], c["bbox"][3]
            if 0.2 < rel < 0.78 and bw > 0.08 * fw and bh > 0.05 * fh:
                eyes.append(c)
        eyes = sorted(eyes, key=lambda c: -c["area"])[:4]
        pair = None
        for i in range(len(eyes)):
            for j in range(i + 1, len(eyes)):
                a, b = eyes[i], eyes[j]
                if abs(a["centroid"][1] - b["centroid"][1]) < 0.16 * fh and abs(a["centroid"][0] - b["centroid"][0]) > 0.18 * fw:
                    ratio = min(a["area"], b["area"]) / max(a["area"], b["area"])
                    if ratio > 0.35:
                        pair = (a, b)
                        break
            if pair:
                break
        if pair is None and eyes:
            pair = (eyes[0],)
        taken = np.zeros_like(face_skin)
        eye_y = None
        if pair:
            for c in sorted(pair, key=lambda c: c["centroid"][0]):
                side = "left" if c["centroid"][0] < fx + fw / 2 else "right"
                if f"eye_{side}" in sem.parts:
                    side = "right" if side == "left" else "left"
                m = c["mask"]
                # include lash / outline strokes that hug the eye
                m = m | (lines & dilate(m, 2) & face_area)
                self._eye_subparts(sem, rgb, L, lines, m, side)
                sem.add(f"eye_{side}", m, confidence=0.7)
                taken |= m
                eye_y = c["bbox"][1] if eye_y is None else min(eye_y, c["bbox"][1])
        rest = [c for c in hcs if not (c["mask"] & taken).any()]
        # eyebrows: holes above the eyes
        if eye_y is not None:
            for c in rest:
                cx, cy = c["centroid"]
                if cy < eye_y and c["bbox"][2] > c["bbox"][3]:
                    side = "left" if cx < fx + fw / 2 else "right"
                    if f"eyebrow_{side}" not in sem.parts:
                        sem.add(f"eyebrow_{side}", c["mask"] | (lines & dilate(c["mask"], 1) & face_area), confidence=0.5)
                        taken |= c["mask"]
        # mouth & nose: holes in the lower face
        lower = [c for c in rest if not (c["mask"] & taken).any() and (c["centroid"][1] - fy) / max(1, fh) > 0.55]
        lower.sort(key=lambda c: -c["area"])
        if lower:
            m = lower[0]["mask"]
            sem.add("mouth", m | (lines & dilate(m, 1) & face_area), confidence=0.55)
            taken |= m
            for c in lower[1:]:
                if c["centroid"][1] < lower[0]["centroid"][1]:
                    sem.add("nose", c["mask"], confidence=0.35)
                    break

    def _eye_subparts(self, sem, rgb, L, lines, eye, side):
        if eye.sum() < 30:
            return
        Ls = L[:, :, 0]
        chroma = np.linalg.norm(L[:, :, 1:] - 128.0, axis=2)
        inner = erode(eye, 1)
        highlight = inner & (Ls > 235) & (chroma < 12)
        hl = np.zeros_like(eye)
        for c in components(highlight, min_area=2):
            if c["area"] < 0.15 * eye.sum():  # big white = sclera, small white = highlight
                hl |= c["mask"]
        iris = inner & (chroma > 22) & ~hl
        iris_c = components(iris, min_area=4)
        iris = iris_c[0]["mask"] if iris_c else np.zeros_like(eye)
        pupil = np.zeros_like(eye)
        if iris.any():
            iris_full = iris | holes_of(iris)
            pupil = iris_full & (Ls < np.percentile(Ls[iris_full], 25) + 8) & ~hl & ~iris
            pc = components(pupil | (holes_of(iris) & (Ls < 90)), min_area=3)
            pupil = pc[0]["mask"] if pc else np.zeros_like(eye)
            iris = iris_full & ~pupil & ~hl
        # lashes = thick dark strokes in the top part of the eye
        ys = np.nonzero(eye)[0]
        top = np.zeros_like(eye)
        top[ys.min() : ys.min() + max(2, int(0.45 * (ys.max() - ys.min() + 1)))] = True
        lash = eye & lines & top & ~iris & ~pupil
        if iris.any():
            sem.add(f"iris_{side}", iris, confidence=0.55, parent=f"eye_{side}")
        if pupil.any():
            sem.add(f"pupil_{side}", pupil, confidence=0.5, parent=f"eye_{side}")
        if hl.any():
            sem.add(f"highlight_{side}", hl, confidence=0.5, parent=f"eye_{side}")
        if lash.sum() > 4:
            sem.add(f"eyelash_{side}", lash, confidence=0.45, parent=f"eye_{side}")
