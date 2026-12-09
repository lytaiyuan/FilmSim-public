#!/usr/bin/env python3
"""Build/run the production full-resolution export regression on iOS Simulator or Mac."""
from pathlib import Path
import argparse
import subprocess
import tempfile
import os
import shutil

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--platform", choices=["simulator","mac"], default="simulator")
parser.add_argument("--device")
parser.add_argument("--derived-data", required=True, type=Path)
parser.add_argument("--output", required=True, type=Path)
parser.add_argument("--repeat", type=int, default=1)
parser.add_argument("--quarter-turns", type=int, default=0)
parser.add_argument("--crop-long-edge", type=int, help="Test a half-width/half-height center crop at this output cap")
parser.add_argument("files", nargs="+", type=Path)
args = parser.parse_args()
if args.crop_long_edge is not None and args.crop_long_edge < 1: parser.error("--crop-long-edge must be positive")
project = Path(__file__).resolve().parent.parent
repo = project
derived = args.derived_data.resolve()
app = derived / "Build/Products/Debug-iphonesimulator/FilmSim.app"
objects = derived / "Build/Intermediates.noindex/FilmSim.build/Debug-iphonesimulator/FilmSim.build/Objects-normal/arm64"
if args.platform == "simulator" and not args.device: parser.error("--device is required for simulator runs")
inputs = [app / "default.metallib", app / "SpektraResources/engine/spektrafilm.metallib"] if args.platform == "simulator" else [repo / "engine/resources/spektrafilm.metallib"]
for path in inputs + args.files:
    if not path.is_file(): parser.error("Missing fixture or built app input: " + str(path))
engine = repo / "engine/src"
cpp = sorted((engine / "core").glob("*.cpp")) + [engine / "gpu/metal_gpu.cpp",engine / "gpu/metal_impl.cpp"]
cpp += sorted(p for p in (engine / "pipeline").glob("*.cpp") if p.name != "windows_unported.cpp")
linked = ([objects / (p.stem + ".o") for p in cpp] + [objects / "FilmSimJPEG.o"]) if args.platform == "simulator" else []
for path in linked:
    if not path.is_file(): parser.error("Build FilmSim arm64 Simulator first; missing " + str(path))
if args.platform == "simulator":
    jpeg_libraries = sorted(derived.rglob("libjpeg.a"))
    if not jpeg_libraries: parser.error("No built iOS Simulator libjpeg.a in derived data")
    jpeg = next((p for p in jpeg_libraries if "simulator" in str(p).lower()), jpeg_libraries[0])
else:
    subprocess.run([str(project/"Tools/build-jpeg.sh"),"--sdk","macosx","--arch","arm64","--output",str(derived/"FullExportMac/JPEG")],check=True)
    jpeg = derived / "FullExportMac/JPEG/libjpeg.a"
sdk_name = "iphonesimulator" if args.platform == "simulator" else "macosx"
sdk = subprocess.check_output(["xcrun","--sdk",sdk_name,"--show-sdk-path"],text=True).strip()
sources = sorted(p for p in (project / "FilmSim").rglob("*.swift")
    if p.name == "ExportMemoryMetrics.swift" or
    (p.parent.name in {"Model", "Rendering", "Storage", "Export"}
     and p.name not in {"MobileSession.swift", "MetalPhotoCanvas.swift"}
     and not p.name.startswith("MobileSession+")))
with tempfile.TemporaryDirectory(prefix="filmsim-full-export-") as temporary:
    executable = Path(temporary) / "FullSizeExportRegression"
    if args.platform == "mac":
        work = Path(temporary)
        app = work / "RegressionResources"
        resources = app / "SpektraResources"
        resources.mkdir(parents=True)
        shutil.copytree(repo/"engine/resources",resources/"engine")
        for profile in (repo/"engine/resources_product/profiles").glob("*.json"):
            shutil.copy2(profile,resources/"engine/profiles"/profile.name)
        shutil.copy2(project/"Resources/StockCatalog.json",resources/"StockCatalog.json")
        engine_library = work / "libFilmSimRegressionEngine.dylib"
        engine_command = ["xcrun","clang++","-std=c++20","-O2","-dynamiclib","-mmacosx-version-min=15.0",
            "-I"+str(repo/"engine/include"),"-I"+str(repo/"engine/src"),"-I"+str(repo/"engine/src/core"),
            "-I"+str(repo/"engine/third_party/metal-cpp"),*map(str,cpp)]
        for framework in ["Foundation","Metal","QuartzCore","CoreText","CoreGraphics","Accelerate"]:
            engine_command += ["-framework",framework]
        engine_command += ["-o",str(engine_library)]
        subprocess.run(engine_command,check=True)
        wrapper = work / "FilmSimJPEG.o"
        subprocess.run(["xcrun","clang","-std=c11","-O2","-target","arm64-apple-macos15.0","-isysroot",sdk,
            "-I"+str(repo/"engine/third_party/libjpeg-turbo/config"),"-I"+str(repo/"engine/third_party/libjpeg-turbo/src"),
            "-c",str(project/"FilmSim/Export/FilmSimJPEG.c"),"-o",str(wrapper)],check=True)
        linked = [engine_library,wrapper]
    target = "arm64-apple-ios17.0-simulator" if args.platform == "simulator" else "arm64-apple-macos15.0"
    command = ["xcrun","swiftc","-swift-version","5","-sdk",sdk,"-target",target,
        "-D","DEBUG","-D","FULL_SIZE_EXPORT_REGRESSION","-module-cache-path",str(Path(temporary)/"ModuleCache"),
        "-import-objc-header",str(project/"FilmSim/Rendering/FilmSim-Bridging-Header.h"),"-I",str(repo/"engine/include"),
        *map(str,sources),str(project/"FilmSimTests/FullSizeExportRegression.swift"),*map(str,linked),str(jpeg)]
    for framework in ["Foundation","Metal","QuartzCore","CoreText","CoreGraphics","Accelerate","CoreImage","ImageIO","UniformTypeIdentifiers"]:
        command += ["-framework",framework]
    command += ["-lc++","-o",str(executable)]
    subprocess.run(command,check=True)
    parameters = [str(executable),str(app),str(args.output.resolve()),str(max(1,args.repeat)),str(args.quarter_turns)]
    if args.crop_long_edge is not None:
        parameters += ["--crop-long-edge", str(args.crop_long_edge)]
    parameters += [str(p.resolve()) for p in args.files]
    environment = dict(os.environ, SIMCTL_CHILD_FILMSIM_EXPORT_MEASURE="1")
    if args.platform == "mac":
        environment["CFFIXED_USER_HOME"] = str(Path(temporary)/"IsolatedHome")
        environment["FILMSIM_TEST_POST_SHADER"] = str(project/"FilmSim/Rendering/MobileOutput.metal")
        environment["FILMSIM_EXPORT_MEASURE"] = "1"
        subprocess.run(parameters,check=True,env=environment)
    else:
        subprocess.run(["xcrun","simctl","spawn",args.device,*parameters],check=True,env=environment)
