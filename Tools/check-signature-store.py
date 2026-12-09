#!/usr/bin/env python3
"""Check the isolated personal-signature library and PNG validation pipeline.

No app, Photos, Metal, network or user fixtures. The regression generates its
own small PNGs in a temporary directory. Three deliberate errors must fail
before production passes: skipping the fully-transparent check, trusting a
damaged catalog, and skipping the digest path guard.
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
    image_source_path = app / "Rendering/MobileSignatureImage.swift"
    store_source_path = app / "Storage/MobileSignatureStore.swift"
    image_source = image_source_path.read_text()
    store_source = store_source_path.read_text()
    regression = project / "FilmSimTests/MobileSignatureStoreRegression.swift"
    # The macOS gate deliberately avoids the app target and Metal. Shared frame
    # models are included because MobileEdit refers to their stable preset IDs.
    dependencies = [
        app / "Model/MobileFrameSettings.swift",
        app / "Model/MobileFrameCatalog.swift",
        app / "Model/MobileSeal.swift",
        app / "Model/MobileFrameLayout.swift",
        app / "Model/MobileFrameText.swift",
        app / "Rendering/MobileFrameFontRegistry.swift",
        app / "Rendering/MobileFrameTypography.swift",
        app / "Model/MobileEdit.swift",
        app / "Model/MobileCaptureSourceFormat.swift",
        app / "Model/MobileCameraCaptureFraming.swift",
        app / "Storage/MobileLibrary.swift",
        app / "Storage/MobileLibraryDeletion.swift",
        app / "Storage/MobileEditorSnapshotStore.swift",
        app / "Storage/MobileThumbnailStore.swift",
        app / "Storage/MobileCaptureStore.swift",
        app / "Storage/MobilePhotoLibrarySaver.swift",
    ]
    missing = [str(path) for path in [*dependencies, image_source_path, store_source_path, regression]
               if not path.exists()]
    if missing:
        raise SystemExit("Missing signature gate sources: " + ", ".join(missing))

    transparency_anchor = '''        guard scan.maxAlpha > 0 else {
            throw MobileSignatureImageError.message("签名图片完全透明，没有可见内容。请换一张 PNG。")
        }'''
    if image_source.count(transparency_anchor) != 1:
        raise SystemExit("transparent-image mutation anchor changed")

    corrupt_index_anchor = '''            throw MobileSignatureStoreError.message(
                "签名索引已损坏，无法安全读取。为避免丢失签名，本次没有覆盖索引。")'''
    if store_source.count(corrupt_index_anchor) != 1:
        raise SystemExit("corrupt-index mutation anchor changed")

    digest_anchor = '''        guard MobileFrameSignatureAsset.isSHA256(sha256) else {
            throw MobileSignatureStoreError.message("签名摘要无效。")
        }
        return assetsURL.appendingPathComponent(sha256 + ".png")'''
    if store_source.count(digest_anchor) != 1:
        raise SystemExit("digest-guard mutation anchor changed")

    with tempfile.TemporaryDirectory(prefix="FilmSimSignatureStoreCheck-") as directory:
        root = Path(directory)
        skip_transparency = root / "MobileSignatureImage-SkipTransparency.swift"
        skip_transparency.write_text(image_source.replace(
            transparency_anchor,
            "        // Negative control: fully transparent PNGs are accepted.\n"))
        trust_corrupt = root / "MobileSignatureStore-TrustCorrupt.swift"
        trust_corrupt.write_text(store_source.replace(corrupt_index_anchor,
                                                      "            return MobileSignatureCatalog()"))
        skip_digest = root / "MobileSignatureStore-SkipDigestGuard.swift"
        skip_digest.write_text(store_source.replace(
            digest_anchor,
            '''        guard !sha256.isEmpty else {
            throw MobileSignatureStoreError.message("签名摘要无效。")
        }
        return assetsURL.appendingPathComponent(sha256 + ".png")'''))

        cases = [
            ("negative_skip_transparency", skip_transparency, store_source_path,
             "Fully transparent PNG was accepted"),
            ("negative_trust_corrupt_index", image_source_path, trust_corrupt,
             "Unrecoverable index was treated as an empty library"),
            ("negative_skip_digest_guard", image_source_path, skip_digest,
             "Path-traversal digest was accepted"),
            ("production", image_source_path, store_source_path, None),
        ]
        results = []
        for name, implementation_image, implementation_store, expected_failure in cases:
            executable = root / name
            command = ["xcrun", "swiftc", "-swift-version", "5", "-D", "SIGNATURE_STORE_REGRESSION",
                       "-parse-as-library", "-target", "arm64-apple-macos15.0",
                       "-warnings-as-errors", "-strict-concurrency=targeted",
                       "-module-cache-path", str(root / "ModuleCache"),
                       *map(str, dependencies),
                       str(implementation_image), str(implementation_store), str(regression),
                       "-o", str(executable)]
            subprocess.run(command, check=True)
            outcome = subprocess.run([str(executable)], capture_output=True, text=True)
            print(outcome.stdout, end="")
            if outcome.stderr:
                print(outcome.stderr, end="")
            if expected_failure:
                expected = outcome.returncode != 0 and expected_failure in outcome.stdout
            else:
                expected = outcome.returncode == 0
            results.append({"name": name, "exitCode": outcome.returncode,
                            "expectedOutcome": expected, "stdout": outcome.stdout,
                            "stderr": outcome.stderr})
            if not expected:
                raise SystemExit(
                    f"{name} did not produce the required "
                    f"{'failure' if expected_failure else 'success'}")
        report = {
            "scope": ("production signature catalog/assets/PNG validation with generated "
                      "PNGs in an isolated temporary directory; no app, Photos, Metal, "
                      "network or user material"),
            "coverage": [
                "actual PNG type, frame count, byte/side/pixel-total limits and overflow-safe maths",
                "orientation normalization, ICC/colour facts and decode size consistency",
                "fully transparent, animated, disguised and damaged rejection",
                "trimmed visible bounds with one-pixel antialias guard and untrimmed full rect",
                "alpha-mask black/white tint without double premultiplication and checkerboard/white/black previews",
                "staged import, content-addressed dedupe, immutable assets and library cataloging",
                "text-signature entries only on explicit save and duplicate dedupe",
                "rename leaves photo references unchanged; replace creates a new digest and keeps the old asset",
                "bounded decode cache, decode leases and missing-asset repair through duplicate import",
                "removal tombstone retains the asset; deferred cleanup with reference callback and grace period",
                "atomic asset publication, catalog write failure retains the previous catalog and reclaims orphans",
                "corrupt primary catalog recovery from the last good backup; damaged copies are never overwritten",
                "path traversal digest refusal, symlinked root/assets/catalog refusal and original filename privacy",
            ],
            "results": results,
        }
        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print("PASS three signature negative controls failed and the production signature library passed")


if __name__ == "__main__":
    main()
