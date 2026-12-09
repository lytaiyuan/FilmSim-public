#!/usr/bin/env python3
"""Check original-file export in isolated /tmp.

No render engine, Photos access or user-library writes. Three deliberate errors
must fail before production passes: overwriting a same-named original, moving
the stored file instead of copying it, and exporting under the stored UUID name
instead of the user's filename.
"""
import argparse
import json
import subprocess
import tempfile
from pathlib import Path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1]
    app = project / "FilmSim"
    implementation = app / "Storage/MobileOriginalExport.swift"
    source = implementation.read_text()
    regression = project / "FilmSimTests/MobileOriginalExportRegression.swift"
    dependencies = [app / "Model/MobileEdit.swift", app / "Model/MobileFrameSettings.swift",
                   app / "Model/MobileFrameCatalog.swift", app / "Model/MobileCaptureSourceFormat.swift", app / "Model/MobileCameraCaptureFraming.swift",
                    app / "Storage/MobileLibrary.swift", app / "Storage/MobileLibraryDeletion.swift",
                    app / "Storage/MobileCaptureStore.swift", app / "Storage/MobilePhotoLibrarySaver.swift",
                    app / "Storage/MobileThumbnailStore.swift",
                    app / "Storage/MobileEditorSnapshotStore.swift"]
    with tempfile.TemporaryDirectory(prefix="FilmSimOriginalExportCheck-") as directory:
        root = Path(directory)
        anchor = "        while FileManager.default.fileExists(atPath: candidate.path) {"
        assert source.count(anchor) == 1, "collision mutation anchor changed"
        copy_anchor = "        try FileManager.default.copyItem(at: source, to: target)"
        assert source.count(copy_anchor) == 1, "copy mutation anchor changed"
        overwrite = root / "MobileOriginalExport-Overwrite.swift"
        overwrite.write_text(source.replace(anchor, "        while false {").replace(
            copy_anchor,
            "        try? FileManager.default.removeItem(at: target)\n" + copy_anchor))
        move = root / "MobileOriginalExport-Move.swift"
        move.write_text(source.replace(copy_anchor,
                                       "        try FileManager.default.moveItem(at: source, to: target)"))
        name_anchor = "        let target = destination(in: folder, filename: filename)"
        assert source.count(name_anchor) == 1, "filename mutation anchor changed"
        stored_name = root / "MobileOriginalExport-StoredName.swift"
        stored_name.write_text(source.replace(
            name_anchor, "        let target = destination(in: folder, filename: source.lastPathComponent)"))
        cases = [
            ("negative_overwrite_collision", overwrite, "overwrote the first original"),
            ("negative_move_source", move, "moved or deleted the stored original"),
            ("negative_stored_filename", stored_name, "was renamed"),
            ("production", implementation, None),
        ]
        results = []
        for name, case_source, expected_failure in cases:
            executable = root / name
            command = ["xcrun", "swiftc", "-swift-version", "5", "-D", "MOBILE_ORIGINAL_EXPORT_REGRESSION",
                       "-parse-as-library", "-target", "arm64-apple-macos15.0", "-warnings-as-errors",
                       "-strict-concurrency=complete", "-module-cache-path", str(root / "ModuleCache"),
                       *map(str, dependencies), str(case_source), str(regression), "-o", str(executable)]
            subprocess.run(command, check=True)
            outcome = subprocess.run([str(executable)], capture_output=True, text=True)
            print(outcome.stdout, end="")
            if outcome.stderr:
                print(outcome.stderr, end="")
            expected = (outcome.returncode != 0 and expected_failure in outcome.stdout) \
                if expected_failure else outcome.returncode == 0
            results.append({"name": name, "exitCode": outcome.returncode, "expectedOutcome": expected,
                            "stdout": outcome.stdout, "stderr": outcome.stderr})
            if not expected:
                raise SystemExit(f"{name} did not produce the required "
                                 f"{'failure' if expected_failure else 'success'}")
        report = {
            "scope": "production original-file export into an isolated /tmp folder; no Photos access, rendering or device camera claim",
            "coverage": ["user filename kept", "exact stored bytes copied", "stored original retained",
                         "same-name collisions separated without overwriting", "empty display name fallback",
                         "missing and empty sources refused"],
            "results": results,
        }
        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print("PASS three original-export negative controls failed and production copying passed")


if __name__ == "__main__":
    main()