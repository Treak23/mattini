"""Aerial cableway, ski-lift, power-line, and utility-mast mesh extraction."""

from __future__ import annotations

import math

import numpy as np

from mattini.infrastructure import (
    LEITUNG,
    MAT_STEEL,
    UEBRIGE_BAHN,
    VERSORGUNGSBAUTE_PKT,
    DtmSampler,
    Point3D,
    clean_polyline,
    empty_counts,
    extrude_profile_polyline,
    horizontal_left_normals,
    make_box,
    make_vertical_prism,
)
from mattini.world import World

CABLEWAY_CABLE_RGBA = (88, 94, 100, MAT_STEEL)
CABLEWAY_PYLON_RGBA = (126, 130, 136, MAT_STEEL)
POWER_CABLE_RGBA = (92, 98, 104, MAT_STEEL)
POWER_PYLON_RGBA = (118, 122, 128, MAT_STEEL)
MAST_RGBA = (138, 142, 148, MAT_STEEL)

CABLEWAY_UNDERGROUND_LIFT = 7
CABLEWAY_SKILIFT = 5
CABLEWAY_SINGLE = frozenset({3, 4})  # Transportseil, Foerderband
SUB_DTM_CLEARANCE_M = 1.0
PYLON_MIN_CLEARANCE_M = 1.2

CABLE_PROFILE = ((-0.055, -0.055), (0.055, -0.055), (0.0, 0.055))
POWER_CABLE_PROFILE = ((-0.045, -0.045), (0.045, -0.045), (0.0, 0.045))


def _above_dtm_runs(
    pts: list[Point3D], sampler: DtmSampler
) -> tuple[list[list[Point3D]], set[int]]:
    """Split polyline into contiguous above-ground runs where `H_tlm >= H_dtm - 1.0 m`."""
    dtm_vals = [sampler(e, n) for e, n, _ in pts]
    point_ok = [
        True if dtm is None else (pt[2] >= dtm - SUB_DTM_CLEARANCE_M)
        for pt, dtm in zip(pts, dtm_vals, strict=True)
    ]
    runs: list[list[Point3D]] = []
    active_vertices: set[int] = set()
    current: list[Point3D] = []
    for i in range(len(pts) - 1):
        if point_ok[i] and point_ok[i + 1]:
            if not current:
                current.append(pts[i])
            current.append(pts[i + 1])
            active_vertices.add(i)
            active_vertices.add(i + 1)
        else:
            if len(current) >= 2:
                runs.append(current)
            current = []
    if len(current) >= 2:
        runs.append(current)
    return runs, active_vertices


def _emit_pylon(
    e: float,
    n: float,
    h: float,
    nx: float,
    ny: float,
    *,
    crossarm_half_w: float,
    r_bot: float,
    r_top: float,
    top_extend: float,
    rgba_pylon: tuple[int, int, int, int],
    sampler: DtmSampler,
    world: World,
    solids: list[tuple[np.ndarray, np.ndarray]],
) -> None:
    dtm = sampler(e, n)
    if dtm is not None and h <= dtm + PYLON_MIN_CLEARANCE_M:
        return
    z_bot = (dtm - 0.5) if dtm is not None else (h - 12.0)
    z_top = h + top_extend
    angle = math.atan2(ny, nx)
    tower = make_vertical_prism(
        e,
        n,
        z_bot,
        z_top,
        r_bot,
        r_top,
        4,
        world,
        rgba_pylon,
        angle_offset_rad=angle + math.pi * 0.25,
    )
    if tower is not None:
        solids.append(tower)
    if crossarm_half_w > 0.0:
        arm = make_box(
            e,
            n,
            h - 0.16,
            h + 0.14,
            crossarm_half_w,
            0.16,
            world,
            rgba_pylon,
            angle_rad=angle,
        )
        if arm is not None:
            solids.append(arm)


def extract_cableways(
    features_by_layer: dict[str, list[dict]],
    world: World,
    sampler: DtmSampler,
) -> tuple[list[tuple[np.ndarray, np.ndarray]], dict[str, int], list[dict]]:
    """Extract aerial cableways, power lines, and antenna masts for one tile."""
    solids: list[tuple[np.ndarray, np.ndarray]] = []
    counts = empty_counts()

    for feat in features_by_layer.get(UEBRIGE_BAHN, ()):
        obj = feat["attributes"].get("OBJEKTART")
        if obj == CABLEWAY_UNDERGROUND_LIFT:
            continue
        if obj in CABLEWAY_SINGLE:
            cable_offsets: tuple[float, ...] = (0.0,)
            arm_half_w = 0.6
        elif obj == CABLEWAY_SKILIFT:
            cable_offsets = (-0.9, 0.9)
            arm_half_w = 1.15
        else:
            cable_offsets = (-1.4, 1.4)
            arm_half_w = 1.65

        emitted = False
        for raw_part in feat["geom"]:
            pts = clean_polyline(raw_part)
            if len(pts) < 2:
                continue
            runs, active_idx = _above_dtm_runs(pts, sampler)
            if not runs:
                continue
            emitted = True
            for run in runs:
                for off in cable_offsets:
                    cable = extrude_profile_polyline(
                        run, CABLE_PROFILE, world, CABLEWAY_CABLE_RGBA, offset_m=off
                    )
                    if cable is not None:
                        solids.append(cable)
            normals = horizontal_left_normals(pts)
            for idx in range(1, len(pts) - 1):
                if idx not in active_idx:
                    continue
                e, n, h = pts[idx]
                nx, ny = normals[idx]
                _emit_pylon(
                    e,
                    n,
                    h,
                    nx,
                    ny,
                    crossarm_half_w=arm_half_w,
                    r_bot=0.72,
                    r_top=0.28,
                    top_extend=0.45,
                    rgba_pylon=CABLEWAY_PYLON_RGBA,
                    sampler=sampler,
                    world=world,
                    solids=solids,
                )
        if emitted:
            counts["cableways"] += 1

    for feat in features_by_layer.get(LEITUNG, ()):
        emitted = False
        for raw_part in feat["geom"]:
            pts = clean_polyline(raw_part)
            if len(pts) < 2:
                continue
            emitted = True
            for off in (-1.2, 0.0, 1.2):
                cable = extrude_profile_polyline(
                    pts, POWER_CABLE_PROFILE, world, POWER_CABLE_RGBA, offset_m=off
                )
                if cable is not None:
                    solids.append(cable)
            normals = horizontal_left_normals(pts)
            for (e, n, h), (nx, ny) in zip(pts, normals, strict=True):
                _emit_pylon(
                    e,
                    n,
                    h,
                    nx,
                    ny,
                    crossarm_half_w=1.50,
                    r_bot=0.85,
                    r_top=0.32,
                    top_extend=1.00,
                    rgba_pylon=POWER_PYLON_RGBA,
                    sampler=sampler,
                    world=world,
                    solids=solids,
                )
        if emitted:
            counts["power_lines"] += 1

    for feat in features_by_layer.get(VERSORGUNGSBAUTE_PKT, ()):
        e, n, h = feat["geom"]
        dtm = sampler(e, n)
        z_bot = (dtm - 0.5) if dtm is not None else (h - 15.0)
        z_top = max(h, (dtm + 5.0) if dtm is not None else h)
        mast = make_vertical_prism(
            e, n, z_bot, z_top, 0.45, 0.14, 4, world, MAST_RGBA, angle_offset_rad=math.pi * 0.25
        )
        if mast is not None:
            solids.append(mast)
            counts["power_lines"] += 1

    return solids, counts, []
