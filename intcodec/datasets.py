"""Deterministic synthetic datasets of the kinds these codecs are used on.

Every generator takes a length and a seed and returns a list of 32-bit unsigned
integers. Nothing is downloaded.
"""
from __future__ import annotations

import bisect
import itertools
import random
from typing import Callable, Dict, List

M32 = (1 << 32) - 1


def sorted_ids(n: int = 16384, seed: int = 1) -> List[int]:
    """Sorted unique keys with geometric gaps (mean gap 64), like a posting list."""
    rng = random.Random(seed)
    out, x = [], 0
    for _ in range(n):
        gap = 1
        while rng.random() >= 1 / 64:
            gap += 1
        x += gap
        out.append(x & M32)
    return out


def timestamps(n: int = 16384, seed: int = 2) -> List[int]:
    """Millisecond timestamps of a one-per-second source: steps of 1000 with a little jitter."""
    rng = random.Random(seed)
    out, t = [], 1_000_000
    for _ in range(n):
        t += 1000 + round(rng.gauss(0, 3))
        out.append(t & M32)
    return out


def random_walk(n: int = 16384, seed: int = 3) -> List[int]:
    """A sensor-like signal: a random walk with Gaussian steps (sigma 20)."""
    rng = random.Random(seed)
    out, x = [], 1 << 20
    for _ in range(n):
        x = max(0, x + round(rng.gauss(0, 20)))
        out.append(x & M32)
    return out


def zipf_counters(n: int = 16384, seed: int = 4, s: float = 1.2, top: int = 65535) -> List[int]:
    """Counters with a Zipf distribution: most are small, a few are large."""
    rng = random.Random(seed)
    cum = list(itertools.accumulate(1.0 / (i ** s) for i in range(1, top + 1)))
    return [bisect.bisect_left(cum, rng.random() * cum[-1]) + 1 for _ in range(n)]


def uniform(n: int = 16384, seed: int = 5) -> List[int]:
    """Uniform random 32-bit values: the control that no codec can shrink."""
    rng = random.Random(seed)
    return [rng.getrandbits(32) for _ in range(n)]


DATASETS: Dict[str, Callable[..., List[int]]] = {
    "sorted_ids": sorted_ids,
    "timestamps": timestamps,
    "random_walk": random_walk,
    "zipf_counters": zipf_counters,
    "uniform": uniform,
}
