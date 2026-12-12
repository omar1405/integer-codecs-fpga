#!/usr/bin/env python3
"""Lint every block with Verilator (-Wall) over a set of parameter corners.

    python scripts/lint.py

Each block is linted with its default parameters, with corner values (minimum
sizes, non-power-of-two sizes, every mode), and with each configuration listed in
ppa/configs.txt. Exits non-zero on any warning or error.
"""
import os
import pathlib
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
RTL = sorted(str(p.relative_to(ROOT).as_posix()) for p in (ROOT / "rtl").glob("*.v"))

CASES = {
    "block_framer": [{}, {"DW": 1, "BLOCK": 2}, {"DW": 64, "BLOCK": 1000}],
    "zigzag_enc": [{}, {"DW": 2}, {"DW": 64, "UW": 64}],
    "zigzag_dec": [{}, {"DW": 2}, {"DW": 64, "UW": 64}],
    "delta_enc": [{}, {"DW": 1}, {"DW": 64}],
    "delta_dec": [{}, {"DW": 1, "N": 1}, {"N": 2}, {"N": 5}, {"N": 8}, {"DW": 64, "N": 16}],
    "bit_length": [{}, {"W": 1}, {"W": 2}, {"W": 71}],
    "block_buffer": [{}, {"DW": 1, "BLOCK": 2, "AW": 2}, {"DW": 64, "UW": 70, "BLOCK": 1000, "AW": 11}],
    "rice_enc": [{}, {"EST": 0}, {"DW": 8, "W": 8, "BLOCK": 2, "QMAX": 8, "KMAX": 1, "BUF_AW": 2},
                 {"DW": 64, "W": 64, "BLOCK": 256, "QMAX": 24, "KMAX": 20, "UW": 64, "BUF_AW": 9},
                 {"DW": 12, "W": 32, "BLOCK": 32, "QMAX": 12, "KMAX": 11, "BUF_AW": 6},
                 {"DW": 32, "W": 16, "BLOCK": 8, "QMAX": 1, "KMAX": 31, "BUF_AW": 4}],
    "rice_dec": [{}, {"DW": 8, "W": 8, "BLOCK": 2, "QMAX": 8, "KMAX": 1},
                 {"DW": 64, "W": 64, "BLOCK": 256, "QMAX": 24, "KMAX": 20, "UW": 64},
                 {"DW": 12, "W": 32, "BLOCK": 32, "QMAX": 12, "KMAX": 11},
                 {"DW": 32, "W": 16, "BLOCK": 8, "QMAX": 1, "KMAX": 31}],
    "for_enc": [{}, {"DW": 8, "W": 8, "BLOCK": 2, "BUF_AW": 2}, {"DW": 64, "W": 256, "BLOCK": 1000, "BUF_AW": 11}],
    "for_dec": [{}, {"DW": 8, "W": 8, "BLOCK": 2}, {"N": 2, "BLOCK": 2}, {"N": 3, "W": 64}, {"N": 4, "W": 128},
                {"N": 8, "W": 256}, {"DW": 64, "W": 256, "BLOCK": 1000, "N": 4}],
    "delta_rice_enc": [{}, {"DW": 64, "W": 64, "BLOCK": 64, "QMAX": 24, "KMAX": 20, "BUF_AW": 7}],
    "delta_rice_dec": [{}, {"DW": 64, "W": 64, "BLOCK": 64, "QMAX": 24, "KMAX": 20}],
    "bit_packer": [{}, {"N": 2, "L": 32, "W": 32}, {"N": 1, "L": 64, "W": 256}],
    "bit_unpacker": [{}, {"W": 32, "PEEK": 48}, {"W": 64, "PEEK": 88}],
    "bit_unpacker_fixed": [{}, {"N": 4, "L": 32, "W": 128}, {"N": 8, "L": 32, "W": 256}],
}


def ppa_cases():
    for line in (ROOT / "ppa" / "configs.txt").read_text().splitlines():
        parts = line.split()
        if not parts or parts[0].startswith("#"):
            continue
        params = {}
        if len(parts) > 3 and parts[3] != "-":
            params = dict(kv.split("=") for kv in parts[3].split(","))
        yield parts[1], params


def find_verilator():
    """(executable, environment). On Windows the `verilator` launcher is a Perl
    script, so call the binary directly and tell it where its files are."""
    env = dict(os.environ)
    exe = shutil.which("verilator")
    if os.name == "nt":
        exe = shutil.which("verilator_bin") or exe
        if exe and "VERILATOR_ROOT" not in env:
            env["VERILATOR_ROOT"] = str(pathlib.Path(exe).resolve().parents[1] / "share" / "verilator")
    if not exe:
        sys.exit("verilator not found on PATH")
    return exe, env


def main():
    exe, env = find_verilator()
    cases = [(top, p) for top, plist in CASES.items() for p in plist]
    if (ROOT / "ppa" / "configs.txt").exists():
        cases += list(ppa_cases())
    bad = 0
    for top, params in cases:
        cmd = [exe, "--lint-only", "-Wall", "--top-module", top]
        cmd += [f"-G{k}={v}" for k, v in params.items()] + RTL
        r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
        msg = "\n".join(l for l in (r.stdout + r.stderr).splitlines() if not l.startswith("- "))
        if r.returncode != 0 or msg.strip():
            bad += 1
            print(f"[FAIL] {top} {params}\n{msg}")
    print(f"lint: {len(cases) - bad}/{len(cases)} parameter sets clean ({len(CASES)} modules)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
