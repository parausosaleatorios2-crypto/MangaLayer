"""Procedural cel-shaded anime character with ground truth for quantitative tests.

The character is drawn in painter's order so we also know, for every part,
exactly what lies behind it (e.g. the bare face under the eyes, the shirt under
the arm). Tests compare the engine's reconstructions against these plates.
"""
from __future__ import annotations

import cv2
import numpy as np

SKIN = (255, 226, 204)
SKIN_SHADE = (236, 190, 170)
HAIR = (120, 72, 160)
HAIR_SHADE = (88, 50, 128)
SHIRT = (60, 110, 200)
SHIRT_SHADE = (40, 80, 160)
IRIS = (40, 150, 90)
LINE = (35, 25, 30)
BG = (244, 244, 238)
BLADE = (200, 204, 210)


def draw_character(size: int = 512, with_eyes=True, with_arm=True, with_bangs=True, with_sword=True, with_mouth=True):
    s = size / 512.0
    S = lambda v: int(round(v * s))
    img = np.full((size, size, 3), BG, np.uint8)
    # back hair
    cv2.ellipse(img, (S(256), S(190)), (S(120), S(140)), 0, 0, 360, HAIR, -1)
    cv2.ellipse(img, (S(256), S(190)), (S(120), S(140)), 0, 0, 360, LINE, max(2, S(3)))
    # torso / shirt
    pts = np.array([[S(150), S(512)], [S(180), S(330)], [S(332), S(330)], [S(362), S(512)]], np.int32)
    cv2.fillPoly(img, [pts], SHIRT)
    cv2.fillPoly(img, [np.array([[S(256), S(330)], [S(332), S(330)], [S(362), S(512)], [S(256), S(512)]], np.int32)], SHIRT_SHADE)
    cv2.polylines(img, [pts], True, LINE, max(2, S(3)))
    # neck
    cv2.rectangle(img, (S(236), S(280)), (S(276), S(335)), SKIN, -1)
    cv2.line(img, (S(236), S(280)), (S(236), S(332)), LINE, max(2, S(2)))
    cv2.line(img, (S(276), S(280)), (S(276), S(332)), LINE, max(2, S(2)))
    # face
    cv2.ellipse(img, (S(256), S(200)), (S(92), S(105)), 0, 0, 360, SKIN, -1)
    cv2.ellipse(img, (S(256), S(200)), (S(92), S(105)), 0, -60, 60, SKIN_SHADE, -1)
    cv2.ellipse(img, (S(256), S(200)), (S(80), S(96)), 0, -70, 70, SKIN, -1)
    cv2.ellipse(img, (S(256), S(200)), (S(92), S(105)), 0, 0, 360, LINE, max(2, S(3)))
    face_plate = img.copy()
    eye_masks = []
    if with_eyes:
        for cx in (S(214), S(298)):
            before = img.copy()
            cv2.ellipse(img, (cx, S(205)), (S(24), S(30)), 0, 0, 360, (255, 255, 255), -1)
            cv2.ellipse(img, (cx, S(210)), (S(15), S(23)), 0, 0, 360, IRIS, -1)
            cv2.ellipse(img, (cx, S(213)), (S(7), S(11)), 0, 0, 360, (20, 40, 30), -1)
            cv2.circle(img, (cx - S(6), S(200)), max(2, S(5)), (255, 255, 255), -1)
            cv2.ellipse(img, (cx, S(205)), (S(24), S(30)), 0, 0, 360, LINE, max(2, S(2)))
            cv2.ellipse(img, (cx, S(205)), (S(26), S(32)), 0, 195, 345, LINE, max(3, S(5)))
            eye_masks.append(np.any(img != before, axis=2))
    brow = []
    for x0, x1 in ((S(190), S(236)), (S(276), S(322))):
        before = img.copy()
        cv2.line(img, (x0, S(160)), (x1, S(156)), LINE, max(3, S(5)))
        brow.append(np.any(img != before, axis=2))
    mouth_mask = None
    if with_mouth:
        before = img.copy()
        cv2.ellipse(img, (S(256), S(262)), (S(16), S(8)), 0, 0, 180, LINE, max(2, S(3)))
        mouth_mask = np.any(img != before, axis=2)
    face_with_features = img.copy()
    bang_mask = None
    if with_bangs:
        before = img.copy()
        bangs = np.array([[S(150), S(150)], [S(170), S(80)], [S(256), S(60)], [S(342), S(80)], [S(362), S(150)],
                          [S(330), S(125)], [S(300), S(140)], [S(270), S(118)], [S(240), S(140)], [S(210), S(120)],
                          [S(180), S(145)]], np.int32)
        cv2.fillPoly(img, [bangs], HAIR)
        cv2.fillPoly(img, [np.array([[S(256), S(60)], [S(342), S(80)], [S(362), S(150)], [S(330), S(125)], [S(300), S(140)], [S(270), S(118)]], np.int32)], HAIR_SHADE)
        cv2.polylines(img, [bangs], True, LINE, max(2, S(3)))
        for x in (S(210), S(256), S(300)):
            cv2.line(img, (x, S(75)), (x + S(5), S(115)), LINE, max(1, S(2)))
        bm = np.zeros(img.shape[:2], np.uint8)
        cv2.fillPoly(bm, [bangs], 1)
        cv2.polylines(bm, [bangs], True, 1, max(2, S(3)))
        bang_mask = bm.astype(bool)
    shirt_plate = img.copy()
    arm_mask = None
    if with_arm:
        before = img.copy()
        arm = np.array([[S(160), S(420)], [S(300), S(380)], [S(312), S(410)], [S(170), S(455)]], np.int32)
        cv2.fillPoly(img, [arm], SKIN)
        cv2.polylines(img, [arm], True, LINE, max(2, S(3)))
        arm_mask = np.any(img != before, axis=2)
    sword_mask = None
    if with_sword:
        before = img.copy()
        cv2.line(img, (S(330), S(470)), (S(470), S(300)), BLADE, max(5, S(9)))
        cv2.line(img, (S(330), S(470)), (S(470), S(300)), LINE, max(1, S(1)))
        sword_mask = np.any(img != before, axis=2)
    gt = {
        "eyes": eye_masks,
        "eyebrows": brow,
        "mouth": mouth_mask,
        "bangs": bang_mask,
        "arm": arm_mask,
        "sword": sword_mask,
        "face_plate": face_plate,  # face before any feature was drawn
        "face_with_features": face_with_features,
        "shirt_plate": shirt_plate,  # everything before the arm
    }
    return img, gt
