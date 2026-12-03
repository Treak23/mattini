"""Railway track, cog-rack, catenary, avalanche gallery, and platform mesh extraction."""

from __future__ import annotations

import math

import numpy as np

from mattini.infrastructure import (
    EISENBAHN,
    MAT_MINERAL,
    MAT_STEEL,
    VERKEHRSBAUTE_PLY,
    DtmSampler,
    Point3D,
    clean_polyline,
    empty_counts,
    extrude_polygon_solid,
    extrude_profile_polyline,
    extrude_variable_wall_polyline,
    horizontal_left_normals,
    make_box,
)
from mattini.world import World

# Colours (sRGB + material byte)
BALLAST_RGBA = (102, 96, 88, MAT_MINERAL)
RAIL_RGBA = (132, 136, 142, MAT_STEEL)
RACK_RGBA = (114, 118, 124, MAT_STEEL)
WIRE_RGBA = (96, 102, 108, MAT_STEEL)
MAST_RGBA = (124, 128, 134, MAT_STEEL)
GALLERY_ROOF_RGBA = (164, 162, 156, MAT_MINERAL)
GALLERY_WALL_RGBA = (150, 148, 142, MAT_MINERAL)
PLATFORM_RGBA = (168, 166, 160, MAT_MINERAL)

# Coded domain constants (swisstlm3d 2026-02 GDB_Items: TLM_BOOLEAN_CD -> 2 = Wahr)
TLM_TRUE = 2
KUNSTBAUTE_OPEN = frozenset({100, 200})
KUNSTBAUTE_BRIDGE = 200
KUNSTBAUTE_GALLERY = 400
PERRON_OBJEKTART = 4

# ASSUMED placeholder geometry dimensions (metres) along measured swissTLM3D track centrelines.
GAUGE_HALF_M = 0.50  # 1.0 m metre-gauge (MGB & GGB)
DUAL_TRACK_HALF_M = 1.75
CATENARY_SPACING_M = 38.0
GALLERY_PILLAR_SPACING_M = 12.0
CATENARY_WIRE_Z_M = 5.20
GGB_TWIN_WIRE_MIN_H_M = 1610.0

RAIL_PROFILE = ((-0.055, 0.20), (0.055, 0.20), (0.0, 0.36))
RACK_PROFILE = ((-0.075, 0.20), (0.075, 0.20), (0.0, 0.35))
WIRE_PROFILE = ((-0.04, 5.16), (0.04, 5.16), (0.0, 5.24))


def _sample_stations_along_polyline(
    pts: list[Point3D], spacing_m: float, min_total_len_m: float
) -> list[tuple[float, float, float, float, float]]:
    """Return `(e, n, h, nx, ny)` samples along `pts` every `spacing_m`."""
    seg_lens = [
        math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][1] - pts[i][1])
        for i in range(len(pts) - 1)
    ]
    total_len = sum(seg_lens)
    if total_len < min_total_len_m:
        return []
    first = min(spacing_m * 0.5, total_len * 0.5)
    targets: list[float] = []
    s = first
    while s <= total_len - 1.0:
        targets.append(s)
        s += spacing_m
    if not targets:
        targets.append(total_len * 0.5)

    out: list[tuple[float, float, float, float, float]] = []
    cum = 0.0
    seg_idx = 0
    for target in targets:
        while seg_idx < len(seg_lens) - 1 and cum + seg_lens[seg_idx] < target:
            cum += seg_lens[seg_idx]
            seg_idx += 1
        slen = seg_lens[seg_idx]
        t = (target - cum) / slen if slen > 0 else 0.0
        p0 = pts[seg_idx]
        p1 = pts[seg_idx + 1]
        e = p0[0] + t * (p1[0] - p0[0])
        n = p0[1] + t * (p1[1] - p0[1])
        h = p0[2] + t * (p1[2] - p0[2])
        nx = -(p1[1] - p0[1]) / slen
        ny = (p1[0] - p0[0]) / slen
        out.append((e, n, h, nx, ny))
    return out


def _track_ground_height(e: float, n: float, h: float, sampler: DtmSampler) -> float:
    dtm = sampler(e, n)
    if dtm is None:
        return h - 0.25
    return max(min(h, dtm) - 0.25, h - 4.0)


def _emit_track_part(
    pts: list[Point3D],
    *,
    is_bridge: bool,
    is_dual: bool,
    is_cog: bool,
    has_catenary: bool,
    twin_wire: bool,
    world: World,
    sampler: DtmSampler,
    solids: list[tuple[np.ndarray, np.ndarray]],
) -> None:
    # Ballast bed (single shared prism)
    ballast_half_w = 2.95 if is_dual else 1.20
    top_hs = [pt[2] + (0.24 if is_bridge else 0.22) for pt in pts]
    if is_bridge:
        bot_hs = [pt[2] - 0.04 for pt in pts]
    else:
        bot_hs = [_track_ground_height(pt[0], pt[1], pt[2], sampler) for pt in pts]
    ballast = extrude_variable_wall_polyline(
        pts, ballast_half_w, top_hs, bot_hs, world, BALLAST_RGBA
    )
    if ballast is not None:
        solids.append(ballast)

    track_offsets = (-DUAL_TRACK_HALF_M, DUAL_TRACK_HALF_M) if is_dual else (0.0,)
    for t_off in track_offsets:
        for r_off in (t_off - GAUGE_HALF_M, t_off + GAUGE_HALF_M):
            rail = extrude_profile_polyline(pts, RAIL_PROFILE, world, RAIL_RGBA, offset_m=r_off)
            if rail is not None:
                solids.append(rail)
        if is_cog:
            rack = extrude_profile_polyline(pts, RACK_PROFILE, world, RACK_RGBA, offset_m=t_off)
            if rack is not None:
                solids.append(rack)
        if has_catenary:
            wire_offsets = (t_off - 0.45, t_off + 0.45) if twin_wire else (t_off,)
            for w_off in wire_offsets:
                wire = extrude_profile_polyline(pts, WIRE_PROFILE, world, WIRE_RGBA, offset_m=w_off)
                if wire is not None:
                    solids.append(wire)

    if has_catenary:
        mast_offset = 3.45 if is_dual else 1.80
        arm_span_reach = 2.30 if is_dual else 0.60
        for e, n, h, nx, ny in _sample_stations_along_polyline(pts, CATENARY_SPACING_M, 12.0):
            angle = math.atan2(ny, nx)
            mast_e = e + nx * mast_offset
            mast_n = n + ny * mast_offset
            dtm = sampler(mast_e, mast_n)
            z_bot = (min(h, dtm) - 0.30) if (dtm is not None and not is_bridge) else (h - 0.30)
            mast = make_box(
                mast_e,
                mast_n,
                z_bot,
                h + 5.65,
                0.11,
                0.11,
                world,
                MAST_RGBA,
                angle_rad=angle,
            )
            if mast is not None:
                solids.append(mast)
            arm_mid_off = (mast_offset - arm_span_reach) * 0.5
            arm_half_len = (mast_offset + arm_span_reach) * 0.5
            arm = make_box(
                e + nx * arm_mid_off,
                n + ny * arm_mid_off,
                h + 5.24,
                h + 5.38,
                arm_half_len,
                0.07,
                world,
                MAST_RGBA,
                angle_rad=angle,
            )
            if arm is not None:
                solids.append(arm)


def _emit_gallery_part(
    pts: list[Point3D],
    *,
    is_dual: bool,
    is_cog: bool,
    world: World,
    sampler: DtmSampler,
    solids: list[tuple[np.ndarray, np.ndarray]],
) -> None:
    # Rails and ballast inside gallery
    _emit_track_part(
        pts,
        is_bridge=False,
        is_dual=is_dual,
        is_cog=is_cog,
        has_catenary=False,
        twin_wire=False,
        world=world,
        sampler=sampler,
        solids=solids,
    )
    roof_half_w = 4.30 if is_dual else 2.60
    wall_offset = 4.00 if is_dual else 2.30
    roof = extrude_profile_polyline(
        pts,
        (
            (-roof_half_w, 6.00),
            (roof_half_w, 6.00),
            (roof_half_w, 5.30),
            (-roof_half_w, 5.30),
        ),
        world,
        GALLERY_ROOF_RGBA,
    )
    if roof is not None:
        solids.append(roof)

    # Uphill/left retaining wall
    normals = horizontal_left_normals(pts)
    wall_pts = [
        (e - nx * wall_offset, n - ny * wall_offset, h)
        for (e, n, h), (nx, ny) in zip(pts, normals, strict=True)
    ]
    top_hs = [pt[2] + 5.30 for pt in pts]
    bot_hs = [_track_ground_height(pt[0], pt[1], pt[2], sampler) for pt in wall_pts]
    wall = extrude_variable_wall_polyline(wall_pts, 0.30, top_hs, bot_hs, world, GALLERY_WALL_RGBA)
    if wall is not None:
        solids.append(wall)

    # Downhill/right concrete pillars every ~12 m
    for e, n, h, nx, ny in _sample_stations_along_polyline(pts, GALLERY_PILLAR_SPACING_M, 4.0):
        pe = e + nx * wall_offset
        pn = n + ny * wall_offset
        z_bot = _track_ground_height(pe, pn, h, sampler)
        pillar = make_box(
            pe,
            pn,
            z_bot,
            h + 5.30,
            0.28,
            0.28,
            world,
            GALLERY_WALL_RGBA,
            angle_rad=math.atan2(ny, nx),
        )
        if pillar is not None:
            solids.append(pillar)


def extract_railways(
    features_by_layer: dict[str, list[dict]],
    world: World,
    sampler: DtmSampler,
) -> tuple[list[tuple[np.ndarray, np.ndarray]], dict[str, int], list[dict]]:
    """Extract railway tracks, galleries, and station platforms for one tile."""
    solids: list[tuple[np.ndarray, np.ndarray]] = []
    counts = empty_counts()

    for feat in features_by_layer.get(EISENBAHN, ()):
        attrs = feat["attributes"]
        kb = attrs.get("KUNSTBAUTE")
        is_dual = attrs.get("ANZAHL_SPUREN") == 2
        is_cog = attrs.get("ZAHNRADBAHN") == TLM_TRUE
        is_funicular = attrs.get("STANDSEILBAHN") == TLM_TRUE

        if kb in KUNSTBAUTE_OPEN:
            emitted = False
            for raw_part in feat["geom"]:
                pts = clean_polyline(raw_part)
                if len(pts) < 2:
                    continue
                mean_h = sum(p[2] for p in pts) / len(pts)
                twin_wire = is_cog and mean_h > GGB_TWIN_WIRE_MIN_H_M
                _emit_track_part(
                    pts,
                    is_bridge=(kb == KUNSTBAUTE_BRIDGE),
                    is_dual=is_dual,
                    is_cog=is_cog,
                    has_catenary=not is_funicular,
                    twin_wire=twin_wire,
                    world=world,
                    sampler=sampler,
                    solids=solids,
                )
                emitted = True
            if emitted:
                counts["railways"] += 1
        elif kb == KUNSTBAUTE_GALLERY:
            emitted = False
            for raw_part in feat["geom"]:
                pts = clean_polyline(raw_part)
                if len(pts) < 2:
                    continue
                _emit_gallery_part(
                    pts,
                    is_dual=is_dual,
                    is_cog=is_cog,
                    world=world,
                    sampler=sampler,
                    solids=solids,
                )
                emitted = True
            if emitted:
                counts["galleries"] += 1

    for feat in features_by_layer.get(VERKEHRSBAUTE_PLY, ()):
        if feat["attributes"].get("OBJEKTART") != PERRON_OBJEKTART:
            continue
        emitted = False
        for poly in feat["geom"]:
            outer = poly[0]
            top_hs: list[float] = []
            bot_hs: list[float] = []
            for e, n, h in outer:
                dtm = sampler(e, n)
                if dtm is None:
                    top_hs.append(h + 0.35)
                    bot_hs.append(h - 0.30)
                else:
                    top_hs.append(max(h, dtm) + 0.35)
                    bot_hs.append(min(h, dtm) - 0.30)
            plat = extrude_polygon_solid(outer, top_hs, bot_hs, world, PLATFORM_RGBA)
            if plat is not None:
                solids.append(plat)
                emitted = True
        if emitted:
            counts["platforms"] += 1

    return solids, counts, []
