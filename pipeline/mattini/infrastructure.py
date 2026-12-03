"""The infrastructure step: unified 3D alpine infrastructure & landmarks from swissTLM3D (1.1.0).

Extracts measured 3D infrastructure across four domain modules and packs them into
per-1 km-tile `mesh-rgba-f32-u32-le` chunks (`V` × 16-byte `<3f4B` vertices + `T` × 12-byte
`<3I` counter-clockwise outward triangle indices) plus deterministic landmark metadata:

1. `infra_railways`: open tracks, twin 1.0 m rails, dual-track spacing, centre cog-racks,
   catenary masts/wires, concrete avalanche galleries (`TLM_EISENBAHN`), and station
   platforms (`TLM_VERKEHRSBAUTE_PLY`).
2. `infra_cableways`: aerial cableways, gondolas, chairlifts, ski lifts, and pylons
   (`TLM_UEBRIGE_BAHN`, excluding underground lifts and sub-DTM segments), power lines
   (`TLM_LEITUNG`), and antenna/utility masts (`TLM_VERSORGUNGSBAUTE_PKT`).
3. `infra_barriers`: snow fences, river embankments, dry-stone walls (`TLM_VERBAUUNG`),
   masonry walls (`TLM_MAUER`), and dams/weirs/dikes (`TLM_STAUBAUTE`).
4. `infra_pois`: summit crosses (`TLM_EINZELOBJEKT`), heliport pad + white H + perimeter
   beacons (`TLM_VERKEHRSAREAL`), station beacons + landmarks (`TLM_HALTESTELLE`), and
   peak/pass/hut landmarks (`TLM_NAME_PKT`, `TLM_GEBAEUDE_FOOTPRINT`).

Every LV95/LN02 coordinate is snapped in 64-bit (E/N to 1 mm, H to 0.1 mm), transformed
via `world.to_local(e, n, h)` in 64-bit before rounding once to float32 (Hard Rule 4), and
verified for positive 64-bit signed volume (closed watertight outward-wound solids).
Features are ordered deterministically by `(layer, uuid)` (Hard Rule 5), and `fiona` is
imported inside `read_tlm_infrastructure` only.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import zipfile
from collections.abc import Callable, Sequence
from pathlib import Path

import numpy as np

from mattini.download import PROVENANCE, TLM
from mattini.lock import entry_sha256, fit_problem, shape_problem
from mattini.terrain import (
    AREA_NAME,
    check_computed_for,
    configured_area,
    inputs_refusal,
    world_refusal,
)
from mattini.world import REPO, World, parse_world, read_config_bytes

INFRASTRUCTURE_CONFIG_PATH = REPO / "config" / "infrastructure.json"
INFRASTRUCTURE_CONFIG_NAME = "config/infrastructure.json"
SCHEMA = 1
FORMAT = "mesh-rgba-f32-u32-le"
DATASET = TLM
INFRASTRUCTURE_COMMAND = "python -m mattini infrastructure"
DOWNLOAD_COMMAND = "python -m mattini download tlm"
LOCK_COMMAND = "python -m mattini lock tlm"

# Material `a` byte values (Contract A)
MAT_MINERAL = 0
MAT_STEEL = 1
MAT_BEACON_WARM = 2
MAT_BEACON_GREEN = 3

# Layer names
EISENBAHN = "TLM_EISENBAHN"
VERKEHRSBAUTE_PLY = "TLM_VERKEHRSBAUTE_PLY"
UEBRIGE_BAHN = "TLM_UEBRIGE_BAHN"
LEITUNG = "TLM_LEITUNG"
VERSORGUNGSBAUTE_PKT = "TLM_VERSORGUNGSBAUTE_PKT"
VERBAUUNG = "TLM_VERBAUUNG"
MAUER = "TLM_MAUER"
STAUBAUTE = "TLM_STAUBAUTE"
EINZELOBJEKT = "TLM_EINZELOBJEKT"
VERKEHRSAREAL = "TLM_VERKEHRSAREAL"
HALTESTELLE = "TLM_HALTESTELLE"
NAME_PKT = "TLM_NAME_PKT"
GEBAEUDE_FOOTPRINT = "TLM_GEBAEUDE_FOOTPRINT"

REQUIRED_LAYERS = (
    EISENBAHN,
    VERKEHRSBAUTE_PLY,
    UEBRIGE_BAHN,
    LEITUNG,
    VERSORGUNGSBAUTE_PKT,
    VERBAUUNG,
    MAUER,
    STAUBAUTE,
    EINZELOBJEKT,
    VERKEHRSAREAL,
    HALTESTELLE,
    NAME_PKT,
)

TILE_M = 1000
EN_STEPS_PER_M = 1000
H_STEPS_PER_M = 10000
SNAP_TOLERANCE_M = 1e-6
MIN_SEGMENT_M = 1e-3
MAX_MITER_RATIO = 2.0
PREFILTER_M = 50.0

VERTEX_BYTES = 16
TRIANGLE_BYTES = 12
MAX_INDEX = 2**32 - 1

VERTEX_DTYPE = np.dtype(
    [
        ("x", "<f4"),
        ("y", "<f4"),
        ("z", "<f4"),
        ("r", "u1"),
        ("g", "u1"),
        ("b", "u1"),
        ("a", "u1"),
    ]
)

AREA_CONFIG_KEYS = {"computed_for", "expected_sha256"}
TILE_ID = re.compile(r"[0-9]+-[0-9]+")
SHA256_HEX = re.compile(r"[0-9a-f]{64}")
SAFE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")

BLOCK_KEYS = {
    "area",
    "chunks",
    "counts",
    "format",
    "landmarks",
    "lv95_box",
    "source",
    "world_sha256",
}
CHUNK_KEYS = {"file", "sha256", "tile", "triangles", "vertices"}
COUNT_KEYS = (
    "barriers",
    "cableways",
    "crosses",
    "dams",
    "galleries",
    "heliports",
    "platforms",
    "power_lines",
    "railways",
    "stations",
)
LANDMARK_KINDS = frozenset({"peak", "pass", "hut", "station", "heliport"})
LANDMARK_KEYS = {"elevation_m", "kind", "local", "name"}
BOX_KEYS = {"e_max", "e_min", "n_max", "n_min"}
SOURCE_KEYS = {"attribution", "collection", "dataset", "edition", "file", "sha256"}

HUT_NAME_TOKENS = (
    "hütte",
    "huette",
    "cabane",
    "rifugio",
    "capanna",
    "biwak",
    "bivouac",
    "bivacco",
    "berghaus",
    "berggasthaus",
    "refuge",
    "chamanna",
)

Box = tuple[float, float, float, float]  # e_min, e_max, n_min, n_max
Point3D = tuple[float, float, float]  # E, N, H
RGBA = tuple[int, int, int, int]
DtmSampler = Callable[[float, float], float | None]
Progress = Callable[[str], None]


class InfrastructureError(ValueError):
    """Infrastructure cannot be read, built, or verified; the message says why."""


def empty_counts() -> dict[str, int]:
    """Return a zeroed `counts` mapping with exact Contract A keys."""
    return {k: 0 for k in COUNT_KEYS}


# --------------------------------------------------------------------------------- config


def load_infrastructure_config(path: Path | str = INFRASTRUCTURE_CONFIG_PATH) -> dict:
    """Read and validate `config/infrastructure.json`; an error names `path`."""
    path = Path(path)
    try:
        data = json.loads(path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise InfrastructureError(f"{path}: cannot read the infrastructure config: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise InfrastructureError(f"{path}: not valid JSON: {exc}") from exc
    check_infrastructure_config(data, path)
    return data


def check_infrastructure_config(
    data: object, where: Path | str = "the infrastructure config"
) -> None:
    """Validate schema-1 infrastructure config with one well-formed area."""

    def fail(message: str) -> InfrastructureError:
        return InfrastructureError(f"{where}: {message}")

    if not isinstance(data, dict) or set(data) != {"schema", "areas"}:
        raise fail("the top level must have exactly the keys ['areas', 'schema']")
    if type(data["schema"]) is not int or data["schema"] != SCHEMA:
        raise fail(f"schema must be {SCHEMA}, found {data['schema']!r}")
    areas = data["areas"]
    if not isinstance(areas, dict) or len(areas) != 1:
        found = sorted(areas) if isinstance(areas, dict) else areas
        raise fail(f"areas must hold exactly one area, found {found!r}")
    for name, area in areas.items():
        if not AREA_NAME.fullmatch(name):
            raise fail(f"area name {name!r} must be lower-case letters, digits and '_'")
        if not isinstance(area, dict) or set(area) != AREA_CONFIG_KEYS:
            raise fail(f"area {name!r} must have exactly the keys {sorted(AREA_CONFIG_KEYS)}")
        expected = area["expected_sha256"]
        if expected is not None:
            if not isinstance(expected, dict):
                raise fail(
                    f"area {name!r}: expected_sha256 must be an object or null, found {expected!r}"
                )
            for tile, value in expected.items():
                if not isinstance(tile, str) or not TILE_ID.fullmatch(tile):
                    raise fail(f"area {name!r}: invalid tile id {tile!r}")
                if not isinstance(value, str) or not SHA256_HEX.fullmatch(value):
                    raise fail(
                        f"area {name!r} tile {tile}: expected SHA-256 must be 64 lower-case "
                        f"hex digits, found {value!r}"
                    )
        try:
            check_computed_for(area["computed_for"], where, f"area {name!r}: ")
        except ValueError as exc:
            raise InfrastructureError(str(exc)) from exc


# ------------------------------------------------------------------------ snapping & mesh


def snap_point(point: Sequence[float], where: str = "infrastructure") -> Point3D:
    """Snap one LV95/LN02 3D point `(E, N, H)` to 1 mm E/N and 0.1 mm H in 64-bit."""
    if len(point) < 3:
        raise InfrastructureError(
            f"{where}: expected 3D vertex (E, N, H), found {len(point)} coordinates"
        )
    coords: list[float] = []
    for raw, steps, axis in zip(
        (point[0], point[1], point[2]),
        (EN_STEPS_PER_M, EN_STEPS_PER_M, H_STEPS_PER_M),
        ("E", "N", "H"),
        strict=True,
    ):
        val = float(raw)
        if not math.isfinite(val):
            raise InfrastructureError(f"{where}: non-finite {axis} coordinate {raw!r}")
        snapped = round(val * steps) / steps
        if abs(val - snapped) >= SNAP_TOLERANCE_M:
            raise InfrastructureError(
                f"{where}: {axis} coordinate {val!r} is more than {SNAP_TOLERANCE_M} m "
                f"off the {1.0 / steps:g} m storage grid"
            )
        coords.append(snapped)
    return coords[0], coords[1], coords[2]


def to_local_f32_point(point: Point3D, world: World) -> list[float]:
    """Convert one 64-bit LV95/LN02 point through `world.to_local` then float32."""
    lx, ly, lz = world.to_local(point[0], point[1], point[2])
    return [float(np.float32(lx)), float(np.float32(ly)), float(np.float32(lz))]


def clean_polyline(points: Sequence[Point3D]) -> list[Point3D]:
    """Drop consecutive points closer than `MIN_SEGMENT_M` in horizontal distance."""
    cleaned: list[Point3D] = []
    for pt in points:
        if not cleaned:
            cleaned.append(pt)
            continue
        prev = cleaned[-1]
        if math.hypot(pt[0] - prev[0], pt[1] - prev[1]) >= MIN_SEGMENT_M:
            cleaned.append(pt)
    return cleaned


def horizontal_left_normals(pts: Sequence[Point3D]) -> list[tuple[float, float]]:
    """Compute clamped miter left-hand horizontal offset vectors `(nx, ny)` per vertex."""
    seg_normals: list[tuple[float, float]] = []
    for i in range(len(pts) - 1):
        de = pts[i + 1][0] - pts[i][0]
        dn = pts[i + 1][1] - pts[i][1]
        length = math.hypot(de, dn)
        seg_normals.append((-dn / length, de / length))

    out: list[tuple[float, float]] = [seg_normals[0]]
    for i in range(1, len(pts) - 1):
        n0 = seg_normals[i - 1]
        n1 = seg_normals[i]
        bx = n0[0] + n1[0]
        by = n0[1] + n1[1]
        blen = math.hypot(bx, by)
        if blen < 1e-6:
            out.append(n1)
            continue
        bx /= blen
        by /= blen
        cos_half = bx * n1[0] + by * n1[1]
        scale = min(MAX_MITER_RATIO, 1.0 / max(cos_half, 1.0 / MAX_MITER_RATIO))
        out.append((bx * scale, by * scale))
    out.append(seg_normals[-1])
    return out


def signed_volume_64(
    vertices: Sequence[tuple[float, float, float]], triangles: Sequence[tuple[int, int, int]]
) -> float:
    """6× signed volume in 64-bit shifted by vertex 0."""
    if not vertices or not triangles:
        return 0.0
    v0 = vertices[0]
    total = 0.0
    for ia, ib, ic in triangles:
        ax, ay, az = vertices[ia][0] - v0[0], vertices[ia][1] - v0[1], vertices[ia][2] - v0[2]
        bx, by, bz = vertices[ib][0] - v0[0], vertices[ib][1] - v0[1], vertices[ib][2] - v0[2]
        cx, cy, cz = vertices[ic][0] - v0[0], vertices[ic][1] - v0[1], vertices[ic][2] - v0[2]
        total += ax * (by * cz - bz * cy) + ay * (bz * cx - bx * cz) + az * (bx * cy - by * cx)
    return total


def finalize_solid(
    local_64: Sequence[tuple[float, float, float]],
    triangles: Sequence[tuple[int, int, int]],
    rgba: RGBA,
) -> tuple[np.ndarray, np.ndarray] | None:
    """Ensure positive outward 64-bit signed volume and pack into structured `<3f4B` + `<3I`."""
    vol = signed_volume_64(local_64, triangles)
    if abs(vol) < 1e-12:
        return None
    if vol < 0.0:
        triangles = [(a, c, b) for a, b, c in triangles]
    verts = np.empty(len(local_64), dtype=VERTEX_DTYPE)
    coords = np.asarray(local_64, dtype=np.float32)
    verts["x"] = coords[:, 0]
    verts["y"] = coords[:, 1]
    verts["z"] = coords[:, 2]
    verts["r"] = rgba[0]
    verts["g"] = rgba[1]
    verts["b"] = rgba[2]
    verts["a"] = rgba[3]
    tris = np.asarray(triangles, dtype="<u4")
    return verts, tris


def extrude_profile_polyline(
    points: Sequence[Point3D],
    profile: Sequence[tuple[float, float]],
    world: World,
    rgba: RGBA,
    *,
    offset_m: float = 0.0,
    z_offset_m: float = 0.0,
    station_z_overrides: Sequence[float] | None = None,
) -> tuple[np.ndarray, np.ndarray] | None:
    """Extrude a closed 2D cross-section `profile` (`(d_left, dz)`) along a 3D polyline.

    `profile` must have >= 3 vertices ordered consistently around the cross-section.
    """
    pts = clean_polyline(points) if station_z_overrides is None else list(points)
    if len(pts) < 2 or len(profile) < 3:
        return None
    if station_z_overrides is not None:
        # Ensure non-degenerate horizontal segments when overrides are provided.
        filtered_pts: list[Point3D] = []
        filtered_z: list[float] = []
        for pt, zv in zip(pts, station_z_overrides, strict=True):
            if (
                not filtered_pts
                or math.hypot(pt[0] - filtered_pts[-1][0], pt[1] - filtered_pts[-1][1])
                >= MIN_SEGMENT_M
            ):
                filtered_pts.append(pt)
                filtered_z.append(zv)
        pts = filtered_pts
        station_z_overrides = filtered_z
        if len(pts) < 2:
            return None

    normals = horizontal_left_normals(pts)
    k = len(profile)
    local_64: list[tuple[float, float, float]] = []
    for idx, ((e, n, h), (nx, ny)) in enumerate(zip(pts, normals, strict=True)):
        base_z = h if station_z_overrides is None else station_z_overrides[idx]
        for d_left, dz in profile:
            pe = e + (offset_m + d_left) * nx
            pn = n + (offset_m + d_left) * ny
            ph = base_z + z_offset_m + dz
            local_64.append(world.to_local(pe, pn, ph))

    tris: list[tuple[int, int, int]] = []
    # Start cap
    for j in range(1, k - 1):
        tris.append((0, j + 1, j))
    # Side quads along segments
    for i in range(len(pts) - 1):
        a = k * i
        b = k * (i + 1)
        for j in range(k):
            jn = (j + 1) % k
            tris.append((a + j, a + jn, b + jn))
            tris.append((a + j, b + jn, b + j))
    # End cap
    last = k * (len(pts) - 1)
    for j in range(1, k - 1):
        tris.append((last, last + j, last + j + 1))

    return finalize_solid(local_64, tris, rgba)


def extrude_variable_wall_polyline(
    points: Sequence[Point3D],
    half_width_m: float,
    top_heights: Sequence[float],
    bot_heights: Sequence[float],
    world: World,
    rgba: RGBA,
) -> tuple[np.ndarray, np.ndarray] | None:
    """Extrude a 4-sided wall/beam along `points` with per-vertex top/bottom elevations."""
    pts: list[Point3D] = []
    tops: list[float] = []
    bots: list[float] = []
    for pt, th, bh in zip(points, top_heights, bot_heights, strict=True):
        if not pts or math.hypot(pt[0] - pts[-1][0], pt[1] - pts[-1][1]) >= MIN_SEGMENT_M:
            pts.append(pt)
            tops.append(th)
            bots.append(min(bh, th - 0.15))
    if len(pts) < 2:
        return None
    normals = horizontal_left_normals(pts)
    local_64: list[tuple[float, float, float]] = []
    for (e, n, _), (nx, ny), th, bh in zip(pts, normals, tops, bots, strict=True):
        le, ln = e + nx * half_width_m, n + ny * half_width_m
        re_, rn = e - nx * half_width_m, n - ny * half_width_m
        local_64.append(world.to_local(le, ln, th))
        local_64.append(world.to_local(re_, rn, th))
        local_64.append(world.to_local(re_, rn, bh))
        local_64.append(world.to_local(le, ln, bh))

    tris: list[tuple[int, int, int]] = [(0, 3, 2), (0, 2, 1)]
    for i in range(len(pts) - 1):
        a = 4 * i
        b = 4 * (i + 1)
        tris.extend(
            [
                (a + 0, a + 1, b + 1),
                (a + 0, b + 1, b + 0),
                (a + 3, b + 3, b + 2),
                (a + 3, b + 2, a + 2),
                (a + 0, b + 0, b + 3),
                (a + 0, b + 3, a + 3),
                (a + 1, a + 2, b + 2),
                (a + 1, b + 2, b + 1),
            ]
        )
    last = 4 * (len(pts) - 1)
    tris.extend([(last + 0, last + 1, last + 2), (last + 0, last + 2, last + 3)])
    return finalize_solid(local_64, tris, rgba)


def make_box(
    center_e: float,
    center_n: float,
    z_bot: float,
    z_top: float,
    half_u: float,
    half_v: float,
    world: World,
    rgba: RGBA,
    *,
    angle_rad: float = 0.0,
) -> tuple[np.ndarray, np.ndarray] | None:
    """Create a closed 8-vertex, 12-triangle oriented rectangular box in LV95/LN02."""
    if z_top <= z_bot + 1e-4 or half_u <= 1e-4 or half_v <= 1e-4:
        return None
    ca = math.cos(angle_rad)
    sa = math.sin(angle_rad)
    corners = ((-half_u, -half_v), (half_u, -half_v), (half_u, half_v), (-half_u, half_v))
    local_64: list[tuple[float, float, float]] = []
    for z in (z_bot, z_top):
        for u, v in corners:
            e = center_e + u * ca - v * sa
            n = center_n + u * sa + v * ca
            local_64.append(world.to_local(e, n, z))
    tris = [
        (0, 2, 1),
        (0, 3, 2),
        (4, 5, 6),
        (4, 6, 7),
        (0, 1, 5),
        (0, 5, 4),
        (1, 2, 6),
        (1, 6, 5),
        (2, 3, 7),
        (2, 7, 6),
        (3, 0, 4),
        (3, 4, 7),
    ]
    return finalize_solid(local_64, tris, rgba)


def make_vertical_prism(
    center_e: float,
    center_n: float,
    z_bot: float,
    z_top: float,
    radius_bot: float,
    radius_top: float,
    sides: int,
    world: World,
    rgba: RGBA,
    *,
    angle_offset_rad: float = 0.0,
) -> tuple[np.ndarray, np.ndarray] | None:
    """Create a closed `sides`-gon tapered vertical prism (e.g. 3 or 4 sides) in LV95/LN02."""
    if sides < 3 or z_top <= z_bot + 1e-4 or radius_bot <= 1e-4 or radius_top <= 1e-4:
        return None
    local_64: list[tuple[float, float, float]] = []
    for z, rad in ((z_bot, radius_bot), (z_top, radius_top)):
        for k in range(sides):
            ang = angle_offset_rad + 2.0 * math.pi * k / sides
            local_64.append(
                world.to_local(center_e + rad * math.cos(ang), center_n + rad * math.sin(ang), z)
            )
    tris: list[tuple[int, int, int]] = []
    for k in range(1, sides - 1):
        tris.append((0, k + 1, k))
    for k in range(sides):
        kn = (k + 1) % sides
        tris.append((k, kn, sides + kn))
        tris.append((k, sides + kn, sides + k))
    for k in range(1, sides - 1):
        tris.append((sides, sides + k, sides + k + 1))
    return finalize_solid(local_64, tris, rgba)


def _ring_signed_area_2d(pts: Sequence[Point3D]) -> float:
    area = 0.0
    n = len(pts)
    for i in range(n):
        j = (i + 1) % n
        area += pts[i][0] * pts[j][1] - pts[j][0] * pts[i][1]
    return area * 0.5


def _dedupe_ring(ring: Sequence[Point3D]) -> list[Point3D]:
    pts = list(ring)
    if len(pts) >= 2 and math.hypot(pts[-1][0] - pts[0][0], pts[-1][1] - pts[0][1]) < MIN_SEGMENT_M:
        pts.pop()
    cleaned: list[Point3D] = []
    for pt in pts:
        if not cleaned or math.hypot(pt[0] - cleaned[-1][0], pt[1] - cleaned[-1][1]) >= 1e-3:
            cleaned.append(pt)
    if (
        len(cleaned) >= 2
        and math.hypot(cleaned[-1][0] - cleaned[0][0], cleaned[-1][1] - cleaned[0][1]) < 1e-3
    ):
        cleaned.pop()
    return cleaned


def _point_in_tri_2d(
    px: float,
    py: float,
    ax: float,
    ay: float,
    bx: float,
    by: float,
    cx: float,
    cy: float,
) -> bool:
    c1 = (bx - ax) * (py - ay) - (by - ay) * (px - ax)
    c2 = (cx - bx) * (py - by) - (cy - by) * (px - bx)
    c3 = (ax - cx) * (py - cy) - (ay - cy) * (px - cx)
    return c1 >= -1e-9 and c2 >= -1e-9 and c3 >= -1e-9


def triangulate_ccw_ring_2d(pts: Sequence[Point3D]) -> list[tuple[int, int, int]]:
    """Ear-clipping triangulation for a simple CCW 2D polygon ring."""
    n = len(pts)
    if n < 3:
        return []
    if n == 3:
        return [(0, 1, 2)]
    indices = list(range(n))
    tris: list[tuple[int, int, int]] = []
    guard = 0
    max_guard = n * n + 10
    while len(indices) > 3 and guard < max_guard:
        guard += 1
        ear_found = False
        m = len(indices)
        for idx in range(m):
            ia = indices[(idx - 1) % m]
            ib = indices[idx]
            ic = indices[(idx + 1) % m]
            ax, ay = pts[ia][0], pts[ia][1]
            bx, by = pts[ib][0], pts[ib][1]
            cx, cy = pts[ic][0], pts[ic][1]
            cross = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
            if cross <= 1e-9:
                continue
            has_inside = False
            for other in indices:
                if other in (ia, ib, ic):
                    continue
                if _point_in_tri_2d(pts[other][0], pts[other][1], ax, ay, bx, by, cx, cy):
                    has_inside = True
                    break
            if not has_inside:
                tris.append((ia, ib, ic))
                indices.pop(idx)
                ear_found = True
                break
        if not ear_found:
            break
    if len(indices) == 3:
        tris.append((indices[0], indices[1], indices[2]))
    elif len(indices) > 3:
        for k in range(1, len(indices) - 1):
            tris.append((indices[0], indices[k], indices[k + 1]))
    return tris


def extrude_polygon_solid(
    outer_ring: Sequence[Point3D],
    top_heights: Sequence[float] | float,
    bot_heights: Sequence[float] | float,
    world: World,
    rgba: RGBA,
) -> tuple[np.ndarray, np.ndarray] | None:
    """Extrude a closed polygon ring into a watertight outward-wound 3D prism."""
    pts = _dedupe_ring(outer_ring)
    if len(pts) < 3:
        return None
    if isinstance(top_heights, (int, float)):
        tops = [float(top_heights)] * len(pts)
    else:
        tops = list(top_heights)[: len(pts)]
    if isinstance(bot_heights, (int, float)):
        bots = [float(bot_heights)] * len(pts)
    else:
        bots = list(bot_heights)[: len(pts)]
    if len(tops) != len(pts) or len(bots) != len(pts):
        return None

    if _ring_signed_area_2d(pts) < 0.0:
        pts = list(reversed(pts))
        tops = list(reversed(tops))
        bots = list(reversed(bots))

    cap_tris = triangulate_ccw_ring_2d(pts)
    if not cap_tris:
        return None

    n = len(pts)
    local_64: list[tuple[float, float, float]] = []
    for (e, n_coord, _), th, bh in zip(pts, tops, bots, strict=True):
        th_adj = max(th, bh + 0.15)
        local_64.append(world.to_local(e, n_coord, th_adj))
    for (e, n_coord, _), th, bh in zip(pts, tops, bots, strict=True):
        bh_adj = min(bh, th - 0.15)
        local_64.append(world.to_local(e, n_coord, bh_adj))

    tris: list[tuple[int, int, int]] = []
    for a, b, c in cap_tris:
        tris.append((a, b, c))
        tris.append((n + a, n + c, n + b))
    for i in range(n):
        j = (i + 1) % n
        tris.append((i, n + i, n + j))
        tris.append((i, n + j, j))
    return finalize_solid(local_64, tris, rgba)


def pack_chunk(meshes: Sequence[tuple[np.ndarray, np.ndarray]]) -> tuple[bytes, int, int]:
    """Pack `(vertices_structured, triangles_u32)` solids into `mesh-rgba-f32-u32-le` bytes."""
    vertex_parts: list[np.ndarray] = []
    index_parts: list[np.ndarray] = []
    offset = 0
    for verts, tris in meshes:
        if len(verts) == 0 or len(tris) == 0:
            continue
        if offset + len(verts) > MAX_INDEX:
            raise InfrastructureError("infrastructure chunk exceeds uint32 vertex index limit")
        vertex_parts.append(np.ascontiguousarray(verts, dtype=VERTEX_DTYPE))
        index_parts.append(np.ascontiguousarray(tris.astype("<u4") + np.uint32(offset)))
        offset += len(verts)
    if not vertex_parts:
        return b"", 0, 0
    all_verts = np.concatenate(vertex_parts, axis=0)
    all_tris = np.concatenate(index_parts, axis=0)
    return all_verts.tobytes() + all_tris.tobytes(), len(all_verts), len(all_tris)


# --------------------------------------------------------------------------- TLM reading


def _gdb_folder(path: Path) -> str:
    """Return the single `.gdb` folder name inside a FileGDB zip (backslash-normalized)."""
    try:
        with zipfile.ZipFile(path) as archive:
            names = archive.namelist()
    except (OSError, zipfile.BadZipFile) as exc:
        raise InfrastructureError(f"{path}: cannot read as a zip: {exc}") from exc
    folders = {
        parts[0]
        for n in names
        for parts in (n.replace("\\", "/").split("/"),)
        if len(parts) > 1 and parts[0].lower().endswith(".gdb")
    }
    if len(folders) != 1:
        raise InfrastructureError(
            f"{path}: expected exactly one .gdb folder inside swisstlm3d zip, "
            f"found {sorted(folders)!r}"
        )
    return next(iter(folders))


def _geom_parts_point(geom, layer: str, uuid: str) -> Point3D:
    if isinstance(geom, dict):
        kind = geom.get("type")
        coords = geom.get("coordinates")
    else:
        kind = geom.type if geom is not None else None
        coords = geom.coordinates if geom is not None else None
    if kind != "Point" or not coords:
        raise InfrastructureError(f"{layer} {uuid}: expected Point, found {kind!r}")
    return snap_point(coords, f"{layer} {uuid}")


def _geom_parts_lines(geom, layer: str, uuid: str) -> list[list[Point3D]]:
    if isinstance(geom, dict):
        kind = geom.get("type")
        coords = geom.get("coordinates")
    else:
        kind = geom.type if geom is not None else None
        coords = geom.coordinates if geom is not None else None
    if kind == "LineString":
        parts = [coords]
    elif kind == "MultiLineString":
        parts = list(coords)
    else:
        raise InfrastructureError(
            f"{layer} {uuid}: expected LineString or MultiLineString, found {kind!r}"
        )
    return [[snap_point(pt, f"{layer} {uuid}") for pt in part] for part in parts if part]


def _geom_parts_polygons(geom, layer: str, uuid: str) -> list[list[list[Point3D]]]:
    if isinstance(geom, dict):
        kind = geom.get("type")
        coords = geom.get("coordinates")
    else:
        kind = geom.type if geom is not None else None
        coords = geom.coordinates if geom is not None else None
    if kind == "Polygon":
        polys = [coords]
    elif kind == "MultiPolygon":
        polys = list(coords)
    else:
        raise InfrastructureError(
            f"{layer} {uuid}: expected Polygon or MultiPolygon, found {kind!r}"
        )
    out: list[list[list[Point3D]]] = []
    for poly in polys:
        if not poly:
            continue
        rings = [[snap_point(pt, f"{layer} {uuid}") for pt in ring] for ring in poly if ring]
        if rings:
            out.append(rings)
    return out


def _is_hut_footprint(props) -> bool:
    nutz = props.get("NUTZUNG")
    if nutz == "Schutzhuette":
        return True
    name = props.get("NAME")
    if not isinstance(name, str) or not name.strip():
        return False
    if nutz not in ("Gasthof abgelegen", None):
        return False
    low = name.lower()
    return any(tok in low for tok in HUT_NAME_TOKENS)


def read_tlm_infrastructure(zip_path: Path, box: Box) -> dict[str, list[dict]]:
    """Read all infrastructure & landmark layers from locked `swisstlm3d` zip intersecting `box`."""
    import fiona

    zip_path = Path(zip_path)
    gdb = _gdb_folder(zip_path)
    vsi = f"/vsizip/{zip_path.resolve().as_posix()}/{gdb}"
    bbox = (
        box[0] - PREFILTER_M,
        box[2] - PREFILTER_M,
        box[1] + PREFILTER_M,
        box[3] + PREFILTER_M,
    )
    try:
        available = set(fiona.listlayers(vsi))
    except Exception as exc:
        raise InfrastructureError(f"{zip_path}: cannot open FileGDB {gdb}: {exc}") from exc

    for layer in REQUIRED_LAYERS:
        if layer not in available:
            raise InfrastructureError(f"{zip_path}: missing required layer {layer}")

    result: dict[str, list[dict]] = {}

    def _read_layer(
        layer: str,
        geom_kind: str,
        prop_keys: tuple[str, ...],
        predicate: Callable | None = None,
    ) -> list[dict]:
        items: list[dict] = []
        seen: set[str] = set()
        with fiona.open(vsi, layer=layer) as src:
            for feat in src.filter(bbox=bbox):
                props = feat.properties
                if predicate is not None and not predicate(props):
                    continue
                uuid = props.get("UUID")
                if not isinstance(uuid, str) or not uuid:
                    raise InfrastructureError(f"{layer}: feature without UUID")
                if uuid in seen:
                    raise InfrastructureError(f"{layer}: duplicate UUID {uuid}")
                seen.add(uuid)
                attrs = {k: props.get(k) for k in prop_keys if props.get(k) is not None}
                if geom_kind == "point":
                    geom_data: object = _geom_parts_point(feat.geometry, layer, uuid)
                elif geom_kind == "line":
                    geom_data = _geom_parts_lines(feat.geometry, layer, uuid)
                    if not geom_data:
                        continue
                else:
                    geom_data = _geom_parts_polygons(feat.geometry, layer, uuid)
                    if not geom_data:
                        continue
                items.append({"layer": layer, "uuid": uuid, "attributes": attrs, "geom": geom_data})
        items.sort(key=lambda item: item["uuid"])
        return items

    result[EISENBAHN] = _read_layer(
        EISENBAHN,
        "line",
        ("OBJEKTART", "KUNSTBAUTE", "ANZAHL_SPUREN", "ZAHNRADBAHN", "STANDSEILBAHN", "NAME"),
        lambda p: type(p.get("KUNSTBAUTE")) is int and p.get("KUNSTBAUTE") in {100, 200, 400},
    )
    result[VERKEHRSBAUTE_PLY] = _read_layer(
        VERKEHRSBAUTE_PLY,
        "polygon",
        ("OBJEKTART",),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") == 4,
    )
    result[UEBRIGE_BAHN] = _read_layer(
        UEBRIGE_BAHN,
        "line",
        ("OBJEKTART", "AUSSER_BETRIEB", "STUFE", "NAME"),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") != 7,
    )
    result[LEITUNG] = _read_layer(
        LEITUNG,
        "line",
        ("OBJEKTART", "NETZEBENE", "STUFE", "NAME"),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") == 0,
    )
    result[VERSORGUNGSBAUTE_PKT] = _read_layer(
        VERSORGUNGSBAUTE_PKT,
        "point",
        ("OBJEKTART",),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") in {0, 1, 2},
    )
    result[VERBAUUNG] = _read_layer(
        VERBAUUNG,
        "line",
        ("OBJEKTART",),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") in {0, 1, 3},
    )
    result[MAUER] = _read_layer(
        MAUER,
        "line",
        ("OBJEKTART",),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") == 0,
    )
    result[STAUBAUTE] = _read_layer(
        STAUBAUTE,
        "polygon",
        ("OBJEKTART", "NAME"),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") in {0, 1, 2, 3, 4},
    )
    result[EINZELOBJEKT] = _read_layer(
        EINZELOBJEKT,
        "point",
        ("OBJEKTART", "NAME"),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") == 4,
    )
    result[VERKEHRSAREAL] = _read_layer(
        VERKEHRSAREAL,
        "polygon",
        ("OBJEKTART", "NAME"),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") == 4,
    )
    result[HALTESTELLE] = _read_layer(
        HALTESTELLE,
        "point",
        ("OBJEKTART", "NAME"),
        lambda p: type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") in {0, 4},
    )
    result[NAME_PKT] = _read_layer(
        NAME_PKT,
        "point",
        ("OBJEKTART", "HOEHE", "NAME"),
        lambda p: (
            type(p.get("OBJEKTART")) is int and p.get("OBJEKTART") in {0, 1, 3, 4, 5, 7, 8, 9}
        ),
    )
    if GEBAEUDE_FOOTPRINT in available:
        result[GEBAEUDE_FOOTPRINT] = _read_layer(
            GEBAEUDE_FOOTPRINT,
            "polygon",
            ("OBJEKTART", "NUTZUNG", "NAME"),
            _is_hut_footprint,
        )
    else:
        result[GEBAEUDE_FOOTPRINT] = []
    return result


# ------------------------------------------------------------------ chunk & tile assembly


def _feature_centre_tile(pts: Sequence[Point3D], box: Box) -> str | None:
    if not pts:
        return None
    ce = (min(p[0] for p in pts) + max(p[0] for p in pts)) * 0.5
    cn = (min(p[1] for p in pts) + max(p[1] for p in pts)) * 0.5
    e_min, e_max, n_min, n_max = box
    if not (e_min <= ce < e_max and n_min <= cn < n_max):
        return None
    return f"{math.floor(ce / TILE_M)}-{math.floor(cn / TILE_M)}"


def _extract_points(feat: dict) -> list[Point3D]:
    geom = feat["geom"]
    if isinstance(geom, tuple):
        return [geom]
    if geom and isinstance(geom[0][0], tuple):
        return [pt for part in geom for pt in part]
    return [pt for poly in geom for ring in poly for pt in ring]


def build_infrastructure_tiles(
    features_by_layer: dict[str, list[dict]],
    box: Box,
    world: World,
    dtm_sampler: DtmSampler | None = None,
) -> dict[str, dict]:
    """Build per-tile meshes, counts, and landmarks for all features centred in `box`.

    Returns `{tile_id: {"tile", "counts", "landmarks", "vertices", "triangles", "data", "sha256"}}`.
    """
    from mattini import infra_barriers, infra_cableways, infra_pois, infra_railways

    sampler: DtmSampler = dtm_sampler if dtm_sampler is not None else (lambda _e, _n: None)

    # Filter & group features per layer to those whose snapped bbox centre falls inside `box`,
    # partitioned by target 1 km tile and sorted deterministically by (layer, uuid).
    tiles_features: dict[str, dict[str, list[dict]]] = {}
    for layer in sorted(features_by_layer):
        seen_uuids: set[str] = set()
        for feat in sorted(features_by_layer[layer], key=lambda f: f["uuid"]):
            uuid = feat["uuid"]
            if uuid in seen_uuids:
                raise InfrastructureError(f"{layer}: duplicate UUID {uuid}")
            seen_uuids.add(uuid)
            tile = _feature_centre_tile(_extract_points(feat), box)
            if tile is None:
                continue
            tiles_features.setdefault(tile, {}).setdefault(layer, []).append(feat)

    built_tiles: dict[str, dict] = {}
    for tile in sorted(tiles_features):
        by_layer = tiles_features[tile]
        solids: list[tuple[np.ndarray, np.ndarray]] = []
        counts = empty_counts()
        landmarks: list[dict] = []

        for extractor in (
            infra_railways.extract_railways,
            infra_cableways.extract_cableways,
            infra_barriers.extract_barriers,
            infra_pois.extract_pois,
        ):
            ext_solids, ext_counts, ext_landmarks = extractor(by_layer, world, sampler)
            solids.extend(ext_solids)
            for k, v in ext_counts.items():
                counts[k] += v
            landmarks.extend(ext_landmarks)

        # Deduplicate landmarks per tile by (kind, name) keeping deterministic order.
        deduped: dict[tuple[str, str], dict] = {}
        for lm in sorted(
            landmarks,
            key=lambda x: (x["kind"], x["name"], x["elevation_m"], x["local"]),
        ):
            key = (lm["kind"], lm["name"])
            if key not in deduped:
                deduped[key] = lm
        tile_landmarks = sorted(
            deduped.values(),
            key=lambda x: (x["kind"], x["name"], x["elevation_m"], x["local"]),
        )

        data, vcount, tcount = pack_chunk(solids)
        if vcount == 0 and not any(counts.values()) and not tile_landmarks:
            continue
        built_tiles[tile] = {
            "tile": tile,
            "counts": counts,
            "landmarks": tile_landmarks,
            "vertices": vcount,
            "triangles": tcount,
            "data": data,
            "sha256": hashlib.sha256(data).hexdigest() if vcount > 0 else None,
        }
    return built_tiles


def build_infrastructure_chunks(
    features_by_layer: dict[str, list[dict]],
    box: Box,
    world: World,
    dtm_sampler: DtmSampler | None = None,
) -> tuple[list[dict], dict[str, int], list[dict]]:
    """Build sorted non-empty binary chunks, total `counts`, and sorted `landmarks` for `box`."""
    tiles = build_infrastructure_tiles(features_by_layer, box, world, dtm_sampler)
    chunks: list[dict] = []
    totals = empty_counts()
    all_landmarks: list[dict] = []
    for tile in sorted(tiles):
        entry = tiles[tile]
        for k, v in entry["counts"].items():
            totals[k] += v
        all_landmarks.extend(entry["landmarks"])
        if entry["vertices"] > 0:
            chunks.append(
                {
                    "tile": tile,
                    "vertices": entry["vertices"],
                    "triangles": entry["triangles"],
                    "data": entry["data"],
                    "sha256": entry["sha256"],
                }
            )
    all_landmarks.sort(key=lambda x: (x["kind"], x["name"], x["elevation_m"], x["local"]))
    return chunks, totals, all_landmarks


# ----------------------------------------------------------------------- step & verification


def _tlm_source(datasets: dict, lock_entry: dict) -> dict:
    ds = datasets[DATASET]
    return {
        "attribution": ds["attribution"],
        "collection": ds["collection"],
        "dataset": DATASET,
        "edition": lock_entry["edition"],
        "file": lock_entry["file"],
        "sha256": lock_entry["sha256"],
    }


def _verify_raw_tlm(raw_root: Path, datasets: dict, lock_entry: dict) -> Path:
    ds = datasets[DATASET]
    folder = Path(raw_root) / DATASET / ds["edition"]
    prov_path = folder / PROVENANCE
    if not prov_path.is_file():
        raise InfrastructureError(
            f"{prov_path}: swisstlm3d has not been downloaded: run `{DOWNLOAD_COMMAND}`"
        )
    try:
        prov = json.loads(prov_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise InfrastructureError(f"{prov_path}: cannot read provenance: {exc}") from exc
    if not isinstance(prov, dict):
        raise InfrastructureError(
            f"{prov_path}: provenance must be a JSON object; run `{DOWNLOAD_COMMAND}`"
        )
    wanted = {
        "dataset": DATASET,
        "collection": ds["collection"],
        "edition": lock_entry["edition"],
        "file": lock_entry["file"],
        "sha256": lock_entry["sha256"],
    }
    for key, value in wanted.items():
        found = prov.get(key)
        if isinstance(found, str) and key == "sha256":
            found = found.lower()
        if found != value:
            raise InfrastructureError(
                f"{prov_path}: lists {key} {prov.get(key)!r}, config and lock ask for {value!r}; "
                f"run `{DOWNLOAD_COMMAND}`"
            )
    size_bytes = prov.get("size_bytes")
    if type(size_bytes) is not int or size_bytes < 1:
        raise InfrastructureError(
            f"{prov_path}: size_bytes {size_bytes!r} is not a positive integer; "
            f"run `{DOWNLOAD_COMMAND}`"
        )
    zip_path = folder / lock_entry["file"]
    if not zip_path.is_file():
        raise InfrastructureError(f"{zip_path}: missing swisstlm3d zip; run `{DOWNLOAD_COMMAND}`")
    if zip_path.stat().st_size != size_bytes:
        raise InfrastructureError(
            f"{zip_path}: size does not match provenance; run `{DOWNLOAD_COMMAND}`"
        )
    h = hashlib.sha256()
    with zip_path.open("rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    if h.hexdigest() != lock_entry["sha256"]:
        raise InfrastructureError(f"{zip_path}: SHA-256 mismatch; run `{DOWNLOAD_COMMAND}`")
    return zip_path


def write_infrastructure(
    out_dir: Path | str,
    area: str,
    chunks: Sequence[dict],
    counts: dict[str, int],
    landmarks: Sequence[dict],
    box: Box,
    world_sha256: str,
    source: dict,
) -> dict:
    """Write `infrastructure/<tile>.bin` chunks and `infrastructure/<area>.json` atomically."""
    out = Path(out_dir) / "infrastructure"
    out.mkdir(parents=True, exist_ok=True)
    written: set[str] = set()
    chunk_meta: list[dict] = []
    for chunk in chunks:
        name = f"{chunk['tile']}.bin"
        target = out / name
        part = out / f"{name}.{os.getpid()}.part"
        part.write_bytes(chunk["data"])
        os.replace(part, target)
        written.add(name)
        chunk_meta.append(
            {
                "file": f"infrastructure/{name}",
                "sha256": chunk["sha256"],
                "tile": chunk["tile"],
                "triangles": chunk["triangles"],
                "vertices": chunk["vertices"],
            }
        )
    ordered_landmarks = sorted(
        landmarks, key=lambda x: (x["kind"], x["name"], x["elevation_m"], x["local"])
    )
    block = {
        "area": area,
        "chunks": chunk_meta,
        "counts": {k: int(counts.get(k, 0)) for k in COUNT_KEYS},
        "format": FORMAT,
        "landmarks": ordered_landmarks,
        "lv95_box": {
            "e_max": float(box[1]),
            "e_min": float(box[0]),
            "n_max": float(box[3]),
            "n_min": float(box[2]),
        },
        "source": source,
        "world_sha256": world_sha256,
    }
    desc_path = out / f"{area}.json"
    desc_part = out / f"{area}.json.{os.getpid()}.part"
    desc_part.write_bytes(
        (json.dumps(block, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")
    )
    os.replace(desc_part, desc_path)
    for stale in out.iterdir():
        if stale.suffix == ".bin" and stale.name not in written or stale.suffix == ".part":
            stale.unlink()
    return block


def build_infrastructure(
    world: World,
    datasets: dict,
    lock: dict,
    infra_config: dict,
    raw_root: Path | str,
    out_dir: Path | str,
    *,
    dtm_sampler: DtmSampler | None = None,
    progress: Progress | None = None,
) -> dict:
    """Build single-area infrastructure from locked `swisstlm3d` and verify config hashes."""
    say = progress or (lambda _msg: None)
    raw_world = read_config_bytes(world.path)
    if parse_world(raw_world, world.path) != world:
        raise InfrastructureError(
            f"{world.path}: the world config changed while building infrastructure"
        )
    world_sha256 = hashlib.sha256(raw_world).hexdigest()

    area = configured_area(infra_config)
    settings = infra_config["areas"][area]
    problem = world_refusal(INFRASTRUCTURE_CONFIG_NAME, settings["computed_for"], world_sha256)
    if problem:
        raise InfrastructureError(f"area {area!r}: {problem}")
    if area not in world.areas:
        raise InfrastructureError(f"{world.path}: no area named {area!r}")
    fit = fit_problem(lock, datasets, world, area, DATASET)
    if fit:
        raise InfrastructureError(fit)
    shape = shape_problem(lock)
    if shape:
        raise InfrastructureError(shape)
    lock_entry = lock["datasets"][DATASET]
    inp = inputs_refusal(INFRASTRUCTURE_CONFIG_NAME, settings["computed_for"], DATASET, lock_entry)
    if inp:
        raise InfrastructureError(f"area {area!r}: {inp}")

    zip_path = _verify_raw_tlm(Path(raw_root), datasets, lock_entry)
    box = world.areas[area]
    say(f"reading swisstlm3d infrastructure for {area}")
    features = read_tlm_infrastructure(zip_path, box)
    chunks, counts, landmarks = build_infrastructure_chunks(
        features, box, world, dtm_sampler=dtm_sampler
    )

    expected = settings["expected_sha256"]
    if expected is not None:
        actual_map = {c["tile"]: c["sha256"] for c in chunks}
        if actual_map != expected:
            raise InfrastructureError(
                f"area {area!r}: built infrastructure chunks {actual_map} do not match "
                f"{INFRASTRUCTURE_CONFIG_NAME} expected_sha256 {expected}"
            )
    source = _tlm_source(datasets, lock_entry)
    block = write_infrastructure(
        out_dir, area, chunks, counts, landmarks, box, world_sha256, source
    )
    say(
        f"infrastructure {area}: {len(chunks)} chunks, "
        f"{sum(c['triangles'] for c in chunks)} triangles, {len(landmarks)} landmarks"
    )
    return block


def _check_landmark_list(landmarks: object, desc_path: Path) -> None:
    if not isinstance(landmarks, list):
        raise InfrastructureError(
            f"{desc_path}: landmarks must be a list; run `{INFRASTRUCTURE_COMMAND}`"
        )
    for item in landmarks:
        if not isinstance(item, dict) or set(item) != LANDMARK_KEYS:
            raise InfrastructureError(
                f"{desc_path}: landmark keys must be {sorted(LANDMARK_KEYS)}; "
                f"run `{INFRASTRUCTURE_COMMAND}`"
            )
        if type(item["elevation_m"]) is not int:
            raise InfrastructureError(
                f"{desc_path}: landmark elevation_m must be int; run `{INFRASTRUCTURE_COMMAND}`"
            )
        if item["kind"] not in LANDMARK_KINDS:
            raise InfrastructureError(
                f"{desc_path}: invalid landmark kind {item['kind']!r}; "
                f"run `{INFRASTRUCTURE_COMMAND}`"
            )
        if not isinstance(item["name"], str) or not item["name"]:
            raise InfrastructureError(
                f"{desc_path}: landmark name must be a non-empty string; "
                f"run `{INFRASTRUCTURE_COMMAND}`"
            )
        loc = item["local"]
        if (
            not isinstance(loc, list)
            or len(loc) != 3
            or not all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in loc)
        ):
            raise InfrastructureError(
                f"{desc_path}: landmark local must be [x, y, z]; run `{INFRASTRUCTURE_COMMAND}`"
            )


def built_infrastructure_block(
    out_dir: Path | str,
    infra_config: dict,
    world: World,
    world_sha256: str,
    datasets: dict,
    lock: dict,
) -> dict | None:
    """Validate an already-built `infrastructure/<area>.json` and its chunk files, or return None."""
    area = configured_area(infra_config)
    out = Path(out_dir)
    desc_path = out / "infrastructure" / f"{area}.json"
    if not desc_path.is_file():
        return None
    settings = infra_config["areas"][area]
    problem = world_refusal(INFRASTRUCTURE_CONFIG_NAME, settings["computed_for"], world_sha256)
    if problem:
        raise InfrastructureError(f"area {area!r}: {problem}")
    if area not in world.areas:
        raise InfrastructureError(f"{desc_path}: area {area!r} is not in {world.path}")
    fit = fit_problem(lock, datasets, world, area, DATASET)
    if fit:
        raise InfrastructureError(fit)
    shape = shape_problem(lock)
    if shape:
        raise InfrastructureError(shape)
    lock_entry = lock["datasets"][DATASET]
    inp = inputs_refusal(INFRASTRUCTURE_CONFIG_NAME, settings["computed_for"], DATASET, lock_entry)
    if inp:
        raise InfrastructureError(f"area {area!r}: {inp}")
    try:
        block = json.loads(desc_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise InfrastructureError(
            f"{desc_path}: cannot read infrastructure description: {exc}; "
            f"run `{INFRASTRUCTURE_COMMAND}`"
        ) from exc
    if not isinstance(block, dict) or set(block) != BLOCK_KEYS:
        raise InfrastructureError(
            f"{desc_path}: keys must be {sorted(BLOCK_KEYS)}; run `{INFRASTRUCTURE_COMMAND}`"
        )
    if block["area"] != area:
        raise InfrastructureError(
            f"{desc_path}: area {block['area']!r} != {area!r}; run `{INFRASTRUCTURE_COMMAND}`"
        )
    if block["format"] != FORMAT:
        raise InfrastructureError(
            f"{desc_path}: format {block['format']!r} != {FORMAT!r}; run `{INFRASTRUCTURE_COMMAND}`"
        )
    if block["world_sha256"] != world_sha256:
        raise InfrastructureError(
            f"{desc_path}: world_sha256 {block['world_sha256']} != {world_sha256}; "
            f"run `{INFRASTRUCTURE_COMMAND}`"
        )
    box = world.areas[area]
    expected_box = {
        "e_min": float(box[0]),
        "e_max": float(box[1]),
        "n_min": float(box[2]),
        "n_max": float(box[3]),
    }
    if block["lv95_box"] != expected_box:
        raise InfrastructureError(
            f"{desc_path}: lv95_box differs from {world.path}; run `{INFRASTRUCTURE_COMMAND}`"
        )
    if block["source"] != _tlm_source(datasets, lock_entry):
        raise InfrastructureError(
            f"{desc_path}: source differs from datasets/lock; run `{INFRASTRUCTURE_COMMAND}`"
        )
    counts = block["counts"]
    if (
        not isinstance(counts, dict)
        or set(counts) != set(COUNT_KEYS)
        or not all(type(counts[k]) is int and counts[k] >= 0 for k in COUNT_KEYS)
    ):
        raise InfrastructureError(f"{desc_path}: invalid counts; run `{INFRASTRUCTURE_COMMAND}`")
    _check_landmark_list(block["landmarks"], desc_path)

    chunks = block["chunks"]
    if not isinstance(chunks, list):
        raise InfrastructureError(
            f"{desc_path}: chunks must be a list; run `{INFRASTRUCTURE_COMMAND}`"
        )
    seen_tiles: set[str] = set()
    actual_map: dict[str, str] = {}
    for entry in chunks:
        if not isinstance(entry, dict) or set(entry) != CHUNK_KEYS:
            raise InfrastructureError(
                f"{desc_path}: chunk keys must be {sorted(CHUNK_KEYS)}; "
                f"run `{INFRASTRUCTURE_COMMAND}`"
            )
        tile = entry["tile"]
        if not isinstance(tile, str) or not TILE_ID.fullmatch(tile) or tile in seen_tiles:
            raise InfrastructureError(
                f"{desc_path}: invalid or duplicate chunk tile {tile!r}; "
                f"run `{INFRASTRUCTURE_COMMAND}`"
            )
        seen_tiles.add(tile)
        rel = entry["file"]
        if rel != f"infrastructure/{tile}.bin":
            raise InfrastructureError(
                f"{desc_path}: unexpected chunk path {rel!r}; run `{INFRASTRUCTURE_COMMAND}`"
            )
        chunk_path = out / rel
        if not chunk_path.is_file():
            raise InfrastructureError(
                f"{chunk_path}: missing infrastructure chunk; run `{INFRASTRUCTURE_COMMAND}`"
            )
        raw = chunk_path.read_bytes()
        expected_bytes = entry["vertices"] * VERTEX_BYTES + entry["triangles"] * TRIANGLE_BYTES
        if len(raw) != expected_bytes:
            raise InfrastructureError(
                f"{chunk_path}: size {len(raw)} != {expected_bytes}; run `{INFRASTRUCTURE_COMMAND}`"
            )
        digest = hashlib.sha256(raw).hexdigest()
        if digest != entry["sha256"]:
            raise InfrastructureError(
                f"{chunk_path}: sha256 {digest} != {entry['sha256']}; "
                f"run `{INFRASTRUCTURE_COMMAND}`"
            )
        actual_map[tile] = digest

    expected_sha = infra_config["areas"][area]["expected_sha256"]
    if expected_sha is not None and actual_map != expected_sha:
        raise InfrastructureError(
            f"{desc_path}: chunks {actual_map} do not match {INFRASTRUCTURE_CONFIG_NAME} "
            f"{expected_sha}; run `{INFRASTRUCTURE_COMMAND}`"
        )
    return block


_ = (entry_sha256, shape_problem)
