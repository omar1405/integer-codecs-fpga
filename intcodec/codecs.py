"""Bit-exact models of the codec cores.

Everything works on blocks. A block is 1 to `Params.block` values of `Params.dw`
bits, held as Python integers in 0 .. 2**dw - 1. An encoder turns a block into a
header (a few small fields) and a payload, a packet of `Params.w`-bit words with
the first bit of the stream in the MSB of the first word. The RTL sends the
header on its own stream and the payload on another, and the functions here
return exactly those transfers.

Golomb-Rice code of a value v with parameter k
    q = v >> k
    q <  QMAX:  q ones, a zero, then the k low bits of v
    q >= QMAX:  QMAX ones, then all dw bits of v           (the escape)
so a code is never longer than QMAX + dw bits.

Frame of reference
    header: the minimum of the block and width = bit length of (max - min)
    payload: v - min for every value, `width` bits each
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import List, Sequence, Tuple

from .bitstream import BitReader, pack_packet

Word = Tuple[int, int, int]         # (data, last, valid bits), as bit_packer sends it


@dataclass(frozen=True)
class Params:
    dw: int = 32        # value width in bits
    w: int = 32         # payload word width in bits, a power of two
    block: int = 128    # most values in a block
    qmax: int = 16      # longest unary part of a Rice code
    kmax: int = 16      # largest Rice parameter

    def __post_init__(self):
        if not 2 <= self.dw <= 64:
            raise ValueError("dw must be 2 to 64")
        if self.w < 2 or self.w & (self.w - 1):
            raise ValueError("w must be a power of two")
        if self.block < 2:
            raise ValueError("block must be 2 or more")
        if not 1 <= self.qmax <= self.dw:
            raise ValueError("qmax must be 1 to dw")
        if not 1 <= self.kmax < self.dw:
            raise ValueError("kmax must be 1 to dw - 1")

    @property
    def mask(self) -> int:
        return (1 << self.dw) - 1

    @property
    def count_bits(self) -> int:
        return self.block.bit_length()          # holds 1 .. block

    @property
    def k_bits(self) -> int:
        return max(1, self.kmax.bit_length())

    @property
    def width_bits(self) -> int:
        return self.dw.bit_length()             # holds 0 .. dw


# ---- front ends -----------------------------------------------------------------------
def zigzag_enc(x: int, dw: int) -> int:
    """Map a dw-bit two's-complement pattern to 0, 1, 2, ... for 0, -1, 1, -2, ..."""
    m = (1 << dw) - 1
    return ((x << 1) ^ (m if x >> (dw - 1) else 0)) & m


def zigzag_dec(u: int, dw: int) -> int:
    m = (1 << dw) - 1
    return (u >> 1) ^ (m if u & 1 else 0)


def delta_enc(values: Sequence[int], dw: int, prev: int | None = None) -> Tuple[int, List[int]]:
    """(base, deltas) of one block. Every delta is the difference to the value
    before it, modulo 2**dw. `prev` is the last value of the block before this
    one; the first block of a stream has none and its first delta is 0.

    The base is the first value of the block. The decoder starts from it and
    ignores the first delta, so a block can be decoded without the one before
    it. The first delta is still a real difference, which keeps it as small as
    its neighbours for whatever codes the deltas next."""
    m = (1 << dw) - 1
    first = 0 if prev is None else (values[0] - prev) & m
    return values[0], [first] + [(b - a) & m for a, b in zip(values, values[1:])]


def delta_dec(base: int, deltas: Sequence[int], dw: int) -> List[int]:
    m = (1 << dw) - 1
    out, acc = [base], base
    for d in deltas[1:]:
        acc = (acc + d) & m
        out.append(acc)
    return out


def split_blocks(values: Sequence[int], block: int) -> List[List[int]]:
    return [list(values[i:i + block]) for i in range(0, len(values), block)]


# ---- Golomb-Rice ----------------------------------------------------------------------
def rice_k(total: int, count: int, kmax: int) -> int:
    """Parameter for a block from its sum: the smallest k with count * 2**k >= total,
    limited to kmax (the rule JPEG-LS uses). About log2 of the mean."""
    k = 0
    while k < kmax and (count << k) < total:
        k += 1
    return k


def rice_fields(v: int, k: int, p: Params) -> List[Tuple[int, int]]:
    """The two fields the encoder gives the bit packer for one value."""
    q = v >> k
    if q < p.qmax:
        return [(q + 1, ((1 << q) - 1) << 1), (k, v & ((1 << k) - 1))]
    return [(p.qmax, (1 << p.qmax) - 1), (p.dw, v)]


def rice_len(v: int, k: int, p: Params) -> int:
    return sum(n for n, _ in rice_fields(v, k, p))


@dataclass
class RiceBlock:
    count: int
    k: int
    words: List[Word]


def rice_enc_block(values: Sequence[int], p: Params, k: int | None = None) -> RiceBlock:
    if not 1 <= len(values) <= p.block:
        raise ValueError("a block has 1 to Params.block values")
    if k is None:
        k = rice_k(sum(values), len(values), p.kmax)
    return RiceBlock(len(values), k, pack_packet([rice_fields(v, k, p) for v in values], p.w, True))


def rice_dec_block(count: int, k: int, words: Sequence[Word], p: Params) -> List[int]:
    r = BitReader([d for d, _, _ in words], p.w, True)
    out = []
    for _ in range(count):
        q = 0
        while q < p.qmax and r.peek(1):
            r.skip(1)
            q += 1
        if q < p.qmax:
            r.skip(1)
            out.append((q << k) | r.read(k))
        else:
            out.append(r.read(p.dw))
    return out


# ---- frame of reference ---------------------------------------------------------------
@dataclass
class ForBlock:
    count: int
    width: int
    min: int
    words: List[Word]


def for_enc_block(values: Sequence[int], p: Params) -> ForBlock:
    if not 1 <= len(values) <= p.block:
        raise ValueError("a block has 1 to Params.block values")
    lo = min(values)
    width = (max(values) - lo).bit_length()
    return ForBlock(len(values), width, lo, pack_packet([[(width, v - lo)] for v in values], p.w, True))


def for_dec_block(count: int, width: int, lo: int, words: Sequence[Word], p: Params) -> List[int]:
    r = BitReader([d for d, _, _ in words], p.w, True)
    return [(lo + r.read(width)) & p.mask for _ in range(count)]


# ---- delta + zigzag + Rice ---------------------------------------------------------------
@dataclass
class DeltaRiceBlock:
    count: int
    k: int
    base: int
    words: List[Word]


def delta_rice_enc_block(values: Sequence[int], p: Params, prev: int | None = None) -> DeltaRiceBlock:
    base, deltas = delta_enc(values, p.dw, prev)
    b = rice_enc_block([zigzag_enc(d, p.dw) for d in deltas], p)
    return DeltaRiceBlock(b.count, b.k, base, b.words)


def delta_rice_dec_block(count: int, k: int, base: int, words: Sequence[Word], p: Params) -> List[int]:
    zz = rice_dec_block(count, k, words, p)
    return delta_dec(base, [zigzag_dec(u, p.dw) for u in zz], p.dw)


# ---- delta + frame of reference (software only) -----------------------------------------
@dataclass
class DeltaForBlock:
    count: int
    width: int
    min: int
    base: int
    words: List[Word]


def delta_for_enc_block(values: Sequence[int], p: Params, prev: int | None = None) -> DeltaForBlock:
    """Frame of reference on the zigzag deltas. The cores can be chained the same
    way; this combination is modelled in software only."""
    base, deltas = delta_enc(values, p.dw, prev)
    b = for_enc_block([zigzag_enc(d, p.dw) for d in deltas], p)
    return DeltaForBlock(b.count, b.width, b.min, base, b.words)


def delta_for_dec_block(count, width, lo, base, words, p: Params) -> List[int]:
    zz = for_dec_block(count, width, lo, words, p)
    return delta_dec(base, [zigzag_dec(u, p.dw) for u in zz], p.dw)


# ---- whole streams ---------------------------------------------------------------------------
CODECS = ("rice", "for", "delta-rice", "delta-for")


def encode(values: Sequence[int], codec: str, p: Params) -> list:
    """One block object per block of the stream."""
    if codec not in CODECS:
        raise ValueError(f"unknown codec {codec!r}")
    if any(not 0 <= v <= p.mask for v in values):
        raise ValueError(f"values must be 0 to 2**{p.dw} - 1")
    fn = {"rice": rice_enc_block, "for": for_enc_block, "delta-rice": delta_rice_enc_block,
          "delta-for": delta_for_enc_block}[codec]
    out, prev = [], None
    for b in split_blocks(values, p.block):
        out.append(fn(b, p, prev) if codec.startswith("delta") else fn(b, p))
        prev = b[-1]
    return out


def decode(blocks: Sequence, codec: str, p: Params) -> List[int]:
    out: List[int] = []
    for b in blocks:
        if codec == "rice":
            out += rice_dec_block(b.count, b.k, b.words, p)
        elif codec == "for":
            out += for_dec_block(b.count, b.width, b.min, b.words, p)
        elif codec == "delta-rice":
            out += delta_rice_dec_block(b.count, b.k, b.base, b.words, p)
        elif codec == "delta-for":
            out += delta_for_dec_block(b.count, b.width, b.min, b.base, b.words, p)
        else:
            raise ValueError(f"unknown codec {codec}")
    return out


def header_bits(codec: str, p: Params) -> int:
    """Bits of one block header, as the fields of the RTL header stream."""
    n = p.count_bits
    if codec in ("rice", "delta-rice"):
        n += p.k_bits
    if codec in ("for", "delta-for"):
        n += p.width_bits + p.dw
    if codec.startswith("delta"):
        n += p.dw
    return n


def encoded_bits(blocks: Sequence, codec: str, p: Params) -> int:
    """Size of an encoded stream: headers plus whole payload words."""
    return sum(header_bits(codec, p) + len(b.words) * p.w for b in blocks)
