#!/usr/bin/env python3
"""Check the native picture-frame compositor on macOS without UIKit or the app.

No device, simulator, network or external fixtures: every test image, including
the transparent PNG signature, is generated in memory by the regression
program. Three deliberate defects in the production compositor must fail before
the unmodified compositor passes:

  * skipping the even-odd canvas/photo clip (decorations overwrite photo pixels)
  * dropping the tile's global row offset when assembling a strip (seams)
  * replacing the deterministic LCG step with an unseeded random number

The production pass also verifies the 20 native mounts, 1/7/31/64-row strip
identity, resolved template text, PNG signature alpha tinting, rgba8/rgb16
packing and (when the host supports it) the 16-bit RGBA bitmap path.
"""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

PRODUCTION_FAILURE_MARKERS = {
    "negative_photo_clip": "photoRect protection",
    "negative_strip_offset": "strip rows",
    "negative_random_seed": "not byte-identical",
}

STATIC_ALLOWED_STRINGS = {"unable to create placeholder image"}
COLOUR_LITERAL = re.compile(r"^#[0-9a-fA-F]{3,8}$")
VISIBLE_TEXT = re.compile(r"[A-Za-z]{2,}|[\u3400-\u9fff\uf900-\ufaff]")


def compositor_literals(source: str):
    """String literals that are not hex material colours."""
    without_comments = []
    for line in source.splitlines():
        index = line.find("//")
        without_comments.append(line[:index] if index >= 0 else line)
    code = "\n".join(without_comments)
    literals = re.findall(r'"((?:[^"\\]|\\.)*)"', code)
    unexpected = []
    for literal in literals:
        if COLOUR_LITERAL.match(literal):
            continue
        if literal in STATIC_ALLOWED_STRINGS:
            continue
        if VISIBLE_TEXT.search(literal):
            unexpected.append(literal)
    return len(literals), unexpected


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()

    project = Path(__file__).resolve().parents[1]
    app = project / "FilmSim"
    compositor = app / "Rendering/MobileFrameCompositor.swift"
    regression = project / "FilmSimTests/MobileFrameCompositorRegression.swift"
    dependencies = [
        app / "Model/MobileFrameSettings.swift",
        app / "Model/MobileFrameCatalog.swift",
        app / "Model/MobileSeal.swift",
        app / "Rendering/MobileSealRenderer.swift",
        app / "Model/MobileFrameLayout.swift",
        app / "Model/MobileFrameText.swift",
        app / "Rendering/MobileFrameFontRegistry.swift",
        app / "Rendering/MobileFrameTypography.swift",
        app / "Export/ExportRaster.swift",
    ]
    for path in [compositor, regression, *dependencies]:
        if not path.exists():
            raise SystemExit(f"missing compositor dependency: {path}")

    source = compositor.read_text()
    literal_count, unexpected_literals = compositor_literals(source)
    if unexpected_literals:
        raise SystemExit(
            "compositor contains string literals that are not material colours: "
            + ", ".join(repr(value) for value in unexpected_literals)
        )

    mutations = [
        (
            "negative_photo_clip",
            "            context.clip(using: .evenOdd)",
            "            _ = path",
            "photoRect protection",
        ),
        (
            "negative_strip_offset",
            "destination.advanced(by: (row - rowRange.lowerBound) * destinationRowBytes)",
            "destination.advanced(by: ((row - rowRange.lowerBound) % Self.decorationTileHeight) * destinationRowBytes)",
            "strip rows",
        ),
        (
            "negative_random_seed",
            "            state = 1664525 &* state &+ 1013904223",
            "            state = UInt32.random(in: 0...UInt32.max)",
            "not byte-identical",
        ),
    ]

    with tempfile.TemporaryDirectory(prefix="FilmSimFrameCompositorCheck-") as directory:
        root = Path(directory)
        # The command-line executable has no Xcode Copy Bundle Resources phase.
        for font in (app / "Fonts").glob("*"):
            if font.suffix in (".ttf", ".otf"):
                (root / font.name).symlink_to(font.resolve())
        module_cache = root / "ModuleCache"
        cases = []
        for name, old, new, marker in mutations:
            if source.count(old) != 1:
                raise SystemExit(
                    f"mutation anchor for {name} changed: expected exactly one occurrence, found {source.count(old)}"
                )
            mutated = root / f"{name}.swift"
            mutated.write_text(source.replace(old, new))
            cases.append((name, mutated, marker))
        cases.append(("production", compositor, None))

        results = []
        for name, implementation, expected_failure in cases:
            executable = root / name
            command = [
                "xcrun", "swiftc", "-O", "-swift-version", "5",
                "-target", "arm64-apple-macos15.0", "-warnings-as-errors",
                "-strict-concurrency=complete",
                "-module-cache-path", str(module_cache),
                "-D", "MOBILE_FRAME_COMPOSITOR_REGRESSION", "-parse-as-library",
            ]
            command += [str(path) for path in dependencies]
            command += [str(implementation), str(regression), "-o", str(executable)]
            build = subprocess.run(command, capture_output=True, text=True)
            if build.returncode != 0:
                print(build.stdout, end="")
                print(build.stderr, end="")
                raise SystemExit(f"{name} did not compile:\n{build.stderr[:4000]}")
            outcome = subprocess.run([str(executable)], capture_output=True, text=True, timeout=900)
            print(outcome.stdout, end="")
            if outcome.stderr:
                print(outcome.stderr, end="")
            if expected_failure:
                expected = outcome.returncode != 0 and expected_failure in outcome.stdout
            else:
                expected = outcome.returncode == 0 and "Frame compositor PASS" in outcome.stdout
            results.append(
                {
                    "name": name,
                    "exitCode": outcome.returncode,
                    "expectedOutcome": expected,
                    "failureMarker": expected_failure,
                    "stdout": outcome.stdout,
                    "stderr": outcome.stderr,
                }
            )
            if not expected:
                wanted = (
                    f"failure containing '{expected_failure}'"
                    if expected_failure
                    else "success with 'Frame compositor PASS'"
                )
                raise SystemExit(f"{name} did not produce the required {wanted}")

        production_stdout = next(item["stdout"] for item in results if item["name"] == "production")
        sixteen_bit = "16-bit path used" in production_stdout
        sixteen_bit_note = (
            "16-bit RGBA16 sRGB bitmap contexts supported and exercised on this macOS host"
            if sixteen_bit
            else "16-bit RGBA16 bitmap contexts unavailable on this host; the TIFF rgb16 export path needs an on-device check"
        )
        notes = [
            sixteen_bit_note,
            "16-bit bitmap contexts are limited to sRGB and displayP3/AdobeRGB by Core Graphics; "
            "extended sRGB and ProPhoto RGB 16-bit contexts are unavailable, so wide-gamut TIFF16 "
            "colour conversion remains the renderer's responsibility",
            "headless macOS gate only: no Simulator or device Metal canvas, file encoding, "
            "camera, Photos library or UI was exercised",
            "iOS Simulator and device answers for 16-bit CGBitmapContext support are not covered here",
        ]
        report = {
            "scope": "production native frame compositor with generated in-memory fixtures; "
                     "no app UI, Metal, camera, Photos or file encoding claim",
            "coverage": [
                "20 preset treatments and rail materials drawn natively",
                "deterministic LCG textures (byte-identical renders)",
                "1, 7, 31 and 64 row strips byte-identical to the full canvas",
                "photoRect pixels never modified by decorations",
                "template text resolved from the plan (no hard-coded visible strings)",
                "PNG signature alpha, black/white tint and opacity",
                "missing signature image draws nothing",
                "rgba8 and rgb16 little-endian packing, 8-bit widening by 257",
                "16-bit context path when the host supports it",
            ],
            "staticChecks": {
                "stringLiteralCount": literal_count,
                "unexpectedVisibleLiterals": unexpected_literals,
                "rule": "every non-comment string literal is a #hex material colour or an allow-listed crash message",
            },
            "negativeControls": [name for name, *_ in mutations],
            "results": results,
            "notes": notes,
        }
        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print("PASS three compositor negative controls failed and the production compositor passed")
        print("Coverage: 20 presets, deterministic textures, 1/7/31/64-row strip seams, photoRect protection,")
        print("          resolved text, PNG signature alpha/tint, rgba8/rgb16 packing, 16-bit path where supported")
        print("Not covered: Simulator/device Metal canvas, file encoding, 16-bit support on iOS, UI")


if __name__ == "__main__":
    main()
