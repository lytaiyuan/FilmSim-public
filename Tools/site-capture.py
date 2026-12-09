#!/usr/bin/env python3
"""Capture FilmSim production-UI screenshots for the website manual.

Seeds real photos into the Debug app's library container on an iPhone 18 Pro
Simulator, drives the production UI with a temporary XCUITest runner (real
gestures, no experiment entry points), and exports the screenshots as named
attachments.

Stages (run in order):
  seed      uninstall/reinstall the app, copy photos into Documents/FilmSim/Originals
  build     build-for-testing the temporary UI-test project
  prepare   run the index-rebuild UI once (library.json is written by the app)
  patch     enrich library.json rows with film stocks, edge toggles, addedAt/filename
  capture   run the capture tests and export attachments
  all       seed + build + prepare + patch + capture

The app is installed from --app (default /tmp/FilmSimWebsiteDerived/...).
Fixtures are reference photos already in the repository. No Photos writes.
"""
from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
import xml.etree.ElementTree as ET
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "com.liyang.FilmSim"
DEFAULT_APP = Path("/tmp/FilmSimWebsiteDerived/Build/Products/Debug-iphonesimulator/FilmSim.app")
TEST_SOURCE = PROJECT / "Tools" / "site-capture" / "SiteCaptureTests.swift"
RUNNER_BUNDLE_ID = "com.filmsim.site.SiteCaptureUITests"
DEFAULT_OUTPUT = Path("/tmp/filmsim-site/capture")

# Stable photo identities so screenshots, the JSON patch and the tests agree.
SEEDS = [
    ("A1B2C3D4-0000-4000-8000-000000000001", "fjord", "generated_images/exec-64d10b0a-349c-48ff-9570-906856517fd9.png"),
    ("A1B2C3D4-0000-4000-8000-000000000002", "oranges", "generated_images/exec-1511531a-f11a-49e5-8410-5f60c79b1544.png"),
    ("A1B2C3D4-0000-4000-8000-000000000003", "stairs", "generated_images/exec-59062472-0a17-4363-88d5-10da73704b21.png"),
    ("A1B2C3D4-0000-4000-8000-000000000004", "leica", "test photos/raw-samples/leica/L1020010.DNG"),
    ("A1B2C3D4-0000-4000-8000-000000000005", "apple", "test photos/raw-samples/apple/IMG_3524.DNG"),
    ("A1B2C3D4-0000-4000-8000-000000000006", "canon", "test photos/raw-samples/canon/RAW.CR3"),
]

# role -> edit fields. Defaults come from the app's rebuilt index; only these
# keys are overwritten so the schema always matches this build.
PATCH = {
    "fjord": {
        "filename": "nordic-house.png",
        "filmStock": "kodak_portra_400",
        "printStock": "kodak_portra_endura",
        "addedMinutesAgo": 0,
        "capturedDaysAgo": 2,
    },
    "oranges": {
        "filename": "tangerines.png",
        "filmStock": "kodak_ektar_100",
        "printStock": "kodak_portra_endura",
        "printExposureEV": 0.15,
        "addedMinutesAgo": 1,
        "capturedDaysAgo": 4,
    },
    "stairs": {
        "filename": "spiral-stairs.png",
        "filmStock": "kodak_tri_x_400",
        "printStock": "ilford_multigrade_iv_rc",
        "addedMinutesAgo": 2,
        "capturedDaysAgo": 6,
    },
    "leica": {
        "filename": "L1020010.DNG",
        "filmStock": "kodak_vision3_250d",
        "printStock": "kodak_2383",
        "edgeEnabled": True,
        "edgeFormat": "135_full",
        "addedMinutesAgo": 3,
        "capturedDaysAgo": 8,
    },
    "apple": {
        "filename": "IMG_3524.DNG",
        "filmStock": "cinestill_800t",
        "printStock": "kodak_2383",
        "edgeEnabled": True,
        "edgeFormat": "135_full",
        "addedMinutesAgo": 4,
        "capturedDaysAgo": 10,
    },
    "canon": {
        "filename": "RAW.CR3",
        "filmStock": "fujifilm_pro_400h",
        "printStock": "fujifilm_crystal_archive_typeii",
        "addedMinutesAgo": 5,
        "capturedDaysAgo": 12,
    },
}

CAPTURE_TESTS = [
    "testCaptureLibrary",
    "testCaptureSelection",
    "testCaptureEditor",
    "testCaptureFilmLibrary",
    "testCaptureInputPrint",
    "testCaptureEdgeDate",
    "testCaptureFinishing",
    "testCaptureCropEditor",
    "testCaptureExport",
    "testCaptureExportOriginal",
    "testCaptureSettings",
    "testCaptureCameraControls",
    "testCaptureCamera",
]

PBXPROJECT = r'''// !$*UTF8*$!
{
 archiveVersion = 1; classes = {}; objectVersion = 56;
 objects = {
  A10000000000000000000001 = {isa = PBXBuildFile; fileRef = A10000000000000000000002; };
  A10000000000000000000002 = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SiteCaptureTests.swift; sourceTree = "<group>"; };
  A10000000000000000000003 = {isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = FilmSimSiteCaptureUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; };
  A10000000000000000000004 = {isa = PBXGroup; children = (A10000000000000000000002, A10000000000000000000005); sourceTree = "<group>"; };
  A10000000000000000000005 = {isa = PBXGroup; children = (A10000000000000000000003); name = Products; sourceTree = "<group>"; };
  A10000000000000000000006 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A10000000000000000000001); runOnlyForDeploymentPostprocessing = 0; };
  A10000000000000000000007 = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
  A10000000000000000000008 = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
  A10000000000000000000009 = {isa = PBXNativeTarget; buildConfigurationList = A1000000000000000000000A; buildPhases = (A10000000000000000000006, A10000000000000000000007, A10000000000000000000008); buildRules = (); dependencies = (); name = FilmSimSiteCaptureUITests; productName = FilmSimSiteCaptureUITests; productReference = A10000000000000000000003; productType = "com.apple.product-type.bundle.ui-testing"; };
  A1000000000000000000000A = {isa = XCConfigurationList; buildConfigurations = (A1000000000000000000000B); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
  A1000000000000000000000B = {isa = XCBuildConfiguration; name = Debug; buildSettings = {CODE_SIGNING_ALLOWED = NO; GENERATE_INFOPLIST_FILE = YES; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SDKROOT = iphonesimulator; PRODUCT_BUNDLE_IDENTIFIER = com.filmsim.site.SiteCaptureUITests; PRODUCT_NAME = "$(TARGET_NAME)"; SWIFT_VERSION = 5.0; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG FILMSIM_SITE_CAPTURE_TESTS"; TARGETED_DEVICE_FAMILY = 1; TEST_HOST = ""; TEST_TARGET_NAME = ""; LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks"); }; };
  A1000000000000000000000C = {isa = XCConfigurationList; buildConfigurations = (A1000000000000000000000D); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
  A1000000000000000000000D = {isa = XCBuildConfiguration; name = Debug; buildSettings = {CLANG_ENABLE_MODULES = YES; SDKROOT = iphonesimulator; SWIFT_VERSION = 5.0; }; };
  A1000000000000000000000E = {isa = PBXProject; attributes = {LastUpgradeCheck = 2700; TargetAttributes = {A10000000000000000000009 = {CreatedOnToolsVersion = 27.2; }; }; }; buildConfigurationList = A1000000000000000000000C; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = A10000000000000000000004; productRefGroup = A10000000000000000000005; projectDirPath = ""; projectRoot = ""; targets = (A10000000000000000000009); };
 };
 rootObject = A1000000000000000000000E;
}
'''


def log(message: str) -> None:
    print(message, flush=True)


def run(command: list[str], log_path: Path, check: bool = False) -> int:
    log("$ " + " ".join(command))
    with log_path.open("a") as stream:
        result = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT)
    if result.returncode and check:
        text = log_path.read_text(errors="replace").splitlines()[-60:]
        print("\n".join(text), file=sys.stderr)
    return result.returncode


def simctl(*arguments: str, check: bool = True) -> str:
    result = subprocess.run(["xcrun", "simctl", *arguments], capture_output=True, text=True)
    if check and result.returncode:
        raise SystemExit("simctl %s failed: %s" % (" ".join(arguments), result.stderr.strip()))
    return result.stdout.strip()


def container(udid: str) -> Path:
    return Path(simctl("get_app_container", udid, BUNDLE_ID, "data"))


def scheme(environments: dict[str, str], test_filter: list[str]) -> str:
    root = ET.Element("Scheme", LastUpgradeVersion="2700", version="1.3")
    build = ET.SubElement(root, "BuildAction", parallelizeBuildables="NO", buildImplicitDependencies="YES")
    entries = ET.SubElement(build, "BuildActionEntries")
    entry = ET.SubElement(entries, "BuildActionEntry", buildForTesting="YES", buildForRunning="NO",
                          buildForProfiling="NO", buildForArchiving="NO", buildForAnalyzing="YES")
    attributes = dict(BuildableIdentifier="primary", BlueprintIdentifier="A10000000000000000000009",
                      BuildableName="FilmSimSiteCaptureUITests.xctest", BlueprintName="FilmSimSiteCaptureUITests",
                      ReferencedContainer="container:FilmSimSiteCaptureUITests.xcodeproj")
    ET.SubElement(entry, "BuildableReference", **attributes)
    test = ET.SubElement(root, "TestAction", buildConfiguration="Debug", selectedDebuggerIdentifier="",
                         selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.PosixSpawn",
                         shouldUseLaunchSchemeArgsEnv="NO")
    testables = ET.SubElement(test, "Testables")
    for name in test_filter or ["FilmSimSiteCaptureUITests"]:
        testable = ET.SubElement(testables, "TestableReference", skipped="NO")
        ET.SubElement(testable, "BuildableReference", **attributes)
        ET.SubElement(testable, "SkippedTests") if False else None
    environment = ET.SubElement(test, "EnvironmentVariables")
    for key, value in environments.items():
        variable = ET.SubElement(environment, "EnvironmentVariable", key=key, value=value, isEnabled="YES")
    return ET.tostring(root, encoding="unicode")


def write_runner(output: Path, environments: dict[str, str]) -> Path:
    project = output / "FilmSimSiteCaptureUITests.xcodeproj"
    schemes = project / "xcshareddata" / "xcschemes"
    schemes.mkdir(parents=True, exist_ok=True)
    (project / "project.pbxproj").write_text(PBXPROJECT)
    (schemes / "FilmSimSiteCaptureUITests.xcscheme").write_text(scheme(environments, []))
    shutil.copyfile(TEST_SOURCE, output / TEST_SOURCE.name)
    return project


def xcodebuild_base(project: Path, udid: str, output: Path) -> list[str]:
    return ["xcodebuild", "-project", str(project), "-scheme", "FilmSimSiteCaptureUITests",
            "-configuration", "Debug", "-destination", "platform=iOS Simulator,id=" + udid,
            "-derivedDataPath", str(output / "DerivedData"), "CODE_SIGNING_ALLOWED=NO"]


def stage_seed(args, output: Path) -> int:
    log("seeding simulator %s" % args.udid)
    simctl("bootstatus", args.udid, check=False)
    simctl("uninstall", args.udid, BUNDLE_ID, check=False)
    simctl("install", args.udid, str(args.app.resolve()))
    documents = container(args.udid) / "Documents"
    library = documents / "FilmSim"
    if library.exists():
        shutil.rmtree(library)
    originals = library / "Originals"
    originals.mkdir(parents=True, exist_ok=True)
    manifest = {}
    for photo_id, role, relative in SEEDS:
        source = PROJECT / relative
        if not source.is_file():
            raise SystemExit("missing seed source: %s" % source)
        destination = originals / (photo_id + source.suffix)
        log("  seed %s <- %s (%.1f MB)" % (destination.name, relative, source.stat().st_size / 1e6))
        shutil.copyfile(source, destination)
        manifest[photo_id] = {"role": role, "file": destination.name, "source": relative}
    (output / "seed.json").write_text(json.dumps(manifest, indent=2) + "\n")
    simctl("status_bar", args.udid, "override", "--time", "9:41", "--dataNetwork", "wifi",
           "--wifiMode", "active", "--wifiBars", "3", "--cellularMode", "active",
           "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100", check=False)
    for permission in ("photos", "photos-add", "camera"):
        simctl("privacy", args.udid, "grant", permission, BUNDLE_ID, check=False)
    return 0


def stage_clone(args, output: Path) -> int:
    """Clone an existing FilmSim library (the user's own photos and edits) into
    the capture simulator instead of seeding synthetic fixtures."""
    if not args.library_source:
        raise SystemExit("--library-source is required for the clone stage")
    source = args.library_source.resolve()
    if not (source / "library.json").is_file():
        raise SystemExit("missing library.json in %s" % source)
    log("cloning user library from %s" % source)
    simctl("bootstatus", args.udid, check=False)
    simctl("uninstall", args.udid, BUNDLE_ID, check=False)
    simctl("install", args.udid, str(args.app.resolve()))
    documents = container(args.udid) / "Documents"
    target = documents / "FilmSim"
    if target.exists():
        shutil.rmtree(target)
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(source, target)
    (output / "cloned-library.json").write_text((target / "library.json").read_text())
    simctl("status_bar", args.udid, "override", "--time", "9:41", "--dataNetwork", "wifi",
           "--wifiMode", "active", "--wifiBars", "3", "--cellularMode", "active",
           "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100", check=False)
    for permission in ("photos", "photos-add", "camera"):
        simctl("privacy", args.udid, "grant", permission, BUNDLE_ID, check=False)
    log("library cloned: %d files" % sum(1 for _ in target.rglob("*") if _.is_file()))
    return 0


def stage_prepare(args, output: Path, project: Path) -> int:
    log("preparing library index through the production rebuild prompt")
    base = xcodebuild_base(project, args.udid, output)
    result = output / "prepare.xcresult"
    if result.exists():
        shutil.rmtree(result)
    code = run(base + ["-resultBundlePath", str(result), "test-without-building",
                       "-only-testing:FilmSimSiteCaptureUITests/FilmSimSiteCaptureUITests/testPrepareLibrary"],
               output / "prepare.log")
    index = container(args.udid) / "Documents" / "FilmSim" / "library.json"
    log("prepare exit=%d, index exists=%s" % (code, index.is_file()))
    return code


def stage_patch(args, output: Path) -> int:
    index = container(args.udid) / "Documents" / "FilmSim" / "library.json"
    if not index.is_file():
        raise SystemExit("library.json missing; run the prepare stage first: %s" % index)
    rows = json.loads(index.read_text())
    seed = json.loads((output / "seed.json").read_text())
    by_file = {entry["file"]: photo_id for photo_id, entry in seed.items()}
    now = time.time()
    reference = now - 978307200.0  # Swift Date: seconds since 2001-01-01
    for row in rows:
        name = Path(row.get("relativeSource", "")).name
        photo_id = by_file.get(name)
        entry = seed.get(photo_id or "", {})
        patch = PATCH.get(entry.get("role", ""))
        if not patch:
            continue
        row["filename"] = patch["filename"]
        row["addedAt"] = reference - patch["addedMinutesAgo"] * 60.0
        if row.get("capturedAt") is not None:
            row["capturedAt"] = reference - patch["capturedDaysAgo"] * 86400.0
        edit = row.setdefault("edit", {})
        for key in ("filmStock", "printStock", "printExposureEV", "edgeEnabled", "edgeFormat"):
            if key in patch:
                edit[key] = patch[key]
        log("  patched %-10s film=%-22s edge=%s" % (entry.get("role"), patch["filmStock"], bool(patch.get("edgeEnabled"))))
    index.write_text(json.dumps(rows, ensure_ascii=False, indent=1))
    backup = index.with_name("library.json.bak")
    if backup.exists():
        shutil.copyfile(index, backup)
    (output / "library-patched.json").write_text(json.dumps(rows, ensure_ascii=False, indent=2))
    return 0


def stage_capture(args, output: Path, project: Path) -> int:
    base = xcodebuild_base(project, args.udid, output)
    result = output / "capture.xcresult"
    if result.exists():
        shutil.rmtree(result)
    tests = []
    for name in args.only or CAPTURE_TESTS:
        tests += ["-only-testing:FilmSimSiteCaptureUITests/FilmSimSiteCaptureUITests/" + name]
    code = run(base + ["-resultBundlePath", str(result), "test-without-building"] + tests,
               output / "capture.log")
    log("capture exit=%d" % code)
    attachments = output / "attachments"
    if attachments.exists():
        shutil.rmtree(attachments)
    if result.exists():
        run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
             "--output-path", str(attachments)], output / "attachments.log")
        manifest = attachments / "manifest.json"
        if manifest.is_file():
            data = json.loads(manifest.read_text())
            listing = []
            for record in data:
                for item in record.get("attachments", []):
                    listing.append({"name": item.get("suggestedHumanReadableName"),
                                    "file": item.get("exportedFileName")})
            (output / "attachments.json").write_text(json.dumps(listing, indent=2) + "\n")
            log("exported %d attachments" % len(listing))
    return code


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--udid", required=True)
    parser.add_argument("--app", type=Path, default=DEFAULT_APP)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--stage", default="all",
                        choices=["seed", "clone", "build", "prepare", "patch", "capture", "all"])
    parser.add_argument("--library-source", type=Path,
                        help="Existing library folder to clone (legacy simulator data)")
    parser.add_argument("--only", action="append", default=[], help="capture test method name")
    parser.add_argument("--photo-id", default=SEEDS[0][0], help="primary photo UUID used by the editor tests")
    args = parser.parse_args()

    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    environments = {
        "FILMSIM_SITE_BUNDLE_ID": BUNDLE_ID,
        "FILMSIM_SITE_PHOTO_ID": args.photo_id,
        "FILMSIM_SITE_CAMERA_EXPERIMENT": "FilmSimCameraControlsExperiment-" + str(uuid.uuid4()).upper(),
    }

    if args.stage in ("seed", "all"):
        code = stage_seed(args, output)
        if code:
            return code
    if args.stage == "clone":
        code = stage_clone(args, output)
        if code:
            return code
    if args.stage in ("build", "all", "prepare", "capture"):
        project = write_runner(output, environments)
        if args.stage in ("build", "all"):
            code = run(xcodebuild_base(project, args.udid, output) + ["build-for-testing"],
                       output / "build.log", check=True)
            if code:
                log("UI runner build failed; see %s" % (output / "build.log"))
                return code
        if args.stage == "build":
            return 0
    else:
        project = write_runner(output, environments)

    if args.stage in ("prepare", "all"):
        code = stage_prepare(args, output, project)
        if code:
            log("prepare failed; continuing only if the index was written")
    if args.stage in ("patch", "all"):
        stage_patch(args, output)
    if args.stage in ("capture", "all"):
        return stage_capture(args, output, project)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())