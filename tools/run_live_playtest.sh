#!/usr/bin/env bash
# Autonomous RTX 4090 Forward+ live-input flight & visual playtest harness for Air Zermatt.
# Usage: tools/run_live_playtest.sh [out_dir]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-/tmp/air_zermatt_playtest}"
GODOT="${GODOT:-godot}"
PLAYTEST_DISPLAY="${DISPLAY_OVERRIDE:-:1}"
PLAYTEST_TIMEOUT="${PLAYTEST_TIMEOUT:-240}"

mkdir -p "$OUT_DIR"
OUT_DIR="$(realpath "$OUT_DIR")"

EXPECTED_PNGS=(
	"01_career_lama_climb_over_zermatt.png"
	"02_free_flight_h125_cruise_over_buildings.png"
)

rm -f "$OUT_DIR/playtest_report.json"
for png in "${EXPECTED_PNGS[@]}"; do
	rm -f "$OUT_DIR/$png"
done

cd "$REPO_ROOT"
if [ ! -f games/air_zermatt/.godot/global_script_class_cache.cfg ]; then
	"$GODOT" --headless --path games/air_zermatt --import > /dev/null
fi

status=0
DISPLAY="$PLAYTEST_DISPLAY" timeout --kill-after=10 "$PLAYTEST_TIMEOUT" \
	"$GODOT" \
	--path games/air_zermatt \
	--rendering-driver vulkan \
	--rendering-method forward_plus \
	--resolution 1920x1080 \
	-s res://tools/live_input_playtest.gd \
	-- "$OUT_DIR" || status=$?

if [ ! -s "$OUT_DIR/playtest_report.json" ]; then
	echo "run_live_playtest: missing or empty $OUT_DIR/playtest_report.json" >&2
	status=1
fi

for png in "${EXPECTED_PNGS[@]}"; do
	if [ ! -s "$OUT_DIR/$png" ]; then
		echo "run_live_playtest: missing or empty $OUT_DIR/$png" >&2
		status=1
	fi
done

exit "$status"
