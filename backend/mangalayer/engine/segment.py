"""Precision Segmentation Engine – CPU implementation of point / box prompts.

Behaves like SAM's prompt interface (positive points, negative points, box) but
uses the structure of cel-shaded artwork: a positive tap grows through regions
of similar colour and stops at lineart. GPU deployments swap in SAM 2 through
the same `Segmenter` protocol.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Optional, Protocol, Sequence

import cv2
import numpy as np

from .imaging import adjust_mask, dilate, flat_regions, holes_of, lab, lineart_mask, refine_edges


@dataclass
class Prompt:
    points: Sequence[tuple[float, float, int]] = ()  # (x, y, label) label 1 = positive, 0 = negative
    box: Optional[tuple[float, float, float, float]] = None  # x0, y0, x1, y1
    tolerance: float = 18.0  # colour tolerance (Lab distance)
    include_lines: bool = True  # absorb enclosed/adjacent lineart into the selection
    expand: int = 0
    multi_region: bool = True  # grow across touching regions of similar colour


class Segmenter(Protocol):
    name: str

    def segment(self, rgb: np.ndarray, prompt: Prompt) -> np.ndarray: ...


@dataclass
class ClassicalSegmenter:
    name: str = "mangalayer-regiongrow"

    def _grow(self, rgb, labels, L, lines, x, y, tol, multi) -> np.ndarray:
        h, w = labels.shape
        x = int(np.clip(round(x), 0, w - 1))
        y = int(np.clip(round(y), 0, h - 1))
        lab_id = labels[y, x]
        if lab_id == 0:  # tapped on a line: pick the stroke itself (connected dark pixels)
            n, cc = cv2.connectedComponents(lines.astype(np.uint8), connectivity=8)
            return cc == cc[y, x] if cc[y, x] else np.zeros((h, w), bool)
        sel = labels == lab_id
        if not multi:
            return sel
        seed_col = L[sel].mean(axis=0)
        # BFS over the region adjacency graph, accepting neighbours within tolerance
        accepted = {int(lab_id)}
        frontier = [int(lab_id)]
        cur = sel.copy()
        for _ in range(64):
            if not frontier:
                break
            ring = dilate(cur, 2) & ~cur
            cand = np.unique(labels[ring])
            frontier = []
            for c in cand:
                c = int(c)
                if c == 0 or c in accepted:
                    continue
                m = labels == c
                if np.linalg.norm(L[m].mean(axis=0) - seed_col) <= tol:
                    accepted.add(c)
                    frontier.append(c)
                    cur |= m
        return cur

    def segment(self, rgb: np.ndarray, prompt: Prompt) -> np.ndarray:
        h, w = rgb.shape[:2]
        lines = lineart_mask(rgb)
        labels = flat_regions(rgb, lines)
        L = lab(rgb)
        pos = [p for p in prompt.points if p[2] == 1]
        neg = [p for p in prompt.points if p[2] == 0]
        mask = np.zeros((h, w), bool)

        if prompt.box is not None and not pos:
            x0, y0, x1, y1 = [int(round(v)) for v in prompt.box]
            x0, x1 = sorted((max(0, x0), min(w - 1, x1)))
            y0, y1 = sorted((max(0, y0), min(h - 1, y1)))
            inbox = np.zeros((h, w), bool)
            inbox[y0 : y1 + 1, x0 : x1 + 1] = True
            # objects inside a box: flat regions that lie (almost) entirely inside it
            ids, total = np.unique(labels, return_counts=True)
            inside = np.bincount(labels[inbox].ravel(), minlength=labels.max() + 1)
            keep = [i for i, t in zip(ids, total) if i and inside[i] >= 0.9 * t]
            mask = np.isin(labels, keep) if keep else mask
            if not mask.any():
                gc = np.full((h, w), cv2.GC_BGD, np.uint8)
                gc[inbox] = cv2.GC_PR_FGD
                bgd, fgd = np.zeros((1, 65), np.float64), np.zeros((1, 65), np.float64)
                try:
                    cv2.grabCut(cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR), gc, None, bgd, fgd, 5, cv2.GC_INIT_WITH_MASK)
                    mask = (gc == cv2.GC_FGD) | (gc == cv2.GC_PR_FGD)
                except cv2.error:
                    mask = inbox.copy()
            # ignore the background colour inside the box
            from .imaging import border_background_mask

            mask &= ~border_background_mask(rgb)
        for x, y, _ in pos:
            mask |= self._grow(rgb, labels, L, lines, x, y, prompt.tolerance, prompt.multi_region)
        if prompt.box is not None and pos:
            x0, y0, x1, y1 = [int(round(v)) for v in prompt.box]
            clip = np.zeros_like(mask)
            clip[max(0, y0) : y1 + 1, max(0, x0) : x1 + 1] = True
            mask &= clip
        for x, y, _ in neg:
            mask &= ~self._grow(rgb, labels, L, lines, x, y, prompt.tolerance, False)  # negatives are local

        if prompt.include_lines and mask.any():
            # enclosed details (pupil lines, highlights) and the 1-2 px contour hugging the region
            # the region's outline closes it: absorb what it encloses (iris inside sclera, pupil, highlight)
            closed = mask | (lines & dilate(mask, 3))
            # whole strokes touching the selection (e.g. the eye outline) when they are small
            n, cc, st, _ = cv2.connectedComponentsWithStats(lines.astype(np.uint8), connectivity=8)
            touch = np.unique(cc[dilate(mask, 2) & lines])
            for t in touch:
                if t and st[t, cv2.CC_STAT_AREA] <= 2 * max(1, mask.sum()):
                    closed |= cc == t
            hol = holes_of(closed)
            if hol.sum() <= 3 * max(1, mask.sum()):
                mask = closed | hol
            mask |= lines & dilate(mask, 2)
        mask = adjust_mask(mask, prompt.expand)
        if mask.any():
            mask = refine_edges(mask, rgb, 1) | adjust_mask(mask, -1)
        return mask


def default_segmenter() -> Segmenter:
    return ClassicalSegmenter()
