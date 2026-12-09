#!/usr/bin/env python3
"""Check actual added-to-app persistence and display order in isolated /tmp.

Three negative controls must fail before production passes: EXIF-based order,
EXIF-based import dates and retimestamped camera recovery. Uses a supplied real
DNG, synthetic JPEGs and production storage; never accesses system Photos.
"""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("dng", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    dng = args.dng.expanduser().resolve(strict=True)
    if dng.suffix.lower() != ".dng":
        parser.error("provide a real DNG fixture")
    project = Path(__file__).resolve().parents[1]
    app = project / "FilmSim"
    library = app / "Storage/MobileLibrary.swift"
    capture = app / "Storage/MobileCaptureStore.swift"
    library_text, capture_text = library.read_text(), capture.read_text()
    regression = project / "FilmSimTests/MobileLibraryOrderingRegression.swift"
    dependencies = [app / "Model/MobileEdit.swift", app / "Model/MobileFrameSettings.swift",
                   app / "Model/MobileFrameCatalog.swift", app / "Model/MobileCaptureSourceFormat.swift", app / "Model/MobileCameraCaptureFraming.swift",
                    app / "Storage/MobileLibraryDeletion.swift", app / "Storage/MobileEditorSnapshotStore.swift",
                    app / "Storage/MobilePhotoLibrarySaver.swift", app / "Storage/MobileThumbnailStore.swift"]
    with tempfile.TemporaryDirectory(prefix="FilmSimLibraryOrderCheck-") as directory:
        root = Path(directory)
        sort_mutant = root / "MobileLibrary-SortByEXIF.swift"
        sort_mutant.write_text(library_text.replace("lhs.element.addedAt", "lhs.element.capturedAt")
                              .replace("rhs.element.addedAt", "rhs.element.capturedAt"))
        assert "addedAt: Date()" in library_text, "import date mutation anchor changed"
        import_mutant = root / "MobileLibrary-DateImportByEXIF.swift"
        import_mutant.write_text(library_text.replace("addedAt: Date()", "addedAt: dateString.flatMap(formatter.date(from:))"))
        assert capture_text.count("committedPhoto = existing") == 1, "camera date mutation anchor changed"
        capture_mutant = root / "MobileCaptureStore-RetimestampRecovery.swift"
        capture_mutant.write_text(capture_text.replace("committedPhoto = existing",
            "var retimestamped = existing\n            retimestamped.addedAt = Date()\n            committedPhoto = retimestamped"))
        variants = [
            ("negative_sort_by_exif", sort_mutant, capture, "Display order follows EXIF instead of addition time"),
            ("negative_import_date_from_exif", import_mutant, capture, "Successful import did not record actual app addition time"),
            ("negative_retimestamp_camera", library, capture_mutant, "Capture retry changed original addedAt or overwrote edits"),
            ("production", library, capture, None),
        ]
        results = []
        for name, library_source, capture_source, expected_failure in variants:
            executable = root / name
            command = ["xcrun", "swiftc", "-swift-version", "5", "-D", "LIBRARY_ORDERING_REGRESSION",
                       "-parse-as-library", "-target", "arm64-apple-macos15.0", "-warnings-as-errors",
                       "-strict-concurrency=complete", "-module-cache-path", str(root / "ModuleCache"),
                       *map(str, dependencies), str(library_source), str(capture_source), str(regression), "-o", str(executable)]
            subprocess.run(command, check=True)
            outcome = subprocess.run([str(executable), str(dng)], capture_output=True, text=True)
            print(outcome.stdout, end="")
            if outcome.stderr:
                print(outcome.stderr, end="")
            expected = (outcome.returncode != 0 and expected_failure in outcome.stdout) if expected_failure else outcome.returncode == 0
            results.append({"name": name, "exitCode": outcome.returncode, "expectedOutcome": expected,
                            "stdout": outcome.stdout, "stderr": outcome.stderr})
            if not expected:
                raise SystemExit(f"{name} did not produce the required {'failure' if expected_failure else 'success'}")
        report = {
            "scope": "production model/storage on macOS using isolated JPEG and supplied real DNG; no camera hardware or Photos-library claim",
            "legacyPolicy": "Missing addedAt remains nil; reverse backing-array insertion order provides stable ordering without inventing historical timestamps.",
            "capturePolicy": "First metadata publication records addedAt; prepublication attempts do not, and recovery/retry preserves existing dates or legacy nil.",
            "results": results,
        }
        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print("PASS three ordering negative controls failed and production storage passed")


if __name__ == "__main__":
    main()
