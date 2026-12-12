#!/usr/bin/env python3
"""Plant one bug at a time in the RTL and confirm that the quick regression fails.

    python scripts/mutation_check.py             all mutants (about 10 minutes)
    python scripts/mutation_check.py --only 3    one mutant by number

Each mutant replaces one expression in one file, runs
`scripts/run_tests.py --quick --failfast`, and restores the file. The script exits non-zero
if any mutant survives.
"""
import argparse
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]

MUTANTS = [
    # (file, original text, replacement, what breaks)
    ("rtl/block_framer.v", "assign m_tlast  = s_tlast || (cnt_r == LAST);", "assign m_tlast  = s_tlast;",
     "blocks are not cut at BLOCK values"),
    ("rtl/delta_enc.v", "if (first_r)", "if (first_r && !have_prev_r)", "base only set for the first block"),
    ("rtl/zigzag_enc.v", "{s_tdata[DW-2:0], 1'b0} ^ {DW{s_tdata[DW-1]}}", "{s_tdata[DW-2:0], 1'b0}",
     "negative differences are not folded"),
    ("rtl/zigzag_dec.v", "{1'b0, s_tdata[DW-1:1]} ^ {DW{s_tdata[0]}}", "{1'b0, s_tdata[DW-1:1]}",
     "odd codes are not turned back into negative differences"),
    ("rtl/delta_dec.v", "wire [DW-1:0] start = p1_first ? p1_base : acc_r;", "wire [DW-1:0] start = acc_r;",
     "a block does not start from its base"),
    ("rtl/delta_dec.v", "(idx[CNW-1:0] < s_tcnt) && !(first_r && gi == 0);", "(idx[CNW-1:0] < s_tcnt);",
     "the first delta of a block is added to the base"),
    ("rtl/delta_dec.v", "wire        keep = (idx[CNW-1:0] < s_tcnt) &&", "wire        keep = 1'b1 &&",
     "lanes past the count are summed"),
    ("rtl/block_buffer.v", "wire [SUMW-1:0] sum_n = first ? v_ext : sum_r + v_ext;",
     "wire [SUMW-1:0] sum_n = sum_r + v_ext;", "the sum runs on into the next block"),
    ("rtl/block_buffer.v", "(first || s_tdata < min_r) ? s_tdata : min_r;", "(s_tdata < min_r) ? s_tdata : min_r;",
     "the minimum is kept from the block before"),
    ("rtl/block_buffer.v", "wire            done  = s_tlast || (cnt_n == FULL);", "wire            done  = s_tlast;",
     "a block is not closed at BLOCK values"),
    ("rtl/rice_enc.v", "(e3_shifted >= e3_sum) ? e3_d", "(e3_shifted > e3_sum) ? e3_d",
     "k one too large when count * 2^k equals the sum"),
    ("rtl/rice_enc.v", "wire          esc    = (|pa_q[DW-1:QW]) || (q_lo >= QMAX_Q);",
     "wire          esc    = (q_lo >= QMAX_Q);", "large quotients are not escaped"),
    ("rtl/rice_enc.v", "pb_len1  <= esc ? DW_L : k_len;", "pb_len1  <= k_len;", "an escape carries k bits, not DW"),
    ("rtl/rice_enc.v", "e3_top   <= (e2_d >= KMAX_S);", "e3_top   <= 1'b0;", "k is not limited to KMAX"),
    ("rtl/rice_dec.v", "wire          esc      = (ones == QMAX_Q);", "wire          esc      = 1'b0;",
     "escapes are decoded as ordinary codes"),
    ("rtl/rice_dec.v", "state_r <= (peek_last && code_len == peek_avail) ? ST_IDLE : ST_FLUSH;",
     "state_r <= ST_FLUSH;", "a block that fills its last word eats the next block"),
    ("rtl/rice_dec.v", "wire [KMAX-1:0] rem_k       = d2_rem >> rshift;", "wire [KMAX-1:0] rem_k       = d2_rem;",
     "the remainder is not aligned for k below KMAX"),
    ("rtl/rice_dec.v", "d2_raw  <= d1_win[DW-1:0];", "d2_raw  <= d1_win[DW:1];", "escaped value read one bit early"),
    ("rtl/for_enc.v", "e1_range <= b_max - b_min;", "e1_range <= b_max;", "width from the maximum, not the range"),
    ("rtl/for_enc.v", "pa_res  <= v_tdata - min_r;", "pa_res  <= v_tdata;", "the minimum is not subtracted"),
    ("rtl/for_dec.v", "u_tdata[i*DW +: DW] + o_min : {DW{1'b0}};", "u_tdata[i*DW +: DW] : {DW{1'b0}};",
     "the minimum is not added back"),
    ("rtl/for_dec.v", "assign o_pop    = o_take && u_tlast;", "assign o_pop    = o_take;",
     "the minimum of the next block is used early"),
]
# Not in the list: reading full-width fields past the count in the last beat of a
# frame-of-reference block. The extra fields fall in the padding up to the word
# boundary, which is dropped at the end of the block, so no output changes.


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--only", type=int, action="append", help="mutant number, from 1 (repeatable)")
    a = ap.parse_args()
    survived = total = 0
    for n, (rel, old, new, what) in enumerate(MUTANTS, 1):
        if a.only and n not in a.only:
            continue
        total += 1
        path = ROOT / rel
        text = path.read_text()
        if text.count(old) != 1:
            print(f"{n:2d} ERROR: '{old}' is not in {rel} exactly once")
            survived += 1
            continue
        path.write_text(text.replace(old, new), newline="\n")
        try:
            r = subprocess.run([sys.executable, str(ROOT / "scripts" / "run_tests.py"), "--quick", "--failfast"],
                               capture_output=True, text=True, timeout=1800)
            killed = r.returncode != 0
            tail = (r.stdout.strip().splitlines() or ["no output"])[-1]
        except subprocess.TimeoutExpired:
            killed, tail = True, "timeout"
        finally:
            path.write_text(text, newline="\n")
        survived += not killed
        print(f"{n:2d} {'caught  ' if killed else 'SURVIVED'} {what} ({tail})", flush=True)
    print(f"{total - survived}/{total} mutants caught")
    return 1 if survived else 0


if __name__ == "__main__":
    sys.exit(main())
