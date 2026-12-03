"""Per-1 km-tile swissTLM3D infrastructure & landmarks builder (source cache for 1.1.0).

Builds deterministic 1 km tile infrastructure chunks under `<source_root>/infrastructure/`:
- `<tile>.bin`: `mesh-rgba-f32-u32-le` closed solids whose bounding-box centres fall in `tile`
  (omitted when `vertices == 0`).
- `<tile>.json`: sidecar recording `tile`, `counts`, `landmarks`, `vertices`, `triangles`,
  `file` (`<tile>.bin` or null), `sha256` (or null when `vertices == 0`), `world_sha256`,
  `entry_sha256`, `format`, `lv95_box`, and `source`.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
from collections.abc import Callable, Iterable
from pathlib import Path

import numpy as np

from mattini import infrastructure
from mattini.download import TLM
from mattini.lock import entry_sha256
from mattini.world import World, parse_world, read_config_bytes

DATASET = TLM
FORMAT = infrastructure.FORMAT
TILE_M = infrastructure.TILE_M
TERRAIN_SPACING_M = 0.5
TERRAIN_GRID_SIZE = round(TILE_M / TERRAIN_SPACING_M) + 1  # 2001 x 2001
TERRAIN_EXPECTED_BYTES = TERRAIN_GRID_SIZE * TERRAIN_GRID_SIZE * 4
TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")

SIDECAR_KEYS = frozenset(
    {
        "counts",
        "entry_sha256",
        "file",
        "format",
        "landmarks",
        "lv95_box",
        "sha256",
        "source",
        "tile",
        "triangles",
        "vertices",
        "world_sha256",
    }
)

Progress = Callable[[str], None]


class SourceInfrastructureError(infrastructure.InfrastructureError):
    """Per-tile infrastructure source cache cannot be built or verified; message says why."""


def parse_tile(tile: str) -> tuple[int, int]:
    """Parse `<e km>-<n km>` into integer km coordinates or raise SourceInfrastructureError."""
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise SourceInfrastructureError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def tile_box(tile: str) -> tuple[float, float, float, float]:
    e_km, n_km = parse_tile(tile)
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


class TileDtmSampler:
    """Read-only bilinear 64-bit DTM sampler backed by `<terrain_dir>/<tile>.f32` grids."""

    def __init__(self, terrain_dir: Path | str, *, height_offset: float = 0.0) -> None:
        self.terrain_dir = Path(terrain_dir)
        self.height_offset = float(height_offset)
        self._cache: dict[str, np.ndarray | None] = {}

    def _load_tile(self, tile: str) -> np.ndarray | None:
        if tile not in self._cache:
            path = self.terrain_dir / f"{tile}.f32"
            if not path.is_file():
                self._cache[tile] = None
            else:
                if path.stat().st_size != TERRAIN_EXPECTED_BYTES:
                    raise SourceInfrastructureError(
                        f"{path}: expected {TERRAIN_EXPECTED_BYTES} bytes, found {path.stat().st_size}"
                    )
                self._cache[tile] = np.fromfile(path, dtype="<f4").reshape(
                    TERRAIN_GRID_SIZE, TERRAIN_GRID_SIZE
                )
        return self._cache[tile]

    def __call__(self, e: float, n: float) -> float | None:
        ek = math.floor(e / TILE_M)
        nk = math.floor(n / TILE_M)
        grid = self._load_tile(f"{ek}-{nk}")
        if grid is None:
            return None
        col = (e - ek * TILE_M) / TERRAIN_SPACING_M
        row = ((nk + 1) * TILE_M - n) / TERRAIN_SPACING_M
        c0 = max(0, min(TERRAIN_GRID_SIZE - 2, math.floor(col)))
        r0 = max(0, min(TERRAIN_GRID_SIZE - 2, math.floor(row)))
        fc = col - c0
        fr = row - r0
        h00 = float(grid[r0, c0])
        h01 = float(grid[r0, c0 + 1])
        h10 = float(grid[r0 + 1, c0])
        h11 = float(grid[r0 + 1, c0 + 1])
        if not (
            math.isfinite(h00) and math.isfinite(h01) and math.isfinite(h10) and math.isfinite(h11)
        ):
            return None
        val = (1.0 - fr) * ((1.0 - fc) * h00 + fc * h01) + fr * ((1.0 - fc) * h10 + fc * h11)
        return val + self.height_offset


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_name(f"{path.name}.{os.getpid()}.part")
    part.write_bytes(data)
    os.replace(part, path)


def build_source_infrastructure(
    world: World,
    datasets: dict,
    lock: dict,
    tiles: Iterable[str],
    raw_root: Path | str,
    source_root: Path | str,
    *,
    dtm_sampler: infrastructure.DtmSampler | None = None,
    progress: Progress | None = None,
) -> dict[str, dict]:
    """Build per-1 km-tile infrastructure chunks under `<source_root>/infrastructure/`."""
    say = progress or (lambda _msg: None)
    ordered = sorted({t for t in tiles}, key=parse_tile)
    if not ordered:
        raise SourceInfrastructureError("at least one tile is required")

    raw_world = read_config_bytes(world.path)
    if parse_world(raw_world, world.path) != world:
        raise SourceInfrastructureError(
            f"{world.path}: the world config changed while building infrastructure"
        )
    world_sha256 = hashlib.sha256(raw_world).hexdigest()

    lock_entry = lock["datasets"][DATASET]
    tlm_entry_sha = entry_sha256(lock_entry)
    source = infrastructure._tlm_source(datasets, lock_entry)
    zip_path = infrastructure._verify_raw_tlm(Path(raw_root), datasets, lock_entry)

    coords = [parse_tile(t) for t in ordered]
    union_box = (
        float(min(e for e, _ in coords) * TILE_M),
        float((max(e for e, _ in coords) + 1) * TILE_M),
        float(min(n for _, n in coords) * TILE_M),
        float((max(n for _, n in coords) + 1) * TILE_M),
    )
    sampler: infrastructure.DtmSampler = (
        dtm_sampler
        if dtm_sampler is not None
        else TileDtmSampler(Path(source_root) / "terrain", height_offset=world.height_offset)
    )
    say(f"reading swisstlm3d infrastructure across {len(ordered)} tiles")
    features = infrastructure.read_tlm_infrastructure(zip_path, union_box)
    all_tiles = infrastructure.build_infrastructure_tiles(
        features, union_box, world, dtm_sampler=sampler
    )

    out_dir = Path(source_root) / "infrastructure"
    out_dir.mkdir(parents=True, exist_ok=True)
    sidecars: dict[str, dict] = {}
    for tile in ordered:
        tbox = tile_box(tile)
        entry = all_tiles.get(tile)
        bin_path = out_dir / f"{tile}.bin"
        if entry is not None and entry["vertices"] > 0:
            _replace(bin_path, entry["data"])
            file_val: str | None = f"{tile}.bin"
            sha_val: str | None = entry["sha256"]
            vcount = entry["vertices"]
            tcount = entry["triangles"]
            counts = entry["counts"]
            landmarks = entry["landmarks"]
        else:
            if bin_path.exists():
                bin_path.unlink()
            file_val = None
            sha_val = None
            vcount = 0
            tcount = 0
            counts = entry["counts"] if entry is not None else infrastructure.empty_counts()
            landmarks = entry["landmarks"] if entry is not None else []
        sidecar = {
            "counts": counts,
            "entry_sha256": tlm_entry_sha,
            "file": file_val,
            "format": FORMAT,
            "landmarks": landmarks,
            "lv95_box": {
                "e_max": tbox[1],
                "e_min": tbox[0],
                "n_max": tbox[3],
                "n_min": tbox[2],
            },
            "sha256": sha_val,
            "source": source,
            "tile": tile,
            "triangles": tcount,
            "vertices": vcount,
            "world_sha256": world_sha256,
        }
        _replace(out_dir / f"{tile}.json", _json_bytes(sidecar))
        sidecars[tile] = sidecar

    total_tris = sum(s["triangles"] for s in sidecars.values())
    non_empty = sum(1 for s in sidecars.values() if s["vertices"] > 0)
    say(
        f"source infrastructure: {total_tris} triangles across {non_empty}/{len(ordered)} "
        f"non-empty tiles"
    )
    return sidecars
