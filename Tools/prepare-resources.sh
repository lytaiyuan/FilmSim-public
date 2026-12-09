#!/bin/bash
# Copy tracked data and compile an iOS-only engine library with safe math.
# This never runs the macOS bundle script and never copies its metallib.
set -euo pipefail

task_here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
task_repo=$(CDPATH= cd -- "$task_here/.." && pwd)
task_engine="$task_repo/engine"
task_catalog="$task_repo/Resources/StockCatalog.json"
# Licence texts shared with the macOS app; the iOS bundle carries its own copy.
task_licenses="$task_repo/Resources/Licenses"

for task_input in "$task_engine/resources/spektrafilm_constants.bin" \
                  "$task_engine/resources/profiles/kodak_portra_400.json" \
                  "$task_engine/resources/print_luts.json" "$task_catalog" \
                  "$task_licenses/FilmSim-GPL-3.0.txt" \
                  "$task_licenses/Profiles-and-LUTs-CC-BY-SA-4.0.txt" \
                  "$task_licenses/metal-cpp-Apache-2.0.txt" \
                  "$task_licenses/Profiles-and-LUTs-CHANGELOG.txt" \
                  "$task_licenses/README.txt" \
                  "$task_licenses/Fonts-OFL-1.1.txt" \
                  "$task_licenses/Kaiyuan-OFL.txt" \
                  "$task_licenses/Seal-Fonts.txt" \
                  "$task_engine/resources_product/NOTICE.md" \
                  "$task_engine/third_party/libjpeg-turbo/LICENSE.md" \
                  "$task_engine/third_party/libjpeg-turbo/README.ijg" \
                  "$task_engine/third_party/libjpeg-turbo/FILMSIM-NOTICE.md"; do
    if [[ ! -s "$task_input" || ! -r "$task_input" ]]; then
        echo "error: Missing or unreadable iOS bundle input: $task_input" >&2
        exit 1
    fi
done
if [[ "${1:-}" == "--check-inputs" ]]; then
    echo "iOS resource inputs are present and readable"
    exit 0
fi

task_platform="${PLATFORM_NAME:-iphonesimulator}"
case "$task_platform" in
    iphoneos) task_target="air64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET:-17.0}" ;;
    iphonesimulator) task_target="air64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET:-17.0}-simulator" ;;
    *) echo "error: iOS engine shaders require iphoneos or iphonesimulator, got $task_platform" >&2; exit 1 ;;
esac
: "${TARGET_BUILD_DIR:?Run from Xcode or set TARGET_BUILD_DIR}"
: "${UNLOCALIZED_RESOURCES_FOLDER_PATH:?Run from Xcode or set UNLOCALIZED_RESOURCES_FOLDER_PATH}"
: "${DERIVED_FILE_DIR:?Run from Xcode or set DERIVED_FILE_DIR}"
task_bundle="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
task_out="$task_bundle/SpektraResources"
task_work="$DERIVED_FILE_DIR/FilmSimResources-$task_platform"
# A root Resources/ directory makes CFBundle treat an iOS app as an old-style
# macOS bundle, hiding its root Info.plist. Migrate only our recognised output;
# unexpected files are preserved and require a separate clean build directory.
python3 - "$task_bundle/Resources" "$task_engine" "$task_catalog" "$task_licenses" <<'PY'
from pathlib import Path
import sys

legacy, engine, catalog, licenses = map(Path, sys.argv[1:])
if not legacy.exists():
    raise SystemExit(0)
if legacy.is_symlink() or not legacy.is_dir():
    raise SystemExit("error: Unexpected legacy Resources path; use a clean build directory.")
files = [p for p in legacy.rglob("*") if p.is_file() or p.is_symlink()]
if not files:
    # A prior failure before resource compilation only created empty folders.
    for p in sorted((p for p in legacy.rglob("*") if p.is_dir()), key=lambda p: len(p.parts), reverse=True):
        p.rmdir()
    legacy.rmdir()
    raise SystemExit(0)
expected = {"engine/" + p.relative_to(engine / "resources").as_posix(): p
            for p in (engine / "resources").rglob("*") if p.is_file() and p.name != "spektrafilm.metallib"}
expected.update({"engine/profiles/" + p.name: p for p in (engine / "resources_product/profiles").glob("*.json")})
expected["engine/PRODUCT_PROFILES_NOTICE.md"] = engine / "resources_product/NOTICE.md"
expected["StockCatalog.json"] = catalog
expected.update({"Licenses/" + p.relative_to(licenses).as_posix(): p for p in licenses.rglob("*") if p.is_file()})
# Two unchanged data copies identify the previous FilmSim resource phase.
for relative in ["StockCatalog.json", "engine/spektrafilm_constants.bin"]:
    p = legacy / relative
    if p.is_symlink() or not p.is_file() or p.read_bytes() != expected[relative].read_bytes():
        raise SystemExit("error: Unrecognised legacy Resources contents; use a clean build directory.")
for p in files:
    relative = p.relative_to(legacy).as_posix()
    if p.is_symlink() or relative not in expected and relative != "engine/spektrafilm.metallib":
        raise SystemExit("error: Preserved unexpected legacy resource: " + str(p) + "; use a clean build directory.")
    if relative in expected and p.read_bytes() != expected[relative].read_bytes():
        raise SystemExit("error: Preserved modified legacy resource: " + str(p) + "; use a clean build directory.")
for p in files:
    p.unlink()
for p in sorted((p for p in legacy.rglob("*") if p.is_dir()), key=lambda p: len(p.parts), reverse=True):
    p.rmdir()
legacy.rmdir()
print("Migrated recognised legacy Resources output to SpektraResources")
PY
mkdir -p "$task_out/engine" "$task_work"
# A failed build must leave no runnable stale/macOS engine library behind.
rm -f "$task_out/engine/spektrafilm.metallib"
if ! task_tool_check=$(xcrun --sdk "$task_platform" metal --version 2>&1); then
    echo "error: Xcode's Metal Toolchain is unavailable. Install the official Metal Toolchain component in Xcode, then rebuild." >&2
    echo "$task_tool_check" >&2
    exit 1
fi

rm -rf "$task_work/engine" "$task_work/air"
mkdir -p "$task_work/engine" "$task_work/air"
rsync -a --delete --exclude=spektrafilm.metallib "$task_engine/resources/" "$task_work/engine/"
if [[ -d "$task_engine/resources_product/profiles" ]]; then
    cp "$task_engine/resources_product/profiles/"*.json "$task_work/engine/profiles/"
    cp "$task_engine/resources_product/NOTICE.md" "$task_work/engine/PRODUCT_PROFILES_NOTICE.md"
fi
task_airs=()
for task_shader in "$task_engine/src/shaders/"*.metal; do
    task_air="$task_work/air/$(basename "$task_shader" .metal).air"
    xcrun --sdk "$task_platform" metal -target "$task_target" \
        -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise \
        -Werror -c "$task_shader" -o "$task_air"
    task_airs+=("$task_air")
done
if [[ ${#task_airs[@]} -eq 0 ]]; then
    echo "error: No engine Metal shaders were found" >&2
    exit 1
fi
xcrun --sdk "$task_platform" metallib "${task_airs[@]}" -o "$task_work/engine/spektrafilm.metallib"
rsync -a --delete "$task_work/engine/" "$task_out/engine/"
cp "$task_catalog" "$task_out/StockCatalog.json"
mkdir -p "$task_out/Licenses"
rsync -a --delete "$task_licenses/" "$task_out/Licenses/"
"$task_here/build-jpeg.sh"
cp "$task_engine/third_party/libjpeg-turbo/LICENSE.md" "$task_out/Licenses/libjpeg-turbo-LICENSE.md"
cp "$task_engine/third_party/libjpeg-turbo/README.ijg" "$task_out/Licenses/libjpeg-turbo-README.ijg"
cp "$task_engine/third_party/libjpeg-turbo/FILMSIM-NOTICE.md" "$task_out/Licenses/libjpeg-turbo-FILMSIM-NOTICE.md"
echo "iOS engine resources: $task_target, safe math, ${#task_airs[@]} shader files"
