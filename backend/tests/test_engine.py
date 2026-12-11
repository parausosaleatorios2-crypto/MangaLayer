"""Engine tests A–G on procedurally drawn cel-shaded characters with ground truth.

They measure real outputs (IoU, reconstruction error, PSNR, PSD round-trip),
not the presence of screens or functions.
"""
from __future__ import annotations

import io
import json
import zipfile

import numpy as np
import pytest
from PIL import Image

from mangalayer.engine.analyze import HeuristicAnalyzer
from mangalayer.engine.decompose import DecomposeOptions, decompose
from mangalayer.engine.export import bundle_zip, manifest, ora_bytes, sprite_sheet
from mangalayer.engine.inpaint import ClassicalInpainter
from mangalayer.engine.layers import composite, psnr
from mangalayer.engine.planner import plan_instruction
from mangalayer.engine.psd import read_psd, write_psd
from mangalayer.engine.segment import ClassicalSegmenter, Prompt

from .synthetic import draw_character

RESULTS: dict = {}


def iou(a, b):
    return float((a & b).sum() / max(1, (a | b).sum()))


@pytest.fixture(scope="module")
def char():
    return draw_character(512)


@pytest.fixture(scope="module")
def full(char):
    img, _ = char
    return decompose(img)


def by_name(res, name):
    return next(l for l in res.layers if l.name == name)


# ---------------------------------------------------------------- A: basic separation
def test_A_basic_character_separation(full):
    visible = [l for l in full.layers if l.visible]
    cats = {l.category for l in visible}
    assert len(visible) >= 15
    for c in ("background", "face", "eye", "hair_front", "hair_back", "arm", "clothing", "weapon"):
        assert c in cats, c
    RESULTS["A_layers"] = len(full.layers)


# ---------------------------------------------------------------- B: eye extraction
def test_B_eye_extraction(char, full):
    img, gt = char
    left, right = by_name(full, "Olho esquerdo"), by_name(full, "Olho direito")
    eyes = [l for l in full.layers if l.category in ("eye", "iris", "pupil", "eye_highlight", "eyelash")]
    # each eye = union of its eye layers; compare with ground truth
    def union(side):
        sub = [l for l in eyes if l.id == (left if side == 0 else right).id or l.parent_id == (left if side == 0 else right).id]
        m = np.zeros(img.shape[:2], bool)
        for l in sub:
            m |= l.alpha > 0
        return m
    for i in (0, 1):
        score = iou(union(i), gt["eyes"][i])
        RESULTS[f"B_eye{i}_iou"] = round(score, 3)
        assert score > 0.85
    # independent transparent layers, original coordinates, full canvas
    for l in (left, right):
        assert l.rgba.shape == (512, 512, 4)
        assert l.alpha[0, 0] == 0
        x, y, w, h = l.bbox()
        assert 150 < x < 320 and 150 < y < 220
    # sub-parts exist
    assert any(l.category == "pupil" for l in eyes) and any(l.category == "iris" for l in eyes)
    assert any(l.category == "eye_highlight" for l in eyes)


# ---------------------------------------------------------------- C: face without eyes
def test_C_face_without_eyes(char, full):
    img, gt = char
    face = by_name(full, "Rosto sem olhos")
    eyes = gt["eyes"][0] | gt["eyes"][1]
    err = np.abs(face.rgba[:, :, :3].astype(int) - gt["face_plate"].astype(int))[eyes]
    RESULTS["C_face_no_eyes_mae"] = round(float(err.mean()), 2)
    RESULTS["C_face_no_eyes_p99"] = float(np.percentile(err, 99))
    assert face.rgba[eyes, 3].min() == 255  # no holes
    assert err.mean() < 6.0  # coherent skin & shading
    # no dark strokes left where the eyes were (no duplicated details)
    lum = face.rgba[:, :, :3].mean(axis=2)
    assert (lum[eyes] < 120).mean() < 0.01
    # mouth & eyebrows kept in this variant
    assert (face.alpha[gt["mouth"]] > 0).all()
    assert (face.rgba[gt["eyebrows"][0], :3].mean(axis=1) < 100).mean() > 0.9
    # forehead redrawn under the bangs: no outline remnants of the hair left on the skin
    base = by_name(full, "Rosto")
    strip = np.zeros(gt["bangs"].shape, bool)
    strip[100:150, 190:322] = True
    dark = (base.rgba[:, :, :3].mean(axis=2) < 150) & (base.alpha > 0) & strip
    RESULTS["C_forehead_dark_px"] = int(dark.sum())
    assert dark.sum() == 0


# ---------------------------------------------------------------- D: hair separation
def test_D_hair_separation(char, full):
    img, gt = char
    front = by_name(full, "Cabelo da frente (franja)")
    score = iou(front.alpha > 0, gt["bangs"])
    RESULTS["D_bangs_iou"] = round(score, 3)
    assert score > 0.7
    # thin strand strokes (2 px) inside the bangs are kept in the hair layer
    strand = np.zeros_like(gt["bangs"])
    strand[80:110, 210:216] = True
    strand &= np.all(img == (35, 25, 30), axis=2)
    assert strand.sum() > 10
    assert (front.alpha[strand] > 0).mean() > 0.95
    # individual locks
    res = decompose(img, DecomposeOptions(targets=["hair"], hair_strands=True))
    locks = [l for l in res.layers if "mecha" in l.name]
    RESULTS["D_locks"] = len(locks)
    assert len(locks) >= 4


# ---------------------------------------------------------------- E: occlusion reconstruction
def test_E_occlusion_reconstruction(char, full):
    img, gt = char
    arm = gt["arm"]
    shirts = [l for l in full.layers if l.category == "clothing"]
    covered = np.zeros_like(arm)
    errs = []
    for l in shirts:
        m = arm & (l.alpha > 0)
        covered |= m
        errs.append(np.abs(l.rgba[:, :, :3].astype(int) - gt["shirt_plate"].astype(int))[m])
    err = np.concatenate(errs)
    shirt_region = np.any(gt["shirt_plate"] != img, axis=2) | arm
    RESULTS["E_under_arm_mae"] = round(float(err.mean()), 2)
    RESULTS["E_under_arm_coverage"] = round(float(covered.sum() / max(1, (arm & _shirt_mask(gt)).sum())), 3)
    assert err.mean() < 15
    assert RESULTS["E_under_arm_coverage"] > 0.9
    # background plate behind the whole character
    bg = by_name(full, "Fundo")
    fg = full.semantic.foreground
    dev = np.abs(bg.rgba[fg, :3].astype(int) - np.array([244, 244, 238])).mean()
    RESULTS["E_background_mae"] = round(float(dev), 2)
    assert dev < 3


def _shirt_mask(gt):
    plate = gt["shirt_plate"]
    blue = (plate[:, :, 2] > 150) & (plate[:, :, 0] < 80)
    blue |= (plate[:, :, 2] > 140) & (plate[:, :, 0] < 50)
    return blue


# ---------------------------------------------------------------- F: reassembly
def test_F_layer_reassembly(char, full):
    img, _ = char
    visible = [l for l in full.layers if l.visible]
    comp = composite(visible, (512, 512))
    p = psnr(comp[:, :, :3], img)
    RESULTS["F_composite_psnr"] = p
    assert p > 45
    zs = [l.z for l in visible]
    assert len(set(zs)) == len(zs)  # strict order
    z = {l.category: l.z for l in visible}
    assert z["hair_back"] < z["face"] < z["eye"] < z["hair_front"]
    assert z["clothing"] < z["arm"]


# ---------------------------------------------------------------- G: export
def test_G_export_psd_png(full):
    layers = full.layers
    blob = write_psd(layers, (512, 512))
    parsed = read_psd(blob)
    assert parsed["width"] == 512 and parsed["height"] == 512
    nonempty = [l for l in layers if not l.is_empty()]
    assert len(parsed["layers"]) == len(nonempty)
    ordered = sorted(nonempty, key=lambda l: l.z)
    for rec, l in zip(parsed["layers"], ordered):
        x, y, w, h = l.bbox()
        assert (rec["left"], rec["top"], rec["right"] - rec["left"], rec["bottom"] - rec["top"]) == (x, y, w, h)
        assert rec["name"] == l.name  # unicode names preserved
        assert rec["visible"] == l.visible
        assert np.array_equal(rec["rgba"], l.rgba[y : y + h, x : x + w])
    RESULTS["G_psd_bytes"] = len(blob)
    try:
        from psd_tools import PSDImage
    except ImportError:
        pass
    else:
        psd = PSDImage.open(io.BytesIO(blob))
        assert len(list(psd)) == len(nonempty)
        RESULTS["G_psd_tools_ok"] = True
    z = zipfile.ZipFile(io.BytesIO(bundle_zip(layers, (512, 512))))
    names = z.namelist()
    for need in ("manifest.json", "mangalayer.psd", "preview.png", "spritesheet.png", "spritesheet.json", "mangalayer.ora"):
        assert need in names
    man = json.loads(z.read("manifest.json"))
    assert man["canvas"] == {"width": 512, "height": 512}
    for entry in man["layers"]:
        im = Image.open(io.BytesIO(z.read(entry["file"])))
        assert im.size == (512, 512) and im.mode == "RGBA"  # full canvas = positions preserved
        a = np.array(im)[:, :, 3]
        ys, xs = np.nonzero(a)
        if xs.size:
            assert (int(xs.min()), int(ys.min())) == (entry["x"], entry["y"])
        for key in ("id", "name", "category", "z_order", "visible", "reconstruction_status", "width", "height"):
            assert key in entry
    ora = zipfile.ZipFile(io.BytesIO(ora_bytes(layers, (512, 512))))
    assert ora.read("mimetype") == b"image/openraster" and "stack.xml" in ora.namelist()
    sheet, atlas = sprite_sheet(layers)
    assert atlas["frames"] and Image.open(io.BytesIO(sheet)).mode == "RGBA"


# ---------------------------------------------------------------- interactive segmentation
def test_tap_segmentation_right_eye(char):
    img, gt = char
    seg = ClassicalSegmenter()
    m = seg.segment(img, Prompt(points=[(318, 205, 1)], tolerance=12))
    # tapping the white of the eye grows to the eye (sclera) and absorbs enclosed iris/pupil/lines
    score = iou(m, gt["eyes"][1])
    RESULTS["tap_eye_iou"] = round(score, 3)
    assert score > 0.75
    assert not (m & gt["eyes"][0]).any()  # the other eye is not selected
    # positive + negative points: select the shirt, then subtract its shaded half
    both = seg.segment(img, Prompt(points=[(220, 480, 1)], tolerance=60))
    minus = seg.segment(img, Prompt(points=[(220, 480, 1), (300, 480, 0)], tolerance=60))
    assert both[480, 300] and not minus[480, 300] and minus[480, 220]


def test_box_segmentation_sword(char):
    img, gt = char
    m = ClassicalSegmenter().segment(img, Prompt(box=(320, 290, 480, 480)))
    assert iou(m, gt["sword"]) > 0.5


# ---------------------------------------------------------------- generality: another character
def test_other_character_without_bangs_or_arm():
    img, gt = draw_character(384, with_bangs=False, with_arm=False, with_sword=False)
    res = decompose(img)
    cats = {l.category for l in res.layers if l.visible}
    assert {"face", "eye", "hair_back", "clothing"} <= cats
    assert res.stats["composite_psnr"] > 45
    face = next(l for l in res.layers if l.name == "Rosto sem olhos")
    eyes = gt["eyes"][0] | gt["eyes"][1]
    assert np.abs(face.rgba[:, :, :3].astype(int) - gt["face_plate"].astype(int))[eyes].mean() < 8


def test_inpaint_strength_and_regenerate(char):
    img, gt = char
    hole = gt["arm"]
    inp = ClassicalInpainter()
    zero = inp.inpaint(img, hole, strength=0.0)
    assert np.array_equal(zero, img)  # strength 0 keeps original pixels
    a = inp.inpaint(img, hole, seed=0)
    b = inp.inpaint(img, hole, seed=1)
    assert not np.array_equal(a[hole], b[hole])  # regenerate gives a different variant
    assert np.array_equal(a[~hole], img[~hole])  # never touches pixels outside the hole


def test_planner_portuguese_and_english():
    p = plan_instruction("Remova os dois olhos e reconstrua o rosto")
    assert "eyes" in p.targets and any(s.op == "reconstruct" and s.target == "face" for s in p.steps)
    assert p.requires_confirmation
    p = plan_instruction("Extract the left hand, including the fingers")
    assert p.targets == ["arms"] and any(s.side == "left" for s in p.steps)
    p = plan_instruction("Separate every strand of hair individually")
    assert any(s.detail == "individual" for s in p.steps)


def test_zz_report():
    print("\nRESULTS", json.dumps(RESULTS, indent=1, default=float))
