#!/usr/bin/env python3
"""Run production RAW import and pixel decoding on a booted iOS simulator."""
from pathlib import Path
import argparse
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--device", required=True, help="Booted simulator UDID")
parser.add_argument("--derived-data", required=True, type=Path)
parser.add_argument("files", nargs="+", type=Path)
args = parser.parse_args()
project = Path(__file__).resolve().parent.parent
repo = project
objects = args.derived_data / "Build/Intermediates.noindex/FilmSim.build/Debug-iphonesimulator/FilmSim.build/Objects-normal/arm64"
engine = repo / "engine/src"
cpp = sorted((engine / "core").glob("*.cpp")) + [engine / "gpu/metal_gpu.cpp", engine / "gpu/metal_impl.cpp"]
cpp += sorted(p for p in (engine / "pipeline").glob("*.cpp") if p.name != "windows_unported.cpp")
linked = [objects / (p.stem + ".o") for p in cpp]
for path in linked + args.files:
    if not path.is_file():
        parser.error("Missing input (build the FilmSim simulator target first): " + str(path))
sdk = subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], text=True).strip()
with tempfile.TemporaryDirectory(prefix="filmsim-raw-regression-") as folder:
    executable = Path(folder) / "RawImportRegression"
    command = ["xcrun", "swiftc", "-swift-version", "5", "-sdk", sdk,
               "-target", "arm64-apple-ios17.0-simulator", "-D", "RAW_IMPORT_REGRESSION",
               "-module-cache-path", str(Path(folder) / "ModuleCache"),
               "-import-objc-header", str(project / "FilmSim/Rendering/FilmSim-Bridging-Header.h"),
               "-I", str(repo / "engine/include")]
    command += [str(project / "FilmSim" / name) for name in ["Model/MobileEdit.swift", "Model/MobileFrameSettings.swift", "Model/MobileFrameCatalog.swift", "Model/MobileGeometry.swift", "Model/MobileCaptureSourceFormat.swift", "Model/MobileCameraCaptureFraming.swift",
                "Storage/MobileLibrary.swift", "Storage/MobileLibraryDeletion.swift", "Storage/MobilePhotoAssetImporter.swift",
                "Storage/MobileCaptureStore.swift", "Storage/MobilePhotoLibrarySaver.swift",
                "Storage/MobileThumbnailStore.swift", "Storage/MobileEditorSnapshotStore.swift",
                "Rendering/MappedRaster.swift", "Rendering/MobileImageDecoder.swift"]]
    command += [str(project / "FilmSimTests/RawImportRegression.swift")] + [str(p) for p in linked]
    for framework in ["Foundation", "Metal", "QuartzCore", "CoreText", "CoreGraphics", "Accelerate",
                      "CoreImage", "ImageIO", "UniformTypeIdentifiers", "Photos"]:
        command += ["-framework", framework]
    command += ["-lc++", "-o", str(executable)]
    subprocess.run(command, check=True)
    subprocess.run(["xcrun", "simctl", "spawn", args.device, str(executable),
                    *[str(p.resolve()) for p in args.files]], check=True)