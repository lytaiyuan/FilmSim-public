#!/usr/bin/env python3
"""Run real gestures against an installed Debug FilmSim in iOS Simulator.

Creates only a temporary UI-test runner. The app must already include the
--filmsim-editor-experiment entry point. Fixtures and preferences are isolated
under FilmSimExportExperiment-* names; no Photos writes are requested.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import uuid
import xml.etree.ElementTree as ET
import zlib


PROJECT = r'''// !$*UTF8*$!
{
 archiveVersion = 1; classes = {}; objectVersion = 56;
 objects = {
  A10000000000000000000001 = {isa = PBXBuildFile; fileRef = A10000000000000000000002; };
  A10000000000000000000002 = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = EditorGestureUITests.swift; sourceTree = "<group>"; };
  A10000000000000000000003 = {isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = FilmSimEditorUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; };
  A10000000000000000000004 = {isa = PBXGroup; children = (A10000000000000000000002, A10000000000000000000005); sourceTree = "<group>"; };
  A10000000000000000000005 = {isa = PBXGroup; children = (A10000000000000000000003); name = Products; sourceTree = "<group>"; };
  A10000000000000000000006 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A10000000000000000000001); runOnlyForDeploymentPostprocessing = 0; };
  A10000000000000000000007 = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
  A10000000000000000000008 = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
  A10000000000000000000009 = {isa = PBXNativeTarget; buildConfigurationList = A1000000000000000000000A; buildPhases = (A10000000000000000000006, A10000000000000000000007, A10000000000000000000008); buildRules = (); dependencies = (); name = FilmSimEditorUITests; productName = FilmSimEditorUITests; productReference = A10000000000000000000003; productType = "com.apple.product-type.bundle.ui-testing"; };
  A1000000000000000000000A = {isa = XCConfigurationList; buildConfigurations = (A1000000000000000000000B); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
  A1000000000000000000000B = {isa = XCBuildConfiguration; name = Debug; buildSettings = {CODE_SIGNING_ALLOWED = NO; GENERATE_INFOPLIST_FILE = YES; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SDKROOT = iphonesimulator; PRODUCT_BUNDLE_IDENTIFIER = com.filmsim.regression.EditorUITests; PRODUCT_NAME = "$(TARGET_NAME)"; SWIFT_VERSION = 5.0; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG FILMSIM_EDITOR_UI_TESTS"; TARGETED_DEVICE_FAMILY = 1; TEST_HOST = ""; TEST_TARGET_NAME = ""; LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks"); }; };
  A1000000000000000000000C = {isa = XCConfigurationList; buildConfigurations = (A1000000000000000000000D); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
  A1000000000000000000000D = {isa = XCBuildConfiguration; name = Debug; buildSettings = {CLANG_ENABLE_MODULES = YES; SDKROOT = iphonesimulator; SWIFT_VERSION = 5.0; }; };
  A1000000000000000000000E = {isa = PBXProject; attributes = {LastUpgradeCheck = 2700; TargetAttributes = {A10000000000000000000009 = {CreatedOnToolsVersion = 27.2; }; }; }; buildConfigurationList = A1000000000000000000000C; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = A10000000000000000000004; productRefGroup = A10000000000000000000005; projectDirPath = ""; projectRoot = ""; targets = (A10000000000000000000009); };
 };
 rootObject = A1000000000000000000000E;
}
'''


def run(command: list[str], log: Path) -> int:
    print("Running:", " ".join(command), flush=True)
    with log.open("w") as output:
        result = subprocess.run(command, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        print("\n".join(log.read_text(errors="replace").splitlines()[-70:]), file=sys.stderr)
    return result.returncode


def scheme(environments: dict[str, str]) -> str:
    root = ET.Element("Scheme", LastUpgradeVersion="2700", version="1.3")
    build = ET.SubElement(root, "BuildAction", parallelizeBuildables="NO", buildImplicitDependencies="YES")
    entries = ET.SubElement(build, "BuildActionEntries")
    entry = ET.SubElement(entries, "BuildActionEntry", buildForTesting="YES", buildForRunning="NO",
                          buildForProfiling="NO", buildForArchiving="NO", buildForAnalyzing="YES")
    attributes = dict(BuildableIdentifier="primary", BlueprintIdentifier="A10000000000000000000009",
                      BuildableName="FilmSimEditorUITests.xctest", BlueprintName="FilmSimEditorUITests",
                      ReferencedContainer="container:FilmSimEditorUITests.xcodeproj")
    ET.SubElement(entry, "BuildableReference", **attributes)
    test = ET.SubElement(root, "TestAction", buildConfiguration="Debug", selectedDebuggerIdentifier="",
                         selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.PosixSpawn",
                         shouldUseLaunchSchemeArgsEnv="NO")
    testable = ET.SubElement(ET.SubElement(test, "Testables"), "TestableReference", skipped="NO")
    ET.SubElement(testable, "BuildableReference", **attributes)
    variables = ET.SubElement(test, "EnvironmentVariables")
    for key, value in environments.items():
        ET.SubElement(variables, "EnvironmentVariable", key=key, value=value, isEnabled="YES")
    ET.indent(root)
    return '<?xml version="1.0" encoding="UTF-8"?>\n' + ET.tostring(root, encoding="unicode") + "\n"


def synthetic_three_two(destination: Path) -> None:
    """Small deterministic exact-3:2 RGB PNG, with no third-party image tools."""
    width, height = 1800, 1200
    pixels = bytearray()
    for y in range(height):
        pixels.append(0)  # PNG filter: none
        for x in range(width):
            alternate = ((x // 80) + (y // 80)) % 2
            pixels.extend((35 + x * 180 // width, 45 + y * 160 // height, 65 + alternate * 120))
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
    data = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(data)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--udid", required=True, help="Booted iOS Simulator device identifier")
    parser.add_argument("--fixture-name", required=True, help="Isolated FilmSimExportExperiment-* directory name")
    parser.add_argument("--fixture", type=Path, help="Optional test image to copy into that experiment directory")
    parser.add_argument("--camera-review-fixture", type=Path,
                        help="Existing real DNG copied into two fresh isolated camera-confirmation fixtures; no PhotoKit writes")
    parser.add_argument("--camera-review-restart-fixture", type=Path,
                        help="Optional second real DNG for the restart-deletes-unconfirmed-review case")
    parser.add_argument("--bundle-id", default="com.liyang.FilmSim")
    parser.add_argument("--photo-import-fixture-name", default="FilmSimPhotoImportExperiment-raw-picker",
                        help="Isolated PhotoKit RAW-pair experiment folder in Simulator Documents")
    parser.add_argument("--output", type=Path, help="New directory for the temporary runner, logs and xcresult")
    parser.add_argument("--only", action="append", default=[], help="Test method name; repeat to choose several")
    parser.add_argument("--build-only", action="store_true", help="Prepare fixtures and compile, without launching the app")
    parser.add_argument("--metal-validation", action="store_true", help="Enable Metal API validation in the editor and thumbnail app launches")
    parser.add_argument("--duo-expected-edge", choices=["leading", "trailing", "horizontal"],
                        help="Wait for this actual Duo system toolbar edge; select the pose in Device Hub after app launch")
    parser.add_argument("--duo-expected-camera-layout", choices=["portrait", "landscape"],
                        help="Wait for this actual expanded Duo camera window layout; select the pose in Device Hub after app launch")
    args = parser.parse_args()
    if not args.fixture_name.startswith("FilmSimExportExperiment-") or Path(args.fixture_name).name != args.fixture_name:
        parser.error("--fixture-name must be a single FilmSimExportExperiment-* directory name")
    source = Path(__file__).resolve().parents[1] / "FilmSimTests" / "EditorGestureUITests.swift"
    if args.output:
        output = args.output.resolve()
        output.mkdir(parents=True, exist_ok=False)
    else:
        output = Path(tempfile.mkdtemp(prefix="filmsim-editor-ui-"))
    container = Path(subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", args.udid, args.bundle_id, "data"], text=True).strip())
    fixture_folder = container / "Documents" / args.fixture_name
    if args.fixture:
        fixture = args.fixture.resolve(strict=True)
        fixture_folder.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(fixture, fixture_folder / ("00-ui-fixture" + fixture.suffix.lower()))
    if not fixture_folder.is_dir() or not any(path.is_file() for path in fixture_folder.iterdir()):
        parser.error("No fixture in the app's experiment directory; pass --fixture /path/to/test-image")
    quarter_turn_name = args.fixture_name + "-quarter-turn-3x2"
    synthetic_three_two(container / "Documents" / quarter_turn_name / "00-three-two.png")
    project = output / "FilmSimEditorUITests.xcodeproj"
    schemes = project / "xcshareddata" / "xcschemes"
    schemes.mkdir(parents=True)
    (project / "project.pbxproj").write_text(PROJECT)
    environments = {"FILMSIM_EDITOR_FIXTURE_NAME": args.fixture_name,
                    "FILMSIM_EDITOR_QUARTER_TURN_FIXTURE_NAME": quarter_turn_name,
                    "FILMSIM_EDITOR_BUNDLE_ID": args.bundle_id,
                    "FILMSIM_PHOTO_IMPORT_FIXTURE_NAME": args.photo_import_fixture_name}
    if args.metal_validation:
        environments["FILMSIM_METAL_VALIDATION"] = "1"
    if args.duo_expected_edge:
        environments["FILMSIM_DUO_EXPECTED_EDGE"] = args.duo_expected_edge
    if args.duo_expected_camera_layout:
        environments["FILMSIM_DUO_EXPECTED_CAMERA_LAYOUT"] = args.duo_expected_camera_layout
    if args.camera_review_fixture:
        review_source = args.camera_review_fixture.resolve(strict=True)
        if not review_source.is_file() or review_source.suffix.lower() != ".dng":
            parser.error("--camera-review-fixture must be a real existing .dng file")
        for scenario in ("RETAKE", "RESTART", "CLOSE", "ORIENTATION"):
            scenario_source = (args.camera_review_restart_fixture.resolve(strict=True)
                               if scenario == "RESTART" and args.camera_review_restart_fixture else review_source)
            if not scenario_source.is_file() or scenario_source.suffix.lower() != ".dng":
                parser.error("Camera review fixtures must be real existing .dng files")
            name = "FilmSimCameraReviewExperiment-" + str(uuid.uuid4()).upper()
            folder = container / "Documents" / name / "Fixtures"
            folder.mkdir(parents=True, exist_ok=False)
            shutil.copyfile(scenario_source, folder / "capture.dng")
            environments["FILMSIM_CAMERA_REVIEW_" + scenario + "_FIXTURE_NAME"] = name
    (schemes / "FilmSimEditorUITests.xcscheme").write_text(scheme(environments))
    shutil.copyfile(source, output / source.name)
    base = ["xcodebuild", "-project", str(project), "-scheme", "FilmSimEditorUITests", "-configuration", "Debug",
            "-destination", "platform=iOS Simulator,id=" + args.udid,
            "-derivedDataPath", str(output / "DerivedData"), "CODE_SIGNING_ALLOWED=NO"]
    code = run(base + ["build-for-testing"], output / "build.log")
    if code or args.build_only:
        print("UI runner artifacts:", output)
        return code
    tests = ["-only-testing:FilmSimEditorUITests/FilmSimEditorGestureUITests/" + name for name in args.only]
    code = run(base + ["-resultBundlePath", str(output / "result.xcresult"), "test-without-building"] + tests,
               output / "test.log")
    diagnostic = container / "tmp" / "filmsim-slider-gestures.log"
    if diagnostic.is_file():
        shutil.copyfile(diagnostic, output / "slider-gestures.log")
    photo_diagnostic = container / "tmp" / "filmsim-photo-picker.log"
    if photo_diagnostic.is_file():
        shutil.copyfile(photo_diagnostic, output / "photo-picker.log")
    if (output / "result.xcresult").exists():
        run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(output / "result.xcresult"),
             "--output-path", str(output / "attachments")], output / "attachments.log")
    (output / "invocation.json").write_text(json.dumps(environments | {"udid": args.udid}, indent=2) + "\n")
    print("UI test artifacts:", output)
    return code


if __name__ == "__main__":
    raise SystemExit(main())
