"""Municipality manifest builder: transforms derive outputs into game manifest blocks.

Bridges `municipality_derived.json` and the 10 derived subsystem descriptions
to the strict schemas checked by the Godot readers in `game/scripts/`.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

from mattini.datasets import load_datasets
from mattini.download import DATASET, PHOTO, SENTINEL, SURFACE
from mattini.lock import entries_sha256, entry_sha256, load_lock
from mattini.sky import built_sky_block, load_sky_config
from mattini.world import REPO, World

DERIVED_SUMMARY_FILE = "municipality_derived.json"
MUNICIPALITY_CONFIG_PATH = REPO / "config" / "municipality.json"
MUNICIPALITY_LOCK_PATH = REPO / "config" / "municipality.lock.json"
SCHEMA = 1

_TERRAIN_TILE_KEYS = ("tile", "file", "sha256", "columns", "rows", "lv95_box", "spacing_m")
_PHOTO_TILE_KEYS = (
    "cell_m",
    "columns",
    "file",
    "rows",
    "sha256",
    "tier",
    "tile",
    "lv95_box",
    "pixels_sha256",
    "source",
)
_SHADOW_TILE_KEYS = (
    "cell_m",
    "columns",
    "file",
    "pixels_sha256",
    "rows",
    "sha256",
    "tier",
    "tile",
    "lv95_box",
    "source",
)
_BRIDGE_CHUNK_KEYS = ("bridges", "file", "sha256", "tile", "triangles", "vertices")
_INFRASTRUCTURE_CHUNK_KEYS = ("file", "sha256", "tile", "triangles", "vertices")
_SURROUNDINGS_COLOUR_KEYS = (
    "colour_cell_m",
    "colour_columns",
    "colour_file",
    "colour_format",
    "colour_pixels_sha256",
    "colour_rows",
    "colour_sha256",
    "colour_source",
    "filled_fraction",
)


class MunicipalityManifestError(ValueError):
    """Refusal while checking or assembling a municipality manifest."""


def load_municipality_config(path: Path | str = MUNICIPALITY_CONFIG_PATH) -> dict:
    """Read and check `config/municipality.json`."""
    try:
        data = json.loads(Path(path).read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise MunicipalityManifestError(f"{path}: cannot read municipality config: {exc}") from exc
    required = {
        "area",
        "inputs_sha256",
        "lv95_box",
        "municipality_derived_sha256",
        "outer_tile_count",
        "schema",
        "subsystems",
        "surroundings_box",
        "tile_count",
        "valley_tile_count",
        "world_sha256",
    }
    if not isinstance(data, dict) or not required.issubset(data):
        missing = sorted(required - set(data)) if isinstance(data, dict) else sorted(required)
        raise MunicipalityManifestError(f"{path}: missing required keys {missing}")
    if data["schema"] != 1:
        raise MunicipalityManifestError(f"{path}: schema must be 1, found {data['schema']!r}")
    return data


def _read_checked_json(out_dir: Path, rel: str, expected_sha256: str | None) -> dict:
    path = out_dir / rel
    if not path.is_file():
        raise MunicipalityManifestError(f"{path}: derived subsystem file is missing")
    raw = path.read_bytes()
    actual = hashlib.sha256(raw).hexdigest()
    if expected_sha256 is not None and actual != expected_sha256:
        raise MunicipalityManifestError(
            f"{path}: sha256 {actual} does not match expected {expected_sha256}"
        )
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise MunicipalityManifestError(f"{path}: invalid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise MunicipalityManifestError(f"{path}: must be a JSON object")
    return data


def _verify_derived_summary(out_dir: Path, config: dict, world_sha256: str) -> dict:
    summary = _read_checked_json(
        out_dir, DERIVED_SUMMARY_FILE, config["municipality_derived_sha256"]
    )
    if summary.get("world_sha256") != world_sha256:
        raise MunicipalityManifestError(
            f"{out_dir / DERIVED_SUMMARY_FILE}: world_sha256 {summary.get('world_sha256')} "
            f"!= {world_sha256}"
        )
    if summary.get("area") != config["area"]:
        raise MunicipalityManifestError(
            f"{out_dir / DERIVED_SUMMARY_FILE}: area {summary.get('area')!r} != {config['area']!r}"
        )
    checks = (
        ("tiles", config["tile_count"]),
        ("valley_tiles", config["valley_tile_count"]),
        ("outer_tiles", config["outer_tile_count"]),
    )
    for key, expected_count in checks:
        items = summary.get(key)
        if not isinstance(items, list) or len(items) != expected_count:
            found = len(items) if isinstance(items, list) else type(items).__name__
            raise MunicipalityManifestError(
                f"{out_dir / DERIVED_SUMMARY_FILE}: {key} count {found} != {expected_count}"
            )
    files = summary.get("files")
    if not isinstance(files, dict) or not files:
        raise MunicipalityManifestError(
            f"{out_dir / DERIVED_SUMMARY_FILE}: files inventory is missing"
        )
    for rel in files:
        target = out_dir / rel
        if not target.is_file():
            raise MunicipalityManifestError(f"{target}: referenced derived file is missing")
    return summary


def _verify_subsystem_counts(out_dir: Path, summary: dict, config: dict) -> dict[str, dict]:
    expected_subs = config["subsystems"]
    actual_subs = summary.get("subsystems")
    if not isinstance(actual_subs, dict):
        raise MunicipalityManifestError(
            f"{out_dir / DERIVED_SUMMARY_FILE}: subsystems map is missing"
        )
    loaded: dict[str, dict] = {}
    for key, spec in expected_subs.items():
        rel = actual_subs.get(key)
        if rel != spec["file"]:
            raise MunicipalityManifestError(
                f"{out_dir / DERIVED_SUMMARY_FILE}: subsystem {key!r} points to {rel!r}, "
                f"expected {spec['file']!r}"
            )
        data = _read_checked_json(out_dir, rel, spec.get("sha256"))
        _check_subsystem_stats(key, data, spec, out_dir / rel)
        loaded[key] = data
    return loaded


def _check_subsystem_stats(key: str, data: dict, spec: dict, where: Path) -> None:
    if "tiles" in spec:
        tiles = data.get("tiles")
        if not isinstance(tiles, list) or len(tiles) != spec["tiles"]:
            raise MunicipalityManifestError(f"{where}: tile count mismatch")
    if key == "terrain":
        valley = sum(1 for t in data["tiles"] if t.get("tier") == "valley")
        outer = sum(1 for t in data["tiles"] if t.get("tier") == "outer")
        if valley != spec["valley_tiles"] or outer != spec["outer_tiles"]:
            raise MunicipalityManifestError(
                f"{where}: tier counts valley={valley}, outer={outer} mismatch"
            )
    elif key == "buildings":
        chunks = data.get("chunks", [])
        if (
            len(chunks) != spec["chunks"]
            or sum(c["buildings"] for c in chunks) != spec["buildings"]
            or sum(c["triangles"] for c in chunks) != spec["triangles"]
            or sum(c["vertices"] for c in chunks) != spec["vertices"]
        ):
            raise MunicipalityManifestError(f"{where}: building totals mismatch")
    elif key == "bridges":
        chunks = data.get("chunks", [])
        if (
            (spec.get("chunks") is not None and len(chunks) != spec["chunks"])
            or (
                spec.get("bridges") is not None
                and sum(c["bridges"] for c in chunks) != spec["bridges"]
            )
            or (
                spec.get("triangles") is not None
                and sum(c["triangles"] for c in chunks) != spec["triangles"]
            )
            or (
                spec.get("vertices") is not None
                and sum(c["vertices"] for c in chunks) != spec["vertices"]
            )
        ):
            raise MunicipalityManifestError(f"{where}: bridge totals mismatch")
    elif key == "infrastructure":
        chunks = data.get("chunks", [])
        counts = data.get("counts", {})
        if (
            (spec.get("chunks") is not None and len(chunks) != spec["chunks"])
            or (
                spec.get("triangles") is not None
                and sum(c["triangles"] for c in chunks) != spec["triangles"]
            )
            or (
                spec.get("vertices") is not None
                and sum(c["vertices"] for c in chunks) != spec["vertices"]
            )
            or (spec.get("counts") is not None and counts != spec["counts"])
            or (
                spec.get("landmarks") is not None
                and len(data.get("landmarks", [])) != spec["landmarks"]
            )
        ):
            raise MunicipalityManifestError(f"{where}: infrastructure totals mismatch")
    elif key == "roofs":
        chunks = data.get("chunks", [])
        if (
            len(chunks) != spec["chunks"]
            or sum(len(c["buildings"]) for c in chunks) != spec["buildings"]
            or sum(b["triangles"] for c in chunks for b in c["buildings"]) != spec["triangles"]
            or sum(b["vertices"] for c in chunks for b in c["buildings"]) != spec["vertices"]
        ):
            raise MunicipalityManifestError(f"{where}: roof totals mismatch")
    elif key == "surroundings_heights":
        if (
            data.get("columns") != spec["columns"]
            or data.get("rows") != spec["rows"]
            or len(data.get("cut_tiles", [])) != spec["cut_tiles"]
            or data.get("sha256") != spec["data_sha256"]
        ):
            raise MunicipalityManifestError(f"{where}: surroundings heights stats mismatch")
    elif key == "surroundings_colour":
        if (
            data.get("colour_columns") != spec["columns"]
            or data.get("colour_rows") != spec["rows"]
            or data.get("colour_sha256") != spec["data_sha256"]
            or data.get("colour_pixels_sha256") != spec["pixels_sha256"]
        ):
            raise MunicipalityManifestError(f"{where}: surroundings colour stats mismatch")
    elif key == "surroundings_shadows":
        if (
            data.get("columns") != spec["columns"]
            or data.get("rows") != spec["rows"]
            or data.get("sha256") != spec["data_sha256"]
            or data.get("pixels_sha256") != spec["pixels_sha256"]
        ):
            raise MunicipalityManifestError(f"{where}: surroundings shadows stats mismatch")


def _terrain_block(
    terrain_src: dict, world_sha256: str, datasets: dict, lock_datasets: dict
) -> dict:
    ds = datasets[DATASET]
    locked = lock_datasets[DATASET]
    tiers_out: dict[str, dict] = {}
    for tier_name in ("outer", "valley"):
        tier_tiles = [
            {k: t[k] for k in _TERRAIN_TILE_KEYS}
            for t in terrain_src["tiles"]
            if t["tier"] == tier_name
        ]
        if tier_tiles:
            tiers_out[tier_name] = {
                "spacing_m": terrain_src["tiers"][tier_name]["spacing_m"],
                "tiles": tier_tiles,
            }
    return {
        "area": terrain_src["area"],
        "format": terrain_src["format"],
        "lv95_box": terrain_src["lv95_box"],
        "source": {
            "attribution": ds["attribution"],
            "collection": ds["collection"],
            "dataset": DATASET,
            "edition": locked["edition"],
            "resolution_m": locked["resolution_m"],
        },
        "tiers": tiers_out,
        "world_sha256": world_sha256,
    }


def _photo_block(photo_src: dict, world_sha256: str, datasets: dict, lock_datasets: dict) -> dict:
    ds_photo = datasets[PHOTO]
    lock_photo = lock_datasets[PHOTO]
    source: dict[str, object] = {
        "attribution": ds_photo["attribution"],
        "collection": ds_photo["collection"],
        "dataset": PHOTO,
        "edition": lock_photo["edition"],
        "resolution_m": lock_photo["resolution_m"],
    }
    if SENTINEL in lock_datasets:
        lock_s2 = lock_datasets[SENTINEL]
        source["sentinel2_l2a"] = {
            "attribution": datasets[SENTINEL]["attribution"],
            "collection": lock_s2["collection"],
            "edition": lock_s2["edition"],
        }
    return {
        "area": photo_src["area"],
        "format": "tiled-jpeg",
        "jpeg": photo_src["jpeg"],
        "lv95_box": photo_src["lv95_box"],
        "source": source,
        "tile_m": 1000.0,
        "tiles": [{k: t[k] for k in _PHOTO_TILE_KEYS if k in t} for t in photo_src["tiles"]],
        "world_sha256": world_sha256,
    }


def _surfaces_block(surfaces_src: dict, tiers_map: dict[str, str], world_sha256: str) -> dict:
    encoding = surfaces_src["flow_encoding"]
    tiles_out = []
    for t in surfaces_src["tiles"]:
        tile_id = t["tile"]
        tier = t.get("tier") or tiers_map[tile_id]
        tiles_out.append(
            {
                "cell_m": t["cell_m"],
                "columns": t["columns"],
                "file": t["classes_file"],
                "flow": {
                    "cell_m": t["flow_cell_m"],
                    "columns": t["flow_columns"],
                    "encoding": encoding,
                    "file": t["flow_file"],
                    "pixels_sha256": t["flow_pixels_sha256"],
                    "rows": t["flow_rows"],
                    "sha256": t["flow_sha256"],
                },
                "lv95_box": t["lv95_box"],
                "pixels_sha256": t["classes_pixels_sha256"],
                "rows": t["rows"],
                "sha256": t["classes_sha256"],
                "tier": tier,
                "tile": tile_id,
            }
        )
    return {
        "area": surfaces_src["area"],
        "classes": surfaces_src["classes"],
        "flow_cell_m": surfaces_src["flow_cell_m"],
        "flow_encoding": encoding,
        "format": "tiled-png-l8",
        "lv95_box": surfaces_src["lv95_box"],
        "source": surfaces_src["source"],
        "tile_m": 1000.0,
        "tiles": tiles_out,
        "world_sha256": world_sha256,
    }


def _shadows_block(
    shadows_src: dict, world_sha256: str, datasets: dict, lock_datasets: dict
) -> dict:
    ds_surface = datasets[SURFACE]
    lock_surface = lock_datasets[SURFACE]
    editions = sorted({entry["edition"] for entry in lock_surface["tiles"].values()})
    return {
        "area": shadows_src["area"],
        "format": "tiled-png-l8",
        "lv95_box": shadows_src["lv95_box"],
        "source": {
            "attribution": ds_surface["attribution"],
            "collection": ds_surface["collection"],
            "dataset": SURFACE,
            "editions": editions,
            "entry_sha256": entry_sha256(lock_surface),
        },
        "sun": shadows_src["sun"],
        "tile_m": 1000.0,
        "tiles": [{k: t[k] for k in _SHADOW_TILE_KEYS if k in t} for t in shadows_src["tiles"]],
        "world_sha256": world_sha256,
    }


def _surroundings_block(
    heights_src: dict,
    colour_src: dict,
    shadows_src: dict,
    datasets: dict,
    lock_datasets: dict,
) -> dict:
    block = {
        **heights_src,
        **{k: colour_src[k] for k in _SURROUNDINGS_COLOUR_KEYS},
        "shadows_box": shadows_src["lv95_box"],
        "shadows_cell_m": shadows_src["cell_m"],
        "shadows_columns": shadows_src["columns"],
        "shadows_file": shadows_src["file"],
        "shadows_format": shadows_src["format"],
        "shadows_pixels_sha256": shadows_src["pixels_sha256"],
        "shadows_rows": shadows_src["rows"],
        "shadows_sha256": shadows_src["sha256"],
        "sun": shadows_src["sun"],
    }
    if colour_src.get("sentinel_filled_fraction", 0.0) > 0.0 and SENTINEL in lock_datasets:
        lock_s2 = lock_datasets[SENTINEL]
        s2_attr = datasets[SENTINEL]["attribution"]
        block["sentinel_attribution"] = s2_attr
        block["sentinel_source"] = {
            "attribution": s2_attr,
            "collection": lock_s2["collection"],
            "dataset": SENTINEL,
            "edition": lock_s2["edition"],
        }
    return block


def _bridges_block(bridges_src: dict) -> dict:
    return {
        **bridges_src,
        "chunks": [{k: c[k] for k in _BRIDGE_CHUNK_KEYS} for c in bridges_src["chunks"]],
    }


def _infrastructure_block(infra_src: dict) -> dict:
    return {
        **infra_src,
        "chunks": [{k: c[k] for k in _INFRASTRUCTURE_CHUNK_KEYS} for c in infra_src["chunks"]],
    }


def _sky_block(
    out_dir: Path, sky_config_path: Path | str, world: World, world_sha256: str
) -> dict | None:
    sky_config = load_sky_config(sky_config_path)
    return built_sky_block(out_dir, sky_config, world, world_sha256)


def build_municipality_manifest(
    out_dir: Path | str,
    raw_world: bytes,
    world: World,
    world_sha256: str,
    *,
    municipality_config_path: Path | str = MUNICIPALITY_CONFIG_PATH,
    municipality_lock_path: Path | str = MUNICIPALITY_LOCK_PATH,
    datasets_path: Path | str,
    sky_config_path: Path | str,
) -> dict:
    """Validate municipality derived outputs and assemble the game manifest dict."""
    out_path = Path(out_dir)
    config = load_municipality_config(municipality_config_path)
    if config["world_sha256"] != world_sha256:
        raise MunicipalityManifestError(
            f"{municipality_config_path}: world_sha256 {config['world_sha256']} != {world_sha256}"
        )
    lock = load_lock(municipality_lock_path)
    lock_datasets = lock["datasets"]
    current_inputs = entries_sha256(lock, sorted(lock_datasets.keys()))
    if config["inputs_sha256"] != current_inputs:
        raise MunicipalityManifestError(
            f"{municipality_config_path}: inputs_sha256 {config['inputs_sha256']} "
            f"!= {current_inputs} from {municipality_lock_path}"
        )
    datasets = load_datasets(datasets_path)
    summary = _verify_derived_summary(out_path, config, world_sha256)
    subs = _verify_subsystem_counts(out_path, summary, config)
    tiers_map = summary["tiers"]

    return {
        "alpine": None,
        "bridges": _bridges_block(subs["bridges"]),
        "buildings": subs["buildings"],
        "infrastructure": _infrastructure_block(subs["infrastructure"])
        if "infrastructure" in subs
        else None,
        "photo": _photo_block(subs["photo"], world_sha256, datasets, lock_datasets),
        "roofs": subs["roofs"],
        "schema": SCHEMA,
        "shadows": _shadows_block(subs["shadows"], world_sha256, datasets, lock_datasets),
        "sky": _sky_block(out_path, sky_config_path, world, world_sha256),
        "surfaces": _surfaces_block(subs["surfaces"], tiers_map, world_sha256),
        "surroundings": _surroundings_block(
            subs["surroundings_heights"],
            subs["surroundings_colour"],
            subs["surroundings_shadows"],
            datasets,
            lock_datasets,
        ),
        "terrain": _terrain_block(subs["terrain"], world_sha256, datasets, lock_datasets),
        "world": json.loads(raw_world.decode("utf-8")),
        "world_sha256": world_sha256,
    }
