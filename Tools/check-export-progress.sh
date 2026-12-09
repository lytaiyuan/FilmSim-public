#!/bin/bash
# Actual codec phase callbacks and Renderer progress completion semantics.
set -euo pipefail
task_here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
task_project=$(CDPATH= cd -- "$task_here/.." && pwd)
task_repo="$task_project"
task_work=$(mktemp -d "${TMPDIR:-/tmp}/filmsim-progress-check.XXXXXX")
trap 'rm -rf "$task_work"' EXIT
"$task_here/build-jpeg.sh" --sdk macosx --arch "$(uname -m)" --output "$task_work/jpeg"
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror \
  -I"$task_repo/engine/third_party/libjpeg-turbo/config" \
  -I"$task_repo/engine/third_party/libjpeg-turbo/src" \
  -c "$task_project/FilmSim/Export/FilmSimJPEG.c" -o "$task_work/bridge.o"
xcrun swiftc -O -swift-version 5 -warnings-as-errors -strict-concurrency=targeted \
  -module-cache-path "$task_work/ModuleCache" \
  -D MOBILE_EXPORT_PROGRESS_REGRESSION \
  -import-objc-header "$task_project/FilmSim/Export/FilmSimJPEG.h" \
  "$task_project/FilmSim/Export/"*.swift \
  "$task_project/FilmSim/Rendering/MobileExportProgress.swift" \
  "$task_project/FilmSimTests/MobileExportProgressRegression.swift" \
  "$task_work/bridge.o" "$task_work/jpeg/libjpeg.a" -o "$task_work/progress-tests"
"$task_work/progress-tests"
