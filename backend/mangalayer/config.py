from __future__ import annotations

import hashlib
import os
from dataclasses import dataclass, field


def _keys() -> dict[str, str]:
    """API keys -> owner id. Keys come ONLY from the environment / secret store.

    MANGALAYER_API_KEYS="key1,key2"  (each key >= 24 chars). Owner id = sha256(key)[:16],
    so keys themselves are never written to disk or logs.
    """
    raw = os.getenv("MANGALAYER_API_KEYS", "")
    out = {}
    for k in [x.strip() for x in raw.split(",") if x.strip()]:
        if len(k) < 24:
            raise ValueError("Every MANGALAYER_API_KEYS entry must have at least 24 characters")
        out[hashlib.sha256(k.encode()).hexdigest()] = hashlib.sha256(k.encode()).hexdigest()[:16]
    return out


@dataclass
class Settings:
    data_dir: str = field(default_factory=lambda: os.getenv("MANGALAYER_DATA_DIR", "./data"))
    api_key_hashes: dict = field(default_factory=_keys)
    max_upload_bytes: int = int(os.getenv("MANGALAYER_MAX_UPLOAD_MB", "25")) * 1024 * 1024
    max_side: int = int(os.getenv("MANGALAYER_MAX_SIDE", "4096"))
    workers: int = int(os.getenv("MANGALAYER_WORKERS", "1"))
    rate_per_minute: int = int(os.getenv("MANGALAYER_RATE_PER_MIN", "120"))
    max_active_jobs: int = int(os.getenv("MANGALAYER_MAX_ACTIVE_JOBS", "4"))
    project_ttl_hours: int = int(os.getenv("MANGALAYER_PROJECT_TTL_HOURS", "168"))
    cors_origins: list = field(default_factory=lambda: [o for o in os.getenv("MANGALAYER_CORS", "").split(",") if o])
