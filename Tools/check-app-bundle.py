#!/usr/bin/env python3
"""Check an iOS app through Foundation, not just its syntactically valid plist.

Usage: python3 Tools/check-app-bundle.py /path/to/FilmSim.app
       python3 Tools/check-app-bundle.py --self-test
The self-test proves the reserved root Resources/ failure and corrected layout.
"""
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile


FOUNDATION_CHECK = r'''
import Foundation
let path = CommandLine.arguments[1]
let expectedID = CommandLine.arguments[2]
guard let bundle = Bundle(path: path), let identifier = bundle.bundleIdentifier,
      identifier == expectedID, let info = bundle.infoDictionary, !info.isEmpty else {
    fputs("Foundation cannot read the iOS app bundle identifier / Info.plist.\n", stderr)
    exit(1)
}
print("Foundation bundle identifier: \(identifier)")
'''

JPEG_LICENCES = [
    "Licenses/libjpeg-turbo-LICENSE.md", "Licenses/libjpeg-turbo-README.ijg",
    "Licenses/libjpeg-turbo-FILMSIM-NOTICE.md",
]

REQUIRED_RESOURCES = [
    "engine/spektrafilm.metallib", "engine/spektrafilm_constants.bin", "StockCatalog.json",
    "engine/PRODUCT_PROFILES_NOTICE.md",
    "Licenses/FilmSim-GPL-3.0.txt", "Licenses/Profiles-and-LUTs-CC-BY-SA-4.0.txt",
    "Licenses/Profiles-and-LUTs-CHANGELOG.txt", "Licenses/README.txt",
    "Licenses/Fonts-OFL-1.1.txt", "Licenses/Kaiyuan-OFL.txt", "Licenses/Seal-Fonts.txt",
    "Licenses/metal-cpp-Apache-2.0.txt", *JPEG_LICENCES,
]


def validate(app: Path) -> None:
    info = plistlib.loads((app / "Info.plist").read_bytes())
    identifier = info.get("CFBundleIdentifier")
    if not isinstance(identifier, str) or not identifier:
        raise ValueError("Root Info.plist has no CFBundleIdentifier")
    if info.get("CFBundlePackageType") != "APPL":
        raise ValueError("Bundle is not an iOS application")
    if not set(info.get("CFBundleSupportedPlatforms", [])) & {"iPhoneOS", "iPhoneSimulator"}:
        raise ValueError("Bundle has no iOS platform metadata")
    # App Store uploads are rejected when the required-reason APIs used by the
    # app are not declared, so the manifest has to be at the .app root.
    privacy = app / "PrivacyInfo.xcprivacy"
    if not privacy.is_file():
        raise ValueError("Missing root PrivacyInfo.xcprivacy")
    manifest = plistlib.loads(privacy.read_bytes())
    if not isinstance(manifest.get("NSPrivacyAccessedAPITypes"), list):
        raise ValueError("PrivacyInfo.xcprivacy has no NSPrivacyAccessedAPITypes array")
    if not isinstance(manifest.get("NSPrivacyTracking"), bool):
        raise ValueError("PrivacyInfo.xcprivacy has no NSPrivacyTracking boolean")
    # plutil can pass even while Foundation chooses a different bundle layout.
    with tempfile.TemporaryDirectory(prefix="filmsim-bundle-check-") as cache:
        subprocess.run(["xcrun", "swift", "-module-cache-path", cache, "-e", FOUNDATION_CHECK,
                        str(app.resolve()), identifier], check=True)
    if (app / "Resources").exists():
        raise ValueError("Reserved root Resources/ must not exist in the iOS app")
    resources = app / "SpektraResources"
    for relative in REQUIRED_RESOURCES:
        path = resources / relative
        if not path.is_file() or path.stat().st_size == 0:
            raise ValueError("Missing or empty app resource: " + str(path))
        if relative.startswith("Licenses/"):
            path.read_text(encoding="utf-8")  # same encoding the About panel reads
    print("iOS bundle metadata and SpektraResources passed: " + str(app))


def self_test() -> None:
    with tempfile.TemporaryDirectory(prefix="filmsim-bundle-fixture-") as folder:
        root = Path(folder)
        info = {"CFBundleIdentifier": "com.filmsim.bundlefixture", "CFBundlePackageType": "APPL",
                "CFBundleExecutable": "Fixture", "CFBundleSupportedPlatforms": ["iPhoneSimulator"]}
        results = {}
        for resource_name in ["Resources", "SpektraResources"]:
            app = root / (resource_name + ".app")
            app.mkdir()
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            (app / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(
                {"NSPrivacyTracking": False, "NSPrivacyAccessedAPITypes": []}))
            (app / "Fixture").write_bytes(b"fixture")
            for relative in REQUIRED_RESOURCES:
                path = app / resource_name / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"fixture")
            result = subprocess.run([sys.executable, __file__, str(app)], capture_output=True, text=True)
            results[resource_name] = result
        old = results["Resources"]
        if old.returncode == 0 or "Foundation cannot read" not in old.stderr:
            raise ValueError("Legacy layout did not reproduce the Foundation bundle failure: " + old.stdout + old.stderr)
        fixed = results["SpektraResources"]
        if fixed.returncode != 0:
            raise ValueError("Corrected bundle layout failed: " + fixed.stdout + fixed.stderr)
        app = root / "SpektraResources.app"
        privacy = app / "PrivacyInfo.xcprivacy"
        privacy_contents = privacy.read_bytes()
        privacy.unlink()
        missing_privacy = subprocess.run([sys.executable, __file__, str(app)], capture_output=True, text=True)
        if missing_privacy.returncode == 0 or "PrivacyInfo.xcprivacy" not in missing_privacy.stderr:
            raise ValueError("Missing privacy manifest was accepted")
        privacy.write_bytes(privacy_contents)
        for relative in JPEG_LICENCES:
            path = app / "SpektraResources" / relative
            contents = path.read_bytes()
            path.unlink()
            missing = subprocess.run([sys.executable, __file__, str(app)], capture_output=True, text=True)
            if missing.returncode == 0 or relative not in missing.stderr:
                raise ValueError("Missing JPEG licence was accepted: " + relative)
            path.write_bytes(contents)
        print("PASS: legacy Resources hides bundle metadata; SpektraResources preserves it")
        print("PASS: a missing PrivacyInfo.xcprivacy is rejected")
        print("PASS: each of the three JPEG licence files is required")


if __name__ == "__main__":
    try:
        if len(sys.argv) != 2:
            raise ValueError("usage: check-app-bundle.py /path/to/App.app | --self-test")
        if sys.argv[1] == "--self-test":
            self_test()
        else:
            validate(Path(sys.argv[1]))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print("error: " + str(error), file=sys.stderr)
        raise SystemExit(1)
