"""MangaLayer AI – inference API (FastAPI).

Run:  uvicorn mangalayer.api:app --host 0.0.0.0 --port 8000
Put it behind HTTPS (see deploy/Caddyfile). Every route except /v1/health needs
`Authorization: Bearer <key>` where the key is listed in MANGALAYER_API_KEYS.
"""
from __future__ import annotations

import hashlib
import hmac
import time
from collections import defaultdict, deque
from typing import Any, Optional

from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Request, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, Response
from pydantic import BaseModel, Field

from . import __version__
from .config import Settings
from .engine.planner import plan_instruction
from .jobs import JobManager
from .operations import OPERATIONS, Operations, export_job
from .providers import build_registry
from .storage import Storage, StorageError, decode_image

settings = Settings()
registry = build_registry()
storage = Storage(settings.data_dir)
manager = JobManager(storage, Operations(registry), settings.workers, settings.max_active_jobs)

app = FastAPI(title="MangaLayer AI", version=__version__, docs_url="/docs", redoc_url=None)
if settings.cors_origins:
    app.add_middleware(CORSMiddleware, allow_origins=settings.cors_origins, allow_methods=["*"], allow_headers=["*"])

_hits: dict[str, deque] = defaultdict(deque)


def _authenticate(authorization: Optional[str], bucket: str, limit: int) -> str:
    if not settings.api_key_hashes:
        raise HTTPException(503, "servidor sem chaves configuradas (MANGALAYER_API_KEYS)")
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(401, "token ausente", headers={"WWW-Authenticate": "Bearer"})
    digest = hashlib.sha256(authorization[7:].strip().encode()).hexdigest()
    for h, owner in settings.api_key_hashes.items():
        if hmac.compare_digest(h, digest):
            q = _hits[f"{bucket}:{owner}"]
            now = time.time()
            while q and now - q[0] > 60:
                q.popleft()
            if len(q) >= limit:
                retry = max(1, int(60 - (now - q[0])) + 1)
                raise HTTPException(429, "limite de requisições atingido", headers={"Retry-After": str(retry)})
            q.append(now)
            return owner
    raise HTTPException(401, "token inválido", headers={"WWW-Authenticate": "Bearer"})


def owner_of(authorization: Optional[str] = Header(default=None)) -> str:
    return _authenticate(authorization, "api", settings.rate_per_minute)


def owner_files(authorization: Optional[str] = Header(default=None)) -> str:
    """Result files (layer PNGs) have their own, larger budget: one decomposition = dozens of files."""
    return _authenticate(authorization, "files", settings.rate_per_minute * 10)


@app.exception_handler(StorageError)
async def _storage_error(_: Request, exc: StorageError):
    return JSONResponse({"detail": str(exc)}, status_code=404 if "não encontrado" in str(exc) else 400)


@app.middleware("http")
async def _security_headers(request: Request, call_next):
    resp = await call_next(request)
    resp.headers["X-Content-Type-Options"] = "nosniff"
    resp.headers["Cache-Control"] = "no-store"
    return resp


# ----------------------------------------------------------------------------- public
@app.get("/v1/health")
def health():
    return {"ok": True, "version": __version__}


@app.get("/v1/capabilities")
def capabilities(owner: str = Depends(owner_of)):
    return {"version": __version__, "operations": list(OPERATIONS), "providers": registry.capabilities(),
            "limits": {"max_upload_mb": settings.max_upload_bytes // (1024 * 1024), "max_side": settings.max_side,
                       "rate_per_minute": settings.rate_per_minute, "max_active_jobs": settings.max_active_jobs}}


# ----------------------------------------------------------------------------- projects
@app.post("/v1/projects", status_code=201)
async def create_project(file: UploadFile = File(...), name: str = Form(""), owner: str = Depends(owner_of)):
    blob = await file.read(settings.max_upload_bytes + 1)
    rgb = decode_image(blob, settings.max_upload_bytes, settings.max_side)
    return storage.create_project(owner, rgb, name)


@app.get("/v1/projects")
def list_projects(owner: str = Depends(owner_of)):
    return {"projects": storage.list_projects(owner)}


@app.delete("/v1/projects/{pid}", status_code=204)
def delete_project(pid: str, owner: str = Depends(owner_of)):
    storage.delete_project(owner, pid)
    return Response(status_code=204)


@app.get("/v1/projects/{pid}/files/{path:path}")
def project_file(pid: str, path: str, owner: str = Depends(owner_files)):
    f = storage.safe_file(owner, pid, path)
    media = {"png": "image/png", "json": "application/json"}.get(f.suffix.lstrip("."), "application/octet-stream")
    return FileResponse(f, media_type=media)


# ----------------------------------------------------------------------------- jobs
class JobRequest(BaseModel):
    operation: str = Field(..., description="analyze | decompose | segment | extract | reconstruct | instruct")
    params: dict[str, Any] = Field(default_factory=dict)


@app.post("/v1/projects/{pid}/jobs", status_code=202)
def create_job(pid: str, req: JobRequest, owner: str = Depends(owner_of)):
    if req.operation not in OPERATIONS:
        raise HTTPException(400, f"operação inválida: {req.operation}")
    try:
        job = manager.submit(owner, pid, req.operation, req.params)
    except OverflowError as e:
        raise HTTPException(429, str(e))
    return job.public()


def _job(owner: str, jid: str):
    try:
        return manager.get(owner, jid)
    except KeyError:
        raise HTTPException(404, "trabalho não encontrado")


@app.get("/v1/jobs/{jid}")
def get_job(jid: str, owner: str = Depends(owner_of)):
    return _job(owner, jid).public()


@app.post("/v1/jobs/{jid}/cancel")
def cancel_job(jid: str, owner: str = Depends(owner_of)):
    _job(owner, jid)
    return manager.cancel(owner, jid).public()


@app.post("/v1/jobs/{jid}/retry", status_code=202)
def retry_job(jid: str, owner: str = Depends(owner_of)):
    _job(owner, jid)
    try:
        return manager.retry(owner, jid).public()
    except ValueError as e:
        raise HTTPException(409, str(e))


@app.get("/v1/jobs/{jid}/export/{fmt}")
def export(jid: str, fmt: str, owner: str = Depends(owner_of)):
    job = _job(owner, jid)
    if job.status != "succeeded" or job.operation not in ("decompose", "extract", "instruct"):
        raise HTTPException(409, "nada para exportar neste trabalho")
    out = storage.job_dir(owner, job.project_id, job.id)
    if not (out / "manifest.json").exists():
        raise HTTPException(409, "nada para exportar neste trabalho")
    try:
        data, media, fname = export_job(out, fmt, None)
    except ValueError as e:
        raise HTTPException(400, str(e))
    return Response(data, media_type=media, headers={"Content-Disposition": f'attachment; filename="{fname}"'})


# ----------------------------------------------------------------------------- planning (sync, cheap)
class PlanRequest(BaseModel):
    text: str = Field(..., max_length=2000)


@app.post("/v1/plan")
def plan(req: PlanRequest, owner: str = Depends(owner_of)):
    return plan_instruction(req.text).to_dict()
