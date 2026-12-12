"""Container files, datasets, entropy and the command line."""
import math
import random

import pytest

from intcodec import CODECS, DATASETS, ContainerError, Params, delta_entropy_bits, dumps, entropy_bits, loads
from intcodec.__main__ import bench_rows, main


@pytest.mark.parametrize("codec", CODECS)
@pytest.mark.parametrize("p", [Params(), Params(64, 64, 64, 24, 20), Params(32, 16, 2, 32, 1)],
                         ids=["d32", "d64", "d32b2"])
def test_container_round_trip(codec, p):
    rng = random.Random(codec)
    for n in (0, 1, p.block, 3 * p.block + 1):
        v = [rng.getrandbits(rng.choice([3, 9, p.dw])) for _ in range(n)]
        got, c, q = loads(dumps(v, codec, p))
        assert (got, c, q) == (v, codec, p)


def test_container_rejects_damage():
    raw = dumps(list(range(300)), "for", Params())
    with pytest.raises(ContainerError):
        loads(b"XXXX" + raw[4:])
    with pytest.raises(ContainerError):
        loads(raw[:4] + b"\x09" + raw[5:])
    with pytest.raises(ContainerError):
        loads(raw[:-3])
    with pytest.raises(ContainerError):
        loads(raw + b"\x00")
    with pytest.raises(ContainerError):
        loads(raw[:10])


def test_container_size_matches_the_layout():
    p = Params()
    raw = dumps([5] * 128, "for", p)
    assert len(raw) == 20 + 2 + 1 + 4 + 4 + 4          # header, count, width, min, word count, one word


@pytest.mark.parametrize("name", list(DATASETS))
def test_datasets_are_fixed_and_in_range(name):
    a, b = DATASETS[name](2000), DATASETS[name](2000)
    assert a == b and len(a) == 2000
    assert all(0 <= x < (1 << 32) for x in a)


def test_dataset_shapes():
    ids = DATASETS["sorted_ids"](3000)
    assert all(y > x for x, y in zip(ids, ids[1:]))
    ts = DATASETS["timestamps"](3000)
    assert all(y >= x for x, y in zip(ts, ts[1:]))


def test_entropy():
    assert entropy_bits([]) == 0.0
    assert entropy_bits([4, 4, 4]) == 0.0
    assert entropy_bits([0, 1, 2, 3] * 10) == pytest.approx(2.0)
    assert delta_entropy_bits(list(range(0, 5000, 5))) == pytest.approx(0.0, abs=0.02)
    assert entropy_bits(list(range(1024))) == pytest.approx(math.log2(1024))


def test_bench_rows_order_of_codecs():
    rows = {name: (hv, hd, bits) for name, hv, hd, bits in bench_rows(2048, Params())}
    assert set(rows) == set(DATASETS)
    hv, hd, bits = rows["sorted_ids"]
    assert hd < hv and bits["delta-rice"] < bits["for"] < bits["rice"]
    hv, hd, bits = rows["uniform"]
    assert bits["for"] < 33.0 and bits["rice"] > 32.0
    hv, hd, bits = rows["timestamps"]
    assert bits["delta-for"] < bits["delta-rice"]


def test_cli_encode_decode(tmp_path, capsys):
    v = DATASETS["random_walk"](1000)
    src = tmp_path / "in.bin"
    src.write_bytes(b"".join(x.to_bytes(4, "little") for x in v))
    for codec in CODECS:
        assert main(["encode", codec, str(src), str(tmp_path / "x.icdc")]) == 0
        assert main(["decode", str(tmp_path / "x.icdc"), str(tmp_path / "out.bin")]) == 0
        assert (tmp_path / "out.bin").read_bytes() == src.read_bytes()
    assert "bits per value" in capsys.readouterr().out


def test_cli_64_bit(tmp_path):
    rng = random.Random(1)
    raw = b"".join(rng.getrandbits(64).to_bytes(8, "little") for _ in range(77))
    (tmp_path / "a").write_bytes(raw)
    assert main(["encode", "delta-rice", str(tmp_path / "a"), str(tmp_path / "b"), "--dw", "64", "--word", "64",
                 "--block", "16", "--qmax", "24", "--kmax", "20"]) == 0
    assert main(["decode", str(tmp_path / "b"), str(tmp_path / "c")]) == 0
    assert (tmp_path / "c").read_bytes() == raw


def test_cli_errors(tmp_path, capsys):
    (tmp_path / "odd").write_bytes(b"\x00" * 7)
    assert main(["encode", "rice", str(tmp_path / "odd"), str(tmp_path / "o")]) == 1
    assert main(["decode", str(tmp_path / "odd"), str(tmp_path / "o")]) == 1
    assert main(["decode", str(tmp_path / "missing"), str(tmp_path / "o")]) == 1
    assert "error:" in capsys.readouterr().err


def test_cli_bench(capsys):
    assert main(["bench", "-n", "512"]) == 0
    out = capsys.readouterr().out
    assert all(name in out for name in DATASETS)
