"""Command line: python -m intcodec {encode,decode,bench} ..."""
from __future__ import annotations

import argparse
import pathlib
import sys

from . import __version__
from .codecs import CODECS, Params, encode, encoded_bits
from .container import ContainerError, dumps, loads
from .datasets import DATASETS
from .entropy import delta_entropy_bits, entropy_bits


def bench_rows(n: int, p: Params):
    """(dataset, entropy of values, entropy of deltas, {codec: bits per value})."""
    for name, fn in DATASETS.items():
        v = fn(n)
        yield name, entropy_bits(v), delta_entropy_bits(v, p.dw), {
            c: encoded_bits(encode(v, c, p), c, p) / len(v) for c in CODECS}


def cmd_bench(a) -> int:
    p = Params(block=a.block, w=a.word, qmax=a.qmax, kmax=a.kmax)
    print(f"{a.n} values per dataset, blocks of {p.block}, {p.w}-bit words; bits per value")
    print(f"{'dataset':<14} {'H(values)':>9} {'H(deltas)':>9} " + " ".join(f"{c:>10}" for c in CODECS))
    for name, hv, hd, bits in bench_rows(a.n, p):
        print(f"{name:<14} {hv:9.2f} {hd:9.2f} " + " ".join(f"{bits[c]:10.2f}" for c in CODECS))
    return 0


def cmd_encode(a) -> int:
    raw = pathlib.Path(a.input).read_bytes()
    nb = a.dw // 8
    if len(raw) % nb:
        raise ContainerError(f"{a.input} is not a whole number of {a.dw}-bit values")
    values = [int.from_bytes(raw[i:i + nb], "little") for i in range(0, len(raw), nb)]
    p = Params(dw=a.dw, block=a.block, w=a.word, qmax=a.qmax, kmax=a.kmax)
    out = dumps(values, a.codec, p)
    pathlib.Path(a.output).write_bytes(out)
    print(f"{len(values)} values, {len(raw)} bytes -> {len(out)} bytes "
          f"({8 * len(out) / max(1, len(values)):.2f} bits per value)")
    return 0


def cmd_decode(a) -> int:
    values, codec, p = loads(pathlib.Path(a.input).read_bytes())
    nb = (p.dw + 7) // 8
    pathlib.Path(a.output).write_bytes(b"".join(v.to_bytes(nb, "little") for v in values))
    print(f"{len(values)} values of {p.dw} bits, codec {codec}")
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="python -m intcodec", description=__doc__)
    ap.add_argument("--version", action="version", version=__version__)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def common(p):
        p.add_argument("--block", type=int, default=128, help="values per block (default 128)")
        p.add_argument("--word", type=int, default=32, help="payload word width (default 32)")
        p.add_argument("--qmax", type=int, default=16)
        p.add_argument("--kmax", type=int, default=16)

    p = sub.add_parser("bench", help="bits per value of every codec on every dataset")
    p.add_argument("-n", type=int, default=16384)
    common(p)
    p.set_defaults(fn=cmd_bench)
    p = sub.add_parser("encode", help="encode a file of little-endian uint32 or uint64 values")
    p.add_argument("codec", choices=CODECS)
    p.add_argument("input")
    p.add_argument("output")
    p.add_argument("--dw", type=int, choices=(32, 64), default=32)
    common(p)
    p.set_defaults(fn=cmd_encode)
    p = sub.add_parser("decode", help="decode a container file")
    p.add_argument("input")
    p.add_argument("output")
    p.set_defaults(fn=cmd_decode)
    a = ap.parse_args(argv)
    try:
        return a.fn(a)
    except (ContainerError, OSError, ValueError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
