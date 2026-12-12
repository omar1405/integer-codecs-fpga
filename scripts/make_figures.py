#!/usr/bin/env python3
"""Draw the README figures into docs/img/ and print the bits-per-value table.

    python scripts/make_figures.py
    python scripts/make_figures.py --table     only print the Markdown table

bits_per_value.png   every codec on every dataset, against the entropy of the deltas
pipeline.png         block diagram of the encoder and decoder chains
"""
import argparse
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from intcodec import CODECS, Params  # noqa: E402
from intcodec.__main__ import bench_rows  # noqa: E402

OUT = ROOT / "docs" / "img"
COLORS = {"rice": "#257de0", "for": "#f47230", "delta-rice": "#00b894", "delta-for": "#8e5bd9"}
INK, INK2, GRID = "#191919", "#666666", "#e6e6e6"
N = 16384
LABEL = {"sorted_ids": "Sorted IDs", "timestamps": "Timestamps", "random_walk": "Random walk",
         "zipf_counters": "Zipf counters", "uniform": "Uniform random"}


def table(rows) -> str:
    out = ["| Dataset | Entropy of values | Entropy of deltas | " + " | ".join(f"`{c}`" for c in CODECS) + " |",
           "|---|---:|---:|" + "---:|" * len(CODECS)]
    for name, hv, hd, bits in rows:
        best = min(bits.values())
        cells = [f"**{bits[c]:.2f}**" if bits[c] == best else f"{bits[c]:.2f}" for c in CODECS]
        out.append(f"| {LABEL[name]} | {hv:.2f} | {hd:.2f} | " + " | ".join(cells) + " |")
    return "\n".join(out)


def bits_figure(rows):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    fig, ax = plt.subplots(figsize=(11, 4.6))
    width = 0.19
    for gi, (name, hv, hd, bits) in enumerate(rows):
        for ci, c in enumerate(CODECS):
            x = gi + (ci - 1.5) * (width + 0.01)
            ax.bar(x, bits[c], width=width, color=COLORS[c], label=c if gi == 0 else None)
            ax.text(x, bits[c] + 0.5, f"{bits[c]:.1f}", ha="center", va="bottom", fontsize=7.5, color=INK2)
        lo, hi = gi - 2 * (width + 0.01), gi + 2 * (width + 0.01)
        ax.plot([lo, hi], [min(hv, hd)] * 2, color=INK, lw=1.6, solid_capstyle="butt",
                label="entropy of values or of deltas, whichever is lower" if gi == 0 else None)
    ax.axhline(32, color=INK2, lw=0.9, ls=(0, (4, 3)))
    ax.text(-0.62, 32.6, "raw: 32 bits", ha="left", fontsize=8, color=INK2)
    ax.set_xticks(range(len(rows)))
    ax.set_xticklabels([LABEL[r[0]] for r in rows], fontsize=9.5, color=INK)
    ax.set_ylabel("bits per value, headers included", color=INK2, fontsize=9)
    ax.set_title(f"Encoded size of {N:,} 32-bit values in blocks of 128", loc="left", fontsize=11, color=INK)
    ax.set_ylim(0, 54)
    ax.grid(True, axis="y", color=GRID, lw=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    ax.tick_params(colors=INK2, labelsize=8)
    ax.tick_params(axis="x", length=0)
    ax.legend(fontsize=8.5, frameon=False, ncol=5, loc="upper left")
    fig.tight_layout()
    fig.savefig(OUT / "bits_per_value.png", dpi=150)
    plt.close(fig)


def pipeline_figure():
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import FancyArrowPatch, FancyBboxPatch

    blue, orange, green = COLORS["rice"], COLORS["for"], COLORS["delta-rice"]
    fig, ax = plt.subplots(figsize=(12, 4.3))
    ax.set_xlim(0, 12)
    ax.set_ylim(0, 4.3)
    ax.axis("off")

    def box(x, y, w, text, color, h=0.8):
        ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.02,rounding_size=0.08",
                                    fc=color + "22", ec=color, lw=1.4))
        ax.text(x + w / 2, y + h / 2, text, ha="center", va="center", fontsize=9, color=INK)

    def arrow(x0, y0, x1, y1, text="", dy=0.12):
        ax.add_patch(FancyArrowPatch((x0, y0), (x1, y1), arrowstyle="-|>", mutation_scale=11, color=INK2, lw=1.2))
        if text:
            ax.text((x0 + x1) / 2, (y0 + y1) / 2 + dy, text, ha="center", fontsize=7.5, color=INK2)

    ax.text(0.1, 4.05, "Encoder: delta_rice_enc", fontsize=10, color=INK, weight="bold")
    y = 3.0
    arrow(0.1, y + 0.4, 0.8, y + 0.4, "values")
    box(0.8, y, 1.5, "block_framer", green)
    arrow(2.3, y + 0.4, 2.8, y + 0.4)
    box(2.8, y, 1.3, "delta_enc", green)
    arrow(4.1, y + 0.4, 4.6, y + 0.4)
    box(4.6, y, 1.4, "zigzag_enc", green)
    arrow(6.0, y + 0.4, 6.5, y + 0.4)
    ax.add_patch(FancyBboxPatch((6.5, y - 0.25), 4.3, 1.3, boxstyle="round,pad=0.02,rounding_size=0.08",
                                fc="none", ec=blue, lw=1.2, ls=(0, (4, 3))))
    ax.text(6.6, y + 1.12, "rice_enc", fontsize=8.5, color=blue)
    box(6.65, y, 1.45, "block_buffer\n(values, sum)", blue)
    arrow(8.1, y + 0.4, 8.5, y + 0.4)
    box(8.5, y, 0.9, "pick k", blue)
    arrow(9.4, y + 0.4, 9.75, y + 0.4)
    box(9.75, y, 0.95, "bit_packer", blue)
    arrow(10.8, y + 0.55, 11.9, y + 0.55, "words")
    arrow(10.8, y + 0.2, 11.9, y + 0.2, "count, k, base", dy=-0.24)

    ax.text(0.1, 2.3, "Decoder: delta_rice_dec", fontsize=10, color=INK, weight="bold")
    y = 0.85
    arrow(0.1, y + 0.55, 1.2, y + 0.55, "words")
    arrow(0.1, y + 0.2, 1.2, y + 0.2, "count, k, base", dy=-0.24)
    ax.add_patch(FancyBboxPatch((1.2, y - 0.25), 4.6, 1.3, boxstyle="round,pad=0.02,rounding_size=0.08",
                                fc="none", ec=blue, lw=1.2, ls=(0, (4, 3))))
    ax.text(1.3, y + 1.12, "rice_dec", fontsize=8.5, color=blue)
    box(1.35, y, 1.25, "bit_unpacker\n(bit window)", blue)
    arrow(2.6, y + 0.4, 3.0, y + 0.4)
    box(3.0, y, 1.3, "count ones,\ncode length", blue)
    arrow(4.3, y + 0.4, 4.7, y + 0.4)
    box(4.7, y, 1.0, "cut value", blue)
    ax.add_patch(FancyArrowPatch((3.65, y), (1.97, y), arrowstyle="-|>", mutation_scale=11, color=orange, lw=1.2,
                                 connectionstyle="arc3,rad=-0.45"))
    ax.text(2.8, y - 0.62, "advance by the code length: the loop, once per value", ha="center", fontsize=7.5,
            color=orange)
    arrow(5.8, y + 0.4, 6.4, y + 0.4)
    box(6.4, y, 1.4, "zigzag_dec", green)
    arrow(7.8, y + 0.4, 8.3, y + 0.4)
    box(8.3, y, 1.9, "delta_dec\n(prefix sums + 1 adder)", green)
    arrow(10.2, y + 0.4, 11.9, y + 0.4, "values")
    fig.tight_layout()
    fig.savefig(OUT / "pipeline.png", dpi=150)
    plt.close(fig)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--table", action="store_true", help="only print the Markdown table")
    a = ap.parse_args()
    rows = list(bench_rows(N, Params()))
    print(table(rows))
    if not a.table:
        OUT.mkdir(parents=True, exist_ok=True)
        bits_figure(rows)
        pipeline_figure()
        print(f"wrote {OUT / 'bits_per_value.png'} and {OUT / 'pipeline.png'}")


if __name__ == "__main__":
    main()
