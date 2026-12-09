#!/usr/bin/env python3
"""Build the pinned libjpeg C sources with Apple's compiler and ARM64 Neon."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import argparse
import hashlib
import json
import os
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--sdk", default=os.environ.get("PLATFORM_NAME", "macosx"))
parser.add_argument("--arch", action="append", help="Repeat for a universal library")
parser.add_argument("--output", type=Path)
args = parser.parse_args()
project = Path(__file__).resolve().parent.parent
source = project / "engine/third_party/libjpeg-turbo"
manifest = json.loads((source / "filmsim-sources.json").read_text())
archs = args.arch or os.environ.get("ARCHS", "arm64").split()
if not archs or any(arch not in ["arm64", "x86_64"] for arch in archs):
    parser.error("Only Apple arm64 and x86_64 targets are supported")
if args.sdk not in ["macosx", "iphoneos", "iphonesimulator"]:
    parser.error("Unsupported SDK: " + args.sdk)
output = args.output
if output is None:
    derived = os.environ.get("DERIVED_FILE_DIR")
    if not derived:
        parser.error("Run from Xcode or supply --output")
    output = Path(derived) / "FilmSimJPEG"
output.mkdir(parents=True, exist_ok=True)
sdk = subprocess.check_output(["xcrun", "--sdk", args.sdk, "--show-sdk-path"], text=True).strip()
compiler = subprocess.check_output(["xcrun", "--sdk", args.sdk, "--find", "clang"], text=True).strip()
minimum = os.environ.get("IPHONEOS_DEPLOYMENT_TARGET", "17.0")
tag = {"iphoneos": "ios" + minimum, "iphonesimulator": "ios" + minimum + "-simulator", "macosx": "macos15.0"}[args.sdk]
hasher = hashlib.sha256()
hasher.update((compiler + sdk + tag + " ".join(archs)).encode())
hasher.update(subprocess.check_output([compiler, "--version"]))
for path in sorted(source.rglob("*")):
    if path.is_file() and path.suffix in [".c", ".h", ".json"]:
        hasher.update(path.relative_to(source).as_posix().encode())
        hasher.update(path.read_bytes())
hasher.update(Path(__file__).read_bytes())
stamp = hasher.hexdigest()
library = output / "libjpeg.a"
stamp_file = output / "source.sha256"
if library.is_file() and stamp_file.is_file() and stamp_file.read_text() == stamp:
    print("libjpeg-turbo 3.2.1 unchanged: " + str(library))
    raise SystemExit(0)

with tempfile.TemporaryDirectory(prefix="jpeg-build-", dir=output) as folder:
    work = Path(folder)
    archives = []
    for arch in archs:
        target = arch + "-apple-" + tag
        files = manifest["common"] + manifest["arm64" if arch == "arm64" else "scalar"]
        objects = []
        commands = []
        for relative in files:
            obj = work / (arch + "-" + relative.replace("/", "_") + ".o")
            objects.append(str(obj))
            commands.append([compiler, "-std=c11", "-O3", "-fPIC", "-fvisibility=hidden",
                             "-isysroot", sdk, "-target", target,
                             "-I" + str(source / "config"), "-I" + str(source / "src"),
                             "-I" + str(source / "simd"), "-I" + str(source / "simd/arm"),
                             "-c", str(source / relative), "-o", str(obj)])
        def compile_one(command):
            result = subprocess.run(command, capture_output=True, text=True)
            if result.returncode:
                raise RuntimeError("JPEG compile failed:\n" + result.stdout + result.stderr)
        with ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 2)) as executor:
            list(executor.map(compile_one, commands))
        archive = work / ("libjpeg-" + arch + ".a")
        subprocess.run(["xcrun", "libtool", "-static", "-o", str(archive), *objects], check=True)
        archives.append(str(archive))
    staged = work / "libjpeg.a"
    subprocess.run(["xcrun", "lipo", "-create", *archives, "-output", str(staged)], check=True)
    os.replace(staged, library)
stamp_file.write_text(stamp)
print("libjpeg-turbo 3.2.1 built for " + args.sdk + ": " + ", ".join(archs))
