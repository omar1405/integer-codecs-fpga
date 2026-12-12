"""Reference models: round trips, code lengths and the rules the RTL follows."""
import random

import pytest

from intcodec import (CODECS, Params, decode, delta_dec, delta_enc, encode, encoded_bits, for_enc_block,
                      header_bits, rice_dec_block, rice_enc_block, rice_fields, rice_k, rice_len, split_blocks,
                      zigzag_dec, zigzag_enc)

SHAPES = [Params(), Params(32, 64, 128, 16, 16), Params(16, 16, 16, 8, 8), Params(8, 8, 4, 8, 5),
          Params(64, 64, 64, 24, 20), Params(32, 16, 2, 32, 1), Params(32, 32, 8, 1, 31)]


def sample(kind, n, dw, seed=0):
    rng = random.Random(f"{kind}-{n}-{dw}-{seed}")
    m = (1 << dw) - 1
    if kind == "small":
        return [min(m, int(rng.expovariate(1 / 5.0))) for _ in range(n)]
    if kind == "uniform":
        return [rng.getrandbits(dw) for _ in range(n)]
    if kind == "zero":
        return [0] * n
    if kind == "max":
        return [m] * n
    if kind == "spikes":
        return [m if rng.random() < 0.1 else rng.randrange(4) for _ in range(n)]
    out, x = [], rng.getrandbits(dw - 1)
    for _ in range(n):                       # sorted
        x = (x + 1 + rng.randrange(40)) & m
        out.append(x)
    return out


KINDS = ["small", "uniform", "zero", "max", "spikes", "sorted"]


@pytest.mark.parametrize("p", SHAPES, ids=lambda p: f"d{p.dw}w{p.w}b{p.block}q{p.qmax}k{p.kmax}")
@pytest.mark.parametrize("codec", CODECS)
@pytest.mark.parametrize("kind", KINDS)
def test_round_trip(p, codec, kind):
    for n in (1, 2, p.block - 1, p.block, p.block + 1, 5 * p.block + 3):
        if n < 1:
            continue
        v = sample(kind, n, p.dw)
        assert decode(encode(v, codec, p), codec, p) == v


@pytest.mark.parametrize("dw", [2, 8, 32, 64])
def test_zigzag(dw):
    m = (1 << dw) - 1
    assert [zigzag_enc(x, dw) for x in (0, m, 1, m - 1)] == [0, 1, 2, 3]
    rng = random.Random(dw)
    for x in [0, 1, m, 1 << (dw - 1), (1 << (dw - 1)) - 1] + [rng.getrandbits(dw) for _ in range(200)]:
        assert zigzag_dec(zigzag_enc(x, dw), dw) == x


def test_zigzag_keeps_small_differences_small():
    for d in range(-100, 101):
        assert zigzag_enc(d & 0xFFFFFFFF, 32) <= 200


def test_delta_wraps_and_ignores_the_first_delta():
    v = [5, 3, 0xFFFFFFFF, 0, 7]
    base, d = delta_enc(v, 32)
    assert base == 5 and d[0] == 0
    assert d[1:] == [0xFFFFFFFE, 0xFFFFFFFC, 1, 7]
    assert delta_dec(base, d, 32) == v
    base2, d2 = delta_enc(v, 32, prev=1)
    assert d2[0] == 4 and d2[1:] == d[1:]
    assert delta_dec(base2, d2, 32) == v
    assert delta_dec(base2, [0xDEAD] + d2[1:], 32) == v


def test_rice_k_rule():
    assert rice_k(0, 5, 16) == 0
    assert rice_k(5, 5, 16) == 0
    assert rice_k(6, 5, 16) == 1
    assert rice_k(10, 5, 16) == 1
    assert rice_k(11, 5, 16) == 2
    assert rice_k(1 << 40, 1, 16) == 16
    for total in range(0, 3000, 7):
        for count in (1, 3, 128):
            k = rice_k(total, count, 16)
            assert (count << k) >= total
            assert k == 0 or (count << (k - 1)) < total


def test_rice_code_shape():
    p = Params()
    assert rice_fields(0, 0, p) == [(1, 0), (0, 0)]
    assert rice_fields(5, 1, p) == [(3, 0b110), (1, 1)]
    assert rice_fields(15 << 4 | 9, 4, p) == [(16, 0xFFFE), (4, 9)]
    assert rice_fields(16 << 4, 4, p) == [(16, 0xFFFF), (32, 16 << 4)]       # escape
    assert rice_len(0xFFFFFFFF, 0, p) == p.qmax + p.dw
    for k in range(p.kmax + 1):
        for v in (0, 1, (1 << k) - 1, 1 << k, (p.qmax << k) - 1, p.qmax << k, p.mask):
            assert rice_len(v, k, p) <= p.qmax + p.dw
            q = v >> k
            assert rice_len(v, k, p) == (q + 1 + k if q < p.qmax else p.qmax + p.dw)


@pytest.mark.parametrize("k", range(0, 17))
def test_rice_given_k(k):
    p = Params()
    v = sample("small", 300, 32, k) + [p.mask, 0, (p.qmax << k) - 1, (p.qmax << k) & p.mask]
    for b in split_blocks(v, p.block):
        e = rice_enc_block(b, p, k)
        assert e.k == k and e.count == len(b)
        assert rice_dec_block(e.count, e.k, e.words, p) == b
        bits = sum(vb for _, _, vb in e.words)
        assert bits == sum(rice_len(x, k, p) for x in b)
        assert [last for _, last, _ in e.words] == [0] * (len(e.words) - 1) + [1]


def test_rice_estimate_is_near_the_best_k():
    p = Params()
    for scale in (1, 20, 700, 50000):
        rng = random.Random(scale)
        b = [int(rng.expovariate(1.0 / scale)) for _ in range(128)]
        e = rice_enc_block(b, p)
        cost = {k: sum(rice_len(x, k, p) for x in b) for k in range(p.kmax + 1)}
        assert cost[e.k] <= 1.10 * min(cost.values())


def test_for_block():
    p = Params()
    e = for_enc_block([7] * 100, p)
    assert (e.count, e.width, e.min) == (100, 0, 7)
    assert e.words == [(0, 1, 0)]                    # width 0: one empty word
    e = for_enc_block([10, 13, 10, 11], p)
    assert (e.width, e.min) == (2, 10)
    assert e.words == [(0b00110001 << 24, 1, 8)]
    e = for_enc_block([0, p.mask], p)
    assert e.width == 32 and len(e.words) == 2
    for lo, span in ((0, 1), (5, 2), (100, 255), (100, 256), (0, p.mask)):
        assert for_enc_block([lo, lo + span], p).width == span.bit_length()


@pytest.mark.parametrize("codec", CODECS)
def test_encoded_bits_counts_headers_and_whole_words(codec):
    p = Params()
    v = sample("sorted", 1000, 32)
    blocks = encode(v, codec, p)
    assert len(blocks) == 8
    assert encoded_bits(blocks, codec, p) == sum(header_bits(codec, p) + p.w * len(b.words) for b in blocks)


def test_delta_codecs_decode_each_block_alone():
    p = Params()
    v = sample("sorted", 700, 32)
    blocks = encode(v, "delta-rice", p)
    assert decode(blocks[3:5], "delta-rice", p) == v[3 * 128:5 * 128]
    blocks = encode(v, "delta-for", p)
    assert decode(blocks[5:], "delta-for", p) == v[5 * 128:]


def test_sorted_data_is_smaller_with_delta():
    p = Params()
    v = sample("sorted", 4096, 32)
    assert encoded_bits(encode(v, "delta-rice", p), "delta-rice", p) < 0.7 * \
        encoded_bits(encode(v, "for", p), "for", p)


def test_params_are_checked():
    for bad in (dict(dw=1), dict(dw=65), dict(w=24), dict(block=1), dict(qmax=0), dict(qmax=33), dict(kmax=0), dict(kmax=32)):
        with pytest.raises(ValueError):
            Params(**bad)


def test_values_are_checked():
    with pytest.raises(ValueError):
        encode([1 << 32], "rice", Params())
    with pytest.raises(ValueError):
        encode([-1], "for", Params())
    with pytest.raises(ValueError):
        encode([1], "lz", Params())
