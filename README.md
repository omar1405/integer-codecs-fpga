# Integer codecs for FPGAs

[![ci](https://github.com/omar1405/integer-codecs-fpga/actions/workflows/ci.yml/badge.svg)](https://github.com/omar1405/integer-codecs-fpga/actions/workflows/ci.yml) ![Verilog-2005](https://img.shields.io/badge/Verilog-2005-blue) ![Python 3.10+](https://img.shields.io/badge/python-3.10%2B-blue) ![License: MIT](https://img.shields.io/badge/license-MIT-green)

Streaming compression cores for columns of integers: Golomb-Rice coding and frame-of-reference bit packing, with delta and zigzag stages in front. These are the lightweight codecs that column stores, time-series databases and posting lists use for sorted keys, timestamps, sensor samples and counters. Every core has an encoder and a decoder in plain Verilog and a Python model that produces the same bits.

![Encoder and decoder chains](docs/img/pipeline.png)

## Features

- **Two codecs, block by block.** Golomb-Rice suits values that are mostly small with a long tail. Frame of reference suits values that sit in a narrow range. Both work on blocks of up to `BLOCK` values (128 by default), and a block decodes without the blocks before it.
- **Delta and zigzag stages.** Sorted or slowly changing data becomes small differences first. The delta decoder takes `N` values per clock with a prefix-sum network, so the running sum does not limit the lane count.
- **One value per clock in every encoder.** A block buffer holds the values while the block's header is worked out, and the next block enters while the current one is coded.
- **`N` values per clock in the frame-of-reference decoder.** The header gives the width of every field, so the decoder has no loop through the data.
- **Bounded code length.** A Rice code never exceeds `QMAX + DW` bits: large quotients escape to the raw value.
- **A bit-exact Python model.** The same package gives a file container, a command line and five synthetic datasets.

## Codecs

### Golomb-Rice

A value `v` with parameter `k` is sent as the quotient `q = v >> k` in unary and the `k` low bits in binary, first bit first:

```text
q <  QMAX:   q ones, a zero, then the k low bits of v
q >= QMAX:   QMAX ones, then all DW bits of v          (the escape)
```

With `k = 2`, the value 9 is `110` then `01`. The encoder picks one `k` per block: the smallest `k` with `count × 2^k ≥ sum of the block`, limited to `KMAX`. This is about log2 of the mean, and it is the rule JPEG-LS uses. Set `EST = 0` to give `k` yourself on `s_tk`.

### Frame of reference with bit packing

The encoder finds the minimum and the maximum of a block and sends each value as its distance to the minimum in exactly `width` bits, where `width` is the bit length of `max − min`. A block of equal values has width 0 and no payload bits.

### Delta and zigzag

`delta_enc` replaces each value by its difference to the one before, modulo 2^`DW`. `zigzag_enc` then maps the signed differences 0, −1, 1, −2, 2 to 0, 1, 2, 3, 4, so that small differences of either sign become small unsigned numbers. Each block carries its first value as a base. The decoder starts a block from the base, so one damaged or skipped block does not affect the next.

## Stream format

An encoder gives two streams per block:

| Stream | Content |
|---|---|
| `h_*` | One header beat: the number of values, then `k` (Rice) or `width` and `min` (frame of reference), and the base for the delta chain. |
| `m_*` | The payload as `W`-bit words. The first bit of the block is the MSB of the first word. `m_tlast` marks the last word, which is zero-padded and has `m_tvbits` valid bits. |

The header of a block is valid before or with its first word. A decoder takes the same two streams and gives the values with `m_tlast` on the last value of each block. Headers travel beside the payload so that you can store or frame them as your system needs; the Python container in [`intcodec/container.py`](intcodec/container.py) is one such framing.

## Modules

| Module | Purpose | Rate |
|---|---|---|
| [`rice_enc`](rtl/rice_enc.v) | Golomb-Rice encoder with a per-block `k` | 1 value per clock |
| [`rice_dec`](rtl/rice_dec.v) | Golomb-Rice decoder | 1 value per clock, see the loop below |
| [`for_enc`](rtl/for_enc.v) | Frame-of-reference encoder | 1 value per clock |
| [`for_dec`](rtl/for_dec.v) | Frame-of-reference decoder | `N` values per clock while `N × width ≤ W` |
| [`delta_enc`](rtl/delta_enc.v), [`zigzag_enc`](rtl/zigzag_enc.v), [`zigzag_dec`](rtl/zigzag_dec.v) | Front-end stages | 1 value per clock |
| [`delta_dec`](rtl/delta_dec.v) | Delta decoder with a prefix-sum network | `N` values per clock |
| [`delta_rice_enc`](rtl/delta_rice_enc.v), [`delta_rice_dec`](rtl/delta_rice_dec.v) | Complete chains: framer, delta, zigzag, Rice | 1 value per clock |
| [`block_framer`](rtl/block_framer.v), [`block_buffer`](rtl/block_buffer.v), [`bit_length`](rtl/bit_length.v) | Helpers | |
| `bit_packer`, `bit_unpacker`, `bit_unpacker_fixed` and their helpers | Variable-length field packing, from [stream-bit-packer](https://github.com/omar1405/stream-bit-packer) | |

### The loop in the Rice decoder

A Rice decoder must know where a code ends before it can find the next one. `rice_dec` does this in one clock: it counts the leading ones in the first `QMAX` bits of the bit window, adds `k + 1` (or takes `QMAX + DW` for an escape) and shifts the window by that amount. This path, from the window register through the count, one adder and the barrel shifter back to the window register, runs once per value and sets the clock rate of the decoder. The value itself is cut out of a copy of the window in three more pipeline stages, outside the loop. The encoder and the frame-of-reference decoder have no such loop.

### The delta decoder

Delta decoding is a running sum, so value `i` depends on every delta before it. `delta_dec` first forms the `N` partial sums of one beat with a Sklansky prefix network, which does not involve the running total, and then adds the running total to all `N` lanes at once. The only loop is one `DW`-bit adder for any `N`.

### Using an encoder

```verilog
delta_rice_enc #(.DW(32), .W(32), .BLOCK(128)) u_enc (
    .clk(clk), .rst(rst),
    .s_tdata(value), .s_tvalid(value_valid), .s_tready(value_ready),
    .s_tlast(last_value_of_stream),          // ends the last, shorter block
    .h_count(h_count), .h_k(h_k), .h_base(h_base), .h_tvalid(h_valid), .h_tready(h_ready),
    .m_tdata(word), .m_tvbits(word_bits), .m_tvalid(word_valid), .m_tready(word_ready),
    .m_tlast(word_last)
);
```

## Compression on the datasets

The Python models encode 16,384 values of each dataset in blocks of 128. The figures are bits per value and include the block headers and the padding of each block's last word. `delta-for` exists in the Python model only.

![Bits per value of every codec on every dataset](docs/img/bits_per_value.png)

| Dataset | Entropy of values | Entropy of deltas | `rice` | `for` | `delta-rice` | `delta-for` |
|---|---:|---:|---:|---:|---:|---:|
| Sorted IDs | 14.00 | 7.41 | 24.68 | 13.84 | **9.33** | 10.61 |
| Timestamps | 14.00 | 3.63 | 48.05 | 17.36 | 12.35 | **6.07** |
| Random walk | 11.60 | 6.37 | 39.49 | 9.26 | **7.28** | 7.73 |
| Zipf counters | 7.33 | 10.07 | **13.18** | 16.23 | 15.16 | 17.48 |
| Uniform random | 14.00 | 14.00 | 48.10 | **32.36** | 48.35 | 32.61 |

The two entropy columns are the empirical zero-order entropy of the values and of their differences. With 16,384 samples an entropy cannot exceed 14 bits, so a value of 14.00 means that every sample is different, not that 14 bits would be enough.

- **Sorted IDs and the random walk** have small differences with a long tail, and `delta-rice` comes within 1 to 2 bits of the entropy of the differences.
- **Timestamps** tick at a nearly fixed period with jitter. The differences are large but sit in a narrow range, so subtracting the minimum (`delta-for`) wins. A Rice code has no offset and pays for the whole difference.
- **Zipf counters** are not ordered, so the delta stage makes them worse. Plain `rice` is best but stays 6 bits above the entropy, because one `k` per block cannot follow a distribution this skewed.
- **Uniform random** values cannot be compressed. `for` costs 0.36 bits per value of header; `rice` with its capped `k` escapes on almost every value and costs 48 bits. Use this row to see the worst case of each codec.

Reproduce the table with `python -m intcodec bench`.

## Python package

```sh
python -m intcodec bench                               # the table above
python -m intcodec encode delta-rice in.bin out.icdc   # in.bin: little-endian uint32 values
python -m intcodec decode out.icdc back.bin
```

```python
from intcodec import Params, encode, decode, encoded_bits

p = Params(dw=32, w=32, block=128, qmax=16, kmax=16)
blocks = encode(values, "delta-rice", p)       # one object per block: count, k, base, words
assert decode(blocks, "delta-rice", p) == values
print(encoded_bits(blocks, "delta-rice", p) / len(values), "bits per value")
```

## PPA

<!-- PPA-TABLE:BEGIN -->
| Config | Parameters | LUT | FF | BRAM | DSP | Fmax (MHz) | Dynamic power (mW) |
|---|---|--:|--:|--:|--:|--:|--:|
| `rice_enc_d32` | DW=32, W=32, BLOCK=128 | 1,145 (105 as RAM) | 1,250 | 0.5 | 0 | 481 | 65 |
| `rice_enc_d32_given` | DW=32, W=32, BLOCK=128, EST=0 | 944 (94 as RAM) | 1,067 | 0.5 | 0 | 477 | 64 |
| `rice_dec_d32` | DW=32, W=32, BLOCK=128 | 984 (47 as RAM) | 428 | 0 | 0 | 308 | 44 |
| `for_enc_d32` | DW=32, W=32, BLOCK=128 | 723 (100 as RAM) | 1,009 | 0.5 | 0 | 520 | 48 |
| `for_dec_n1` | DW=32, W=32, BLOCK=128, N=1 | 493 (73 as RAM) | 652 | 0 | 0 | 578 | 29 |
| `for_dec_n4` | DW=32, W=128, BLOCK=128, N=4 | 2,021 (208 as RAM) | 2,193 | 0 | 0 | 464 | 132 |
| `for_dec_n8` | DW=32, W=256, BLOCK=128, N=8 | 4,451 (388 as RAM) | 4,286 | 0 | 0 | 334 | 225 |
| `delta_dec_n1` | DW=32, N=1 | 35 | 104 | 0 | 0 | 775 | 3 |
| `delta_dec_n8` | DW=32, N=8 | 745 | 593 | 0 | 0 | 338 | 41 |
| `delta_rice_enc_d32` | DW=32, W=32, BLOCK=128 | 1,261 (140 as RAM) | 1,547 | 0.5 | 0 | 467 | 72 |
| `delta_rice_dec_d32` | DW=32, W=32, BLOCK=128 | 1,054 (65 as RAM) | 658 | 0 | 0 | 316 | 50 |

- **Vivado**: Vivado 2025.2, part `xczu7ev-ffvc1156-2-e` (ZCU104), out-of-context, placed and routed. Fmax is the lowest of three limits: the worst logic path, 1 / (clock period − WNS); the minimum clock period of the cells used, from the pulse-width checks of the timing report (637 MHz for a RAMB36, 600 MHz for an UltraRAM); and the 775 MHz limit of the clock buffer (DS925, speed grade -2), which an out-of-context run does not contain. BRAM counts RAMB36 tiles (a RAMB18 is 0.5); UltraRAM blocks are listed beside it.
- **Dynamic power** is Vivado's vectorless estimate at the constrained clock, so compare it between configurations, not against measurements.
- n/a means the run is missing or failed. Raw tool reports are not committed; the parsed CSV files are in [`ppa/results/`](ppa/results/).
<!-- PPA-TABLE:END -->

![LUTs, flip-flops and Fmax per configuration](docs/img/ppa.png)

Each configuration has its own clock constraint, from 2.0 ns to 4.0 ns (see [`ppa/configs.txt`](ppa/configs.txt)). Ten of the eleven meet it. `delta_dec_n8` misses its 2.5 ns constraint by 0.46 ns and closes at 338 MHz, so constrain it at 3 ns. The encoders run at 467 to 520 MHz and take one value per clock. The Rice decoders run at 308 to 316 MHz and return one value per clock. The frame-of-reference decoder returns `N` values per clock: 578 MHz with one lane, 464 MHz with four and 334 MHz with eight, which is 2.67 billion 32-bit values per second at its Fmax when the source and sink keep up.

## Verification

Every RTL module is compared with the Python model in `intcodec/`, which is the reference for the bit-exact formats.

| Check | Result |
|---|---|
| Unit tests of the Python models (`pytest`) | 229 pass |
| RTL regression, full list (`scripts/run_tests.py`) | 1,452 of 1,452 cases, 534,620 values |
| RTL regression, quick list (`--quick`) | 256 of 256 cases |
| Verilator lint, `-Wall` (`scripts/lint.py`) | 70 of 70 parameter sets clean, 16 modules |
| Planted bugs (`scripts/mutation_check.py`) | 22 of 22 detected by the quick regression |

- An encoder case passes only if its block headers and packed words equal the model's, header for header and word for word.
- A decoder case passes only if it returns the original values and block boundaries.
- Input and output streams are stalled at random in most cases. The cases without stalls also check the clock count.
- The planted-bug check edits one line of RTL at a time, for example a missing escape or a minimum taken from the wrong block, and requires the quick regression to fail. One further edit was tried and left out of the list: reading full-width fields past the count in the last beat of a frame-of-reference block changes no output, because those bits are padding that is dropped at the block's end.

The simulator is Icarus Verilog. The designs have not run on a board.

## Running it

You need Python 3.10 or later with `pytest` and `matplotlib`, Icarus Verilog and Verilator. `make synth` also needs Yosys.

```sh
make quick      # unit tests and the short RTL regression, about one minute
make test       # unit tests and the full RTL regression
make lint
make synth
make mutants    # plant bugs in the RTL, confirm the regression fails
make bench
make figures
```

On Windows, add `PY=python`.

## Repository layout

```text
rtl/        encoders, decoders, front-end stages, block buffer, bit packer and unpackers
tb/         file-driven testbenches for the encoders, the decoders and the delta decoder
intcodec/   Python package: reference models, container format, datasets, command line
tests/      pytest cases for the package
scripts/    RTL regression, lint, synthesis check, mutation check, figures, PPA report
ppa/        PPA configurations, tool scripts and parsed results
docs/img/   figures
```

## References

- S. W. Golomb, "Run-length encodings," *IEEE Transactions on Information Theory*, vol. 12, no. 3, 1966.
- R. F. Rice, "Some practical universal noiseless coding techniques," JPL Publication 79-22, 1979.
- M. J. Weinberger, G. Seroussi and G. Sapiro, "The LOCO-I lossless image compression algorithm: principles and standardization into JPEG-LS," *IEEE Transactions on Image Processing*, vol. 9, no. 8, 2000. The rule for `k`.
- D. Lemire and L. Boytsov, "Decoding billions of integers per second through vectorization," *Software: Practice and Experience*, vol. 45, no. 1, 2015. Frame of reference and bit packing in software.
- M. Zukowski, S. Heman, N. Nes and P. Boncz, "Super-scalar RAM-CPU cache compression," ICDE 2006. Related work: frame of reference with patched exceptions, which this repository does not implement.

## License

MIT. See [LICENSE](LICENSE).
