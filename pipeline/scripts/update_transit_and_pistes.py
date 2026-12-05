"""Fast incremental updater for `manifest.json` transit splines, `pistes/r_*.bin`, and `piste_markers.bin`.

Re-extracts corrected 4-class aerialways + rail routes from swissTLM3D, queries/loads cached
OpenStreetMap downhill pistes, drapes them onto existing `terrain/r_*_col.f32` collision grids,
and updates `games/air_zermatt/assets/generated/manifest.json` in place in a few seconds.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from mattini import osm_pistes, stylized, stylized_transit
from mattini.world import DEFAULT_PATH as WORLD_DEFAULT_PATH
from mattini.world import REPO, World, load_world

_MATTINI_MAIN_ROOT = Path("/home/reto/mattini")


def _default_path(rel: str) -> Path:
    local = REPO / rel
    if local.exists():
        return local
    fallback = _MATTINI_MAIN_ROOT / rel
    if fallback.exists():
        return fallback
    return local


def _infer_tiles_from_collision(sampler: osm_pistes.CollisionTerrainSampler) -> list[str]:
    tiles: list[str] = []
    for chunk in sampler._chunks.values():
        for de in range(osm_pistes.REGION_KM):
            for dn in range(osm_pistes.REGION_KM):
                e = (chunk.re_km + de + 0.5) * osm_pistes.TILE_M
                n = (chunk.rn_km + dn + 0.5) * osm_pistes.TILE_M
                if sampler.sample_en(e, n) is not None:
                    tiles.append(f"{chunk.re_km + de}-{chunk.rn_km + dn}")
    return sorted(set(tiles))


def update_generated_assets(
    *,
    generated_dir: Path,
    tlm_zip: Path | None,
    cache_path: Path,
    world_path: Path,
    source_root: Path | None = None,
    refresh_osm: bool = False,
    progress: osm_pistes.Progress | None = None,
) -> dict:
    """Update `manifest.json`, `pistes/r_*.bin`, and `piste_markers.bin` inside `generated_dir`."""
    say = progress or (lambda msg: print(msg, file=sys.stderr, flush=True))
    manifest_path = generated_dir / "manifest.json"
    if not manifest_path.is_file():
        raise stylized.StylizedError(f"{manifest_path}: manifest.json not found")

    manifest = json.loads(manifest_path.read_bytes().decode("utf-8"))
    world: World = load_world(world_path)

    say(f"update: loading collision terrain from {generated_dir / 'terrain'}...")
    sampler = osm_pistes.CollisionTerrainSampler.from_manifest(
        generated_dir, manifest["terrain"]["chunks"], world
    )

    terrain_src = source_root / "terrain" if source_root is not None else None
    if terrain_src is not None and terrain_src.is_dir():
        selected_tiles = sorted(p.stem for p in terrain_src.glob("*.json"))
    else:
        selected_tiles = _infer_tiles_from_collision(sampler)
    if not selected_tiles:
        raise stylized.StylizedError("no selected terrain tiles found")

    say(f"update: extracting swissTLM3D transit routes across {len(selected_tiles)} tiles...")
    transit_block = stylized_transit.extract_transit_routes(tlm_zip, world, selected_tiles)

    say(f"update: loading OSM downhill pistes ({cache_path})...")
    overpass_data = osm_pistes.fetch_overpass_pistes(
        cache_path, force_refresh=refresh_osm, progress=say
    )
    pistes_block, piste_markers_block, has_pistes = osm_pistes.build_pistes_from_overpass(
        overpass_data, sampler, world, generated_dir, progress=say
    )

    manifest["transit"] = transit_block
    manifest["attribution"] = (
        osm_pistes.COMBINED_ATTRIBUTION if has_pistes else osm_pistes.SWISSTOPO_ATTRIBUTION
    )
    if has_pistes:
        manifest["pistes"] = pistes_block
        manifest["piste_markers"] = piste_markers_block
    else:
        manifest.pop("pistes", None)
        manifest.pop("piste_markers", None)

    stylized._replace(manifest_path, stylized._json_bytes(manifest))
    say(f"update: wrote updated {manifest_path}")
    return manifest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Update generated manifest.json transit splines, ski pistes, and pole markers."
    )
    parser.add_argument(
        "--generated-dir",
        type=Path,
        default=_default_path("games/air_zermatt/assets/generated"),
        help="Path to games/air_zermatt/assets/generated/",
    )
    parser.add_argument(
        "--tlm-zip",
        type=Path,
        default=_default_path(
            "data/raw/swisstlm3d/2026-02/swisstlm3d_2026-02_2056_5728.gdb.zip"
        ),
        help="Path to swisstlm3d .gdb.zip",
    )
    parser.add_argument(
        "--cache",
        type=Path,
        default=(
            REPO / "data/raw/osm_pistes/zermatt_downhill.json"
            if (REPO / "data").is_dir()
            else _MATTINI_MAIN_ROOT / "data/raw/osm_pistes/zermatt_downhill.json"
        ),
        help="Path to cached Overpass OSM downhill pistes JSON",
    )
    parser.add_argument(
        "--source-root",
        type=Path,
        default=_default_path("data/source"),
        help="Optional per-tile data/source root for selected tile list",
    )
    parser.add_argument(
        "--world",
        type=Path,
        default=WORLD_DEFAULT_PATH,
        help="Path to config/world.json",
    )
    parser.add_argument(
        "--refresh-osm",
        action="store_true",
        help="Re-query Overpass API even if cache file already exists",
    )
    args = parser.parse_args(argv)

    manifest = update_generated_assets(
        generated_dir=args.generated_dir,
        tlm_zip=args.tlm_zip,
        cache_path=args.cache,
        world_path=args.world,
        source_root=args.source_root if args.source_root.is_dir() else None,
        refresh_osm=args.refresh_osm,
    )
    transit = manifest["transit"]
    pistes = manifest.get("pistes", {})
    markers = manifest.get("piste_markers", {})
    print(
        json.dumps(
            {
                "attribution": manifest["attribution"],
                "transit_counts": {k: len(v) for k, v in transit.items()},
                "piste_chunks": len(pistes.get("chunks", [])),
                "piste_polylines": len(pistes.get("map_polylines", [])),
                "piste_markers": markers.get("count", 0),
            },
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
