"""Private per-owner storage. Originals are written once and made read-only."""
from __future__ import annotations

import io
import json
import os
import re
import shutil
import stat
import time
import uuid
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

ID_RE = re.compile(r"^[a-f0-9]{8,32}$")
Image.MAX_IMAGE_PIXELS = 80_000_000  # decompression-bomb guard


class StorageError(ValueError):
    pass


def check_id(v: str) -> str:
    if not ID_RE.match(v or ""):
        raise StorageError("identificador inválido")
    return v


def decode_image(blob: bytes, max_bytes: int, max_side: int) -> np.ndarray:
    """Validate and normalise an upload to RGB uint8. Rejects non-images, bombs, huge files."""
    if len(blob) > max_bytes:
        raise StorageError("arquivo muito grande")
    if not (blob[:8] == b"\x89PNG\r\n\x1a\n" or blob[:3] == b"\xff\xd8\xff" or blob[:4] == b"RIFF" and blob[8:12] == b"WEBP"
            or blob[4:12] in (b"ftypheic", b"ftypheix", b"ftypmif1")):
        raise StorageError("formato não suportado (use PNG, JPEG ou WEBP)")
    try:
        with Image.open(io.BytesIO(blob)) as im:
            im.verify()
        im = Image.open(io.BytesIO(blob))
        im = ImageOps.exif_transpose(im)
        if max(im.size) > max_side:
            im.thumbnail((max_side, max_side), Image.LANCZOS)
        if im.mode in ("RGBA", "LA", "P"):
            im = im.convert("RGBA")
            bg = Image.new("RGBA", im.size, (255, 255, 255, 255))
            bg.alpha_composite(im)
            im = bg
        return np.array(im.convert("RGB"))
    except StorageError:
        raise
    except Exception as e:
        raise StorageError(f"imagem inválida: {type(e).__name__}") from e


class Storage:
    def __init__(self, root: str):
        self.root = Path(root).resolve()
        self.root.mkdir(parents=True, exist_ok=True)
        os.chmod(self.root, 0o700)

    def _owner(self, owner: str) -> Path:
        p = self.root / "owners" / check_id(owner)
        p.mkdir(parents=True, exist_ok=True)
        return p

    def project_dir(self, owner: str, pid: str) -> Path:
        p = self._owner(owner) / "projects" / check_id(pid)
        if not p.is_dir():
            raise StorageError("projeto não encontrado")
        return p

    def create_project(self, owner: str, rgb: np.ndarray, name: str = "") -> dict:
        pid = uuid.uuid4().hex
        p = self._owner(owner) / "projects" / pid
        p.mkdir(parents=True)
        orig = p / "original.png"
        Image.fromarray(rgb).save(orig, "PNG")
        os.chmod(orig, stat.S_IRUSR | stat.S_IRGRP)  # never overwritten
        meta = {"id": pid, "name": (name or "Projeto")[:120], "width": int(rgb.shape[1]), "height": int(rgb.shape[0]),
                "created_at": time.time()}
        (p / "meta.json").write_text(json.dumps(meta, ensure_ascii=False))
        return meta

    def list_projects(self, owner: str) -> list[dict]:
        base = self._owner(owner) / "projects"
        if not base.exists():
            return []
        out = []
        for d in sorted(base.iterdir(), key=lambda d: d.stat().st_mtime, reverse=True):
            try:
                out.append(json.loads((d / "meta.json").read_text()))
            except Exception:
                continue
        return out

    def load_original(self, owner: str, pid: str) -> np.ndarray:
        return np.array(Image.open(self.project_dir(owner, pid) / "original.png").convert("RGB"))

    def delete_project(self, owner: str, pid: str) -> None:
        p = self.project_dir(owner, pid)
        for f in p.rglob("*"):
            try:
                os.chmod(f, 0o700)
            except OSError:
                pass
        shutil.rmtree(p)

    def job_dir(self, owner: str, pid: str, jid: str) -> Path:
        p = self.project_dir(owner, pid) / "jobs" / check_id(jid)
        p.mkdir(parents=True, exist_ok=True)
        return p

    def safe_file(self, owner: str, pid: str, rel: str) -> Path:
        base = self.project_dir(owner, pid).resolve()
        target = (base / rel).resolve()
        if base not in target.parents or not target.is_file():
            raise StorageError("arquivo não encontrado")
        return target

    def purge_expired(self, ttl_hours: int) -> int:
        cutoff = time.time() - ttl_hours * 3600
        n = 0
        for d in (self.root / "owners").glob("*/projects/*"):
            if d.is_dir() and d.stat().st_mtime < cutoff:
                for f in d.rglob("*"):
                    os.chmod(f, 0o700)
                shutil.rmtree(d, ignore_errors=True)
                n += 1
        return n
