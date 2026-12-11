"""See-through (SIGGRAPH 2026) layer-decomposition provider.

Runs the official research pipeline (github.com/shitagaki-lab/see-through, Apache-2.0 code)
as a subprocess on a GPU worker and converts its layered PSD into MangaLayer layers.
See-through already inpaints occluded regions (LayerDiff 3D) and infers depth
(Marigold), so its layers are used as-is; MangaLayer adds the background plate,
manifest, ordering metadata and exports.

Environment:
  SEETHROUGH_DIR      path to a checkout with its conda/venv set up (required)
  SEETHROUGH_PYTHON   python executable of that environment (default: python)
  SEETHROUGH_SCRIPT   inference script (default inference/scripts/inference_psd.py;
                      use inference_psd_quantized.py for ~8 GB GPUs)
  SEETHROUGH_ARGS     extra args, e.g. "--group_offload" or "--resolution 1024"

NOTE: the model weights (layerdifforg/*, 24yearsold/*) do not publish a licence on
their model cards at the time of writing – review terms before commercial use.
"""
from __future__ import annotations

import glob
import os
import shlex
import subprocess
import tempfile

import numpy as np
from PIL import Image

from ..engine.analyze import HeuristicAnalyzer, SemanticMap
from ..engine.imaging import border_background_mask, lineart_mask

TAG_CATEGORY = [
    ("back hair", "hair_back"), ("hair_back", "hair_back"), ("backhair", "hair_back"),
    ("front hair", "hair_front"), ("fronthair", "hair_front"), ("hair", "hair_front"),
    ("eyebrow", "eyebrow"), ("brow", "eyebrow"), ("eyelash", "eyelash"), ("lash", "eyelash"),
    ("iris", "iris"), ("pupil", "pupil"), ("eyewhite", "eye"), ("eye", "eye"),
    ("mouth", "mouth"), ("nose", "nose"), ("ear", "ear"), ("face", "face"), ("head", "face"),
    ("neck", "neck"), ("handwear", "hand"), ("hand", "hand"), ("arm", "arm"),
    ("topwear", "clothing"), ("bottomwear", "clothing"), ("legwear", "clothing"), ("footwear", "clothing"),
    ("headwear", "accessory"), ("wear", "clothing"), ("leg", "leg"), ("body", "body"), ("tail", "accessory"),
    ("wing", "accessory"), ("object", "object"), ("weapon", "weapon"),
]


def tag_to_category(name: str) -> str:
    n = name.lower()
    for k, c in TAG_CATEGORY:
        if k in n:
            return c
    return "other"


class SeeThroughAnalyzer:
    name = "see-through (LayerDiff 3D + Marigold)"

    def __init__(self, repo: str, python: str = "python", script: str = "inference/scripts/inference_psd.py", args: str = ""):
        if not repo or not os.path.isdir(repo):
            raise FileNotFoundError("SEETHROUGH_DIR is not a directory")
        if not os.path.exists(os.path.join(repo, script)):
            raise FileNotFoundError(f"{script} not found in {repo}")
        import psd_tools  # noqa: F401  (fail early if missing)

        self.repo, self.python, self.script, self.args = repo, python, script, args
        self.fallback = HeuristicAnalyzer()

    @classmethod
    def from_env(cls) -> "SeeThroughAnalyzer":
        return cls(os.getenv("SEETHROUGH_DIR", ""), os.getenv("SEETHROUGH_PYTHON", "python"),
                   os.getenv("SEETHROUGH_SCRIPT", "inference/scripts/inference_psd.py"), os.getenv("SEETHROUGH_ARGS", ""))

    def analyze(self, rgb: np.ndarray) -> SemanticMap:
        from psd_tools import PSDImage

        H, W = rgb.shape[:2]
        with tempfile.TemporaryDirectory(prefix="ml_seethrough_") as td:
            src = os.path.join(td, "input.png")
            Image.fromarray(rgb).save(src)
            before = set(glob.glob(os.path.join(self.repo, "workspace", "**", "*.psd"), recursive=True))
            cmd = [self.python, self.script, "--srcp", src, "--save_to_psd", *shlex.split(self.args)]
            proc = subprocess.run(cmd, cwd=self.repo, capture_output=True, text=True, timeout=1800)
            if proc.returncode != 0:
                raise RuntimeError("See-through failed: " + proc.stderr[-800:])
            after = set(glob.glob(os.path.join(self.repo, "workspace", "**", "*.psd"), recursive=True))
            new = sorted(after - before, key=os.path.getmtime) or sorted(after, key=os.path.getmtime)
            if not new:
                raise RuntimeError("See-through produced no PSD")
            psd = PSDImage.open(new[-1])
            provided = []
            for idx, layer in enumerate(psd.descendants()):
                if layer.is_group():
                    continue
                img = layer.topil()
                if img is None:
                    continue
                rgba = np.zeros((psd.height, psd.width, 4), np.uint8)
                arr = np.array(img.convert("RGBA"))
                x, y = layer.left, layer.top
                ys0, xs0 = max(0, -y), max(0, -x)
                ys1 = min(arr.shape[0], psd.height - y)
                xs1 = min(arr.shape[1], psd.width - x)
                if ys1 > ys0 and xs1 > xs0:
                    rgba[y + ys0 : y + ys1, x + xs0 : x + xs1] = arr[ys0:ys1, xs0:xs1]
                if (psd.width, psd.height) != (W, H):
                    rgba = np.array(Image.fromarray(rgba).resize((W, H), Image.LANCZOS))
                provided.append((f"st_{idx}", layer.name, tag_to_category(layer.name), rgba, idx))
        fg = ~border_background_mask(rgb)
        sem = SemanticMap(size=(W, H), foreground=fg, lines=lineart_mask(rgb), provider=self.name)
        sem.provided_layers = provided  # type: ignore[attr-defined]
        for key, label, cat, rgba, _ in provided:
            sem.add(key, rgba[:, :, 3] > 0, confidence=0.9, label=label, category=cat)
        sem.add("background", ~fg, confidence=0.9)
        sem.notes.append("Camadas geradas pelo See-through (reconstrução por difusão).")
        return sem
