#!/usr/bin/env python3
"""Check production gallery thumbnail and editor snapshot storage in isolated /tmp.

No engine, camera, Photos access or external fixtures. Three deliberate errors
must fail before production passes: omitted edits, trusting corrupt cache and
pruning the last good revision before atomic publication.
"""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1]
    app = project / "FilmSim"
    store = app / "Storage/MobileThumbnailStore.swift"
    source = store.read_text()
    regression = project / "FilmSimTests/MobileThumbnailStoreRegression.swift"
    dependencies = [app / "Model/MobileEdit.swift", app / "Model/MobileFrameSettings.swift",
                   app / "Model/MobileFrameCatalog.swift", app / "Model/MobileSeal.swift",
                   app / "Model/MobileCaptureSourceFormat.swift",
                   app / "Model/MobileCameraCaptureFraming.swift", app / "Storage/MobileLibrary.swift",
                    app / "Storage/MobileLibraryDeletion.swift", app / "Storage/MobileEditorSnapshotStore.swift",
                    app / "Storage/MobileCaptureStore.swift",
                    app / "Storage/MobilePhotoLibrarySaver.swift"]
    with tempfile.TemporaryDirectory(prefix="FilmSimThumbnailStoreCheck-") as directory:
        root = Path(directory)
        assert source.count("edit: photo.edit,") == 1, "edit mutation anchor changed"
        omitted = root / "MobileThumbnailStore-OmittedEdits.swift"
        omitted.write_text(source.replace("edit: photo.edit,", "edit: Self.ignoredEditForMutation,") +
            "\nextension MobileThumbnailStore {\n static var ignoredEditForMutation: MobileEdit { var edit = MobileEdit(); edit.dateDate = Date(timeIntervalSince1970: 0); return edit }\n}\n")
        anchor = "guard let data = try readBounded(target), validJPEG(data) else { return nil }"
        assert source.count(anchor) == 1, "cache validation mutation anchor changed"
        corrupt = root / "MobileThumbnailStore-TrustCorrupt.swift"
        corrupt.write_text(source.replace(anchor, "guard try readBounded(target) != nil else { return nil }"))
        anchor = 'let temporary = directory.appendingPathComponent(".pending-" + UUID().uuidString)'
        assert source.count(anchor) == 1, "publication mutation anchor changed"
        premature = root / "MobileThumbnailStore-PruneBeforePublish.swift"
        premature.write_text(source.replace(anchor, "try prune(directory, keeping: target.lastPathComponent)\n        " + anchor))
        cases = [
            ("negative_omitted_edits", omitted, "did not invalidate its result thumbnail"),
            ("negative_trust_corrupt", corrupt, "Corrupt cache was reported ready"),
            ("negative_prune_before_publish", premature, "Failed publication removed last good revision"),
            ("production", store, None),
        ]
        results = []
        for name, implementation, expected_failure in cases:
            executable = root / name
            command = ["xcrun", "swiftc", "-swift-version", "5", "-D", "THUMBNAIL_STORE_REGRESSION",
                       "-parse-as-library", "-target", "arm64-apple-macos15.0", "-warnings-as-errors",
                       "-strict-concurrency=complete", "-module-cache-path", str(root / "ModuleCache"),
                       *map(str, dependencies), str(implementation), str(regression), "-o", str(executable)]
            subprocess.run(command, check=True)
            outcome = subprocess.run([str(executable)], capture_output=True, text=True)
            print(outcome.stdout, end="")
            if outcome.stderr:
                print(outcome.stderr, end="")
            expected = (outcome.returncode != 0 and expected_failure in outcome.stdout) if expected_failure else outcome.returncode == 0
            results.append({"name": name, "exitCode": outcome.returncode, "expectedOutcome": expected,
                            "stdout": outcome.stdout, "stderr": outcome.stderr})
            if not expected:
                raise SystemExit(f"{name} did not produce the required {'failure' if expected_failure else 'success'}")
        report = {
            "scope": ("production cache/deletion storage with isolated synthetic JPEGs, including the "
                      "picture-frame mount fields now carried by MobileEdit; no rendering or device camera claim"),
            "coverage": ["each Codable edit field", "stable persisted SHA256 identity", "source/date/WB metadata",
                         "conditional timezone", "complete bounded JPEG validation", "atomic publication and same-key replacement",
                         "prune after success", "multiple-photo isolation", "import thumbnails/originals/metadata unchanged",
                         "fixed original snapshot and edit-keyed result snapshot", "independent editor snapshot recovery",
                         "non-empty pictureFrame result identity plus stable save/reload",
                         "nested mount mutation: enabled/preset/margin/unused margin/shared text/unused template text/"
                         "switch/acrylic backing and every signature field invalidates the result thumbnail",
                         "clearing pictureFrame restores the old unframed key and editor paths",
                         "framed and unframed revisions do not share a cache path; originals and old behaviour unchanged",
                         "symlink and unknown-file refusal", "rollback retains cache", "committed deletion cleanup/recovery",
                         "derived cleanup failure does not fail committed deletion"],
            "results": results,
        }
        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print("PASS three thumbnail negative controls failed and production cache storage passed")


if __name__ == "__main__":
    main()
