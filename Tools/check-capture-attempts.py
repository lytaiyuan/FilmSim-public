#!/usr/bin/env python3
"""Check fixed-exposure contracts and unconfirmed-capture deletion.

Uses real DNG bytes in temporary roots. This does not start a camera or write
Photos; the production controller's one-retry scheduling is checked separately.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("dng", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    fixture = args.dng.expanduser().resolve(strict=True)
    if fixture.suffix.lower() != ".dng":
        parser.error("provide an existing real DNG")
    project = Path(__file__).resolve().parents[1]
    app = project / "FilmSim"
    store = app / "Storage/MobileCaptureStore.swift"
    dependencies = [app / "Model/MobileEdit.swift", app / "Model/MobileFrameSettings.swift",
                   app / "Model/MobileFrameCatalog.swift", app / "Model/MobileGeometry.swift",
                    app / "Model/MobileCaptureSourceFormat.swift", app / "Model/MobileCameraCaptureFraming.swift", app / "Storage/MobileLibrary.swift",
                    app / "Storage/MobileLibraryDeletion.swift", app / "Storage/MobileEditorSnapshotStore.swift",
                    app / "Storage/MobilePhotoLibrarySaver.swift", app / "Storage/MobileThumbnailStore.swift"]
    regression = project / "FilmSimTests/MobileCaptureStoreRegression.swift"
    original = store.read_text()
    with tempfile.TemporaryDirectory(prefix="FilmSimCaptureAttempts-") as temporary:
        root = Path(temporary)
        mutants = []
        for name, needle, replacement, failure in [
            ("wrong_shutter_accepted", "multiplier: 1, tolerance: 0.08)",
             "multiplier: 1, tolerance: 10)", "Wrong RAW shutter escaped the exposure contract"),
            ("iris_not_area", "multiplier: 2, tolerance: 0.15)",
             "multiplier: 1, tolerance: 0.15)", "Wrong RAW iris escaped the aperture-area contract"),
            ("iso_too_permissive", "multiplier: 1, tolerance: 1.0 / 6)",
             "multiplier: 1, tolerance: 1)", "Material ISO error escaped nominal tolerance"),
            ("ignore_software_shutter", "shutterSeconds ?? metadata.commandedShutterSeconds",
             "shutterSeconds", "Software-metered A shutter escaped the per-attempt contract"),
            ("ignore_software_iso", "(iso ?? metadata.commandedISO).map(Double.init)",
             "iso.map(Double.init)", "Software-metered S ISO escaped the per-attempt contract"),
            ("ignore_software_iris", "(aperture ?? metadata.commandedAperture).map(Double.init)",
             "aperture.map(Double.init)", "Software-metered iris escaped the per-attempt contract"),
            ("ignore_parameter_frame", "delta.isFinite, delta < -0.000001",
             "delta.isFinite, delta < -100", "Native automatic pre-parameter RAW frame escaped the contract"),
            ("keep_unconfirmed_across_restart",
             """                if manifest.effectiveReviewDisposition == .awaitingConfirmation {
                    // No shooting recovery: an original the user never confirmed
                    // does not survive the screen that took it. The durable
                    // tombstone still blocks a late camera callback for this ID.""",
             """                if manifest.effectiveReviewDisposition == .awaitingConfirmation { continue }
                if true {
                    // No shooting recovery: an original the user never confirmed
                    // does not survive the screen that took it. The durable
                    // tombstone still blocks a late camera callback for this ID.""",
             "An unconfirmed replacement survived a restart"),
        ]:
            assert original.count(needle) == 1, f"negative-control anchor changed: {name}"
            mutant = root / f"MobileCaptureStore-{name}.swift"
            mutant.write_text(original.replace(needle, replacement))
            mutants.append((name, mutant, failure))
        results = []
        for name, implementation, failure in [*mutants, ("production", store, None)]:
            executable = root / name
            subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-D", "CAPTURE_STORAGE_REGRESSION",
                            "-parse-as-library", "-target", "arm64-apple-macos15.0", "-warnings-as-errors",
                            "-strict-concurrency=complete", "-module-cache-path", str(root / "ModuleCache"),
                            *map(str, dependencies), str(implementation), str(regression), "-o", str(executable)], check=True)
            result = subprocess.run([str(executable), str(fixture), "--attempts-only"], capture_output=True, text=True)
            expected = (result.returncode != 0 and failure in result.stdout) if failure else result.returncode == 0
            print(f"{name}: {'EXPECTED' if expected else 'UNEXPECTED'} exit={result.returncode}")
            print(result.stdout, end="")
            if result.stderr:
                print(result.stderr, end="")
            results.append({"name": name, "exitCode": result.returncode, "expectedOutcome": expected,
                            "stdout": result.stdout, "stderr": result.stderr})
            if not expected:
                raise SystemExit(f"{name} failed the required outcome")
        report = {"scope": "real DNG filesystem preservation, unconfirmed-capture deletion and pure fixed-exposure contract; no camera/Photos/native retry performance claim",
                  "fixture": {"path": str(fixture), "sha256": hashlib.sha256(fixture.read_bytes()).hexdigest()},
                  "sourceSHA256": hashlib.sha256(original.encode()).hexdigest(), "results": results}
        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print(f"PASS {len(mutants)} deliberate broken implementations failed; production capture-attempt storage passed")


if __name__ == "__main__":
    main()
