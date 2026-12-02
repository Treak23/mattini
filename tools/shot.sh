#!/usr/bin/env bash
# Software screenshots of the main scene reading a manifest (docs/SPEC.md §12; briefs M1-04,
# M1-05, M2-05, M2-08; game/tools/shot.gd renders main.tscn): its terrain, buildings, sun,
# sky, error panel and pause screen. Evidence, never a gate: Godot's Compatibility renderer
# on Mesa's llvmpipe under Xvfb, not the Forward+ look (brain.md H12).
#
#   tools/shot.sh <manifest> <out_dir> "<view>;<view>;..."
#
# Views run in order; each is one of:
#   name,E,N,above_m,bearing_deg,pitch_deg   the camera over an LV95 point: E and N in
#       metres, above_m over the terrain there, facing the bearing (clockwise from north),
#       pitched that many degrees below the horizon;
#   name                                     the camera where it is (the scene's start
#       view when it comes first: over the terrain, or over the buildings when only the
#       terrain is refused);
#   name,pause                               the same with the pause screen open.
# A manifest the scene refuses, in whole or in part (missing, not built, stale), does not
# stop the run: the scene shows its error panel over what it can still show, and that is
# what the views name and name,pause capture. A six-field view fails when the terrain is
# refused (the whole manifest or only its terrain block), having no terrain to stand over;
# when only the buildings are refused, it is taken, with the error panel over the terrain.
# The manifest's folder must exist (the path is resolved first). Writes
# <out_dir>/<name>.jpg (1280 x 720) per view, and fails unless every one was written: Godot
# exits 0 even when its script does not parse (brain.md H2), and a runtime error in a
# script run with -s leaves Godot running, so the run is killed after SHOT_TIMEOUT seconds
# (default 300).
set -euo pipefail

if [ "$#" -ne 3 ]; then
	echo "usage: tools/shot.sh <manifest> <out_dir> \"<view>;<view>;...\"" >&2
	echo "  each view: name,E,N,above_m,bearing_deg,pitch_deg  or  name  or  name,pause" >&2
	exit 2
fi
if ! command -v xvfb-run > /dev/null; then
	echo "shot: xvfb-run is missing; it is needed to render without a display (brain.md H12)" >&2
	exit 1
fi

GODOT="${GODOT:-godot}"
MANIFEST="$(realpath "$1")"
mkdir -p "$2"
OUT="$(realpath "$2")"
VIEWS="$3"

# The names this run must write; a stale file of the same name must not pass for a new one.
NAMES=()
IFS=';' read -r -a SPECS <<< "$VIEWS"
for spec in "${SPECS[@]}"; do
	[ -n "${spec// /}" ] || continue
	name="${spec%%,*}"
	name="${name// /}"
	NAMES+=("$name")
	rm -f "$OUT/$name.jpg"
done

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/data" "$SCRATCH/config" "$SCRATCH/cache"

cd "$(dirname "${BASH_SOURCE[0]}")/.."
xvfb_flag="-a"
if xvfb-run --help 2>&1 | grep -F -- '--auto-display' > /dev/null; then
	xvfb_flag="-d"
fi
status=0
env \
	XDG_DATA_HOME="$SCRATCH/data" \
	XDG_CONFIG_HOME="$SCRATCH/config" \
	XDG_CACHE_HOME="$SCRATCH/cache" \
	xvfb-run "$xvfb_flag" timeout --kill-after=10 "${SHOT_TIMEOUT:-300}" "$GODOT" --path game --rendering-method gl_compatibility --resolution 1280x720 \
	-s res://tools/shot.gd -- "$MANIFEST" "$OUT" "$VIEWS" || status=$?

for name in "${NAMES[@]}"; do
	if [ ! -s "$OUT/$name.jpg" ]; then
		echo "shot: $OUT/$name.jpg was not written" >&2
		status=1
	fi
done
exit "$status"
