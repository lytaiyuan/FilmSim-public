#!/bin/bash
# Build the pinned libjpeg-turbo source for this SDK. No downloads or CMake.
set -euo pipefail
task_here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec python3 "$task_here/build-jpeg.py" "$@"
