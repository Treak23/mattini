"""Snow-fence, embankment, dry-stone wall, retaining wall, and dam mesh extraction."""

from __future__ import annotations

import numpy as np

from mattini.infrastructure import (
    MAT_MINERAL,
    MAT_STEEL,
    MAUER,
    STAUBAUTE,
    VERBAUUNG,
    DtmSampler,
    clean_polyline,
    empty_counts,
    extrude_polygon_solid,
    extrude_profile_polyline,
    extrude_variable_wall_polyline,
    make_vertical_prism,
)
from mattini.world import World

SNOW_FENCE_RAIL_RGBA = (120, 124, 128, MAT_STEEL)
SNOW_FENCE_POST_RGBA = (108, 112, 118, MAT_STEEL)
EMBANKMENT_RGBA = (128, 124, 118, MAT_MINERAL)
DRYWALL_RGBA = (138, 130, 118, MAT_MINERAL)
MASONRY_WALL_RGBA = (144, 138, 130, MAT_MINERAL)
DAM_CONCRETE_RGBA = (156, 154, 148, MAT_MINERAL)
DAM_EARTH_RGBA = (134, 128, 118, MAT_MINERAL)

VERBAUUNG_EMBANKMENT = 0
VERBAUUNG_SNOW_FENCE = 1
VERBAUUNG_DRYWALL = 3
STAUBAUTE_CONCRETE = frozenset({0, 2, 3})

RAIL_SLAT_PROFILE = ((-0.09, -0.18), (0.09, -0.18), (0.0, 0.02))


def _snow_fence_part(
    pts: list[tuple[float, float, float]],
    world: World,
    sampler: DtmSampler,
    solids: list[tuple[np.ndarray, np.ndarray]],
) -> bool:
    top_hs: list[float] = []
    mid_hs: list[float] = []
    bot_hs: list[float] = []
    for e, n, h in pts:
        dtm = sampler(e, n)
        if dtm is None:
            th = h
            bh = h - 3.5
        elif h < dtm + 0.3:
            th = dtm + 2.5
            bh = dtm - 0.2
        else:
            th = h
            bh = max(dtm - 0.2, h - 7.0)
        top_hs.append(th)
        bot_hs.append(bh)
        mid_hs.append(bh + 0.55 * (th - bh))

    emitted = False
    for z_list in (top_hs, mid_hs):
        rail = extrude_profile_polyline(
            pts,
            RAIL_SLAT_PROFILE,
            world,
            SNOW_FENCE_RAIL_RGBA,
            station_z_overrides=z_list,
        )
        if rail is not None:
            solids.append(rail)
            emitted = True

    for (e, n, _), th, bh in zip(pts, top_hs, bot_hs, strict=True):
        post = make_vertical_prism(e, n, bh, th + 0.05, 0.14, 0.11, 3, world, SNOW_FENCE_POST_RGBA)
        if post is not None:
            solids.append(post)
            emitted = True
    return emitted


def _wall_part(
    pts: list[tuple[float, float, float]],
    *,
    half_width_m: float,
    min_above_dtm: float,
    default_height: float,
    foot_below_m: float,
    rgba: tuple[int, int, int, int],
    world: World,
    sampler: DtmSampler,
    solids: list[tuple[np.ndarray, np.ndarray]],
) -> bool:
    top_hs: list[float] = []
    bot_hs: list[float] = []
    for e, n, h in pts:
        dtm = sampler(e, n)
        if dtm is None:
            top_hs.append(h + 0.4)
            bot_hs.append(h - default_height)
        else:
            top_hs.append(max(h, dtm + min_above_dtm))
            bot_hs.append(min(h, dtm) - foot_below_m)
    wall = extrude_variable_wall_polyline(pts, half_width_m, top_hs, bot_hs, world, rgba)
    if wall is not None:
        solids.append(wall)
        return True
    return False


def extract_barriers(
    features_by_layer: dict[str, list[dict]],
    world: World,
    sampler: DtmSampler,
) -> tuple[list[tuple[np.ndarray, np.ndarray]], dict[str, int], list[dict]]:
    """Extract snow fences, embankments, masonry/dry-stone walls, and dams for one tile."""
    solids: list[tuple[np.ndarray, np.ndarray]] = []
    counts = empty_counts()

    for feat in features_by_layer.get(VERBAUUNG, ()):
        obj = feat["attributes"].get("OBJEKTART")
        emitted = False
        for raw_part in feat["geom"]:
            pts = clean_polyline(raw_part)
            if len(pts) < 2:
                continue
            if obj == VERBAUUNG_SNOW_FENCE:
                emitted |= _snow_fence_part(pts, world, sampler, solids)
            elif obj == VERBAUUNG_EMBANKMENT:
                emitted |= _wall_part(
                    pts,
                    half_width_m=0.55,
                    min_above_dtm=0.60,
                    default_height=1.50,
                    foot_below_m=0.50,
                    rgba=EMBANKMENT_RGBA,
                    world=world,
                    sampler=sampler,
                    solids=solids,
                )
            elif obj == VERBAUUNG_DRYWALL:
                emitted |= _wall_part(
                    pts,
                    half_width_m=0.32,
                    min_above_dtm=1.00,
                    default_height=1.10,
                    foot_below_m=0.30,
                    rgba=DRYWALL_RGBA,
                    world=world,
                    sampler=sampler,
                    solids=solids,
                )
        if emitted:
            counts["barriers"] += 1

    for feat in features_by_layer.get(MAUER, ()):
        emitted = False
        for raw_part in feat["geom"]:
            pts = clean_polyline(raw_part)
            if len(pts) < 2:
                continue
            emitted |= _wall_part(
                pts,
                half_width_m=0.35,
                min_above_dtm=1.10,
                default_height=1.40,
                foot_below_m=0.40,
                rgba=MASONRY_WALL_RGBA,
                world=world,
                sampler=sampler,
                solids=solids,
            )
        if emitted:
            counts["barriers"] += 1

    for feat in features_by_layer.get(STAUBAUTE, ()):
        obj = feat["attributes"].get("OBJEKTART")
        rgba = DAM_CONCRETE_RGBA if obj in STAUBAUTE_CONCRETE else DAM_EARTH_RGBA
        emitted = False
        for poly in feat["geom"]:
            outer = poly[0]
            top_hs: list[float] = []
            bot_hs: list[float] = []
            for e, n, h in outer:
                dtm = sampler(e, n)
                top_hs.append(h + 0.55)
                bot_hs.append((min(h, dtm) - 1.50) if dtm is not None else (h - 2.00))
            dam = extrude_polygon_solid(outer, top_hs, bot_hs, world, rgba)
            if dam is not None:
                solids.append(dam)
                emitted = True
        if emitted:
            counts["dams"] += 1

    return solids, counts, []
