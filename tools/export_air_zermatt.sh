#!/usr/bin/env bash
# Exports and packages Air Zermatt (Linux smoke-test + Windows x64 playable zip)
# into build/air_zermatt/ (gitignored).
#
# Usage:
#   tools/export_air_zermatt.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

GODOT="${GODOT:-godot}"
GODOT_VERSION="4.6.3.stable"
PROJECT_DIR="$ROOT/games/air_zermatt"
BUILD_DIR="$ROOT/build/air_zermatt"
LINUX_DIR="$BUILD_DIR/linux"
WIN_DIR="$BUILD_DIR/windows"
STAGE_DIR="$BUILD_DIR/AirZermatt"
TEMPLATES_ROOT="${HOME}/.local/share/godot/export_templates"
TEMPLATES_DIR="${TEMPLATES_ROOT}/${GODOT_VERSION}"

REQUIRED_TEMPLATES=(
	version.txt
	linux_debug.x86_64
	linux_release.x86_64
	windows_debug_x86_64.exe
	windows_release_x86_64.exe
)

fail() {
	echo "export_air_zermatt: ERROR: $*" >&2
	exit 1
}

check_godot_log() {
	local label="$1"
	local log_file="$2"
	if grep -E -q '(^|[[:space:]])(ERROR|SCRIPT ERROR):' "$log_file"; then
		echo "export_air_zermatt: $label emitted Godot ERROR/SCRIPT ERROR lines:" >&2
		grep -E -n '(^|[[:space:]])(ERROR|SCRIPT ERROR):' "$log_file" >&2 || true
		exit 1
	fi
}

[[ "$(uname -s)" == "Linux" ]] || fail "Must run on Linux (got $(uname -s))"
command -v "$GODOT" >/dev/null 2>&1 || fail "godot binary not found: $GODOT"
command -v zip >/dev/null 2>&1 || fail "zip command not found"
command -v sha256sum >/dev/null 2>&1 || fail "sha256sum command not found"

INSTALLED_GODOT="$("$GODOT" --version | tr -d '\r' | head -n 1)"
[[ "$INSTALLED_GODOT" == "${GODOT_VERSION}"* ]] || fail "Expected Godot ${GODOT_VERSION}, got ${INSTALLED_GODOT}"

[[ -d "$TEMPLATES_DIR" ]] || fail "Missing export templates directory: $TEMPLATES_DIR"
for tmpl in "${REQUIRED_TEMPLATES[@]}"; do
	[[ -f "$TEMPLATES_DIR/$tmpl" ]] || fail "Missing export template: $TEMPLATES_DIR/$tmpl"
done

[[ -f "$PROJECT_DIR/assets/generated/manifest.json" ]] || fail "Missing generated manifest at $PROJECT_DIR/assets/generated/manifest.json"
[[ -f "$PROJECT_DIR/export_presets.cfg" ]] || fail "Missing $PROJECT_DIR/export_presets.cfg"

VERSION="$(grep -E '^config/version=' "$PROJECT_DIR/project.godot" | head -n 1 | sed -E 's/^config\/version="(.*)"/\1/')"
[[ -n "$VERSION" ]] || VERSION="0.4.0"
ZIP_NAME="AirZermatt-v${VERSION}-Windows-x64.zip"
ZIP_PATH="$BUILD_DIR/$ZIP_NAME"

TMP_XDG="$(mktemp -d)"
SMOKE_XDG="$(mktemp -d)"
cleanup() {
	rm -rf "$TMP_XDG" "$SMOKE_XDG"
}
trap cleanup EXIT

mkdir -p "$TMP_XDG/godot"
ln -s "$TEMPLATES_ROOT" "$TMP_XDG/godot/export_templates"

echo "[1/6] Cleaning build directories under $BUILD_DIR..."
rm -rf "$LINUX_DIR" "$WIN_DIR" "$STAGE_DIR" "$ZIP_PATH" "$BUILD_DIR/SHA256SUMS.txt" "$BUILD_DIR/release-notes.md"
mkdir -p "$LINUX_DIR" "$WIN_DIR" "$STAGE_DIR"

echo "[2/6] Running isolated Godot --import..."
IMPORT_LOG="$TMP_XDG/import.log"
XDG_DATA_HOME="$TMP_XDG" "$GODOT" --headless --path "$PROJECT_DIR" --import 2>&1 | tee "$IMPORT_LOG"
check_godot_log "--import" "$IMPORT_LOG"

echo "[3/6] Exporting Linux preset..."
LINUX_LOG="$TMP_XDG/export_linux.log"
XDG_DATA_HOME="$TMP_XDG" "$GODOT" --headless --path "$PROJECT_DIR" --export-release "Linux" "$LINUX_DIR/AirZermatt.x86_64" 2>&1 | tee "$LINUX_LOG"
check_godot_log "export Linux" "$LINUX_LOG"
[[ -x "$LINUX_DIR/AirZermatt.x86_64" ]] || fail "Linux binary missing: $LINUX_DIR/AirZermatt.x86_64"
[[ -s "$LINUX_DIR/AirZermatt.pck" ]] || fail "Linux PCK missing or empty: $LINUX_DIR/AirZermatt.pck"

echo "[4/6] Exporting Windows Desktop preset..."
WIN_LOG="$TMP_XDG/export_windows.log"
XDG_DATA_HOME="$TMP_XDG" "$GODOT" --headless --path "$PROJECT_DIR" --export-release "Windows Desktop" "$WIN_DIR/AirZermatt.exe" 2>&1 | tee "$WIN_LOG"
check_godot_log "export Windows Desktop" "$WIN_LOG"
[[ -s "$WIN_DIR/AirZermatt.exe" ]] || fail "Windows exe missing or empty: $WIN_DIR/AirZermatt.exe"
[[ -s "$WIN_DIR/AirZermatt.pck" ]] || fail "Windows PCK missing or empty: $WIN_DIR/AirZermatt.pck"

echo "[5/6] Smoke-testing Linux binary (120 frames from /tmp with isolated XDG_DATA_HOME)..."
SMOKE_LOG="$TMP_XDG/smoke_linux.log"
(
	cd /tmp
	XDG_DATA_HOME="$SMOKE_XDG" "$LINUX_DIR/AirZermatt.x86_64" --headless --quit-after 120
) 2>&1 | tee "$SMOKE_LOG"
check_godot_log "Linux smoke test" "$SMOKE_LOG"

echo "[6/6] Packaging Windows x64 playable zip, SHA256SUMS.txt & release-notes.md..."
cp "$WIN_DIR/AirZermatt.exe" "$STAGE_DIR/AirZermatt.exe"
cp "$WIN_DIR/AirZermatt.pck" "$STAGE_DIR/AirZermatt.pck"

cat >"$STAGE_DIR/Play Air Zermatt.bat" <<'BAT'
@echo off
cd /d "%~dp0"
start "" "%~dp0AirZermatt.exe"
BAT
# Ensure CRLF line endings for Windows batch compatibility
sed -i 's/\r$//; s/$/\r/' "$STAGE_DIR/Play Air Zermatt.bat"

cat >"$STAGE_DIR/HOW_TO_PLAY.txt" <<EOF
========================================================================
AIR ZERMATT v${VERSION} — Matterhorn Rescue & Flight Operations (Windows x64)
========================================================================

QUICK START
-----------
1. Extract the entire "AirZermatt" folder anywhere on your PC
   (keep AirZermatt.exe and AirZermatt.pck in the same folder!).
2. Double-click "Play Air Zermatt.bat" or "AirZermatt.exe".
3. Wait through the ~4.5 s Matterhorn rotor-spool intro (or press any
   key / mouse button / controller button to fly right away).

FLIGHT & CAMERA CONTROLS
------------------------
  Cyclic (Pitch / Roll)   : W / A / S / D  or  Arrow Keys  or  Left Stick
  Collective (Up / Down)  : Shift / Ctrl   or  R2 / L2 (RT / LT)
  Tail Rotor Yaw          : Q / E          or  L1 / R1 (LB / RB)
  Camera Mode Cycle       : C  or  Select / Back (Diorama -> Follow -> Seated Cockpit)
  Free Look / Orbit       : Mouse (or Right Stick, R3 to recenter)
  Cockpit 3D Switches     : Hold Alt + Left Click on overhead/pedestal switches
  Hoist Cable Up / Down   : I / K or Mouse Wheel or D-Pad Up / Down
  Hook / Release Load     : Space or A
  Emergency Jettison      : X
  SAS Assisted / Pro Mode : Z or D-Pad Left
  Searchlight ON/OFF      : L
  Kneeboard Tablet        : Hold Tab or M or Y
  Day / Night Scrub       : , / . (-0.5 h / +0.5 h)  |  T (Time speed 1x/60x/240x)
  Reset to Helipad        : R or D-Pad Right (also respawns after helicopter crash!)
  Pause & Controller Menu : Esc or Start (open Pause -> Controller Settings to remap any button/axis)

CRASHES & LANDINGS
------------------
- Skids tolerate smooth & firm landings cleanly; overly hard impacts damage
  hull integrity, and high-energy impacts or rotor strikes trigger a crash
  explosion. Press R (or open Pause Menu -> Reset) to respawn at the helipad.

AUDIO & CUSTOM MUSIC
--------------------
- Includes the 3-track Air Zermatt original soundtrack ("High Pass",
  "Modern Chill Electronic Loop", and "Twilight Ridge") playing in a loop.
- You can also drop additional .mp3, .ogg, or .wav files into a "music" folder
  next to AirZermatt.exe to include your own tracks automatically.
- Open Pause Menu (Esc) to adjust Music & Sound (SFX) ON/OFF and volume
  sliders independently (saved automatically).
- Graphics Quality defaults to "High" for crisp smooth frame rates; switch
  between "High", "Ultra RTX", and "Performance" anytime in Pause Menu.

STEAM CONTROLLER NOTES
----------------------
- On Windows, Steam Input / XInput works directly.
- On Linux desktop launches, use games/air_zermatt/run_air_zermatt.sh
  (if in Lizard Desktop Mode, hold Menu ≡ for 2 s until it buzzes to
  switch to Gamepad Mode).
EOF

(
	cd "$BUILD_DIR"
	zip -rq "$ZIP_NAME" "AirZermatt"
	sha256sum "$ZIP_NAME" >"SHA256SUMS.txt"
)

ZIP_SIZE_HUMAN="$(du -h "$ZIP_PATH" | cut -f1)"
ZIP_SHA256="$(awk '{print $1}' "$BUILD_DIR/SHA256SUMS.txt")"

cat >"$BUILD_DIR/release-notes.md" <<EOF
# Air Zermatt v${VERSION} (Windows x64 Playable Build)

Playable Windows x64 build of **Air Zermatt — Matterhorn Rescue & Flight Operations** built with Godot ${GODOT_VERSION} (Forward+ / Jolt Physics).

## Download & Play (Windows x64)
1. Download **\`${ZIP_NAME}\`** (\`${ZIP_SIZE_HUMAN}\`).
2. Extract the **\`AirZermatt\`** folder (keep \`AirZermatt.exe\` and \`AirZermatt.pck\` together).
3. Double-click **\`Play Air Zermatt.bat\`** or **\`AirZermatt.exe\`** (see \`HOW_TO_PLAY.txt\` for full controls).

## What's New in v${VERSION}
- **Classic Clay Chalets & Crisp ~1.2 m/px Ground Textures:** Per-region 4096×4096 Zermatt ground albedo maps (\`zermatt_terrain.gdshader\`) with crisp roads, trails, plazas, and soft warm dim night glow on classic v0.2.0 chalets (while gondolas stay unlit at night).
- **Carved Flow-Directed Glacial Rivers & Alpine Lakes:** \`1,257\` river channels carved into the terrain mesh and \`501×501\` collision grids with monotonic downstream elevations and mineral glacial water shaders (\`alpine_water.gdshader\`).
- **Agile H125 Flight & Crash/Explosion Physics:** Snappier lateral cyclic strafe, rapid collective-dump descent (\`-18 to -22 m/s\`) with smooth hover flare, forgiving skid landings, hull integrity tracking, and fireball/debris crash FX (\`R\` / Reset respawns at helipad).
- **Soundtrack, Minimal H125 Audio & Intro:** Bundled 3-track original soundtrack (\`High Pass\`, \`Modern Chill Electronic Loop\`, \`Twilight Ridge\`) + custom \`music/\` folder decoding, softened minimal H125 engine/rotor hum + crash boom on \`SFX\` bus, independent Pause Menu Music/SFX sliders, 4.5 s rotor-spool intro sequence, non-double-interpolated smooth camera, \`High\` default graphics preset, and Steam Controller Lizard-Mode detection.

## Checksum (\`SHA256SUMS.txt\`)
\`\`\`
${ZIP_SHA256}  ${ZIP_NAME}
\`\`\`
EOF

echo "export_air_zermatt: SUCCESS -> $ZIP_PATH ($ZIP_SIZE_HUMAN)"
echo "export_air_zermatt: SHA256  -> $ZIP_SHA256"
