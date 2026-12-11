"""Low-level image helpers tuned for manga / anime artwork (flat fills + dark lineart)."""
from __future__ import annotations

import cv2
import numpy as np


def to_rgb(img: np.ndarray) -> np.ndarray:
    if img.ndim == 2:
        return np.repeat(img[:, :, None], 3, axis=2)
    if img.shape[2] == 4:
        a = img[:, :, 3:4].astype(np.float32) / 255.0
        rgb = img[:, :, :3].astype(np.float32) * a + 255.0 * (1 - a)  # flatten on white
        return rgb.astype(np.uint8)
    return img[:, :, :3].copy()


def luma(rgb: np.ndarray) -> np.ndarray:
    return cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)


def lineart_mask(rgb: np.ndarray, sensitivity: float = 0.5) -> np.ndarray:
    """Dark, thin strokes. Combines absolute darkness with local contrast (adaptive)."""
    g = luma(rgb).astype(np.float32)
    dark = g < (60 + 60 * sensitivity)
    blur = cv2.GaussianBlur(g, (0, 0), 3)
    local = (blur - g) > (25 - 15 * sensitivity)
    m = dark | (local & (g < 150))
    # strokes are thin: drop wide dark fills (dark hair shading, black clothing, pupils)
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (9, 9))
    wide = cv2.morphologyEx(m.astype(np.uint8), cv2.MORPH_OPEN, k).astype(bool)
    # ...but keep strokes drawn on top of / next to dark fills (clearly darker than surroundings)
    med = cv2.medianBlur(g.astype(np.uint8), 15).astype(np.float32)
    darker = (med - g) > 18
    # near-black ink up to ~12 px thick (junctions, bold outlines) is always lineart
    k2 = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (13, 13))
    very_dark = g < 50
    wide2 = cv2.morphologyEx(very_dark.astype(np.uint8), cv2.MORPH_OPEN, k2).astype(bool)
    return (m & ~wide) | (wide & darker & dark) | (very_dark & ~wide2)


def lab(rgb: np.ndarray) -> np.ndarray:
    return cv2.cvtColor(rgb, cv2.COLOR_RGB2LAB).astype(np.float32)


def border_background_mask(rgb: np.ndarray, tol: float = 14.0) -> np.ndarray:
    """Background = colours connected to the image border and close to the border palette."""
    h, w = rgb.shape[:2]
    L = lab(rgb)
    sides = [L[0], L[-1], L[:, 0], L[:, -1]]
    border = np.concatenate(sides, axis=0)
    # dominant border colours: quantised bins that cover >= 5% of at least two sides
    # (a character cut by the frame touches one side; real background touches several)
    q_sides = [np.round(sd / 8.0).astype(np.int32) for sd in sides]
    q = np.concatenate(q_sides, axis=0)
    keys, inv, counts = np.unique(q, axis=0, return_inverse=True, return_counts=True)
    inv = inv.ravel()
    centers = []
    for i, key in enumerate(keys):
        present = sum(1 for qs in q_sides if (np.all(qs == key, axis=1)).mean() >= 0.05)
        if present >= 2 or (counts[i] >= 0.5 * len(border)):
            centers.append(border[inv == i].mean(axis=0))
    if not centers:
        centers = [np.median(border, axis=0)]
    close = np.zeros((h, w), bool)
    for c in centers:
        close |= np.linalg.norm(L - c[None, None, :], axis=2) < tol
    # keep only the parts connected to the border
    n, cc = cv2.connectedComponents(close.astype(np.uint8), connectivity=4)
    edge_labels = set(np.unique(np.concatenate([cc[0], cc[-1], cc[:, 0], cc[:, -1]]))) - {0}
    bg = np.isin(cc, list(edge_labels)) if edge_labels else np.zeros_like(close)
    return bg


def flat_regions(rgb: np.ndarray, lines: np.ndarray, tol: float = 10.0, min_area: int = 12):
    """Split the image into flat-colour regions separated by lineart.

    Returns labels (int32 HxW, 0 = lineart / tiny specks). Quantise-then-connect:
    robust on cel shading, where each tone is a flat patch bounded by lines.
    """
    from skimage.measure import label as sk_label

    L = lab(rgb)
    q = np.round(L / tol).astype(np.int64)
    key = q[:, :, 0] * 1_000_003 + q[:, :, 1] * 1009 + q[:, :, 2]
    key[lines] = -1
    labels = sk_label(key, background=-1, connectivity=1).astype(np.int32)
    areas = np.bincount(labels.ravel())
    small = areas < min_area
    small[0] = True
    labels[small[labels]] = 0
    return labels


def holes_of(mask: np.ndarray) -> np.ndarray:
    """Pixels enclosed by `mask` that are not part of it (filled interior minus mask)."""
    m = mask.astype(np.uint8)
    h, w = m.shape
    ff = np.zeros((h + 4, w + 4), np.uint8)
    inv = (1 - m).copy()
    # flood the outside from a padded border
    padded = np.pad(inv, 1, constant_values=1)
    cv2.floodFill(padded, ff, (0, 0), 2, flags=4)
    outside = padded[1:-1, 1:-1] == 2
    return (~outside) & (~mask.astype(bool))


def components(mask: np.ndarray, min_area: int = 1):
    n, cc, stats, cent = cv2.connectedComponentsWithStats(mask.astype(np.uint8), connectivity=8)
    out = []
    for i in range(1, n):
        if stats[i, cv2.CC_STAT_AREA] >= min_area:
            out.append(
                {
                    "mask": cc == i,
                    "area": int(stats[i, cv2.CC_STAT_AREA]),
                    "bbox": tuple(int(v) for v in stats[i, :4]),
                    "centroid": (float(cent[i, 0]), float(cent[i, 1])),
                }
            )
    out.sort(key=lambda c: -c["area"])
    return out


def dilate(mask: np.ndarray, r: int) -> np.ndarray:
    if r <= 0:
        return mask.astype(bool)
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))
    return cv2.dilate(mask.astype(np.uint8), k).astype(bool)


def erode(mask: np.ndarray, r: int) -> np.ndarray:
    if r <= 0:
        return mask.astype(bool)
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))
    return cv2.erode(mask.astype(np.uint8), k).astype(bool)


def adjust_mask(mask: np.ndarray, expand: int = 0) -> np.ndarray:
    """Positive = expand, negative = contract (pixels)."""
    return dilate(mask, expand) if expand >= 0 else erode(mask, -expand)


def soft_alpha(mask: np.ndarray, feather: float = 0.8) -> np.ndarray:
    """Anti-aliased alpha from a binary mask (keeps hard interior, softens 1px edge)."""
    if feather <= 0:
        return mask.astype(np.float32)
    f = cv2.GaussianBlur(mask.astype(np.float32), (0, 0), feather)
    f[mask.astype(bool) & (f < 0.5)] = 0.5
    return np.clip(f, 0, 1)


def refine_edges(mask: np.ndarray, rgb: np.ndarray, radius: int = 2) -> np.ndarray:
    """Snap a coarse mask to image edges (guided by colour) – cheap guided-filter variant."""
    g = luma(rgb).astype(np.float32) / 255.0
    m = mask.astype(np.float32)
    r = max(1, radius)
    try:
        ref = cv2.ximgproc.guidedFilter(g, m, r, 1e-3)  # type: ignore[attr-defined]
    except Exception:
        mean_g = cv2.blur(g, (2 * r + 1, 2 * r + 1))
        mean_m = cv2.blur(m, (2 * r + 1, 2 * r + 1))
        cov = cv2.blur(g * m, (2 * r + 1, 2 * r + 1)) - mean_g * mean_m
        var = cv2.blur(g * g, (2 * r + 1, 2 * r + 1)) - mean_g * mean_g
        a = cov / (var + 1e-3)
        b = mean_m - a * mean_g
        ref = cv2.blur(a, (2 * r + 1, 2 * r + 1)) * g + cv2.blur(b, (2 * r + 1, 2 * r + 1))
    return np.clip(ref, 0, 1) > 0.5
