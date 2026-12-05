#!/usr/bin/env bash
# Autonomous RTX 4090 Forward+ screenshot harness for Air Zermatt (Component 9).
# Usage: tools/capture_air_zermatt_shots.sh [out_dir]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-/tmp/air_zermatt_audit}"
GODOT="${GODOT:-godot}"
CAPTURE_DISPLAY="${DISPLAY_OVERRIDE:-:1}"
CAPTURE_TIMEOUT="${CAPTURE_TIMEOUT:-180}"

mkdir -p "$OUT_DIR"
OUT_DIR="$(realpath "$OUT_DIR")"

EXPECTED_PNGS=(
	"01_heliport_0800_summer.png"
	"02_heliport_0800_winter.png"
	"03_heliport_2200_night_tail_light.png"
	"04_taesch_deep_winter_1230.png"
	"05_frozen_schwarzsee_and_rivers_winter.png"
	"06_ski_pistes_and_matterhorn_alpenglow_1745.png"
	"07_gondolas_furi_small_vs_pendelbahn_vs_3s.png"
	"08_cockpit_gtn750_zoom_and_dto.png"
)

for png in "${EXPECTED_PNGS[@]}"; do
	rm -f "$OUT_DIR/$png"
done

cd "$REPO_ROOT"
if [ ! -f games/air_zermatt/.godot/global_script_class_cache.cfg ]; then
	"$GODOT" --headless --path games/air_zermatt --import > /dev/null
fi
status=0
DISPLAY="$CAPTURE_DISPLAY" timeout --kill-after=10 "$CAPTURE_TIMEOUT" \
	"$GODOT" \
	--path games/air_zermatt \
	--rendering-driver vulkan \
	--rendering-method forward_plus \
	--resolution 1920x1080 \
	-s res://tools/visual_audit_capture.gd \
	-- "$OUT_DIR" || status=$?

for png in "${EXPECTED_PNGS[@]}"; do
	if [ ! -s "$OUT_DIR/$png" ]; then
		echo "capture_air_zermatt_shots: missing or empty $OUT_DIR/$png" >&2
		status=1
	fi
done

exit "$status"
