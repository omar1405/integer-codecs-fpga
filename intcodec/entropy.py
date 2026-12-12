"""Empirical entropy, the yardstick for the bits-per-value tables."""
from __future__ import annotations

import math
from collections import Counter
from typing import Sequence

from .codecs import delta_enc, zigzag_enc


def entropy_bits(symbols: Sequence[int]) -> float:
    """Zeroth-order empirical entropy in bits per symbol."""
    n = len(symbols)
    if n == 0:
        return 0.0
    return -sum(c / n * math.log2(c / n) for c in Counter(symbols).values())


def delta_entropy_bits(values: Sequence[int], dw: int = 32) -> float:
    """Entropy of the zigzag first differences of the whole stream (one base)."""
    _, deltas = delta_enc(values, dw)       # one block: the whole stream
    return entropy_bits([zigzag_enc(d, dw) for d in deltas[1:]]) if len(values) > 1 else 0.0
