"""Asynchronous job manager: id, status, progress, current operation, errors,
cancellation, retry and output references. Jobs are owned by the caller's key."""
from __future__ import annotations

import json
import threading
import time
import traceback
import uuid
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field, fields
from typing import Optional

from .operations import Operations
from .storage import Storage

TERMINAL = {"succeeded", "failed", "cancelled"}


@dataclass
class Job:
    id: str
    owner: str
    project_id: str
    operation: str
    params: dict
    status: str = "queued"  # queued | running | succeeded | failed | cancelled
    progress: float = 0.0
    message: str = "Na fila"
    error: Optional[str] = None
    result: Optional[dict] = None
    created_at: float = field(default_factory=time.time)
    started_at: Optional[float] = None
    finished_at: Optional[float] = None
    retry_of: Optional[str] = None
    _cancel: threading.Event = field(default_factory=threading.Event, repr=False)

    def public(self) -> dict:
        d = {f.name: getattr(self, f.name) for f in fields(self) if f.name not in ("_cancel", "owner")}
        d["params"] = {k: v for k, v in self.params.items() if k not in ("mask", "context_mask", "image")}
        return d


class JobManager:
    def __init__(self, storage: Storage, ops: Operations, workers: int = 1, max_active_per_owner: int = 4):
        self.storage = storage
        self.ops = ops
        self.pool = ThreadPoolExecutor(max_workers=max(1, workers), thread_name_prefix="ml-worker")
        self.jobs: dict[str, Job] = {}
        self.lock = threading.Lock()
        self.max_active = max_active_per_owner

    def submit(self, owner: str, project_id: str, operation: str, params: dict, retry_of: str | None = None) -> Job:
        self.storage.project_dir(owner, project_id)  # ownership + existence
        with self.lock:
            active = sum(1 for j in self.jobs.values() if j.owner == owner and j.status not in TERMINAL)
            if active >= self.max_active:
                raise OverflowError("muitos trabalhos em andamento; aguarde")
            job = Job(id=uuid.uuid4().hex, owner=owner, project_id=project_id, operation=operation, params=params, retry_of=retry_of)
            self.jobs[job.id] = job
        self.pool.submit(self._run, job)
        return job

    def get(self, owner: str, jid: str) -> Job:
        job = self.jobs.get(jid)
        if job is None or job.owner != owner:  # never reveal other owners' jobs
            raise KeyError("trabalho não encontrado")
        return job

    def cancel(self, owner: str, jid: str) -> Job:
        job = self.get(owner, jid)
        if job.status not in TERMINAL:
            job._cancel.set()
            if job.status == "queued":
                job.status = "cancelled"
                job.message = "Cancelado"
                job.finished_at = time.time()
        return job

    def retry(self, owner: str, jid: str) -> Job:
        old = self.get(owner, jid)
        if old.status not in TERMINAL:
            raise ValueError("o trabalho ainda está em andamento")
        return self.submit(owner, old.project_id, old.operation, dict(old.params), retry_of=old.id)

    def _run(self, job: Job) -> None:
        if job._cancel.is_set():
            return
        job.status = "running"
        job.started_at = time.time()
        job.message = "Iniciando"

        def progress(f: float, msg: str) -> None:
            if job._cancel.is_set():
                raise InterruptedError
            job.progress = round(max(job.progress, min(1.0, float(f))), 3)
            job.message = msg

        try:
            rgb = self.storage.load_original(job.owner, job.project_id)
            out = self.storage.job_dir(job.owner, job.project_id, job.id)
            rel = f"jobs/{job.id}"
            job.result = self.ops.run(job.operation, rgb, job.params, out, rel, progress, job._cancel.is_set)
            (out / "job.json").write_text(json.dumps(job.public(), ensure_ascii=False, default=str))
            job.status, job.progress, job.message = "succeeded", 1.0, "Concluído"
        except InterruptedError:
            job.status, job.message = "cancelled", "Cancelado"
        except (ValueError, KeyError) as e:
            job.status, job.error, job.message = "failed", str(e), "Falhou"
        except Exception as e:  # pragma: no cover - logged for operators, generic message to clients
            traceback.print_exc()
            job.status, job.error, job.message = "failed", f"erro interno ({type(e).__name__})", "Falhou"
        finally:
            job.finished_at = time.time()
