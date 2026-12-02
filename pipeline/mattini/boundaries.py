"""swissBOUNDARIES3D reader and deterministic municipality + valley-floor 1 km tile grids.

Reads zipped FileGDBs (`swissboundaries3d_<edition>_2056_5728.gdb.zip`, whose member names use
backslashes) through GDAL's `/vsizip/` via `fiona`, without unzipping to disk and without
`shapely`. Computes:

- `touching_tiles(boundary, buffer_m=2000.0, max_e_m=2_639_000.0)`: every 1 km LV95 tile
  `[E, E + 1000] x [N, N + 1000]` whose exact Euclidean distance to the municipality polygon
  (here Zermatt, `BFS_NUMMER = 6300` in `TLM_HOHEITSGEBIET`) is `<= buffer_m`, clamped to
  east edge `E + 1000 <= max_e_m` (Terrain3D 32 x 32 x 1024 m east bound).
  On `swissboundaries3d_2026-01`, exact Euclidean distance `<= 2000.0` m yields 298 direct
  tiles (`buffer_m=0`) and 466 buffered tiles inside E 2'608'000..2'639'000,
  N 1'083'000..1'104'000 (388 with Swiss coverage, 78 Italian; tile `2610-1097` is at
  2000.008 m, 7.9 mm outside the 2000 m buffer).
- `VALLEY_FLOOR_TILES`: 25 contiguous 1 km tiles covering the Zermatt valley-floor high-res
  corridor (Zermatt, Winkelmatten, Spiss, Furi, Zmutt, Findeln, Sunnegga, and the Mattertal
  corridor north to the Täsch edge; defined by `_VALLEY_FLOOR_BANDS`).
"""

from __future__ import annotations

import math
import re
import zipfile
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

import numpy as np

ZERMATT_BFS = 6300
DEFAULT_BUFFER_M = 2000.0
DEFAULT_MAX_E_M = 2_639_000.0
TILE_M = 1000
MUNICIPALITY_LAYER = "TLM_HOHEITSGEBIET"
COUNTRY_LAYER = "TLM_LANDESGEBIET"
BFS_FIELD = "BFS_NUMMER"
ICC_FIELD = "ICC"
TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")

# (east_km, start_north_km, tile_count): 25 contiguous 1 km tiles on the valley-floor corridor.
_VALLEY_FLOOR_BANDS: tuple[tuple[int, int, int], ...] = (
    (2621, 1094, 2),
    (2622, 1094, 3),
    (2623, 1094, 5),
    (2624, 1094, 7),
    (2625, 1095, 6),
    (2626, 1095, 2),
)

# 25 contiguous 1 km LV95 tiles (east outer, north inner) for the valley-floor high-res mask.
VALLEY_FLOOR_TILES: tuple[str, ...] = tuple(
    f"{e_km}-{n_km}"
    for e_km, start_n, count in _VALLEY_FLOOR_BANDS
    for n_km in range(start_n, start_n + count)
)

# Landmark -> 1 km LV95 tile ID for the valley-floor high-res corridor.
VALLEY_FLOOR_LANDMARKS: dict[str, str] = {
    "Zermatt": VALLEY_FLOOR_TILES[7],
    "Winkelmatten": VALLEY_FLOOR_TILES[6],
    "Spiss": VALLEY_FLOOR_TILES[13],
    "Furi": VALLEY_FLOOR_TILES[2],
    "Zmutt": VALLEY_FLOOR_TILES[1],
    "Findeln": VALLEY_FLOOR_TILES[17],
    "Sunnegga": VALLEY_FLOOR_TILES[18],
    "Täsch edge": VALLEY_FLOOR_TILES[22],
}


class BoundariesError(ValueError):
    """A swissBOUNDARIES3D FileGDB is missing, malformed, or lacks the requested boundary."""


@dataclass(frozen=True)
class MunicipalityBoundary:
    """2-D LV95 polygon rings of one municipality read from `TLM_HOHEITSGEBIET`."""

    bfs_nummer: int
    name: str
    rings: tuple[np.ndarray, ...]
    ring_bounds: tuple[tuple[float, float, float, float], ...]
    bounds: tuple[float, float, float, float]


def read_municipality_boundary(
    path: Path | str,
    bfs_nummer: int = ZERMATT_BFS,
    *,
    layer: str = MUNICIPALITY_LAYER,
) -> MunicipalityBoundary:
    """Read all 2-D polygon rings for `bfs_nummer` from a zipped swissBOUNDARIES3D FileGDB."""
    if type(bfs_nummer) is not int or bfs_nummer <= 0:
        raise BoundariesError(f"BFS_NUMMER must be a positive integer, found {bfs_nummer!r}")
    rings, names = _read_filtered_rings(
        Path(path),
        layer,
        lambda props: props.get(BFS_FIELD) == bfs_nummer,
        f"{BFS_FIELD}={bfs_nummer}",
    )
    name = names[0] or str(bfs_nummer)
    return _make_boundary(bfs_nummer, name, rings)


def read_country_rings(
    path: Path | str,
    icc: str = "CH",
    *,
    layer: str = COUNTRY_LAYER,
) -> tuple[np.ndarray, ...]:
    """Read 2-D polygon rings for country code `icc` (default `'CH'`) from `TLM_LANDESGEBIET`."""
    if not isinstance(icc, str) or not icc:
        raise BoundariesError(f"country ICC must be a non-empty string, found {icc!r}")
    rings, _ = _read_filtered_rings(
        Path(path),
        layer,
        lambda props: props.get(ICC_FIELD) == icc,
        f"{ICC_FIELD}={icc!r}",
    )
    return rings


def touching_tiles(
    boundary: MunicipalityBoundary,
    *,
    buffer_m: float = DEFAULT_BUFFER_M,
    max_e_m: float | None = DEFAULT_MAX_E_M,
) -> list[str]:
    """Every 1 km LV95 tile within `buffer_m` of `boundary`, clamped to east <= `max_e_m`.

    Sorted east outer, north inner (`<E km>-<N km>`).
    """
    if type(buffer_m) not in (int, float) or not (math.isfinite(buffer_m) and buffer_m >= 0):
        raise BoundariesError(f"buffer_m must be finite metres >= 0, found {buffer_m!r}")
    if max_e_m is not None and (type(max_e_m) not in (int, float) or not math.isfinite(max_e_m)):
        raise BoundariesError(f"max_e_m must be finite metres or None, found {max_e_m!r}")

    e_min, e_max, n_min, n_max = boundary.bounds
    first_e = math.floor((e_min - buffer_m) / TILE_M)
    last_e_edge = e_max + buffer_m
    if max_e_m is not None:
        last_e_edge = min(last_e_edge, float(max_e_m))
    # A tile [E, E + 1000] satisfies E + 1000 <= max_e_m iff E <= floor(max_e_m / 1000) - 1,
    # and can only be within buffer_m of e_max if E < ceil((e_max + buffer_m) / 1000) (or <= on boundary).
    last_e = math.floor(last_e_edge / TILE_M)
    if max_e_m is not None and (last_e + 1) * TILE_M > max_e_m:
        last_e -= 1
    first_n = math.floor((n_min - buffer_m) / TILE_M)
    last_n = math.floor((n_max + buffer_m) / TILE_M)

    result: list[str] = []
    for e_km in range(first_e, last_e + 1):
        bx0 = float(e_km * TILE_M)
        bx1 = float((e_km + 1) * TILE_M)
        for n_km in range(first_n, last_n + 1):
            by0 = float(n_km * TILE_M)
            by1 = float((n_km + 1) * TILE_M)
            if (
                _rings_box_distance(boundary.rings, boundary.ring_bounds, bx0, by0, bx1, by1)
                <= buffer_m
            ):
                result.append(f"{e_km}-{n_km}")
    return result


def partition_tiles_by_country(
    tiles: Iterable[str], country_rings: tuple[np.ndarray, ...] | list[np.ndarray]
) -> tuple[list[str], list[str]]:
    """Split `tiles` into `(inside_country, outside_country)` preserving input order."""
    ring_bounds = tuple(_ring_bounds(r) for r in country_rings)
    inside: list[str] = []
    outside: list[str] = []
    for tile in tiles:
        bx0, bx1, by0, by1 = tile_box(tile)
        if _rings_box_distance(country_rings, ring_bounds, bx0, by0, bx1, by1) == 0.0:
            inside.append(tile)
        else:
            outside.append(tile)
    return inside, outside


def tile_box(tile: str) -> tuple[float, float, float, float]:
    """The LV95 box `(e_min, e_max, n_min, n_max)` in metres for a `<E km>-<N km>` tile id."""
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise BoundariesError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    e_km, n_km = int(match.group(1)), int(match.group(2))
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


def valley_floor_mask(
    tiles: Iterable[str], high_res_tiles: Iterable[str] = VALLEY_FLOOR_TILES
) -> list[bool]:
    """Boolean mask parallel to `tiles`: True for each tile in the valley-floor high-res set."""
    wanted = set(high_res_tiles)
    return [tile in wanted for tile in tiles]


def _gdb_folder(path: Path) -> str:
    """The single `.gdb` folder inside the zip at `path` (handles backslash member names)."""
    try:
        with zipfile.ZipFile(path) as archive:
            names = archive.namelist()
    except (OSError, zipfile.BadZipFile) as exc:
        raise BoundariesError(f"{path}: cannot read it as a zip: {exc}") from exc
    folders = set()
    for name in names:
        parts = name.replace("\\", "/").split("/")
        if len(parts) > 1 and parts[0].lower().endswith(".gdb"):
            folders.add(parts[0])
    if len(folders) != 1:
        raise BoundariesError(
            f"{path}: expected exactly one .gdb folder in the zip, found {sorted(folders)}"
        )
    return folders.pop()


def _read_filtered_rings(
    path: Path, layer: str, predicate, label: str
) -> tuple[tuple[np.ndarray, ...], list[str]]:
    import fiona  # here only: other commands read no FileGDB

    folder = _gdb_folder(path)
    uri = f"/vsizip/{path.resolve().as_posix()}/{folder}"
    try:
        present = fiona.listlayers(uri)
    except Exception as exc:
        raise BoundariesError(f"{path}: cannot open the FileGDB {folder}: {exc}") from exc
    if layer not in present:
        raise BoundariesError(
            f"{path}: the FileGDB {folder} has no layer {layer} (it has {present})"
        )
    rings: list[np.ndarray] = []
    names: list[str] = []
    with fiona.open(uri, layer=layer) as source:
        for feature in source:
            props = feature.properties
            if not predicate(props):
                continue
            geom = feature.geometry
            if geom is None:
                raise BoundariesError(f"{path}: {layer} ({label}) has a feature with no geometry")
            rings.extend(_extract_polygon_rings(geom, path, layer, label))
            names.append(str(props.get("NAME") or ""))
    if not rings:
        raise BoundariesError(f"{path}: {layer} has no feature matching {label}")
    return tuple(rings), names


def _extract_polygon_rings(geom, path: Path, layer: str, label: str) -> list[np.ndarray]:
    kind, coords = geom.type, geom.coordinates
    if kind == "Polygon":
        polygons = [coords]
    elif kind == "MultiPolygon":
        polygons = coords
    else:
        raise BoundariesError(
            f"{path}: {layer} ({label}) expected Polygon/MultiPolygon, got {kind}"
        )
    rings: list[np.ndarray] = []
    for polygon in polygons:
        for ring in polygon:
            arr = np.asarray(ring, dtype=np.float64)
            if arr.ndim != 2 or len(arr) < 4 or arr.shape[1] < 2:
                raise BoundariesError(f"{path}: {layer} ({label}) has an invalid polygon ring")
            pts = np.ascontiguousarray(arr[:, :2])
            if not np.isfinite(pts).all():
                raise BoundariesError(f"{path}: {layer} ({label}) has non-finite coordinates")
            if not np.array_equal(pts[0], pts[-1]):
                pts = np.vstack([pts, pts[0:1]])
            rings.append(pts)
    return rings


def _ring_bounds(ring: np.ndarray) -> tuple[float, float, float, float]:
    return (
        float(ring[:, 0].min()),
        float(ring[:, 0].max()),
        float(ring[:, 1].min()),
        float(ring[:, 1].max()),
    )


def _make_boundary(
    bfs_nummer: int, name: str, rings: tuple[np.ndarray, ...]
) -> MunicipalityBoundary:
    rbounds = tuple(_ring_bounds(r) for r in rings)
    bounds = (
        min(b[0] for b in rbounds),
        max(b[1] for b in rbounds),
        min(b[2] for b in rbounds),
        max(b[3] for b in rbounds),
    )
    return MunicipalityBoundary(
        bfs_nummer=bfs_nummer,
        name=name,
        rings=rings,
        ring_bounds=rbounds,
        bounds=bounds,
    )


def _point_in_rings(px: float, py: float, rings: Iterable[np.ndarray]) -> bool:
    """Even-odd point-in-polygon over all outer and hole rings."""
    inside = False
    for ring in rings:
        x1, y1 = ring[:-1, 0], ring[:-1, 1]
        x2, y2 = ring[1:, 0], ring[1:, 1]
        across = (y1 > py) != (y2 > py)
        if not np.any(across):
            continue
        dy = y2 - y1
        x_int = x1[across] + (py - y1[across]) * (x2[across] - x1[across]) / dy[across]
        if int(np.sum(px < x_int)) % 2 == 1:
            inside = not inside
    return inside


def _ring_box_distance_sq(
    ring: np.ndarray, bx0: float, by0: float, bx1: float, by1: float
) -> float:
    """Minimum squared Euclidean distance from a closed ring's boundary to [bx0,bx1] x [by0,by1]."""
    x1, y1 = ring[:-1, 0], ring[:-1, 1]
    x2, y2 = ring[1:, 0], ring[1:, 1]
    dx = x2 - x1
    dy = y2 - y1

    # Liang-Barsky segment-rectangle intersection check: 0.0 if any segment meets the box.
    t0 = np.zeros_like(x1)
    t1 = np.ones_like(x1)
    hit = np.ones_like(x1, dtype=bool)
    for pi, qi in ((-dx, x1 - bx0), (dx, bx1 - x1), (-dy, y1 - by0), (dy, by1 - y1)):
        zero = pi == 0.0
        hit &= ~(zero & (qi < 0.0))
        safe_pi = np.where(zero, 1.0, pi)
        r = np.where(zero, 0.0, qi / safe_pi)
        neg = (~zero) & (pi < 0.0)
        pos = (~zero) & (pi > 0.0)
        t0 = np.where(neg, np.maximum(t0, r), t0)
        t1 = np.where(pos, np.minimum(t1, r), t1)
    if np.any(hit & (t0 <= t1)):
        return 0.0

    # Disjoint convex sets: minimum distance is attained at a segment endpoint or a box corner.
    ex1 = np.maximum(0.0, np.maximum(bx0 - x1, x1 - bx1))
    ey1 = np.maximum(0.0, np.maximum(by0 - y1, y1 - by1))
    ex2 = np.maximum(0.0, np.maximum(bx0 - x2, x2 - bx1))
    ey2 = np.maximum(0.0, np.maximum(by0 - y2, y2 - by1))
    best = min(float(np.min(ex1 * ex1 + ey1 * ey1)), float(np.min(ex2 * ex2 + ey2 * ey2)))

    len2 = dx * dx + dy * dy
    safe_len2 = np.where(len2 > 0.0, len2, 1.0)
    for cx, cy in ((bx0, by0), (bx1, by0), (bx0, by1), (bx1, by1)):
        t = np.where(
            len2 > 0.0,
            np.clip(((cx - x1) * dx + (cy - y1) * dy) / safe_len2, 0.0, 1.0),
            0.0,
        )
        px = x1 + t * dx
        py = y1 + t * dy
        best = min(best, float(np.min((cx - px) ** 2 + (cy - py) ** 2)))
    return best


def _rings_box_distance(
    rings: tuple[np.ndarray, ...] | list[np.ndarray],
    ring_bounds: tuple[tuple[float, float, float, float], ...],
    bx0: float,
    by0: float,
    bx1: float,
    by1: float,
) -> float:
    """Exact Euclidean distance between polygon `rings` and axis-aligned box [bx0,bx1] x [by0,by1]."""
    if _point_in_rings(0.5 * (bx0 + bx1), 0.5 * (by0 + by1), rings):
        return 0.0
    min_d2 = float("inf")
    for ring, (rx0, rx1, ry0, ry1) in zip(rings, ring_bounds, strict=True):
        # Lower bound from ring bbox to box: skip rings that cannot beat current min_d2.
        b_dx = max(0.0, bx0 - rx1, rx0 - bx1)
        b_dy = max(0.0, by0 - ry1, ry0 - by1)
        if b_dx * b_dx + b_dy * b_dy >= min_d2:
            continue
        d2 = _ring_box_distance_sq(ring, bx0, by0, bx1, by1)
        if d2 == 0.0:
            return 0.0
        min_d2 = min(min_d2, d2)
    return math.sqrt(min_d2)
