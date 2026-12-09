#!/usr/bin/env python3
"""Exercise capture persistence using a real user-supplied DNG in isolated /tmp.

No PhotoKit authorization or asset writes. The negative controls deliberately
allow an ambiguous save to retry, and keep an unconfirmed original across a
restart; both binaries must fail before the production implementation is
checked. FilmSim has no shooting-recovery surface.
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
    parser.add_argument("--framing-fixture", type=Path,
                        help="contrasting real DNG for the thumbnail pixel gate if the primary decoder preview lacks detail")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    fixture = args.dng.expanduser().resolve(strict=True)
    if fixture.suffix.lower() != ".dng":
        parser.error("provide a real DNG fixture")
    framing_fixture = args.framing_fixture.expanduser().resolve(strict=True) if args.framing_fixture else fixture
    if framing_fixture.suffix.lower() != ".dng":
        parser.error("framing fixture must be a real DNG")
    project = Path(__file__).resolve().parents[1]
    app = project / "FilmSim"
    store = app / "Storage/MobileCaptureStore.swift"
    dependencies = [app / "Model/MobileEdit.swift", app / "Model/MobileFrameSettings.swift",
                   app / "Model/MobileFrameCatalog.swift", app / "Model/MobileGeometry.swift",
                    app / "Model/MobileCaptureSourceFormat.swift", app / "Model/MobileCameraCaptureFraming.swift", app / "Storage/MobileEditorSnapshotStore.swift",
                    app / "Storage/MobileLibrary.swift", app / "Storage/MobileLibraryDeletion.swift",
                    app / "Storage/MobilePhotoLibrarySaver.swift",
                    app / "Storage/MobileThumbnailStore.swift"]
    regression = project / "FilmSimTests/MobileCaptureStoreRegression.swift"
    with tempfile.TemporaryDirectory(prefix="FilmSimCaptureStorage-") as temporary:
        root = Path(temporary)
        original = store.read_text()
        needle = "(manifest.photoSaveStatus == .unknown && allowUnknownRetry)"
        assert original.count(needle) == 1, "negative-control anchor changed"
        unknown_mutant = root / "MobileCaptureStore-AmbiguousBlindRetry.swift"
        unknown_mutant.write_text(original.replace(needle, "(manifest.photoSaveStatus == .unknown)"))
        mutations = [("negative_control_unknown", unknown_mutant, "Expected protected operation to fail")]
        for name, label in [("metadata_sync", "metadata published; directory sync deferred"),
                            ("journal_sync", "metadata committed; journal sync deferred")]:
            anchor = 'print("FilmSim capture: ' + label + ': \\(error.localizedDescription)")\n            return committedPhoto'
            assert original.count(anchor) == 1, f"{name} negative-control anchor changed"
            mutated = root / f"MobileCaptureStore-RejectPublished-{name}.swift"
            mutated.write_text(original.replace(anchor, anchor.replace("return committedPhoto", "throw error")))
            mutations.append((f"negative_control_{name}", mutated, "INJECTED_CAPTURE_PUBLICATION_FAILURE"))
        review_delete = """                if manifest.effectiveReviewDisposition == .awaitingConfirmation {
                    // No shooting recovery: an original the user never confirmed
                    // does not survive the screen that took it. The durable
                    // tombstone still blocks a late camera callback for this ID."""
        assert original.count(review_delete) == 1, "unconfirmed-capture deletion anchor changed"
        unsafe_review = root / "MobileCaptureStore-KeepUnconfirmed.swift"
        unsafe_review.write_text(original.replace(review_delete, """                if manifest.effectiveReviewDisposition == .awaitingConfirmation { continue }
                if true {
                    // No shooting recovery: an original the user never confirmed
                    // does not survive the screen that took it. The durable
                    // tombstone still blocks a late camera callback for this ID."""))
        mutations.append(("negative_control_unconfirmed_kept", unsafe_review,
                          "An unconfirmed review survived the restart instead of being deleted"))
        discard_anchor = """        try writeManifest(manifest, transaction: transaction)
        try checkpoint?(.reviewDiscarded)
        try cleanCommittedPayload(transaction, manifest: manifest)"""
        assert original.count(discard_anchor) == 1, "durable Retake anchor changed"
        unsafe_discard = root / "MobileCaptureStore-RetakeBeforeDurableMarker.swift"
        unsafe_discard.write_text(original.replace(discard_anchor,
            """        try cleanCommittedPayload(transaction, manifest: manifest)
        try checkpoint?(.reviewDiscarded)
        try writeManifest(manifest, transaction: transaction)"""))
        mutations.append(("negative_control_discard_durability", unsafe_discard,
                          "Injected interruption did not retain pre-cleanup RAW"))
        framing_anchor = "MobileCameraCaptureFraming.initialEdit(framingZoomFactor: manifest.metadata.framingZoomFactor)"
        assert original.count(framing_anchor) == 1, "capture framing anchor changed"
        unframed = root / "MobileCaptureStore-IgnoreCaptureFraming.swift"
        unframed.write_text(original.replace(framing_anchor, "MobileEdit()"))
        mutations.append(("negative_control_framing", unframed, "Cropped capture ignored initial framing"))
        thumbnail_anchor = "let factor = MobileCameraCaptureFraming.zoomFactor(framingZoomFactor)"
        assert original.count(thumbnail_anchor) == 1, "capture thumbnail framing anchor changed"
        full_thumbnail = root / "MobileCaptureStore-UncroppedThumbnail.swift"
        full_thumbnail.write_text(original.replace(thumbnail_anchor, "let factor = MobileCameraCaptureFraming.zoomFactor(nil)"))
        mutations.append(("negative_control_framing_thumbnail", full_thumbnail,
                          "Capture gallery placeholder shows the uncropped sensor view"))
        results = []
        for name, implementation, expected_failure in [*mutations, ("production", store, None)]:
            executable = root / name
            command = ["xcrun", "swiftc", "-swift-version", "5", "-D", "CAPTURE_STORAGE_REGRESSION",
                       "-parse-as-library", "-target", "arm64-apple-macos15.0", "-warnings-as-errors",
                       "-strict-concurrency=complete", "-module-cache-path", str(root / "ModuleCache"),
                       *map(str, dependencies), str(implementation), str(regression), "-o", str(executable)]
            subprocess.run(command, check=True)
            result = subprocess.run([str(executable), str(fixture), str(framing_fixture)], capture_output=True, text=True)
            print(result.stdout, end="")
            if result.stderr:
                print(result.stderr, end="")
            expected = (result.returncode != 0 and expected_failure in result.stdout) if expected_failure else result.returncode == 0
            results.append({"name": name, "exitCode": result.returncode, "expectedOutcome": expected,
                            "stdout": result.stdout, "stderr": result.stderr})
            if not expected:
                raise SystemExit(f"{name} did not produce the required {'failure' if expected_failure else 'success'}")
            if name == "production":
                jpeg = subprocess.run([str(executable), "--jpeg-only"], capture_output=True, text=True)
                print(jpeg.stdout, end="")
                if jpeg.stderr:
                    print(jpeg.stderr, end="")
                results.append({"name": "jpeg_storage", "exitCode": jpeg.returncode,
                                "expectedOutcome": jpeg.returncode == 0,
                                "stdout": jpeg.stdout, "stderr": jpeg.stderr})
                if jpeg.returncode != 0:
                    raise SystemExit("JPEG capture storage did not preserve and commit its source")
        report = {
            "scope": "native macOS DNG/JPEG filesystem and stub PhotoKit boundary; no device camera claims",
            "fixture": {"path": str(fixture), "sha256": hashlib.sha256(fixture.read_bytes()).hexdigest()},
            "framingPixelFixture": {"path": str(framing_fixture), "sha256": hashlib.sha256(framing_fixture.read_bytes()).hexdigest()},
            "durabilityChecks": {
                "beforeMetadataPublication": "Failure throws and retains the complete staged DNG for recovery.",
                "metadataRenameBeforeDirectorySync": "Exact published metadata returns the authoritative photo; prepared journal and inbox remain.",
                "metadataCommittedBeforeJournalPublication": "Failure returns the authoritative photo; inbox cleanup remains deferred.",
                "journalRenameBeforeDirectorySync": "Failure returns the authoritative photo and retains inbox until recovery verifies the library copy.",
                "deferredCleanup": "Recovery preserves caller edits and cleans inbox only after safe publication; a retained sole original repairs a missing library copy.",
                "deletionBarrier": "Marker sync failure aborts deletion without mutations; durable marker followed by deletion cannot resurrect a prepared capture.",
                "incompleteIntentDiscard": "Explicit cleanup removes only no-result intent/owned unpublished writes; staged/prepared/committed RAW and any published original are preserved, including late callbacks.",
                "unconfirmedCaptureDeletion": "New awaitingConfirmation captures retain exact source bytes while the camera is open and remain absent from library and Photos jobs until explicit durable Save; a restart deletes an unconfirmed original instead of offering recovery, while old journals with no disposition remain authorized.",
                "retakeTombstone": "Discarded is fsynced before unlink; interrupted cleanup is completed on restart and late callbacks cannot resurrect a discarded ID.",
                "saveRetry": "Authorization and committed handoff retries are idempotent; Retake cannot delete any authorized, prepared or committed original.",
                "framing": "2x software framing persists as an initial center crop and a matching placeholder thumbnail, keeps the complete DNG SHA unchanged, migrates into the existing film gate when enabled, and never reapplies over later user edits. Legacy/nil/invalid framing remains identity."
            },
            "results": results,
        }
        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print(f"PASS {len(mutations)} negative controls failed and production capture persistence passed")


if __name__ == "__main__":
    main()
