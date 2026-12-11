"""Model providers. Each heavy model sits behind the same small protocol as the CPU
engine (`analyze`, `segment`, `inpaint`) so it can be swapped without touching the
API or the iOS app. Providers are selected with environment variables:

    MANGALAYER_ANALYZER   = heuristic | seethrough
    MANGALAYER_SEGMENTER  = classical | sam2
    MANGALAYER_INPAINTER  = classical | lama
    MANGALAYER_DETECTOR   = none | grounding-dino

If a GPU provider cannot be imported or loaded, the registry falls back to the CPU
implementation and reports the reason in /v1/capabilities.
"""
from __future__ import annotations

import logging
import os
from dataclasses import dataclass, field

from ..engine.analyze import HeuristicAnalyzer
from ..engine.inpaint import ClassicalInpainter
from ..engine.segment import ClassicalSegmenter

log = logging.getLogger("mangalayer.providers")


@dataclass
class Registry:
    analyzer: object
    segmenter: object
    inpainter: object
    detector: object | None = None
    status: dict = field(default_factory=dict)

    def capabilities(self) -> dict:
        return {
            "analyzer": getattr(self.analyzer, "name", "?"),
            "segmenter": getattr(self.segmenter, "name", "?"),
            "inpainter": getattr(self.inpainter, "name", "?"),
            "detector": getattr(self.detector, "name", None),
            "status": self.status,
        }


def _try(kind: str, wanted: str, factory, fallback, status: dict):
    if wanted in ("", "classical", "heuristic", "none", None):
        status[kind] = {"provider": getattr(fallback, "name", wanted), "ok": True}
        return fallback
    try:
        obj = factory()
        status[kind] = {"provider": getattr(obj, "name", wanted), "ok": True}
        return obj
    except Exception as e:  # pragma: no cover - depends on GPU stack
        log.warning("provider %s=%s unavailable: %s", kind, wanted, e)
        status[kind] = {"provider": getattr(fallback, "name", "cpu"), "ok": False, "requested": wanted, "error": str(e)[:300]}
        return fallback


def build_registry() -> Registry:
    status: dict = {}
    a = os.getenv("MANGALAYER_ANALYZER", "heuristic")
    s = os.getenv("MANGALAYER_SEGMENTER", "classical")
    i = os.getenv("MANGALAYER_INPAINTER", "classical")
    d = os.getenv("MANGALAYER_DETECTOR", "none")

    def seethrough():
        from .seethrough import SeeThroughAnalyzer

        return SeeThroughAnalyzer.from_env()

    def sam2():
        from .sam2 import Sam2Segmenter

        return Sam2Segmenter.from_env()

    def lama():
        from .lama import LamaInpainter

        return LamaInpainter.from_env()

    def gdino():
        from .grounding import GroundingDinoDetector

        return GroundingDinoDetector.from_env()

    analyzer = _try("analyzer", a, seethrough, HeuristicAnalyzer(), status)
    segmenter = _try("segmenter", s, sam2, ClassicalSegmenter(), status)
    inpainter = _try("inpainter", i, lama, ClassicalInpainter(), status)
    detector = _try("detector", d, gdino, None, status) if d not in ("none", "") else None
    if detector is None:
        status["detector"] = {"provider": None, "ok": True}
    return Registry(analyzer=analyzer, segmenter=segmenter, inpainter=inpainter, detector=detector, status=status)
