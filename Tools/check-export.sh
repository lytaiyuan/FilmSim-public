#!/bin/bash
# Production codec regression. Optional --large also encodes 8064x6048 JPEG
# from generated scanlines and checks sampled incremental phys_footprint.
set -euo pipefail
task_here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
task_project=$(CDPATH= cd -- "$task_here/.." && pwd)
task_repo="$task_project"
task_work=$(mktemp -d "${TMPDIR:-/tmp}/filmsim-export-check.XXXXXX")
trap 'rm -rf "$task_work"' EXIT
task_arch=$(uname -m)
"$task_here/build-jpeg.sh" --sdk macosx --arch "$task_arch" --output "$task_work/jpeg"
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror \
    -I"$task_repo/engine/third_party/libjpeg-turbo/config" \
    -I"$task_repo/engine/third_party/libjpeg-turbo/src" \
    -c "$task_project/FilmSim/Export/FilmSimJPEG.c" -o "$task_work/bridge.o"
xcrun swiftc -O -swift-version 5 -module-cache-path "$task_work/ModuleCache" \
    -D EXPORT_STANDALONE_TESTS -import-objc-header "$task_project/FilmSim/Export/FilmSimJPEG.h" \
    "$task_project/FilmSim/Export/"*.swift "$task_project/FilmSimTests/ExportTests.swift" \
    "$task_work/bridge.o" "$task_work/jpeg/libjpeg.a" -o "$task_work/export-tests"
if [[ "${1:-}" == "--large" ]]; then
    FILMSIM_LARGE_JPEG_TEST=1 "$task_work/export-tests"
else
    "$task_work/export-tests"
fi
