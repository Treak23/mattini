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
[[ -n "$VERSION" ]] || VERSION="0.6.0"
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

echo "[6/6] Packaging Windows x64 installer + playable zip, SHA256SUMS.txt & release-notes.md..."
cp "$WIN_DIR/AirZermatt.exe" "$STAGE_DIR/AirZermatt.exe"
cp "$WIN_DIR/AirZermatt.pck" "$STAGE_DIR/AirZermatt.pck"

cat >"$STAGE_DIR/Play Air Zermatt.bat" <<'BAT'
@echo off
cd /d "%~dp0"
start "" "%~dp0AirZermatt.exe"
BAT
sed -i 's/\r$//; s/$/\r/' "$STAGE_DIR/Play Air Zermatt.bat"

cat >"$STAGE_DIR/Install Air Zermatt.bat" <<'BAT'
@echo off
setlocal
set "SRC=%~dp0"
set "DEST=%LOCALAPPDATA%\Programs\AirZermatt"
echo Installing Air Zermatt to "%DEST%"...
if not exist "%DEST%" mkdir "%DEST%"
copy /Y "%SRC%AirZermatt.exe" "%DEST%\AirZermatt.exe" >nul || goto :err
copy /Y "%SRC%AirZermatt.pck" "%DEST%\AirZermatt.pck" >nul || goto :err
copy /Y "%SRC%Play Air Zermatt.bat" "%DEST%\Play Air Zermatt.bat" >nul || goto :err
copy /Y "%SRC%Uninstall Air Zermatt.bat" "%DEST%\Uninstall Air Zermatt.bat" >nul || goto :err
copy /Y "%SRC%HOW_TO_PLAY.txt" "%DEST%\HOW_TO_PLAY.txt" >nul || goto :err
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ws = New-Object -ComObject WScript.Shell; foreach ($lnk in @('%USERPROFILE%\Desktop\Air Zermatt.lnk', '%APPDATA%\Microsoft\Windows\Start Menu\Programs\Air Zermatt.lnk')) { $s = $ws.CreateShortcut($lnk); $s.TargetPath = '%LOCALAPPDATA%\Programs\AirZermatt\AirZermatt.exe'; $s.WorkingDirectory = '%LOCALAPPDATA%\Programs\AirZermatt'; $s.Description = 'Air Zermatt - Matterhorn Rescue and Flight Operations'; $s.Save() }" || goto :err
echo.
echo Air Zermatt installed! Desktop and Start Menu shortcuts created.
choice /C YN /N /M "Launch Air Zermatt now? [Y/N]: "
if errorlevel 2 exit /b 0
start "" "%DEST%\AirZermatt.exe"
exit /b 0
:err
echo ERROR: Installation failed.
pause
exit /b 1
BAT
sed -i 's/\r$//; s/$/\r/' "$STAGE_DIR/Install Air Zermatt.bat"

cat >"$STAGE_DIR/Uninstall Air Zermatt.bat" <<'BAT'
@echo off
setlocal
set "DEST=%LOCALAPPDATA%\Programs\AirZermatt"
echo Uninstalling Air Zermatt...
if exist "%USERPROFILE%\Desktop\Air Zermatt.lnk" del /F /Q "%USERPROFILE%\Desktop\Air Zermatt.lnk"
if exist "%APPDATA%\Microsoft\Windows\Start Menu\Programs\Air Zermatt.lnk" del /F /Q "%APPDATA%\Microsoft\Windows\Start Menu\Programs\Air Zermatt.lnk"
if exist "%DEST%" rmdir /S /Q "%DEST%"
echo Air Zermatt has been uninstalled.
pause
BAT
sed -i 's/\r$//; s/$/\r/' "$STAGE_DIR/Uninstall Air Zermatt.bat"

cat >"$STAGE_DIR/HOW_TO_PLAY.txt" <<EOF
========================================================================
AIR ZERMATT v${VERSION} — Matterhorn Rescue & Flight Operations (Windows x64)
========================================================================

INSTALL OR PLAY (WINDOWS x64)
-----------------------------
Option A — Local Install (Desktop + Start Menu Shortcuts, No Admin Needed):
  1. Extract the entire "AirZermatt" folder.
  2. Double-click "Install Air Zermatt.bat" (installs to
     %LOCALAPPDATA%\Programs\AirZermatt with Desktop/Start Menu shortcuts).
  3. Double-click "Uninstall Air Zermatt.bat" anytime to remove it cleanly.

Option B — Portable Play:
  1. Keep AirZermatt.exe and AirZermatt.pck in the same folder.
  2. Double-click "Play Air Zermatt.bat" or "AirZermatt.exe".

FLIGHT & CAMERA CONTROLS
------------------------
  Cyclic (Pitch / Roll)   : W / A / S / D  or  Arrow Keys  or  Left Stick
  Collective (Up / Down)  : Shift / Ctrl   or  R2 / L2 (RT / LT)
  Tail Rotor Yaw          : Q / E          or  L1 / R1 (LB / RB)
  Auto-Hover Toggle       : H
  Camera Mode Cycle       : C  or  Select / Back (Diorama -> Follow -> Seated Cockpit)
  Free Look / Orbit       : Mouse (or Right Stick, R3 to recenter)
  Cockpit 3D Switches     : Hold Alt + Left Click (GTN 750Xi touchscreen + switches)
  Hoist Cable Up / Down   : I / K or Mouse Wheel or D-Pad Up / Down
  Hook / Release Load     : Space or A
  Emergency Jettison      : X
  SAS Assisted / Pro Mode : Z or D-Pad Left
  Searchlight ON/OFF      : L
  Kneeboard Tablet        : Hold Tab or M or Y (LB/RB or Q/E switches tabs in HQ)
  Day / Night Scrub       : , / . (-0.5 h / +0.5 h)  |  T (Time speed 1x/60x/240x)
  Reset to Helipad        : R or D-Pad Right (also respawns after helicopter crash)
  Pause & Controller Menu : Esc or Start (Pause -> Controller Settings to remap)

WHAT'S NEW IN v${VERSION}
-------------------------
- 4-Aircraft Career Operations & Auto HQ Turnaround: Fly the Lama, H125, H130,
  and Bell 429 across VIP Tours (with VIP Thrill bonus), Alpine Hut Slings,
  Construction Longlines, Cliff Side-Hoist Rescues, Heli-Ski Drops, Avalanche
  Control, and 24h Emergency Night Scrambles. Returning and landing back on the
  Zermatt Heliport automatically opens the Mid-Shift HQ Turnaround menu.
- Flat-Rated Alpine Climb & Brisk Descent: Flat-rated turboshaft climb curves to
  2,500 m ASL, Vy translational lift bonus, crisp two-stage lowering, self-explaining
  HUD caution banners (silent of false over-torque warnings), and Steam Controller /
  gamepad navigation across every menu.
- Mountain Name Popups & Avionics: Subtle 3D peak popups appear as you approach
  major Valais summits (highlighting VIP Tour peaks), alongside an interactive
  Garmin GTN 750Xi cockpit moving map (zoom, pan, HDG-UP/NORTH-UP, active DTO).
- SWISSIMAGE Satellite Landscape, Pure Clay Chalets & Deep Winter Ice/Snow: Terrain
  and surroundings painted from real swisstopo orthophotos without synthetic concrete
  aprons around huts or villages, pure matte clay buildings, 4-class aerialways,
  OSM ski pistes, frozen rivers/lakes, and snow + rime-ice winter cliffs.
EOF

(
	cd "$BUILD_DIR"
	zip -rq "$ZIP_NAME" "AirZermatt"
	sha256sum "$ZIP_NAME" >"SHA256SUMS.txt"
)

ZIP_SIZE_HUMAN="$(du -h "$ZIP_PATH" | cut -f1)"
ZIP_SHA256="$(awk '{print $1}' "$BUILD_DIR/SHA256SUMS.txt")"

cat >"$BUILD_DIR/release-notes.md" <<EOF
# Air Zermatt v${VERSION} (Windows x64 Playable & Installer Build)

Playable & installable Windows x64 build of **Air Zermatt — Matterhorn Rescue & Flight Operations** built with Godot ${GODOT_VERSION} (Forward+ / Jolt Physics).

## Download & Install (Windows x64)
1. Download **\`${ZIP_NAME}\`** (\`${ZIP_SIZE_HUMAN}\`).
2. Extract the **\`AirZermatt\`** folder.
3. Either run **\`Install Air Zermatt.bat\`** (installs to \`%LOCALAPPDATA%\\Programs\\AirZermatt\` with Desktop & Start Menu shortcuts and an \`Uninstall Air Zermatt.bat\`, no admin required) **or** play portably with **\`Play Air Zermatt.bat\`** / **\`AirZermatt.exe\`** (keep \`AirZermatt.exe\` and \`AirZermatt.pck\` together).

## What's New in v${VERSION}
- **4-Aircraft Career HQ, Tutorial & Auto-Open Helipad Turnaround:** Operate the **Lama**, **H125**, **H130**, and **Bell 429** across VIP Tours (with **VIP Thrill** tips), Alpine Hut Slings, Longline Construction, Side-Hoist Mountain Rescues, Heli-Ski Drops, Avalanche Control, and 24h Night Scrambles with AI fleet routing, interactive Career Tutorial, and automatic mid-shift HQ menu open on helipad return.
- **Flat-Rated Alpine Climb, Crisp Descent & Avionics:** POH-ordered flat-rated climb (\`10.2–14.0 m/s\`), responsive two-stage lowering (\`-15 to -17 m/s\`), longitudinal cyclic propulsion without steep-tilt lift loss, silent false warnings with clear HUD caution banners, subtle **3D Mountain Name & VIP Tour Peak Popups** (\`★ Matterhorn · 4478 m · VIP VIEW\`), interactive **Garmin GTN 750Xi** & Kneeboard moving map, and full gamepad/Steam Controller UI support.
- **SWISSIMAGE Satellite Landscape, Pure Matte Clay Chalets & Winter Snow/Ice:** Zermatt valley, huts, and 60×50 km surroundings painted from swisstopo \`SWISSIMAGE\` orthophotos with 2D roof-ghost inpainting and zero synthetic concrete aprons around huts or villages; pure matte clay buildings; Deep Winter snow & rime-ice cliffs; carved frozen rivers/lakes; OSM ski pistes; and 4-class aerialways (3S, Pendelbahn, Gondola, Chairlift).

## Checksum (\`SHA256SUMS.txt\`)
\`\`\`
${ZIP_SHA256}  ${ZIP_NAME}
\`\`\`
EOF

echo "export_air_zermatt: SUCCESS -> $ZIP_PATH ($ZIP_SIZE_HUMAN)"
echo "export_air_zermatt: SHA256  -> $ZIP_SHA256"
