#!/usr/bin/env python3
"""Gate the product's one exposure policy, without XCTest.

Compiles the real production model files plus the standalone regression:
every develop states the calibrated pre-film exposure for its source kind,
the engine is never asked to meter, a library record written before the policy
still decodes, and film exposure compensation round-trips.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

project = Path(__file__).resolve().parent.parent
sources = [
    "FilmSim/Model/MobileExposure.swift",
    "FilmSim/Model/MobileSeal.swift",
    "FilmSim/Model/MobileFrameCatalog.swift",
    "FilmSim/Model/MobileFrameText.swift",
    "FilmSim/Model/MobileFrameLayout.swift",
    "FilmSim/Model/MobileFrameSettings.swift",
    "FilmSim/Model/MobileEdit.swift",
    "FilmSimTests/ExposurePolicyRegression.swift",
]
with tempfile.TemporaryDirectory(prefix="filmsim-exposure-policy-") as temporary:
    binary = Path(temporary) / "ExposurePolicyRegression"
    cache = Path(temporary) / "ModuleCache"
    compile_command = [
        "xcrun", "swiftc", "-swift-version", "5",
        "-module-cache-path", str(cache),
        *[str(project / source) for source in sources],
        "-o", str(binary),
    ]
    subprocess.run(compile_command, check=True)
    result = subprocess.run([str(binary)], check=False)
    if result.returncode != 0:
        sys.exit(result.returncode)
