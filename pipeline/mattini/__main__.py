"""Command line: `python -m mattini <command>`.

`lock` and `download` take the same nine choices: terrain, buildings, photo, surface, tlm,
regio, farphoto, boundaries or sentinel (swissALTIRegio, briefs v0.6.0-01 and v0.6.0-02: `lock regio`
pins its tiles and `download regio` fetches and verifies them; SWISSIMAGE's 2 m asset over the
surroundings, brief v0.6.0-05: `lock farphoto` pins its tiles and the cells that have none,
`download farphoto` fetches and verifies the tiles, eight at once; swissBOUNDARIES3D,
`lock boundaries` and `download boundaries` pin and fetch the national FileGDB zip; Sentinel-2A
L2A, `lock sentinel` and `download sentinel` pin and fetch the four 10 m scenes from Earth Search
STAC); they,
`terrain` and `buildings` all serve the one area config/terrain.json names (briefs M2-01,
M2-03, M2-04, M3-03; M1 R1 T-06): the area has one home. swissTLM3D (`tlm`),
swissBOUNDARIES3D (`boundaries`) and Sentinel-2A (`sentinel`) have none. `lock <dataset>` writes that
dataset's entry of config/datasets.lock.json and keeps every other entry (brief M2-03); the
nine lock entries are written by the nine `lock` choices. `lock regio` and `download regio`
take the tiles' margin and spacing for that area from config/surroundings.json, and
`lock farphoto` and
`download farphoto` its margin; the file is read once, by `surroundings.load_surroundings_config`
(brief v0.6.0-07), and the config goes to the lock's entry, the download and the lock's fit; each
ends in one `mattini: error:` line naming the file when it cannot, before swisstopo is asked
anything.

`photo`, `roofs`, `surfaces` and `bridges` build the ground/roof/bridge steps' outputs as `terrain` and
`buildings` build theirs (brief M3-13, v1.0.0); each then writes the manifest. They read the
datasets that `download` fetched, and a step without its download ends in one
`mattini: error:` line naming the `download` command.

`surroundings` builds the far terrain's heights, a grid of vertices over the area's box grown by
the margin, from the downloaded swissALTIRegio tiles (`download regio`), and `farcolour` its
colour, a grid of pixels, from the downloaded SWISSIMAGE 2 m tiles and swissALTIRegio's (`download
farphoto` and `download regio`); both read config/surroundings.json through
`surroundings.load_surroundings_config`, and each then writes the manifest, whose `surroundings`
block is null until both are built (brief v0.6.0-07). A step without its downloads ends in one
`mattini: error:` line naming the `download` command, and writes nothing.

`alpine` builds the 10 m alpine ring heights, 2 m colour mosaic and 10 m far capture shadows
for the configured area from the downloaded swissALTIRegio and SWISSIMAGE 2 m tiles
(`download regio` and `download farphoto`), reading config/alpine.json through
`alpine.load_alpine_config`, config/surroundings.json and config/shadows.json, then writes the
manifest (brief v0.7.0-05). Missing downloads or a refused config end in one `mattini: error:`
line and write nothing.

`shadows` builds the capture shadows mask of the configured area from the downloaded
swissSURFACE3D tiles and config/shadows.json, then writes the manifest (brief v0.5.0-02); a
`shadows` without `download surface` ends in one `mattini: error:` line naming that command.

`sky` writes the sun's place for the configured area from config/sky.json, then the manifest
(brief v0.4.0-07); it reads no download, so it has no `--raw`.

A file-system error (an unusable `--out`, a folder where a file belongs) ends any command in
one `mattini: error:` line naming the path, never a traceback (I-03).

A Ctrl-C ends any command with one line, `mattini: interrupted: ...` naming the command to
run again, and exit status 130, never a traceback (brief M3-03). `download tlm` keeps the
part of its file, and the next run resumes it.
"""

from __future__ import annotations

import argparse
import sys
import threading
from pathlib import Path

from mattini import (
    alpine,
    boundaries,
    bridges,
    buildings,
    derive,
    download,
    farcolour,
    infrastructure,
    lock,
    municipality_manifest,
    photo,
    roofs,
    sentinel,
    shadows,
    sky,
    source_bridges,
    source_buildings,
    source_infrastructure,
    source_photo,
    source_roofs,
    source_shadows,
    source_surfaces,
    source_terrain,
    stylized,
    surfaces,
    surroundings,
    terrain,
)
from mattini.datasets import DatasetsConfigError, load_datasets
from mattini.manifest import DEFAULT_OUT, write_manifest
from mattini.world import DEFAULT_PATH as WORLD_DEFAULT_PATH
from mattini.world import World, WorldConfigError, load_world

# the datasets `lock` and `download` serve: (their name in the configs and the lock, what
# they are made of)
DATASETS = {
    "boundaries": (download.BOUNDARIES, "file"),
    "buildings": (download.BUILDINGS, "sheets"),
    "farphoto": (download.FARPHOTO, "tiles"),
    "photo": (download.PHOTO, "tiles"),
    "regio": (download.REGIO, "tiles"),
    "sentinel": (download.SENTINEL, "scenes"),
    "surface": (download.SURFACE, "tiles"),
    "terrain": (download.DATASET, "tiles"),
    "tlm": (download.TLM, "file"),
}
# `lock` serves the same nine datasets as `download` (swissALTIRegio's download is brief
# v0.6.0-02's, the far photo's brief v0.6.0-05's): one table, under both its names
LOCK_DATASETS = DATASETS
# the M3+ steps, in pipeline order: what each builds from the downloads
STEPS = {
    "photo": "build the aerial photo of the area from the downloaded tiles",
    "roofs": "measure each building's roof colour from the photo",
    "surfaces": "classify roads, paths, water and rock from swissTLM3D",
    "bridges": "extrude 3D bridge decks from swissTLM3D road and railway lines",
    "infrastructure": "extrude 3D alpine infrastructure and landmarks from swissTLM3D",
    "surroundings": "build the far terrain's heights from the swissALTIRegio tiles",
    "farcolour": "build the far terrain's colour from the 2 m aerial photo",
    "alpine": "build the 10 m alpine ring heights, 2 m colour and 10 m far capture shadows",
    "shadows": "build the capture shadows mask from the surface model",
}
SOURCE_STEPS = (
    "bridges",
    "buildings",
    "infrastructure",
    "photo",
    "roofs",
    "shadows",
    "surfaces",
    "terrain",
)
DATASETS_HELP = (
    "terrain: swissALTI3D; buildings: swissBUILDINGS3D 3.0, its map sheets; photo: "
    "SWISSIMAGE 10 cm; surface: the swissSURFACE3D raster; regio: swissALTIRegio, its 10 km "
    "tiles around the area, grown by the margin and spacing config/surroundings.json gives it; "
    "farphoto: SWISSIMAGE 2 m, its 1 km cells around the area, grown by the margin "
    "config/surroundings.json gives it; "
    "all for the area config/terrain.json names; tlm: swissTLM3D, national (2.9 GB); "
    "boundaries: swissBOUNDARIES3D, national (18 MiB); "
    "sentinel: Sentinel-2A L2A, 10 m True Color scenes (Earth Search STAC)"
)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m mattini")
    commands = parser.add_subparsers(dest="command", required=True)
    pin = commands.add_parser(
        "lock", help="pin the published SHA-256 of the inputs in config/datasets.lock.json"
    )
    pin.add_argument("dataset", choices=sorted(DATASETS), help=DATASETS_HELP)
    fetch = commands.add_parser("download", help="fetch and verify pinned swisstopo inputs")
    fetch.add_argument("dataset", choices=sorted(DATASETS), help=DATASETS_HELP)
    fetch.add_argument(
        "--out", default=download.DEFAULT_OUT, help="download root (default: data/raw)"
    )
    build = commands.add_parser(
        "terrain", help="build the terrain heights from the downloaded tiles, then the manifest"
    )
    build.add_argument(
        "--raw", default=download.DEFAULT_OUT, help="download root (default: data/raw)"
    )
    build.add_argument(
        "--out", default=DEFAULT_OUT, help="output directory (default: game/assets/generated)"
    )
    solids = commands.add_parser(
        "buildings",
        help="build the building chunks from the downloaded map sheets, then the manifest",
    )
    solids.add_argument(
        "--raw", default=download.DEFAULT_OUT, help="download root (default: data/raw)"
    )
    solids.add_argument(
        "--out", default=DEFAULT_OUT, help="output directory (default: game/assets/generated)"
    )
    for name, summary in STEPS.items():
        step = commands.add_parser(name, help=f"{summary}, then the manifest")
        step.add_argument(
            "--raw", default=download.DEFAULT_OUT, help="download root (default: data/raw)"
        )
        step.add_argument(
            "--out", default=DEFAULT_OUT, help="output directory (default: game/assets/generated)"
        )
        if name == "bridges":
            step.add_argument(
                "--inspect",
                action="store_true",
                help="measure swissTLM3D bridge counts and heights without writing outputs",
            )
            step.add_argument(
                "--lock",
                default=None,
                help="optional lock JSON path for --inspect (default: municipality lock if present)",
            )
    sun = commands.add_parser(
        "sky", help="write the sun's place for the configured area, then the manifest"
    )
    sun.add_argument(
        "--out", default=DEFAULT_OUT, help="output directory (default: game/assets/generated)"
    )
    manifest = commands.add_parser("manifest", help="write the generated manifest.json")
    manifest.add_argument(
        "--out", default=DEFAULT_OUT, help="output directory (default: game/assets/generated)"
    )
    manifest.add_argument(
        "--target",
        choices=("area", "municipality"),
        default=None,
        help="Manifest target mode (auto-detected from output folder when omitted)",
    )
    src = commands.add_parser("source", help="build per-tile reusable source cache assets")
    src.add_argument("step", choices=SOURCE_STEPS, help="source step to build")
    src.add_argument(
        "--raw", default=download.DEFAULT_OUT, help="download root (default: data/raw)"
    )
    src.add_argument(
        "--out",
        default=derive.DEFAULT_SOURCE_ROOT,
        help="source cache root (default: data/source)",
    )
    src.add_argument(
        "--lock",
        default=None,
        help="lock JSON path (default: config/municipality.lock.json when present)",
    )
    src.add_argument("--area", default=None, help="optional area name from config/world.json")
    src.add_argument("--tiles", nargs="*", default=None, help="optional list of 1 km tile IDs")
    src.add_argument("--workers", type=int, default=None, help="worker process count")
    drv = commands.add_parser(
        "derive", help="derive single-area or mixed-resolution municipality game assets"
    )
    drv.add_argument(
        "--target",
        choices=("area", "municipality"),
        default="municipality",
        help="Derivation target ('area' or 'municipality', default: municipality)",
    )
    drv.add_argument("--area", default=None, help="area name from config/world.json")
    drv.add_argument(
        "--source-root",
        default=derive.DEFAULT_SOURCE_ROOT,
        help="per-tile source cache root (default: data/source)",
    )
    drv.add_argument(
        "--raw", default=download.DEFAULT_OUT, help="download root (default: data/raw)"
    )
    drv.add_argument(
        "--out", default=DEFAULT_OUT, help="output directory (default: game/assets/generated)"
    )
    drv.add_argument(
        "--lock",
        default=None,
        help="lock JSON path (default: config/municipality.lock.json for municipality)",
    )
    drv.add_argument("--workers", type=int, default=None, help="worker process count")
    sty = commands.add_parser(
        "stylized",
        help="build stylized low-poly map chunks, trees, and landmarks into manifest.json",
    )
    sty.add_argument(
        "--profile",
        choices=(stylized.PROFILE,),
        default=stylized.PROFILE,
        help="Stylized map profile (default: stylized_lowpoly)",
    )
    sty.add_argument(
        "--source-root",
        default=stylized.DEFAULT_SOURCE_ROOT,
        help="per-tile source cache root (default: data/source)",
    )
    sty.add_argument(
        "--surroundings-dir",
        default=stylized.DEFAULT_SURROUNDINGS_DIR,
        help="derived surroundings directory (default: game/assets/generated/surroundings)",
    )
    sty.add_argument(
        "--no-surroundings",
        action="store_true",
        help="omit 60 x 50 km surroundings decimation",
    )
    sty.add_argument(
        "--out",
        default=stylized.DEFAULT_OUT,
        help="output directory (default: games/air_zermatt/assets/generated)",
    )
    sty.add_argument(
        "--world",
        default=WORLD_DEFAULT_PATH,
        help="path to config/world.json",
    )
    sty.add_argument("--tiles", nargs="*", default=None, help="optional list of 1 km tile IDs")
    sty.add_argument("--workers", type=int, default=None, help="worker process count")
    args = parser.parse_args(argv)

    try:
        if args.command == "manifest":
            if args.target is not None:
                print(write_manifest(args.out, target=args.target))
            else:
                print(write_manifest(args.out))
        elif args.command == "lock":
            print(_lock(args.dataset))
        elif args.command == "download":
            return _download(args.dataset, Path(args.out))
        elif args.command == "terrain":
            print(_build_terrain(Path(args.raw), Path(args.out)))
        elif args.command == "buildings":
            print(_build_buildings(Path(args.raw), Path(args.out)))
        elif args.command in STEPS:
            if args.command == "bridges" and getattr(args, "inspect", False):
                print(_inspect_bridges(Path(args.raw), getattr(args, "lock", None)))
            else:
                print(_build_step(args.command, Path(args.raw), Path(args.out)))
        elif args.command == "sky":
            print(_build_sky(Path(args.out)))
        elif args.command == "source":
            print(
                _build_source(
                    args.step,
                    Path(args.raw),
                    Path(args.out),
                    lock_path=Path(args.lock) if args.lock else None,
                    area=args.area,
                    tiles=args.tiles,
                    workers=args.workers,
                )
            )
        elif args.command == "derive":
            print(
                _build_derive(
                    args.target,
                    args.area,
                    Path(args.source_root),
                    Path(args.raw),
                    Path(args.out),
                    lock_path=Path(args.lock) if args.lock else None,
                    workers=args.workers,
                )
            )
        elif args.command == "stylized":
            print(
                stylized.build_stylized(
                    world_path=Path(args.world),
                    source_root=Path(args.source_root),
                    surroundings_dir=(
                        None if args.no_surroundings else Path(args.surroundings_dir)
                    ),
                    out_dir=Path(args.out),
                    profile=args.profile,
                    tiles=args.tiles,
                    workers=args.workers,
                    progress=lambda message: print(message, file=sys.stderr, flush=True),
                )
            )
    except KeyboardInterrupt:
        command = f"python -m mattini {args.command}"
        if args.command in ("lock", "download"):
            command += f" {args.dataset}"
        kept = (
            "; any part of the file is kept and the next run resumes it"
            if (args.command, getattr(args, "dataset", None)) == ("download", "tlm")
            else ""
        )
        print(
            f"mattini: interrupted: `{command}` did not finish; run it again{kept}",
            file=sys.stderr,
        )
        return 130
    except (
        WorldConfigError,
        DatasetsConfigError,
        lock.LockError,
        download.DownloadError,
        boundaries.BoundariesError,
        sentinel.SentinelError,
        terrain.TerrainError,
        buildings.BuildingsError,
        bridges.BridgesError,
        infrastructure.InfrastructureError,
        photo.PhotoError,
        roofs.RoofsError,
        surfaces.SurfacesError,
        surroundings.SurroundingsError,
        farcolour.FarColourError,
        alpine.AlpineError,
        shadows.ShadowsError,
        sky.SkyError,
        source_terrain.SourceTerrainError,
        source_photo.SourcePhotoError,
        source_roofs.SourceRoofsError,
        source_surfaces.SourceSurfacesError,
        source_bridges.SourceBridgesError,
        source_infrastructure.SourceInfrastructureError,
        derive.DeriveError,
        municipality_manifest.MunicipalityManifestError,
        stylized.StylizedError,
        OSError,
    ) as exc:
        print(f"mattini: error: {exc}", file=sys.stderr)
        return 1
    return 0


def _lock(dataset: str) -> Path:
    """Write the dataset's entry of the lock, from STAC only.

    The tile and sheet datasets read the terrain config's area; swissTLM3D is national. Every
    other dataset's entry of the committed lock is kept; with no lock yet, the new one holds
    this entry alone. A lock that exists but cannot be read is refused before swisstopo is
    asked anything. swissALTIRegio's tiles also depend on the margin and spacing that
    config/surroundings.json gives the area, and the far photo's cells on the margin (with the 1806
    items read eight at once): the file is read once, through `surroundings.load_surroundings_config`
    before the first request, and its config goes to the entry; a config that reader refuses ends
    the command before swisstopo is asked anything.
    """
    if dataset == "sentinel":
        datasets = load_datasets()
        current = lock.load_lock_or_none(lock.LOCK_PATH)
        entry = lock.sentinel_entry(
            datasets,
            sentinel.urllib_post_json,
            fetch_file=download.urllib_fetch_file,
            progress=lambda message: print(message, file=sys.stderr, flush=True),
        )
    elif dataset in ("tlm", "boundaries"):
        datasets = load_datasets()
        current = lock.load_lock_or_none(lock.LOCK_PATH)
        entry_fn = lock.tlm_entry if dataset == "tlm" else lock.boundaries_entry
        entry = entry_fn(datasets, download.urllib_fetch_json)
    elif dataset in ("regio", "farphoto"):
        area = terrain.configured_area(terrain.load_terrain_config())
        world, datasets = load_world(), load_datasets()
        config = surroundings.load_surroundings_config()
        current = lock.load_lock_or_none(lock.LOCK_PATH)
        entry_of = {"regio": lock.regio_entry, "farphoto": lock.farphoto_entry}[dataset]
        entry = entry_of(
            world, datasets, download.urllib_fetch_json, area=area, surroundings=config
        )
    else:
        area = terrain.configured_area(terrain.load_terrain_config())
        world, datasets = load_world(), load_datasets()
        current = lock.load_lock_or_none(lock.LOCK_PATH)
        entry_of = {
            "terrain": lock.terrain_entry,
            "buildings": lock.buildings_entry,
            "photo": lock.photo_entry,
            "surface": lock.surface_entry,
        }[dataset]
        entry = entry_of(world, datasets, download.urllib_fetch_json, area=area)
    return lock.write_lock(
        lock.with_entry(current, LOCK_DATASETS[dataset][0], entry), lock.LOCK_PATH
    )


def _download(dataset: str, out_root: Path) -> int:
    """Fetch the files of the terrain config's area that the committed lock vouches for.

    With urllib; progress on stderr, the provenance path on stdout. swissTLM3D is one national
    file, resumed when a transfer is cut (`download.download_tlm`). swissALTIRegio's tiles
    (`download.download_regio`) are the area's surroundings, whose margin and spacing the lock's
    fit takes from config/surroundings.json (read once, through
    `surroundings.load_surroundings_config`, before swisstopo is asked anything). SWISSIMAGE's 2 m
    tiles (`download.download_farphoto`) are the surroundings' too, fetched eight at once: one
    `fetching <url>` line per fetch (the order they start in is not fixed), then `<n> tiles
    verified, <f> fetches, <a> cells without an item` (the lock's cells that have no item).
    """
    name, unit = DATASETS[dataset]
    fetched = []
    printing = threading.Lock()  # the far photo's fetches run in several threads: a line at a time

    def say(message: str) -> None:
        with printing:
            print(message, file=sys.stderr, flush=True)

    def fetch_file(url: str, dest: Path) -> None:
        say(f"fetching {url}")
        fetched.append(url)
        download.urllib_fetch_file(url, dest)

    def fetch_range(url: str, part: Path, start: int) -> None:
        fetched.append(url)
        download.urllib_fetch_range(url, part, start, progress=say)

    if dataset == "tlm":
        datasets = load_datasets()
        pinned = lock.load_lock(lock.LOCK_PATH)
        download.download_tlm(
            datasets,
            out_root,
            download.urllib_fetch_json,
            download.urllib_head,
            fetch_range,
            lock=pinned,
            progress=say,
        )
        count = 1
    elif dataset == "boundaries":
        datasets = load_datasets()
        pinned = lock.load_lock(lock.LOCK_PATH)
        download.download_boundaries(
            datasets,
            out_root,
            download.urllib_fetch_json,
            fetch_file,
            lock=pinned,
        )
        count = 1
    elif dataset == "sentinel":
        datasets = load_datasets()
        pinned = lock.load_lock(lock.LOCK_PATH)
        count = len(
            sentinel.download_sentinel(
                datasets,
                out_root,
                lock=pinned,
                post_json=sentinel.urllib_post_json,
                fetch_file=fetch_file,
            )
        )
    else:
        area = terrain.configured_area(terrain.load_terrain_config())
        world, datasets = load_world(), load_datasets()
        extra = {}
        if dataset in ("regio", "farphoto"):  # their tiles and cells are the config's
            extra["surroundings"] = surroundings.load_surroundings_config()
        pinned = lock.load_lock(lock.LOCK_PATH)
        run = {
            "terrain": download.download_terrain,
            "buildings": download.download_buildings,
            "farphoto": download.download_farphoto,
            "photo": download.download_photo,
            "regio": download.download_regio,
            "surface": download.download_surface,
        }[dataset]
        count = len(
            run(
                world,
                datasets,
                out_root,
                download.urllib_fetch_json,
                fetch_file,
                lock=pinned,
                area=area,
                **extra,
            )
        )
    out_dir = out_root / name / download.raw_folder(datasets, name)
    summary = f"{count} {unit} verified, {len(fetched)} fetches"
    if dataset == "farphoto":  # the cells the lock records as without an item (all still are)
        summary += f", {len(pinned['datasets'][name]['absent'])} cells without an item"
    print(summary, file=sys.stderr)
    print(out_dir / download.PROVENANCE)
    return 0


def _build_terrain(raw_root: Path, out_dir: Path) -> Path:
    """Build the configured area's terrain, then the manifest; progress on stderr."""

    def progress(message: str) -> None:
        print(message, file=sys.stderr, flush=True)

    terrain.build_terrain(
        load_world(),
        load_datasets(),
        lock.load_lock(lock.LOCK_PATH),
        terrain.load_terrain_config(),
        raw_root,
        out_dir,
        progress=progress,
    )
    return write_manifest(out_dir)


def _build_buildings(raw_root: Path, out_dir: Path) -> Path:
    """Build the configured area's building chunks, then the manifest; progress on stderr."""

    def progress(message: str) -> None:
        print(message, file=sys.stderr, flush=True)

    buildings.build_buildings(
        load_world(),
        load_datasets(),
        lock.load_lock(lock.LOCK_PATH),
        buildings.load_buildings_config(),
        terrain.load_terrain_config(),
        raw_root,
        out_dir,
        progress=progress,
    )
    return write_manifest(out_dir)


def _build_step(step: str, raw_root: Path, out_dir: Path) -> Path:
    """Build one of the steps (`STEPS`) for the configured area, then the manifest.

    Each loads config/world.json, datasets.json, datasets.lock.json and its own config, the
    roofs config/terrain.json too (`surroundings` and `farcolour` both read
    config/surroundings.json, through `surroundings.load_surroundings_config`), and calls its
    module's `build_<step>` through the module, so a step is replaced in one place only. Progress
    on stderr.
    """

    def progress(message: str) -> None:
        print(message, file=sys.stderr, flush=True)

    world, datasets, pinned = load_world(), load_datasets(), lock.load_lock(lock.LOCK_PATH)
    if step == "photo":
        photo.build_photo(
            world, datasets, pinned, photo.load_photo_config(), raw_root, out_dir, progress=progress
        )
    elif step == "roofs":
        roofs.build_roofs(
            world,
            datasets,
            pinned,
            roofs.load_roofs_config(),
            terrain.load_terrain_config(),
            raw_root,
            out_dir,
            progress=progress,
        )
    elif step == "surfaces":
        surfaces.build_surfaces(
            world,
            datasets,
            pinned,
            surfaces.load_surfaces_config(),
            raw_root,
            out_dir,
            progress=progress,
        )
    elif step == "surroundings":
        surroundings.build_surroundings(
            world,
            datasets,
            pinned,
            surroundings.load_surroundings_config(),
            raw_root,
            out_dir,
            progress=progress,
        )
    elif step == "farcolour":
        farcolour.build_farcolour(
            world,
            datasets,
            pinned,
            surroundings.load_surroundings_config(),
            raw_root,
            out_dir,
            progress=progress,
        )
    elif step == "alpine":
        alpine.build_alpine(
            world,
            datasets,
            pinned,
            alpine.load_alpine_config(),
            surroundings.load_surroundings_config(),
            shadows.load_shadows_config(),
            raw_root,
            out_dir,
            progress=progress,
        )
    elif step == "bridges":
        bridges.build_bridges(
            world,
            datasets,
            pinned,
            bridges.load_bridges_config(),
            raw_root,
            out_dir,
            progress=progress,
        )
    elif step == "infrastructure":
        infrastructure.build_infrastructure(
            world,
            datasets,
            pinned,
            infrastructure.load_infrastructure_config(),
            raw_root,
            out_dir,
            progress=progress,
        )
    else:
        shadows.build_shadows(
            world,
            datasets,
            pinned,
            shadows.load_shadows_config(),
            raw_root,
            out_dir,
            progress=progress,
        )
    return write_manifest(out_dir)


def _inspect_bridges(raw_root: Path, lock_arg: str | None) -> str:
    """Print JSON summary of swissTLM3D bridge counts over configured world and municipality boxes."""
    import json

    world = load_world()
    datasets = load_datasets()
    resolved_lock = Path(lock_arg) if lock_arg else _default_source_lock_path()
    pinned = lock.load_lock(resolved_lock)
    zip_path = bridges._verify_raw_tlm(raw_root, datasets, pinned["datasets"][download.TLM])
    report: dict[str, object] = {}
    for area_name, box in sorted(world.areas.items()):
        report[area_name] = bridges.inspect_bridges_elevation(zip_path, box)
    if municipality_manifest.MUNICIPALITY_CONFIG_PATH.is_file():
        mcfg = municipality_manifest.load_municipality_config()
        mbox = mcfg["lv95_box"]
        report["municipality"] = bridges.inspect_bridges_elevation(
            zip_path,
            (mbox["e_min"], mbox["e_max"], mbox["n_min"], mbox["n_max"]),
        )
    return json.dumps(report, indent=2, sort_keys=True)


def _build_sky(out_dir: Path) -> Path:
    """Write the configured area's sun place, then the manifest; progress on stderr."""

    def progress(message: str) -> None:
        print(message, file=sys.stderr, flush=True)

    sky.build_sky(load_world(), sky.load_sky_config(), out_dir, progress=progress)
    return write_manifest(out_dir)


def _default_source_lock_path() -> Path:
    candidate = municipality_manifest.MUNICIPALITY_LOCK_PATH
    return candidate if candidate.exists() else lock.LOCK_PATH


def _default_source_tiles(
    world: World,
    pinned: dict,
    tiles: list[str] | None,
    area: str | None,
) -> list[str]:
    if tiles is not None:
        return tiles
    if area is not None:
        return download.area_tiles(world, area)
    alti_entry = pinned["datasets"][download.DATASET]
    return sorted({*alti_entry["tiles"].keys(), *alti_entry.get("absent", ())})


def _build_source(
    step: str,
    raw_root: Path,
    source_root: Path,
    *,
    lock_path: Path | None = None,
    area: str | None = None,
    tiles: list[str] | None = None,
    workers: int | None = None,
) -> Path:
    """Build reusable per-tile source cache assets for one step."""

    def progress(message: str) -> None:
        print(message, file=sys.stderr, flush=True)

    resolved_lock = lock_path or _default_source_lock_path()
    world, datasets, pinned = load_world(), load_datasets(), lock.load_lock(resolved_lock)
    if step == "terrain":
        source_terrain.build_source_terrain(
            world,
            datasets,
            pinned,
            raw_root,
            source_root,
            tiles=tiles,
            area=area,
            workers=workers,
            progress=progress,
        )
    elif step == "buildings":
        selected = _default_source_tiles(world, pinned, tiles, area)
        source_buildings.build_source_buildings(
            world,
            datasets,
            pinned,
            selected,
            raw_root,
            source_root,
            workers=workers,
            progress=progress,
        )
    elif step == "bridges":
        selected = _default_source_tiles(world, pinned, tiles, area)
        source_bridges.build_source_bridges(
            world,
            datasets,
            pinned,
            selected,
            raw_root,
            source_root,
            progress=progress,
        )
    elif step == "infrastructure":
        selected = _default_source_tiles(world, pinned, tiles, area)
        source_infrastructure.build_source_infrastructure(
            world,
            datasets,
            pinned,
            selected,
            raw_root,
            source_root,
            progress=progress,
        )
    elif step == "photo":
        source_photo.build_source_photo(
            world,
            datasets,
            pinned,
            raw_root,
            source_root,
            tiles=tiles,
            workers=workers,
            progress=progress,
        )
    elif step == "roofs":
        source_roofs.build_source_roofs(
            world,
            datasets,
            pinned,
            raw_root,
            source_root,
            tiles=tiles,
            workers=workers,
            progress=progress,
        )
    elif step == "surfaces":
        selected = _default_source_tiles(world, pinned, tiles, area)
        source_surfaces.build_source_surfaces(
            world,
            datasets,
            pinned,
            raw_root,
            source_root,
            tiles=selected,
            area=area,
            workers=workers,
            progress=progress,
        )
    else:
        source_shadows.build_source_shadows(
            datasets,
            pinned,
            raw_root,
            source_root,
            shadows_config=shadows.load_shadows_config(),
            world=world,
            tiles=tiles,
            workers=workers,
            progress=progress,
        )
    return source_root


def _build_derive(
    target: str,
    area: str | None,
    source_root: Path,
    raw_root: Path,
    out_dir: Path,
    *,
    lock_path: Path | None = None,
    workers: int | None = None,
) -> Path:
    """Derive area or municipality assets from `source_root` into `out_dir`."""

    def progress(message: str) -> None:
        print(message, file=sys.stderr, flush=True)

    resolved_lock = lock_path or (
        municipality_manifest.MUNICIPALITY_LOCK_PATH if target == "municipality" else lock.LOCK_PATH
    )
    world, datasets, pinned = load_world(), load_datasets(), lock.load_lock(resolved_lock)
    if target == "area":
        if not area:
            raise derive.DeriveError("--area is required when --target area")
        derive.derive_area(
            world, datasets, pinned, source_root, out_dir, area=area, progress=progress
        )
        return out_dir
    derive.derive_municipality(
        world,
        datasets,
        pinned,
        source_root,
        raw_root,
        out_dir,
        workers=workers,
        progress=progress,
    )
    return out_dir / derive.DERIVED_SUMMARY_FILE


if __name__ == "__main__":
    sys.exit(main())
