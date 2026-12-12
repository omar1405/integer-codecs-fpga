"""A file format for encoded streams of uint32 or uint64 values.

All integers are little-endian except the payload words, which are big-endian so
that the first bit of the stream is the first bit of the file.

    file header, 20 bytes
        4   magic "ICDC"
        1   version (1)
        1   codec: 1 rice, 2 for, 3 delta-rice, 4 delta-for
        1   dw      value width in bits
        1   w       payload word width in bits
        2   block   most values in a block
        1   qmax
        1   kmax
        8   number of values
    then one record per block
        2   count
        1   k                 (rice, delta-rice)
        1   width             (for, delta-for)
        dw/8 rounded up  min  (for, delta-for)
        dw/8 rounded up  base (delta-rice, delta-for)
        4   number of payload words
        payload words, w/8 bytes each
"""
from __future__ import annotations

import struct
from typing import List, Tuple

from .codecs import (CODECS, DeltaForBlock, DeltaRiceBlock, ForBlock, Params, RiceBlock, decode, encode)

MAGIC = b"ICDC"
VERSION = 1
_HEAD = struct.Struct("<4sBBBBHBBQ")


class ContainerError(ValueError):
    pass


def dumps(values, codec: str, p: Params) -> bytes:
    if codec not in CODECS:
        raise ContainerError(f"unknown codec {codec}")
    if p.w % 8:
        raise ContainerError("the container needs a word width of whole bytes")
    vb, wb = (p.dw + 7) // 8, p.w // 8
    out = bytearray(_HEAD.pack(MAGIC, VERSION, CODECS.index(codec) + 1, p.dw, p.w, p.block, p.qmax, p.kmax,
                               len(values)))
    for b in encode(values, codec, p):
        out += struct.pack("<H", b.count)
        if hasattr(b, "k"):
            out.append(b.k)
        if hasattr(b, "width"):
            out.append(b.width)
            out += b.min.to_bytes(vb, "little")
        if hasattr(b, "base"):
            out += b.base.to_bytes(vb, "little")
        out += struct.pack("<I", len(b.words))
        for data, _, _ in b.words:
            out += data.to_bytes(wb, "big")
    return bytes(out)


def loads(raw: bytes) -> Tuple[List[int], str, Params]:
    if len(raw) < _HEAD.size:
        raise ContainerError("file is shorter than its header")
    magic, version, cid, dw, w, block, qmax, kmax, total = _HEAD.unpack_from(raw)
    if magic != MAGIC:
        raise ContainerError("bad magic")
    if version != VERSION:
        raise ContainerError(f"version {version} is not supported")
    if not 1 <= cid <= len(CODECS):
        raise ContainerError(f"unknown codec id {cid}")
    codec = CODECS[cid - 1]
    try:
        p = Params(dw=dw, w=w, block=block, qmax=qmax, kmax=kmax)
    except ValueError as e:
        raise ContainerError(str(e)) from e
    vb, wb = (dw + 7) // 8, w // 8
    pos, blocks, seen = _HEAD.size, [], 0

    def take(n):
        nonlocal pos
        if pos + n > len(raw):
            raise ContainerError("file ends inside a block")
        chunk = raw[pos:pos + n]
        pos += n
        return chunk

    while seen < total:
        count = struct.unpack("<H", take(2))[0]
        if not 1 <= count <= block:
            raise ContainerError(f"block of {count} values")
        k = width = lo = base = 0
        if codec in ("rice", "delta-rice"):
            k = take(1)[0]
            if k > kmax:
                raise ContainerError(f"k = {k} is above kmax")
        if codec in ("for", "delta-for"):
            width = take(1)[0]
            if width > dw:
                raise ContainerError(f"width {width} is above dw")
            lo = int.from_bytes(take(vb), "little")
        if codec.startswith("delta"):
            base = int.from_bytes(take(vb), "little")
        n = struct.unpack("<I", take(4))[0]
        data = [int.from_bytes(take(wb), "big") for _ in range(n)]
        words = [(d, int(i == n - 1), w) for i, d in enumerate(data)]
        blocks.append({"rice": lambda: RiceBlock(count, k, words),
                       "for": lambda: ForBlock(count, width, lo, words),
                       "delta-rice": lambda: DeltaRiceBlock(count, k, base, words),
                       "delta-for": lambda: DeltaForBlock(count, width, lo, base, words)}[codec]())
        seen += count
    if seen != total or pos != len(raw):
        raise ContainerError("block counts do not add up to the header, or bytes are left over")
    return decode(blocks, codec, p), codec, p
