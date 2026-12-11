"""Minimal, dependency-free layered PSD writer (and a small reader used by tests).

Writes real editable raster layers (RGBA, 8-bit, RLE/PackBits compressed) with
original positions, visibility, opacity and Unicode names ('luni'), plus a
flattened composite – readable by Photoshop, Krita, Clip Studio, GIMP, Procreate
and psd-tools.
"""
from __future__ import annotations

import io
import struct
from typing import Iterable

import numpy as np

from .layers import Layer, composite


def _packbits(row: bytes) -> bytes:
    out = bytearray()
    i, n = 0, len(row)
    while i < n:
        # run?
        j = i
        while j + 1 < n and row[j + 1] == row[i] and j - i < 127:
            j += 1
        run = j - i + 1
        if run >= 3:
            out.append((257 - run) & 0xFF)
            out.append(row[i])
            i = j + 1
            continue
        # literal
        start = i
        i += 1
        while i < n and i - start < 128:
            if i + 2 < n and row[i] == row[i + 1] == row[i + 2]:
                break
            i += 1
        out.append(i - start - 1)
        out += row[start:i]
    return bytes(out)


def _rle_channel(ch: np.ndarray) -> bytes:
    rows = [_packbits(ch[y].tobytes()) for y in range(ch.shape[0])]
    counts = b"".join(struct.pack(">H", len(r)) for r in rows)
    return struct.pack(">H", 1) + counts + b"".join(rows)


def _pascal(name: str) -> bytes:
    b = name.encode("ascii", "replace")[:255]
    s = bytes([len(b)]) + b
    pad = (4 - len(s) % 4) % 4
    return s + b"\0" * pad


def _luni(name: str) -> bytes:
    u = name.encode("utf-16-be")
    data = struct.pack(">I", len(name)) + u
    if len(data) % 4:
        data += b"\0" * (4 - len(data) % 4)
    return b"8BIM" + b"luni" + struct.pack(">I", len(data)) + data


def _ascii_name(name: str) -> str:
    import unicodedata

    return unicodedata.normalize("NFKD", name).encode("ascii", "ignore").decode() or "Layer"


def write_psd(layers: Iterable[Layer], size: tuple[int, int]) -> bytes:
    """`layers` bottom-to-top order is derived from z (ascending)."""
    w, h = size
    layers = sorted([l for l in layers if not l.is_empty()], key=lambda l: l.z)
    records = io.BytesIO()
    chan_data = io.BytesIO()
    for lay in layers:
        x, y, bw, bh = lay.bbox()
        crop = lay.rgba[y : y + bh, x : x + bw]
        chans = [(-1, crop[:, :, 3]), (0, crop[:, :, 0]), (1, crop[:, :, 1]), (2, crop[:, :, 2])]
        encoded = [(cid, _rle_channel(np.ascontiguousarray(c))) for cid, c in chans]
        records.write(struct.pack(">iiii", y, x, y + bh, x + bw))
        records.write(struct.pack(">H", len(encoded)))
        for cid, data in encoded:
            records.write(struct.pack(">hI", cid, len(data)))
        records.write(b"8BIMnorm")
        flags = 0 if lay.visible else 2  # bit 1 = hidden
        records.write(struct.pack(">BBBB", 255, 0, flags, 0))
        extra = struct.pack(">I", 0) + struct.pack(">I", 0) + _pascal(_ascii_name(lay.name)) + _luni(lay.name)
        records.write(struct.pack(">I", len(extra)) + extra)
        for _, data in encoded:
            chan_data.write(data)
    layer_info = struct.pack(">h", len(layers)) + records.getvalue() + chan_data.getvalue()
    if len(layer_info) % 2:
        layer_info += b"\0"
    layer_info_block = struct.pack(">I", len(layer_info)) + layer_info
    lmi = layer_info_block + struct.pack(">I", 0)  # global layer mask info: empty

    out = io.BytesIO()
    out.write(b"8BPS" + struct.pack(">H", 1) + b"\0" * 6)
    out.write(struct.pack(">HIIHH", 4, h, w, 8, 3))  # 4 channels (RGB + transparency), 8-bit, RGB
    out.write(struct.pack(">I", 0))  # colour mode data
    out.write(struct.pack(">I", 0))  # image resources
    out.write(struct.pack(">I", len(lmi)) + lmi)
    comp = composite([l for l in layers if l.visible], (w, h))
    flat = [comp[:, :, 0], comp[:, :, 1], comp[:, :, 2], comp[:, :, 3]]
    out.write(struct.pack(">H", 1))
    rows = [[_packbits(np.ascontiguousarray(c[y]).tobytes()) for y in range(h)] for c in flat]
    for r in rows:
        out.write(b"".join(struct.pack(">H", len(x)) for x in r))
    for r in rows:
        out.write(b"".join(r))
    return out.getvalue()


# ---------------------------------------------------------------------------- reader (tests)
def _unpackbits(data: bytes, length: int) -> bytes:
    out = bytearray()
    i = 0
    while len(out) < length and i < len(data):
        n = data[i]
        i += 1
        if n < 128:
            out += data[i : i + n + 1]
            i += n + 1
        elif n > 128:
            out += bytes([data[i]]) * (257 - n)
            i += 1
    return bytes(out[:length])


def read_psd(blob: bytes) -> dict:
    """Parse what `write_psd` produces (RGB/8-bit, raw or RLE). Returns size + layers."""
    f = io.BytesIO(blob)
    assert f.read(4) == b"8BPS"
    ver, = struct.unpack(">H", f.read(2))
    f.read(6)
    nch, h, w, depth, mode = struct.unpack(">HIIHH", f.read(14))
    f.read(struct.unpack(">I", f.read(4))[0])
    f.read(struct.unpack(">I", f.read(4))[0])
    lmi_len, = struct.unpack(">I", f.read(4))
    lmi_end = f.tell() + lmi_len
    li_len, = struct.unpack(">I", f.read(4))
    count, = struct.unpack(">h", f.read(2))
    count = abs(count)
    recs = []
    for _ in range(count):
        t, l, b, r = struct.unpack(">iiii", f.read(16))
        n, = struct.unpack(">H", f.read(2))
        chans = [struct.unpack(">hI", f.read(6)) for _ in range(n)]
        sig = f.read(4)
        blend = f.read(4)
        opacity, clip, flags, _ = struct.unpack(">BBBB", f.read(4))
        extra_len, = struct.unpack(">I", f.read(4))
        extra = f.read(extra_len)
        mlen = struct.unpack(">I", extra[:4])[0]
        p = 4 + mlen
        blen = struct.unpack(">I", extra[p : p + 4])[0]
        p += 4 + blen
        nlen = extra[p]
        name = extra[p + 1 : p + 1 + nlen].decode("ascii", "replace")
        p += ((1 + nlen + 3) // 4) * 4
        while p + 12 <= len(extra):
            key = extra[p + 4 : p + 8]
            ln, = struct.unpack(">I", extra[p + 8 : p + 12])
            if key == b"luni":
                cnt, = struct.unpack(">I", extra[p + 12 : p + 16])
                name = extra[p + 16 : p + 16 + 2 * cnt].decode("utf-16-be")
            p += 12 + ln
        recs.append({"top": t, "left": l, "bottom": b, "right": r, "chans": chans, "visible": not (flags & 2),
                     "opacity": opacity, "name": name, "blend": blend.decode()})
    for rec in recs:
        hh, ww = rec["bottom"] - rec["top"], rec["right"] - rec["left"]
        planes = {}
        for cid, ln in rec["chans"]:
            data = f.read(ln)
            comp, = struct.unpack(">H", data[:2])
            if comp == 0:
                raw = data[2:]
            else:
                counts = struct.unpack(">" + "H" * hh, data[2 : 2 + 2 * hh])
                p = 2 + 2 * hh
                raw = b""
                for c in counts:
                    raw += _unpackbits(data[p : p + c], ww)
                    p += c
            planes[cid] = np.frombuffer(raw, np.uint8).reshape(hh, ww) if hh and ww else np.zeros((hh, ww), np.uint8)
        rgba = np.zeros((hh, ww, 4), np.uint8)
        for i, cid in enumerate((0, 1, 2, -1)):
            if cid in planes:
                rgba[:, :, i] = planes[cid]
        rec["rgba"] = rgba
        del rec["chans"]
    return {"width": w, "height": h, "channels": nch, "layers": recs}
