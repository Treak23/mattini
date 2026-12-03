"""Summit crosses, heliport pad/H/beacons, station beacons, and landmark extraction."""

from __future__ import annotations

import math

import numpy as np

from mattini.infrastructure import (
    EINZELOBJEKT,
    GEBAEUDE_FOOTPRINT,
    HALTESTELLE,
    MAT_BEACON_GREEN,
    MAT_BEACON_WARM,
    MAT_MINERAL,
    MAT_STEEL,
    NAME_PKT,
    VERKEHRSAREAL,
    DtmSampler,
    empty_counts,
    extrude_polygon_solid,
    make_box,
    to_local_f32_point,
)
from mattini.world import World

CROSS_RGBA = (142, 146, 152, MAT_STEEL)
HELIPORT_PAD_RGBA = (142, 144, 146, MAT_MINERAL)
HELIPORT_H_RGBA = (238, 240, 242, MAT_MINERAL)
BEACON_WARM_RGBA = (255, 198, 120, MAT_BEACON_WARM)
BEACON_AMBER_RGBA = (255, 185, 50, MAT_BEACON_WARM)
BEACON_GREEN_RGBA = (40, 255, 110, MAT_BEACON_GREEN)

OBJEKTART_CROSS = 4
OBJEKTART_HELIPORT = 4
PEAK_OBJEKTART = frozenset({0, 1, 3, 4, 5, 7})
PASS_OBJEKTART = frozenset({8, 9})
STATION_OBJEKTART = frozenset({0, 4})


def extract_pois(
    features_by_layer: dict[str, list[dict]],
    world: World,
    sampler: DtmSampler,
) -> tuple[list[tuple[np.ndarray, np.ndarray]], dict[str, int], list[dict]]:
    """Extract summit crosses, heliports, station beacons, and landmarks for one tile."""
    solids: list[tuple[np.ndarray, np.ndarray]] = []
    counts = empty_counts()
    landmarks: list[dict] = []

    # 1. Summit crosses (TLM_EINZELOBJEKT OBJEKTART == 4)
    for feat in features_by_layer.get(EINZELOBJEKT, ()):
        if feat["attributes"].get("OBJEKTART") != OBJEKTART_CROSS:
            continue
        e, n, h = feat["geom"]
        dtm = sampler(e, n)
        base_h = (min(h, dtm) - 0.5) if dtm is not None else (h - 0.5)
        top_h = h + 3.0
        post = make_box(e, n, base_h, top_h, 0.09, 0.09, world, CROSS_RGBA)
        bar = make_box(e, n, h + 2.05, h + 2.23, 0.80, 0.08, world, CROSS_RGBA)
        if post is not None and bar is not None:
            solids.append(post)
            solids.append(bar)
            counts["crosses"] += 1

    # 2. Heliport pad + white H + green/amber perimeter beacons + heliport landmark
    for feat in features_by_layer.get(VERKEHRSAREAL, ()):
        if feat["attributes"].get("OBJEKTART") != OBJEKTART_HELIPORT:
            continue
        emitted = False
        all_outer: list[tuple[float, float, float]] = []
        for poly in feat["geom"]:
            outer = poly[0]
            all_outer.extend(outer)
            top_hs: list[float] = []
            bot_hs: list[float] = []
            for e, n, h in outer:
                dtm = sampler(e, n)
                top_hs.append(h)
                bot_hs.append((min(h, dtm) - 0.5) if dtm is not None else (h - 0.6))
            pad = extrude_polygon_solid(outer, top_hs, bot_hs, world, HELIPORT_PAD_RGBA)
            if pad is not None:
                solids.append(pad)
                emitted = True
            # Perimeter beacons around outer ring (avoid duplicate closing vertex)
            ring_pts = outer[:-1] if len(outer) > 1 and outer[0] == outer[-1] else outer
            for idx, (ve, vn, vh) in enumerate(ring_pts):
                rgba = BEACON_AMBER_RGBA if idx % 3 == 0 else BEACON_GREEN_RGBA
                beacon = make_box(ve, vn, vh, vh + 0.45, 0.18, 0.18, world, rgba)
                if beacon is not None:
                    solids.append(beacon)
        if not emitted or not all_outer:
            continue
        counts["heliports"] += 1
        ce = (min(p[0] for p in all_outer) + max(p[0] for p in all_outer)) * 0.5
        cn = (min(p[1] for p in all_outer) + max(p[1] for p in all_outer)) * 0.5
        mean_h = sum(p[2] for p in all_outer) / len(all_outer)
        # White 'H' marking centred on pad
        for bar_box in (
            make_box(ce - 1.6, cn, mean_h + 0.02, mean_h + 0.08, 0.40, 3.0, world, HELIPORT_H_RGBA),
            make_box(ce + 1.6, cn, mean_h + 0.02, mean_h + 0.08, 0.40, 3.0, world, HELIPORT_H_RGBA),
            make_box(ce, cn, mean_h + 0.02, mean_h + 0.08, 1.20, 0.40, world, HELIPORT_H_RGBA),
        ):
            if bar_box is not None:
                solids.append(bar_box)
        raw_name = feat["attributes"].get("NAME")
        name = raw_name.strip() if isinstance(raw_name, str) and raw_name.strip() else "Heliport"
        if "heliport" not in name.lower():
            name = f"Heliport {name}"
        landmarks.append(
            {
                "elevation_m": round(mean_h),
                "kind": "heliport",
                "local": to_local_f32_point((ce, cn, mean_h + 0.5), world),
                "name": name,
            }
        )

    # 3. Stations (TLM_HALTESTELLE OBJEKTART in {0, 4}) -> warm beacon + station landmark
    for feat in features_by_layer.get(HALTESTELLE, ()):
        if feat["attributes"].get("OBJEKTART") not in STATION_OBJEKTART:
            continue
        e, n, h = feat["geom"]
        dtm = sampler(e, n)
        if dtm is not None and h <= dtm + 2.0:
            z_bot = dtm + 2.0
        else:
            z_bot = h - 0.4
        z_top = z_bot + 1.1
        beacon = make_box(e, n, z_bot, z_top, 0.35, 0.35, world, BEACON_WARM_RGBA)
        if beacon is not None:
            solids.append(beacon)
        counts["stations"] += 1
        raw_name = feat["attributes"].get("NAME")
        if isinstance(raw_name, str) and raw_name.strip():
            landmarks.append(
                {
                    "elevation_m": round(h),
                    "kind": "station",
                    "local": to_local_f32_point((e, n, z_top), world),
                    "name": raw_name.strip(),
                }
            )

    # 4. Peak and pass landmarks (TLM_NAME_PKT)
    for feat in features_by_layer.get(NAME_PKT, ()):
        attrs = feat["attributes"]
        obj = attrs.get("OBJEKTART")
        if obj in PEAK_OBJEKTART:
            kind = "peak"
        elif obj in PASS_OBJEKTART:
            kind = "pass"
        else:
            continue
        raw_name = attrs.get("NAME")
        if not isinstance(raw_name, str) or not raw_name.strip():
            continue
        e, n, h = feat["geom"]
        hoehe = attrs.get("HOEHE")
        elev = (
            round(float(hoehe))
            if isinstance(hoehe, (int, float)) and math.isfinite(float(hoehe))
            else round(h)
        )
        landmarks.append(
            {
                "elevation_m": elev,
                "kind": kind,
                "local": to_local_f32_point((e, n, h), world),
                "name": raw_name.strip(),
            }
        )

    # 5. Mountain hut landmarks (TLM_GEBAEUDE_FOOTPRINT)
    for feat in features_by_layer.get(GEBAEUDE_FOOTPRINT, ()):
        raw_name = feat["attributes"].get("NAME")
        if not isinstance(raw_name, str) or not raw_name.strip():
            continue
        pts = [pt for poly in feat["geom"] for ring in poly for pt in ring]
        if not pts:
            continue
        ce = (min(p[0] for p in pts) + max(p[0] for p in pts)) * 0.5
        cn = (min(p[1] for p in pts) + max(p[1] for p in pts)) * 0.5
        mean_h = sum(p[2] for p in pts) / len(pts)
        landmarks.append(
            {
                "elevation_m": round(mean_h),
                "kind": "hut",
                "local": to_local_f32_point((ce, cn, mean_h), world),
                "name": raw_name.strip(),
            }
        )

    return solids, counts, landmarks
