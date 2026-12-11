"""End-to-end API tests: upload -> async job -> progress -> results -> export, plus security."""
from __future__ import annotations

import base64
import importlib
import io
import os
import time

import numpy as np
import pytest
from PIL import Image

pytest.importorskip("fastapi")
pytest.importorskip("httpx")
from fastapi.testclient import TestClient  # noqa: E402

from .synthetic import draw_character  # noqa: E402

KEY_A = "test-key-aaaaaaaaaaaaaaaaaaaaaaaa"
KEY_B = "test-key-bbbbbbbbbbbbbbbbbbbbbbbb"


@pytest.fixture(scope="module")
def client(tmp_path_factory):
    os.environ["MANGALAYER_API_KEYS"] = f"{KEY_A},{KEY_B}"
    os.environ["MANGALAYER_DATA_DIR"] = str(tmp_path_factory.mktemp("data"))
    os.environ["MANGALAYER_WORKERS"] = "2"
    os.environ["MANGALAYER_RATE_PER_MIN"] = "100000"  # polling in tests; limiter tested separately
    import mangalayer.api as api

    importlib.reload(api)
    c = TestClient(api.app)
    c.api = api
    return c


def H(key=KEY_A):
    return {"Authorization": f"Bearer {key}"}


def png(img) -> bytes:
    b = io.BytesIO()
    Image.fromarray(img).save(b, "PNG")
    return b.getvalue()


def wait(client, jid, key=KEY_A, timeout=120):
    t0 = time.time()
    seen = []
    while time.time() - t0 < timeout:
        j = client.get(f"/v1/jobs/{jid}", headers=H(key)).json()
        seen.append(j["progress"])
        if j["status"] in ("succeeded", "failed", "cancelled"):
            return j, seen
        time.sleep(0.05)
    raise AssertionError("timeout")


@pytest.fixture(scope="module")
def project(client):
    img, gt = draw_character(512)
    r = client.post("/v1/projects", headers=H(), files={"file": ("char.png", png(img), "image/png")}, data={"name": "Teste"})
    assert r.status_code == 201, r.text
    return r.json(), img, gt


def test_health_and_auth(client):
    assert client.get("/v1/health").json()["ok"]
    assert client.get("/v1/capabilities").status_code == 401
    assert client.get("/v1/capabilities", headers=H("wrong-key-xxxxxxxxxxxxxxxxxxxx")).status_code == 401
    caps = client.get("/v1/capabilities", headers=H()).json()
    assert "decompose" in caps["operations"] and caps["providers"]["inpainter"]


def test_upload_validation(client):
    r = client.post("/v1/projects", headers=H(), files={"file": ("x.png", b"not an image at all", "image/png")})
    assert r.status_code == 400
    r = client.post("/v1/projects", headers=H(), files={"file": ("x.png", b"\x89PNG\r\n\x1a\n" + b"0" * 100, "image/png")})
    assert r.status_code == 400


def test_decompose_job_end_to_end(client, project):
    meta, img, gt = project
    r = client.post(f"/v1/projects/{meta['id']}/jobs", headers=H(), json={"operation": "decompose", "params": {}})
    assert r.status_code == 202
    job, seen = wait(client, r.json()["id"])
    assert job["status"] == "succeeded", job
    assert job["progress"] == 1.0
    man = job["result"]["manifest"]
    assert len(man["layers"]) >= 15
    eye = next(l for l in man["layers"] if l["name"] == "Olho direito")
    f = client.get(f"/v1/projects/{meta['id']}/files/{eye['url']}", headers=H())
    assert f.status_code == 200
    a = np.array(Image.open(io.BytesIO(f.content)))
    assert a.shape == (512, 512, 4) and a[eye["y"]:eye["y"] + eye["height"], eye["x"]:eye["x"] + eye["width"], 3].any()
    psd = client.get(f"/v1/jobs/{job['id']}/export/psd", headers=H())
    assert psd.status_code == 200 and psd.content[:4] == b"8BPS"
    z = client.get(f"/v1/jobs/{job['id']}/export/zip", headers=H())
    assert z.status_code == 200 and z.content[:2] == b"PK"
    # owner isolation
    assert client.get(f"/v1/jobs/{job['id']}", headers=H(KEY_B)).status_code == 404
    assert client.get(f"/v1/projects/{meta['id']}/files/{eye['url']}", headers=H(KEY_B)).status_code == 404
    # path traversal
    bad = client.get(f"/v1/projects/{meta['id']}/files/../../../../etc/passwd", headers=H())
    assert bad.status_code in (400, 404)
    # retry creates a new job
    rr = client.post(f"/v1/jobs/{job['id']}/retry", headers=H())
    assert rr.status_code == 202 and rr.json()["retry_of"] == job["id"]
    wait(client, rr.json()["id"])


def test_segment_extract_reconstruct_instruct(client, project):
    meta, img, gt = project
    pid = meta["id"]
    r = client.post(f"/v1/projects/{pid}/jobs", headers=H(), json={"operation": "segment", "params": {"points": [{"x": 318, "y": 205, "label": 1}]}})
    job, _ = wait(client, r.json()["id"])
    assert job["status"] == "succeeded" and job["result"]["pixels"] > 1000
    r = client.post(f"/v1/projects/{pid}/jobs", headers=H(), json={"operation": "extract", "params": {"box": [320, 290, 480, 480], "name": "Espada"}})
    job, _ = wait(client, r.json()["id"])
    assert job["status"] == "succeeded", job
    names = [l["name"] for l in job["result"]["manifest"]["layers"]]
    assert "Espada" in names and "Imagem sem espada" in names
    m = Image.fromarray((gt["eyes"][1] * 255).astype(np.uint8))
    b = io.BytesIO()
    m.save(b, "PNG")
    r = client.post(f"/v1/projects/{pid}/jobs", headers=H(), json={"operation": "reconstruct",
                    "params": {"mask": base64.b64encode(b.getvalue()).decode(), "preserve_lines": False}})
    job, _ = wait(client, r.json()["id"])
    assert job["status"] == "succeeded"
    res = client.get(f"/v1/projects/{pid}/files/{job['result']['result_url']}", headers=H())
    out = np.array(Image.open(io.BytesIO(res.content)))[:, :, :3]
    err = np.abs(out.astype(int) - gt["face_plate"].astype(int))[gt["eyes"][1]].mean()
    assert err < 8
    r = client.post(f"/v1/projects/{pid}/jobs", headers=H(), json={"operation": "instruct",
                    "params": {"text": "Separe os olhos e reconstrua o rosto sem os olhos", "execute": True}})
    job, _ = wait(client, r.json()["id"])
    assert job["status"] == "succeeded"
    assert "eyes" in job["result"]["plan"]["targets"]
    assert any(l["name"] == "Rosto sem olhos" for l in job["result"]["manifest"]["layers"])


def test_cancel(client, project):
    meta, _, _ = project
    ids = [client.post(f"/v1/projects/{meta['id']}/jobs", headers=H(), json={"operation": "decompose", "params": {}}).json()["id"] for _ in range(3)]
    c = client.post(f"/v1/jobs/{ids[-1]}/cancel", headers=H()).json()
    final, _ = wait(client, ids[-1])
    assert final["status"] in ("cancelled", "succeeded")  # may finish before cancel lands
    for j in ids[:-1]:
        wait(client, j)


def test_plan_and_delete(client, project):
    r = client.post("/v1/plan", headers=H(), json={"text": "Separate the sword from the hand"})
    assert "objects" in r.json()["targets"]
    img, _ = draw_character(256)
    p = client.post("/v1/projects", headers=H(), files={"file": ("c.png", png(img), "image/png")}).json()
    assert client.delete(f"/v1/projects/{p['id']}", headers=H()).status_code == 204
    assert client.get(f"/v1/projects/{p['id']}/files/original.png", headers=H()).status_code == 404


def test_rate_limit(client):
    api = client.api
    old = api.settings.rate_per_minute
    api.settings.rate_per_minute = 3
    api._hits.clear()
    try:
        codes = [client.get("/v1/capabilities", headers=H(KEY_B)).status_code for _ in range(5)]
        assert codes[:3] == [200, 200, 200] and codes[3] == 429
        r = client.get("/v1/capabilities", headers=H(KEY_B))
        assert r.status_code == 429 and int(r.headers["Retry-After"]) >= 1
        # result files use a separate, 10x larger budget (a decomposition yields dozens of PNGs)
        files = client.get("/v1/projects/0123456789abcdef/files/x.png", headers=H(KEY_B)).status_code
        assert files == 404
    finally:
        api.settings.rate_per_minute = old
        api._hits.clear()
