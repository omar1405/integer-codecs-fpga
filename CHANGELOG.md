# Changelog

## 1.0.0 (2026-12-12)

- `rice_enc` and `rice_dec`: Golomb-Rice coding with a per-block parameter, chosen from the block sum or given, and an escape that bounds the code length.
- `for_enc` and `for_dec`: frame of reference with bit packing; the decoder gives `N` values per clock.
- `delta_enc`, `delta_dec` (N lanes, prefix-sum network), `zigzag_enc`, `zigzag_dec`.
- `delta_rice_enc` and `delta_rice_dec`: complete chains.
- `intcodec` Python package: bit-exact models, container format, five synthetic datasets, command line.
- RTL regression against the model, unit tests, lint, synthesis check, mutation check, PPA flow.
