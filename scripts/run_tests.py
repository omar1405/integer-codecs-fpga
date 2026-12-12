#!/usr/bin/env python3
"""RTL regression: every core against the Python model, bit for bit.

    python scripts/run_tests.py            full run
    python scripts/run_tests.py --quick    short subset
    python scripts/run_tests.py --only NAME_SUBSTRING

Encoders (rice_enc, for_enc, delta_rice_enc): the header beats and the payload
words must equal the model's. Decoders (rice_dec, for_dec, delta_rice_dec) are
fed the model's headers and words and must return the original values.
delta_dec is tested alone with 1 to 8 lanes. All streams are stalled at random,
and runs without stalls also check the number of clocks.
"""
from __future__ import annotations

import argparse
import pathlib
import random
import re
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from intcodec import (Params, delta_dec, delta_rice_enc_block, for_enc_block, rice_enc_block)  # noqa: E402

BUILD = ROOT / "build" / "sim"
RTL = sorted((ROOT / "rtl").glob("*.v"))

SHAPES = {                       # dw, w, block, qmax, kmax
    "d32": Params(32, 32, 128, 16, 16),
    "d32w64": Params(32, 64, 128, 16, 16),
    "d16": Params(16, 16, 16, 8, 8),
    "d8": Params(8, 8, 4, 8, 5),
    "d12": Params(12, 32, 32, 12, 11),
    "d64": Params(64, 64, 64, 24, 20),
    "d32q1": Params(32, 32, 8, 1, 31),
    "d32b2": Params(32, 16, 2, 32, 1),
}


# ---- data ---------------------------------------------------------------------------
def data(kind: str, n: int, dw: int, rng: random.Random):
    m = (1 << dw) - 1
    if kind == "small":
        return [min(m, int(rng.expovariate(1 / 6.0))) for _ in range(n)]
    if kind == "medium":
        return [min(m, int(rng.expovariate(1 / 900.0))) for _ in range(n)]
    if kind == "uniform":
        return [rng.getrandbits(dw) for _ in range(n)]
    if kind == "zero":
        return [0] * n
    if kind == "equal":
        v = rng.getrandbits(dw)
        return [v] * n
    if kind == "max":
        return [m] * n
    if kind == "spikes":
        return [m if rng.random() < 0.05 else rng.randrange(8) for _ in range(n)]
    if kind == "sorted":
        out, x = [], rng.getrandbits(max(1, dw - 2))
        for _ in range(n):
            x = (x + 1 + int(rng.expovariate(1 / 20.0))) & m
            out.append(x)
        return out
    if kind == "walk":
        out, x = [], rng.getrandbits(max(1, dw - 1))
        for _ in range(n):
            x = (x + round(rng.gauss(0, 9))) & m
            out.append(x)
        return out
    if kind == "bits":           # every bit length from 0 to dw, in turn
        return [rng.getrandbits(i % (dw + 1)) if i % (dw + 1) else 0 for i in range(n)]
    raise ValueError(kind)


KINDS = ["small", "medium", "uniform", "zero", "equal", "max", "spikes", "sorted", "walk", "bits"]


def lasts(kind: str, n: int, block: int, rng: random.Random):
    """tlast flag of every value. The cores also end a block after `block` values."""
    flags = [0] * n
    if kind == "full":           # only the stream end is marked
        pass
    elif kind == "short":        # random blocks from 1 value up
        i = 0
        while i < n:
            i += rng.choice([1, 1, 2, 3, block // 2 or 1, block, block + 3])
            if i <= n:
                flags[i - 1] = 1
    elif kind == "ones":         # every value is its own block
        flags = [1] * n
    elif kind == "exact":        # tlast exactly on every block-th value
        for i in range(block - 1, n, block):
            flags[i] = 1
    flags[-1] = 1
    return flags


def blocks_of(values, flags, block):
    out, cur = [], []
    for v, f in zip(values, flags):
        cur.append(v)
        if f or len(cur) == block:
            out.append(cur)
            cur = []
    assert not cur
    return out


# ---- running ----------------------------------------------------------------------------
_builds = {}


def compile_tb(tb: str, params: dict) -> pathlib.Path:
    """Build a testbench once per parameter set; the data comes from plusargs."""
    key = (tb, tuple(sorted(params.items())))
    if key in _builds:
        return _builds[key]
    out = BUILD / f"{tb}_{len(_builds)}.vvp"
    _builds[key] = out
    cmd = ["iverilog", "-g2005", "-o", str(out)] + [f"-P{tb}.{k}={v}" for k, v in params.items()]
    cmd += [str(ROOT / "tb" / f"{tb}.v")] + [str(f) for f in RTL]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode or r.stderr.strip():
        raise RuntimeError(f"iverilog failed:\n{r.stdout}{r.stderr}")
    return out


def simulate(vvp: pathlib.Path, plusargs: dict):
    r = subprocess.run(["vvp", "-n", str(vvp)] + [f"+{k}={v}" for k, v in plusargs.items()],
                       capture_output=True, text=True)
    m = re.search(r"^RESULT (.*)$", r.stdout, re.M)
    if not m:
        return None, (r.stdout.strip()[-300:] + " " + r.stderr.strip()[-300:]).strip()
    return {k: int(v) for k, v in (kv.split("=") for kv in m.group(1).split())}, ""


def rows(path: pathlib.Path):
    """Hex fields of each line; a field with x or z in it becomes -1, which matches nothing."""
    def val(x):
        try:
            return int(x, 16)
        except ValueError:
            return -1
    return [tuple(val(x) for x in line.split()) for line in path.read_text().splitlines() if line.strip()]


def first_diff(got, want):
    i = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
    g = got[i] if i < len(got) else None
    w = want[i] if i < len(want) else None
    return f"item {i} of {len(want)} (got {len(got)}): {g} != {w}"


class Case:
    def __init__(self, name, fn, records):
        self.name, self.fn, self.records = name, fn, records


def model_blocks(codec, p, values, flags, ks=None):
    """[(count, field, user, words)] as the encoder under test must send them."""
    out, prev = [], None
    for i, b in enumerate(blocks_of(values, flags, p.block)):
        if codec == 0:
            e = rice_enc_block(b, p, None if ks is None else ks[i])
            out.append((e.count, e.k, (b[0] & 0xFF) ^ 0xA5, e.words))
        elif codec == 1:
            e = for_enc_block(b, p)
            out.append((e.count, e.width, e.min, e.words))
        else:
            e = delta_rice_enc_block(b, p, prev)
            out.append((e.count, e.k, e.base, e.words))
        prev = b[-1]
    return out


def enc_case(name, codec, p: Params, values, flags, stalls, seed, est=1, ks=None, rate=False):
    def run():
        d = BUILD / name
        d.mkdir(parents=True, exist_ok=True)
        blks = blocks_of(values, flags, p.block)
        kline = []                                  # k on the input: used when EST = 0
        for i, b in enumerate(blks):
            k = ks[i] if ks is not None else 0
            # only the k of the first value of a block counts
            kline += [k] + [(k + 1 + j) % (p.kmax + 1) for j in range(len(b) - 1)]
        (d / "in.hex").write_text("".join(f"{f:01x}{k:02x}{v:016x}\n" for v, f, k in zip(values, flags, kline)))
        want = model_blocks(codec, p, values, flags, ks if est == 0 else None)
        want_h = [(c, f, u) for c, f, u, _ in want]
        want_w = [w for _, _, _, ws in want for w in ws]
        vvp = compile_tb("tb_enc", {"CODEC": codec, "DW": p.dw, "W": p.w, "BLOCK": p.block, "QMAX": p.qmax,
                                    "KMAX": p.kmax, "EST": est,
                                    "BUF_AW": max(2, (2 * p.block - 1).bit_length())})
        res, err = simulate(vvp, {"in": (d / "in.hex").as_posix(), "hdr": (d / "hdr.txt").as_posix(),
                                  "words": (d / "words.txt").as_posix(), "nv": len(values), "nh": len(want_h),
                                  "nw": len(want_w), "seed": seed, "s_stall": stalls[0],
                                  "h_stall": stalls[1], "m_stall": stalls[2]})
        if res is None:
            return [f"no result: {err}"]
        bad = []
        got_h = rows(d / "hdr.txt")
        got_w = [(a, c, b) for a, b, c in rows(d / "words.txt")]      # file order: data vbits last
        if got_h != want_h:
            bad.append("headers differ at " + first_diff(got_h, want_h))
        if got_w != want_w:
            bad.append("words differ at " + first_diff(got_w, want_w))
        if rate and res["in_span"] != len(values):
            bad.append(f"{len(values)} values took {res['in_span']} clocks to enter")
        return bad
    return Case(name, run, len(values))


def dec_case(name, codec, p: Params, values, flags, stalls, seed, n=1, ks=None, max_span=None):
    def run():
        d = BUILD / name
        d.mkdir(parents=True, exist_ok=True)
        rng = random.Random(name)
        blks = blocks_of(values, flags, p.block)
        want_blocks = model_blocks(codec, p, values, flags, ks)
        if codec == 0:                               # any user word, it only passes through
            want_blocks = [(c, f, rng.getrandbits(8), ws) for c, f, _, ws in want_blocks]
        (d / "hdr.hex").write_text("".join(f"{c:04x}{f:02x}{u:016x}\n" for c, f, u, _ in want_blocks))
        words = [w for _, _, _, ws in want_blocks for w in ws]
        (d / "words.hex").write_text("".join(f"{last:01x}{vb:03x}{data:064x}\n" for data, last, vb in words))
        want = []
        for b, (_, _, u, _) in zip(blks, want_blocks):
            for i in range(0, len(b), n):
                lane = b[i:i + n]
                packed = sum(v << (j * p.dw) for j, v in enumerate(lane))
                want.append((packed, len(lane), int(i + n >= len(b)), u if codec == 0 else 0))
        vvp = compile_tb("tb_dec", {"CODEC": codec, "DW": p.dw, "W": p.w, "BLOCK": p.block, "QMAX": p.qmax,
                                    "KMAX": p.kmax, "N": n})
        res, err = simulate(vvp, {"hdr": (d / "hdr.hex").as_posix(), "words": (d / "words.hex").as_posix(),
                                  "out": (d / "out.txt").as_posix(), "nb": len(want), "nh": len(want_blocks),
                                  "nw": len(words), "seed": seed,
                                  "h_stall": stalls[0], "s_stall": stalls[1], "m_stall": stalls[2]})
        if res is None:
            return [f"no result: {err}"]
        bad = []
        got = rows(d / "out.txt")
        if got != want:
            bad.append("values differ at " + first_diff(got, want))
        if res["headers_in"] != len(want_blocks) or res["words_in"] != len(words):
            bad.append("the decoder did not take every header and word")
        if max_span is not None and res["out_span"] > max_span(len(want), len(blks)):
            bad.append(f"{len(want)} beats in {len(blks)} blocks took {res['out_span']} clocks")
        return bad
    return Case(name, run, len(values))


def delta_case(name, dw, n, nblocks, stalls, seed, full=False):
    def run():
        d = BUILD / name
        d.mkdir(parents=True, exist_ok=True)
        rng = random.Random(name)
        m = (1 << dw) - 1
        lines, want = [], []
        for _ in range(nblocks):
            base = rng.getrandbits(dw)
            cnts = [n if full else rng.randint(1, n) for _ in range(rng.choice([1, 1, 2, 5, 17]))]
            deltas = [rng.choice([0, 1, m, rng.getrandbits(dw), rng.getrandbits(4)]) for _ in range(sum(cnts))]
            vals = delta_dec(base, deltas, dw)
            pos = 0
            for bi, c in enumerate(cnts):
                last = int(bi == len(cnts) - 1)
                junk = [rng.getrandbits(dw) for _ in range(n - c)]          # lanes past cnt are ignored
                dpack = sum(v << (j * dw) for j, v in enumerate(deltas[pos:pos + c] + junk))
                # the base is only read on the first beat of a block
                b = base if bi == 0 else rng.getrandbits(dw)
                lines.append(f"{last:01x}{c:02x}{b:016x}{dpack:0128x}\n")
                want.append((vals[pos:pos + c], c, last))
                pos += c
        (d / "in.hex").write_text("".join(lines))
        vvp = compile_tb("tb_delta_dec", {"DW": dw, "N": n})
        res, err = simulate(vvp, {"in": (d / "in.hex").as_posix(), "out": (d / "out.txt").as_posix(),
                                  "nb": len(lines), "seed": seed, "s_stall": stalls[0], "m_stall": stalls[1]})
        if res is None:
            return [f"no result: {err}"]
        bad = []
        got = []
        for packed, c, last in rows(d / "out.txt"):
            got.append(([(packed >> (j * dw)) & m for j in range(c)], c, last))
        if got != want:
            bad.append("values differ at " + first_diff(got, want))
        if stalls == (0, 0) and res["out_span"] != len(lines):
            bad.append(f"{len(lines)} beats took {res['out_span']} clocks")
        return bad
    return Case(name, run, 0)


# ---- the list ------------------------------------------------------------------------------
STALLS = [(0, 0, 0), (100, 0, 0), (0, 150, 150), (60, 60, 60), (0, 0, 230), (200, 200, 0)]


def cases(quick: bool):
    out = []
    names = {0: "rice", 1: "for", 2: "chain"}
    shapes = ["d32", "d16", "d8"] if quick else list(SHAPES)
    for sname in shapes:
        p = SHAPES[sname]
        n = min(1200, 12 * p.block + 5) if not quick else min(400, 5 * p.block + 3)
        for codec in (0, 1, 2):
            for ki, kind in enumerate(KINDS):
                for li, lk in enumerate(["full", "short", "ones", "exact"]):
                    # the full run takes two of the four block layouts per data kind, the quick run one
                    if (ki + li + codec) % (4 if quick else 2):
                        continue
                    rng = random.Random(f"{sname}-{codec}-{kind}-{lk}")
                    nn = n if lk != "ones" else min(n, 60)
                    values = data(kind, nn, p.dw, rng)
                    flags = lasts(lk, nn, p.block, rng)
                    st = STALLS[(ki + li + codec) % len(STALLS)]
                    tag = f"{names[codec]}_{sname}_{kind}_{lk}"
                    out.append(enc_case(f"enc_{tag}", codec, p, values, flags, st, ki + 1))
                    out.append(dec_case(f"dec_{tag}", codec, p, values, flags, st, li + 1))
        # a given k from 0 to kmax, on data that fits it and data that does not
        for k in range(0, p.kmax + 1, 3 if quick else 1):
            rng = random.Random(f"{sname}-k{k}")
            values = [min((1 << p.dw) - 1, int(rng.expovariate(1.0 / (1 << min(k, p.dw - 2)))))
                      for _ in range(3 * p.block + 1)]
            flags = lasts("full", len(values), p.block, rng)
            ks = [k] * len(blocks_of(values, flags, p.block))
            st = STALLS[k % len(STALLS)]
            out.append(enc_case(f"enc_rice_{sname}_k{k}", 0, p, values, flags, st, k + 1, est=0, ks=ks))
            out.append(dec_case(f"dec_rice_{sname}_k{k}", 0, p, values, flags, st, k + 1, ks=ks))
        # a different given k in every block, on uniform data (every code escapes for small k)
        rng = random.Random(f"{sname}-kmix")
        values = data("uniform", 6 * p.block, p.dw, rng)
        flags = lasts("short", len(values), p.block, rng)
        ks = [rng.randint(0, p.kmax) for _ in blocks_of(values, flags, p.block)]
        out.append(enc_case(f"enc_rice_{sname}_kmix", 0, p, values, flags, STALLS[3], 5, est=0, ks=ks))
        out.append(dec_case(f"dec_rice_{sname}_kmix", 0, p, values, flags, STALLS[3], 5, ks=ks))

    # frame-of-reference decoder with N lanes, word widths below and above N * dw
    for n, w in ([(2, 64), (4, 128), (8, 256)] if quick else
                 [(2, 32), (2, 64), (3, 128), (4, 32), (4, 128), (5, 256), (8, 64), (8, 256)]):
        p = Params(32, w, 128, 16, 16)
        for ki, kind in enumerate(KINDS):
            if quick and ki % 3:
                continue
            for li, lk in enumerate(["full", "short"]):
                rng = random.Random(f"forn-{n}-{w}-{kind}-{lk}")
                values = data(kind, 700, 32, rng)
                flags = lasts(lk, 700, 128, rng)
                out.append(dec_case(f"dec_for_n{n}_w{w}_{kind}_{lk}", 1, p, values, flags,
                                    STALLS[(ki + li + n) % len(STALLS)], ki + 1, n=n))
    p = Params(64, 256, 64, 24, 20)
    for kind in ("uniform", "sorted", "bits"):
        rng = random.Random(f"forn64-{kind}")
        values = data(kind, 500, 64, rng)
        out.append(dec_case(f"dec_for_d64_n4_{kind}", 1, p, values, lasts("short", 500, 64, rng),
                            STALLS[3], 2, n=4))

    # clock counts without stalls
    p = SHAPES["d32"]
    for codec in (0, 1, 2):
        rng = random.Random(f"rate-{codec}")
        values = data("sorted" if codec == 2 else "small", 8 * p.block, 32, rng)
        flags = lasts("full", len(values), p.block, rng)
        out.append(enc_case(f"rate_enc_{names[codec]}", codec, p, values, flags, (0, 0, 0), 1, rate=True))
        out.append(dec_case(f"rate_dec_{names[codec]}", codec, p, values, flags, (0, 0, 0), 1,
                            max_span=lambda beats, blocks: beats + 3 * blocks))
    for n, w in [(1, 32), (4, 128), (8, 256)]:
        p = Params(32, w, 128, 16, 16)
        rng = random.Random(f"rate-for-{n}")
        values = data("uniform", 8 * 128, 32, rng)
        out.append(dec_case(f"rate_dec_for_n{n}", 1, p, values, lasts("full", len(values), 128, rng),
                            (0, 0, 0), 1, n=n, max_span=lambda beats, blocks: beats + 3 * blocks))

    # delta decoder
    for dw in ((32,) if quick else (8, 32, 64)):
        for n in ((1, 4, 8) if quick else (1, 2, 3, 4, 5, 8)):
            for si, st in enumerate([(0, 0), (90, 0), (0, 160), (120, 120)]):
                out.append(delta_case(f"delta_d{dw}_n{n}_s{si}", dw, n, 40, st, si + 1, full=(si == 0)))
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--only", default="")
    ap.add_argument("--failfast", action="store_true", help="stop at the first failure")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    BUILD.mkdir(parents=True, exist_ok=True)
    todo = [c for c in cases(a.quick) if a.only in c.name]
    t0, failed, values, ran = time.time(), 0, 0, 0
    for c in todo:
        ran += 1
        bad = c.fn()
        values += c.records
        if bad:
            failed += 1
            print(f"FAIL {c.name}: " + "; ".join(bad), flush=True)
            if a.failfast:
                break
        elif a.verbose:
            print(f"ok   {c.name}", flush=True)
    print(f"{ran - failed}/{ran} cases passed, {values} values through the codecs, "
          f"{len(_builds)} testbench builds, {time.time() - t0:.0f} s")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
