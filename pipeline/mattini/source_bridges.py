"""Per-1 km-tile swissTLM3D bridge deck builder (source cache for M5/1.0.0).

Builds deterministic 1 km tile bridge chunks under `<source_root>/bridges/`:
- `<tile>.bin`: `mesh-f32-u32-le` closed bridge solids whose bounding-box centres fall in `tile`
  (omitted when a tile contains 0 bridges).
- `<tile>.json`: sidecar recording `tile`, `bridges`, `vertices`, `triangles`, `sha256` (or null
  when 0 bridges), `world_sha256`, `entry_sha256`, `format`, `lv95_box`, and `source`.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
from collections.abc import Callable, Iterable
from pathlib import Path

from mattini import bridges
from mattini.download import TLM
from mattini.lock import entry_sha256
from mattini.world import World, parse_world, read_config_bytes

DATASET = TLM
FORMAT = bridges.FORMAT
TILE_M = bridges.TILE_M
TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")

SIDECAR_KEYS = frozenset(
    {
        "bridges",
        "entry_sha256",
        "file",
        "format",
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


class SourceBridgesError(bridges.BridgesError):
    """Per-tile bridge source cache cannot be built or verified; the message says why."""


def parse_tile(tile: str) -> tuple[int, int]:
    """Parse `<e km>-<n km>` into integer km coordinates or raise SourceBridgesError."""
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise SourceBridgesError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def tile_box(tile: str) -> tuple[float, float, float, float]:
    e_km, n_km = parse_tile(tile)
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_name(f"{path.name}.{os.getpid()}.part")
    part.write_bytes(data)
    os.replace(part, path)


def build_source_bridges(
    world: World,
    datasets: dict,
    lock: dict,
    tiles: Iterable[str],
    raw_root: Path | str,
    source_root: Path | str,
    *,
    progress: Progress | None = None,
) -> dict[str, dict]:
    """Build per-1 km-tile bridge chunks under `<source_root>/bridges/` for `tiles`."""
    say = progress or (lambda _msg: None)
    ordered = sorted({t for t in tiles}, key=parse_tile)
    if not ordered:
        raise SourceBridgesError("at least one tile is required")

    raw_world = read_config_bytes(world.path)
    if parse_world(raw_world, world.path) != world:
        raise SourceBridgesError(f"{world.path}: the world config changed while building bridges")
    world_sha256 = hashlib.sha256(raw_world).hexdigest()

    lock_entry = lock["datasets"][DATASET]
    tlm_entry_sha = entry_sha256(lock_entry)
    source = bridges._tlm_source(datasets, lock_entry)
    zip_path = bridges._verify_raw_tlm(Path(raw_root), datasets, lock_entry)

    coords = [parse_tile(t) for t in ordered]
    union_box = (
        float(min(e for e, _ in coords) * TILE_M),
        float((max(e for e, _ in coords) + 1) * TILE_M),
        float(min(n for _, n in coords) * TILE_M),
        float((max(n for _, n in coords) + 1) * TILE_M),
    )
    say(f"reading swisstlm3d bridges across {len(ordered)} tiles")
    features = bridges.read_tlm_bridges(zip_path, union_box)
    all_chunks = {c["tile"]: c for c in bridges.build_bridge_chunks(features, union_box, world)}

    out_dir = Path(source_root) / "bridges"
    out_dir.mkdir(parents=True, exist_ok=True)
    sidecars: dict[str, dict] = {}
    for tile in ordered:
        tbox = tile_box(tile)
        chunk = all_chunks.get(tile)
        bin_path = out_dir / f"{tile}.bin"
        if chunk is not None:
            _replace(bin_path, chunk["data"])
            sidecar = {
                "bridges": chunk["bridges"],
                "entry_sha256": tlm_entry_sha,
                "file": f"{tile}.bin",
                "format": FORMAT,
                "lv95_box": {
                    "e_max": tbox[1],
                    "e_min": tbox[0],
                    "n_max": tbox[3],
                    "n_min": tbox[2],
                },
                "sha256": chunk["sha256"],
                "source": source,
                "tile": tile,
                "triangles": chunk["triangles"],
                "vertices": chunk["vertices"],
                "world_sha256": world_sha256,
            }
        else:
            if bin_path.exists():
                bin_path.unlink()
            sidecar = {
                "bridges": 0,
                "entry_sha256": tlm_entry_sha,
                "file": None,
                "format": FORMAT,
                "lv95_box": {
                    "e_max": tbox[1],
                    "e_min": tbox[0],
                    "n_max": tbox[3],
                    "n_min": tbox[2],
                },
                "sha256": None,
                "source": source,
                "tile": tile,
                "triangles": 0,
                "vertices": 0,
                "world_sha256": world_sha256,
            }
        _replace(out_dir / f"{tile}.json", _json_bytes(sidecar))
        sidecars[tile] = sidecar

    total_b = sum(s["bridges"] for s in sidecars.values())
    non_empty = sum(1 for s in sidecars.values() if s["bridges"] > 0)
    say(f"source bridges: {total_b} bridges across {non_empty}/{len(ordered)} non-empty tiles")
    return sidecars


# Keep math used if helpers expand.
_ = math.floor
