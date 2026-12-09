#!/usr/bin/env python3
"""CPU geometry and real Metal full-input/windowed geometry regression."""
from pathlib import Path
import argparse
import os
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--engine-library", type=Path)
parser.add_argument("--shader", type=Path)
parser.add_argument("--probe-only", action="store_true")
args = parser.parse_args()
project = Path(__file__).resolve().parent.parent
repo = project
app = project / "FilmSim"
shader = (args.shader or app/"Rendering/MobileOutput.metal").resolve()
with tempfile.TemporaryDirectory(prefix="filmsim-geometry-", dir="/tmp") as temporary:
    work = Path(temporary)
    base = ["xcrun","swiftc","-swift-version","5","-warnings-as-errors","-parse-as-library",
            "-module-cache-path",str(work/"ModuleCache")]
    models = [app/"Model/MobileEdit.swift",app/"Model/MobileFrameSettings.swift",app/"Model/MobileFrameCatalog.swift",app/"Model/MobileGeometry.swift",app/"Model/MobileCaptureSourceFormat.swift",app/"Model/MobileCameraCaptureFraming.swift"]
    cpu = work/"geometry-cpu"
    subprocess.run([*base,"-D","MOBILE_GEOMETRY_REGRESSION",*map(str,models),str(app/"Model/CropDraft.swift"),
        str(project/"FilmSimTests/MobileGeometryRegression.swift"),"-o",str(cpu)],check=True)
    subprocess.run([str(cpu)],check=True)
    library = args.engine_library.resolve() if args.engine_library else work/"libFilmSimGeometryEngine.dylib"
    if not args.engine_library:
        source = repo/"engine/src"
        files = sorted((source/"core").glob("*.cpp")) + [source/"gpu/metal_gpu.cpp",source/"gpu/metal_impl.cpp"]
        files += sorted(p for p in (source/"pipeline").glob("*.cpp") if p.name != "windows_unported.cpp")
        command = ["xcrun","clang++","-std=c++20","-O2","-dynamiclib","-mmacosx-version-min=15.0",
            "-I"+str(repo/"engine/include"),"-I"+str(source),"-I"+str(source/"core"),
            "-I"+str(repo/"engine/third_party/metal-cpp"),*map(str,files)]
        for name in ["Foundation","Metal","QuartzCore","CoreText","CoreGraphics","Accelerate"]:
            command += ["-framework",name]
        subprocess.run([*command,"-o",str(library)],check=True)
    gpu = work/"geometry-gpu"
    sources = [*models,app/"Storage/MobileLibrary.swift",app/"Rendering/MappedRaster.swift",
        app/"Storage/MobileLibraryDeletion.swift",app/"Storage/MobileCaptureStore.swift",app/"Storage/MobilePhotoLibrarySaver.swift",
        app/"Storage/MobileThumbnailStore.swift",app/"Storage/MobileEditorSnapshotStore.swift",
        app/"Rendering/MobileColourTransform.swift",app/"Rendering/MobilePostProcessor.swift",
        app/"Rendering/MobileGPUSubmissionGate.swift",
        app/"Rendering/MobileImageDecoder.swift",app/"Export/ExportRaster.swift",
        project/"FilmSimTests/WindowOutputRegression.swift",project/"FilmSimTests/SourceFramingRegression.swift"]
    subprocess.run([*base,"-D","WINDOW_OUTPUT_REGRESSION","-import-objc-header",
        str(app/"Rendering/FilmSim-Bridging-Header.h"),"-I",str(repo/"engine/include"),
        *map(str,sources),str(library),"-Xlinker","-rpath","-Xlinker",str(library.parent),"-o",str(gpu)],check=True)
    environment = dict(os.environ,CFFIXED_USER_HOME=str(work/"Home"))
    if args.probe_only: environment["FILMSIM_GEOMETRY_PROBE_ONLY"] = "1"
    subprocess.run([str(gpu),str(shader),str(repo/"engine/resources")],check=True,env=environment)