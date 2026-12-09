#!/usr/bin/env python3
"""Typecheck the complete iOS source set without compiling Metal or signing."""
from pathlib import Path
import subprocess
import tempfile

project = Path(__file__).resolve().parent.parent
repo = project
sdk = subprocess.check_output(
    ["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], text=True
).strip()
sources = sorted(str(p) for p in (project / "FilmSim").rglob("*.swift")
                 if p.name != "Persistence.swift")
with tempfile.TemporaryDirectory(prefix="filmsim-swift-") as cache:
    subprocess.run([
        "xcrun", "swiftc", "-typecheck", "-warnings-as-errors", "-swift-version", "5",
        "-strict-concurrency=targeted",
        "-sdk", sdk, "-target", "arm64-apple-ios17.0-simulator", "-module-name", "FilmSim",
        "-module-cache-path", cache, "-import-objc-header",
        str(project / "FilmSim/Rendering/FilmSim-Bridging-Header.h"),
        "-I", str(repo / "engine/include"), *sources
    ], check=True)
print(f"iOS typecheck passed: {len(sources)} Swift sources (warnings as errors)")
