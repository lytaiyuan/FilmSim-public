#!/usr/bin/env python3
"""Run the DEBUG picture-frame end-to-end experiment on a booted iOS Simulator.

The app exposes --filmsim-frame-experiment FilmSimFrameExperiment-<uuid>; this
script creates that isolated Documents folder, writes a synthetic 3000x2000
fixture, installs/launches the Debug app, captures the editor screenshot at 8s,
waits for the in-app report, pulls the sample images and validates every
assertion (20 previews, histogram identity, develop counters, PNG/TIFF16
exports, pixel protection, signatures, UI screenshot).

Only the Python standard library is required. Pillow is used through the
bundled interpreter when available; otherwise a deterministic stdlib PNG
generator is used.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import uuid
import zlib
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "com.liyang.FilmSim"
DEFAULT_APP = Path("/tmp/FilmSimDerived/Build/Products/Debug-iphonesimulator/FilmSim.app")
DEFAULT_OUTPUT = PROJECT / "Validation" / "2026-12-06-picture-frames"
BUNDLED_PYTHON = Path("/Users/liyang/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3")
EXPERIMENT_PREFIX = "FilmSimFrameExperiment-"
REPORT_LIMITATIONS = []

PILLOW_SCRIPT = r'''
import sys
from PIL import Image, ImageDraw

width, height = 3000, 2000
image = Image.new("RGB", (width, height))
draw = ImageDraw.Draw(image)
colours = [(196, 62, 50), (38, 118, 176), (54, 156, 90), (214, 178, 62)]
draw.rectangle([0, 0, width // 2 - 1, height // 2 - 1], fill=colours[0])
draw.rectangle([width // 2, 0, width - 1, height // 2 - 1], fill=colours[1])
draw.rectangle([0, height // 2, width // 2 - 1, height - 1], fill=colours[2])
draw.rectangle([width // 2, height // 2, width - 1, height - 1], fill=colours[3])
for x in range(width):
    value = (255 * x) // width
    draw.line([(x, 0), (x, 120)], fill=(value, 255 - value, 128))
for x in range(0, width, 150):
    draw.line([(x, 0), (x, height)], fill=(18, 18, 18), width=1)
for y in range(0, height, 150):
    draw.line([(0, y), (width, y)], fill=(18, 18, 18), width=1)

def checker(x0, y0, size, cell):
    for x in range(x0, x0 + size, cell):
        for y in range(y0, y0 + size, cell):
            shade = 255 if ((x // cell) + (y // cell)) % 2 == 0 else 0
            draw.rectangle([x, y, x + cell - 1, y + cell - 1], fill=(shade, shade, shade))

checker(120, 120, 480, 40)
checker(width - 600, height - 600, 480, 40)
draw.line([(0, height - 1), (width - 1, 0)], fill=(255, 255, 255), width=1)
draw.line([(0, 0), (width - 1, height - 1)], fill=(0, 0, 0), width=1)
image.save(sys.argv[1], format="PNG")
'''


LARGE_PILLOW_SCRIPT = r'''
import sys
from PIL import Image, ImageDraw

width, height = 6000, 4000
image = Image.new("RGB", (width, height), (128, 128, 128))
draw = ImageDraw.Draw(image)
colours = [(196, 62, 50), (38, 118, 176), (54, 156, 90), (214, 178, 62)]
draw.rectangle([0, 0, width // 2 - 1, height // 2 - 1], fill=colours[0])
draw.rectangle([width // 2, 0, width - 1, height // 2 - 1], fill=colours[1])
draw.rectangle([0, height // 2, width // 2 - 1, height - 1], fill=colours[2])
draw.rectangle([width // 2, height // 2, width - 1, height - 1], fill=colours[3])
for x in range(0, width, 300):
    draw.line([(x, 0), (x, height)], fill=(18, 18, 18), width=2)
for y in range(0, height, 300):
    draw.line([(0, y), (width, y)], fill=(18, 18, 18), width=2)
for y in range(0, 360):
    value = (255 * y) // 360
    draw.line([(0, y), (width, y)], fill=(value, 255 - value, 128))
checker = 240
for cy in range(600, 1600, checker):
    for cx in range(900, 2100, checker):
        if ((cx // checker) + (cy // checker)) % 2 == 0:
            draw.rectangle([cx, cy, cx + checker - 1, cy + checker - 1], fill=(250, 250, 250))
image.save(sys.argv[1], format="PNG")
'''


def log(message: str) -> None:
    print(message, flush=True)


def run_command(command, *, capture=False, check=False, env=None, timeout=None):
    log("$ " + " ".join(command))
    result = subprocess.run(command, capture_output=capture, text=True, env=env, timeout=timeout)
    if check and result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        raise SystemExit("命令失败（返回码 %d）：%s\n%s" % (result.returncode, " ".join(command), detail[-2000:]))
    return result


def simctl(*args, capture=True):
    return subprocess.run(["xcrun", "simctl", *map(str, args)],
                          capture_output=capture, text=True)


def device_description(udid: str):
    try:
        result = subprocess.run(["xcrun", "simctl", "list", "-j", "devices", "available"],
                                capture_output=True, text=True)
        data = json.loads(result.stdout)
    except Exception:
        return {"name": "unknown", "runtime": "unknown"}
    for runtime, devices in (data.get("devices") or {}).items():
        for device in devices:
            if device.get("udid") == udid:
                return {"name": device.get("name", "unknown"),
                        "runtime": runtime.replace("com.apple.CoreSimulator.SimRuntime.", "")}
    return {"name": "unknown", "runtime": "unknown"}


def app_container(udid: str, kind: str):
    result = subprocess.run(["xcrun", "simctl", "get_app_container", udid, BUNDLE_ID, kind],
                            capture_output=True, text=True)
    if result.returncode != 0:
        return None
    path = result.stdout.strip()
    return Path(path) if path else None


def install_app(udid: str, app: Path) -> None:
    if not app.is_dir():
        raise SystemExit("构建产物不存在：%s（先运行 xcodebuild）" % app)
    result = subprocess.run(["xcrun", "simctl", "install", udid, str(app)],
                            capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit("simctl install 失败：%s" % (result.stderr or result.stdout).strip())


def write_png_rgb(path: Path, width: int, height: int, rows) -> None:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))

    raw = b"".join(b"\x00" + bytes(row) for row in rows)
    data = (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 6))
            + chunk(b"IEND", b""))
    path.write_bytes(data)


def stdlib_fixture(path: Path) -> None:
    """Deterministic 3000x2000 RGB PNG without third-party imaging tools."""
    width, height = 3000, 2000
    quadrants = [(196, 62, 50), (38, 118, 176), (54, 156, 90), (214, 178, 62)]
    rows = []
    for y in range(height):
        top = y < height // 2
        row = bytearray(bytes(quadrants[0] if top else quadrants[2]) * (width // 2)
                        + bytes(quadrants[1] if top else quadrants[3]) * (width - width // 2))
        if y < 120:
            for x in range(width):
                value = (255 * x) // width
                row[x * 3] = value
                row[x * 3 + 1] = 255 - value
                row[x * 3 + 2] = 128
        if y % 150 == 0:
            row = bytearray(bytes([18]) * (width * 3))
        else:
            for x in range(0, width, 150):
                row[x * 3] = 18
                row[x * 3 + 1] = 18
                row[x * 3 + 2] = 18
        for x0, y0 in ((120, 120), (width - 600, height - 600)):
            if y0 <= y < y0 + 480:
                for x in range(x0, x0 + 480):
                    shade = 255 if ((x // 40) + (y // 40)) % 2 == 0 else 0
                    row[x * 3] = shade
                    row[x * 3 + 1] = shade
                    row[x * 3 + 2] = shade
        index = (y * (width - 1)) // max(1, height - 1)
        row[index * 3] = row[index * 3 + 1] = row[index * 3 + 2] = 255
        mirror = width - 1 - index
        row[mirror * 3] = row[mirror * 3 + 1] = row[mirror * 3 + 2] = 0
        rows.append(row)
    write_png_rgb(path, width, height, rows)


def try_pillow_fixture(path: Path) -> bool:
    interpreters = []
    if BUNDLED_PYTHON.exists():
        interpreters.append(str(BUNDLED_PYTHON))
    interpreters.append(sys.executable)
    for interpreter in interpreters:
        probe = subprocess.run([interpreter, "-c", "import PIL"],
                               capture_output=True, text=True)
        if probe.returncode != 0:
            continue
        result = subprocess.run([interpreter, "-c", PILLOW_SCRIPT, str(path)],
                                capture_output=True, text=True)
        if result.returncode == 0 and path.is_file() and path.stat().st_size > 0:
            return True
    return False


def generate_fixture(path: Path) -> str:
    if try_pillow_fixture(path):
        return "pillow"
    stdlib_fixture(path)
    return "stdlib"


def generate_large_fixture(path: Path) -> bool:
    interpreters = []
    if BUNDLED_PYTHON.exists():
        interpreters.append(str(BUNDLED_PYTHON))
    interpreters.append(sys.executable)
    for interpreter in interpreters:
        probe = subprocess.run([interpreter, "-c", "import PIL"],
                               capture_output=True, text=True)
        if probe.returncode != 0:
            continue
        result = subprocess.run([interpreter, "-c", LARGE_PILLOW_SCRIPT, str(path)],
                                capture_output=True, text=True)
        if result.returncode == 0 and path.is_file() and path.stat().st_size > 0:
            return True
    return False


def png_size(path: Path):
    try:
        data = path.read_bytes()[:33]
    except OSError:
        return (0, 0)
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        return (0, 0)
    width, height = struct.unpack(">II", data[16:24])
    return (width, height)


def file_bytes(path: Path) -> int:
    try:
        return path.stat().st_size
    except OSError:
        return 0


# --------------------------------------------------------------------------
# Validation
# --------------------------------------------------------------------------

def validate_report(report: dict, out_dir: Path, screenshot: Path):
    """Return (checks, failed_check_names). Every check is machine readable."""
    checks = []

    def check(name: str, passed: bool, detail=None) -> bool:
        checks.append({"name": name, "passed": bool(passed), "detail": detail or {}})
        return bool(passed)

    if not isinstance(report, dict):
        check("report.parsed", False, {"error": "report.json 不是 JSON 对象"})
        return checks

    check("report.schema", report.get("schema") == 1, {"schema": report.get("schema")})
    check("report.experiment", report.get("experiment") == "frame-end-to-end",
          {"experiment": report.get("experiment")})
    check("report.result", report.get("result") == "PASS", {"result": report.get("result")})
    report_failures = report.get("failures") or []
    check("report.failures", len(report_failures) == 0, {"failures": report_failures[:12]})

    environment = report.get("environment") or {}
    check("environment.simulator", environment.get("simulator") is True)
    check("environment.fixedSeeds", environment.get("fixedSeedsRequested") is True,
          {"fixedSeedsRequested": environment.get("fixedSeedsRequested")})
    check("environment.sixteenBitContext", environment.get("sixteenBitBitmapContext") is True,
          {"sixteenBitBitmapContext": environment.get("sixteenBitBitmapContext")})
    fixture = report.get("fixture") or {}
    check("fixture.size", fixture.get("width") == 3000 and fixture.get("height") == 2000,
          {"width": fixture.get("width"), "height": fixture.get("height")})
    photo = report.get("photo") or {}
    check("photo.imported", photo.get("width") == 3000 and photo.get("height") == 2000,
          {"width": photo.get("width"), "height": photo.get("height")})

    report_checks = report.get("checks") or []
    failed_named = [item.get("name") for item in report_checks if item.get("passed") is not True]
    check("report.allChecksPassed", len(failed_named) == 0, {"failed": failed_named[:12]})
    check("report.checkCount", len(report_checks) >= 10, {"count": len(report_checks)})

    # ---- Stage A: preview / histogram / develop counters ----
    preview = report.get("preview") or {}
    entries = preview.get("entries") or []
    check("preview.caseCount", len(entries) == 22, {"count": len(entries)})
    ids = sorted({entry.get("presetID") for entry in entries if entry.get("presetID")})
    check("preview.presetCount", len(ids) == 20, {"presetCount": len(ids)})
    black_margins = sorted(entry.get("margin") for entry in entries
                           if entry.get("presetID") == "museumBlack")
    check("preview.museumBlackMargins", black_margins == [60, 100, 160],
          {"margins": black_margins})
    check("preview.firstDevelop", preview.get("firstDevelopStarts") == 1,
          {"firstDevelopStarts": preview.get("firstDevelopStarts")})
    check("preview.allPassedFlag", preview.get("allPassed") is True)

    entry_failures = []
    for entry in entries:
        label = "%s@%s%%" % (entry.get("presetID"), entry.get("margin"))
        if entry.get("status") != "pass":
            entry_failures.append(label + ": " + str(entry.get("error")))
            continue
        if entry.get("developDelta") != 0:
            entry_failures.append(label + ": developDelta=" + str(entry.get("developDelta")))
        if entry.get("histogramSame") is not True:
            entry_failures.append(label + ": histogramSame=false")
        if entry.get("histogramBaseBeforeChecksum") != entry.get("histogramBaseAfterChecksum"):
            entry_failures.append(label + ": histogram checksum changed")
        if entry.get("baseTextureSameObject") is not True:
            entry_failures.append(label + ": base texture replaced")
        if entry.get("sizeMatchesPlan") is not True:
            entry_failures.append(label + ": preview size != plan")
        if entry.get("textureSize") != entry.get("expectedCanvas"):
            entry_failures.append(label + ": textureSize != expectedCanvas")
        if entry.get("outsideNotTransparentNotBlack") is not True:
            entry_failures.append(label + ": outside photo transparent/black")
        if entry.get("photoRectInsideCanvas") is not True:
            entry_failures.append(label + ": photoRect outside canvas")
        expected = entry.get("expectedCanvas") or [0, 0]
        expected_photo = entry.get("expectedPhotoRect") or [0, 0, 0, 0]
        if len(expected) != 2 or expected[0] <= expected_photo[2] or expected[1] <= expected_photo[3]:
            entry_failures.append(label + ": canvas not larger than photo")
        preview_file = entry.get("previewFile")
        if not preview_file:
            entry_failures.append(label + ": missing previewFile")
        else:
            path = out_dir / Path(preview_file).name
            if not path.is_file():
                entry_failures.append(label + ": preview PNG missing")
            else:
                size = png_size(path)
                if list(size) != list(expected):
                    entry_failures.append(label + ": preview PNG %s != %s" % (size, expected))
    check("preview.entriesAllPass", len(entry_failures) == 0, {"failures": entry_failures[:12]})
    checksums = {entry.get("histogramBaseAfterChecksum") for entry in entries}
    check("preview.histogramStableAcrossPresets", len(checksums) == 1,
          {"uniqueChecksums": len(checksums), "checksums": sorted(str(item) for item in checksums)[:8]})
    deltas = {entry.get("developDelta") for entry in entries}
    check("preview.noExtraDevelopOnMountChange", deltas == {0}, {"developDeltas": sorted(str(item) for item in deltas)})
    base_identity = [entry.get("baseTextureSameObject") for entry in entries]
    check("preview.baseTextureReused", all(value is True for value in base_identity))

    # ---- Stage B: exports ----
    export_section = report.get("export") or {}
    export_entries = export_section.get("entries") or []
    check("export.allPassedFlag", export_section.get("allPassed") is True)
    by_key = {}
    for entry in export_entries:
        by_key[(entry.get("presetID"), entry.get("format"))] = entry
    required = [("museumBlack", "png"), ("signedEdition", "png"),
                ("acrylicFloat", "png"), ("museumBlack", "tiff")]
    export_failures = []
    for preset, fmt in required:
        entry = by_key.get((preset, fmt))
        if entry is None:
            export_failures.append("%s/%s missing" % (preset, fmt))
            continue
        label = "%s/%s" % (preset, fmt)
        if entry.get("status") != "pass":
            export_failures.append(label + ": " + str(entry.get("error")))
            continue
        if entry.get("canvas") != entry.get("expectedCanvas"):
            export_failures.append(label + ": canvas != plan")
        expected = entry.get("expectedCanvas") or [0, 0]
        file_path = out_dir / Path(entry.get("file") or "").name
        if not file_path.is_file():
            export_failures.append(label + ": file missing")
            continue
        if fmt == "png":
            if list(png_size(file_path)) != list(expected):
                export_failures.append(label + ": PNG file canvas header %s != %s"
                                       % (png_size(file_path), expected))
            if entry.get("photoRegionBitEqual") is not True:
                export_failures.append(label + ": photo region differs from unframed export")
            if (entry.get("photoRegionMismatchedPixels") or 0) != 0:
                export_failures.append(label + ": mismatched photo pixels")
            if entry.get("photoRegionGeometryError"):
                export_failures.append(label + ": photoRect/bitmap geometry error: "
                                       + str(entry.get("photoRegionGeometryError")))
            if (entry.get("decorationInkFraction") or 0) <= 0.002:
                export_failures.append(label + ": decoration pixels missing")
            if (entry.get("unframedCanvas") or []) != (entry.get("unframedExpectedCanvas") or []):
                export_failures.append(label + ": unframed reference size mismatch")
            unframed_path = out_dir / Path(entry.get("unframedFile") or "").name
            if not unframed_path.is_file():
                export_failures.append(label + ": unframed reference PNG missing")
            unframed_file_canvas = entry.get("unframedFileCanvas") or [0, 0]
            if list(unframed_file_canvas) != list(entry.get("unframedExpectedCanvas") or [0, 0]):
                export_failures.append(label + ": unframed file canvas mismatch")
        else:
            file_info = entry.get("fileInfo") or {}
            if [file_info.get("width"), file_info.get("height")] != expected:
                export_failures.append(label + ": TIFF file canvas %s != %s"
                                       % ([file_info.get("width"), file_info.get("height")], expected))
            structure = entry.get("tiffStructure") or {}
            if entry.get("depth") != 16:
                export_failures.append(label + ": TIFF depth != 16")
            if entry.get("decodedHasNoAlpha") is not True:
                export_failures.append(label + ": TIFF decoded image has alpha")
            if entry.get("channels") != 3:
                export_failures.append(label + ": TIFF channels != 3")
            if entry.get("bitsPerComponent") != 16 or entry.get("bitsPerPixel") != 48:
                export_failures.append(label + ": TIFF decoded bit layout wrong")
            if structure.get("bitsPerSample") != [16, 16, 16]:
                export_failures.append(label + ": IFD BitsPerSample != [16,16,16]")
            if structure.get("samplesPerPixel") != 3:
                export_failures.append(label + ": IFD SamplesPerPixel != 3")
            if structure.get("photometric") != 2:
                export_failures.append(label + ": IFD photometric != RGB")
            if structure.get("sampleFormat") != [1, 1, 1]:
                export_failures.append(label + ": IFD SampleFormat != unsigned int")
            if "extraSamples" in structure:
                export_failures.append(label + ": IFD declares ExtraSamples (alpha)")
            if entry.get("tiffAnatomyMatches") is not True:
                export_failures.append(label + ": tiffAnatomyMatches=false")
            if entry.get("tiffStructureMatches") is not True:
                export_failures.append(label + ": tiffStructureMatches=false")
            if entry.get("photoRegionBitEqual16") is not True:
                export_failures.append(label + ": TIFF photo region differs")
            if (entry.get("photoRegionMismatchedPixels") or 0) != 0:
                export_failures.append(label + ": TIFF mismatched photo pixels")
            if entry.get("photoRegionGeometryError"):
                export_failures.append(label + ": TIFF photoRect/bitmap geometry error: "
                                       + str(entry.get("photoRegionGeometryError")))
            if entry.get("sixteenBitPrecisionVerified") is not True:
                export_failures.append(label + ": TIFF is not true 16-bit (samples look widened from 8-bit)")
            if (entry.get("unframedCanvas") or []) != (entry.get("unframedExpectedCanvas") or []):
                export_failures.append(label + ": TIFF unframed reference size mismatch")
    check("export.entriesAllPass", len(export_failures) == 0, {"failures": export_failures[:12]})

    # ---- Stage C: signatures ----
    signature = report.get("signature") or {}
    check("signature.allPassedFlag", signature.get("allPassed") is True)
    png_signature = signature.get("png") or {}
    text_signature = signature.get("text") or {}
    missing_signature = signature.get("missing") or {}
    check("signature.png.pass", png_signature.get("pass") is True,
          {"mismatched": png_signature.get("signatureMismatchedPixels"),
           "photoEqual": png_signature.get("photoRegionEqual")})
    check("signature.text.pass", text_signature.get("pass") is True,
          {"mismatched": text_signature.get("signatureMismatchedPixels"),
           "photoEqual": text_signature.get("photoRegionEqual")})
    check("signature.missing.pass", missing_signature.get("pass") is True,
          {"unavailable": missing_signature.get("previewSignatureUnavailable")})
    check("signature.png.assetSize", (png_signature.get("assetPixelSize") or []) == [400, 160],
          {"assetPixelSize": png_signature.get("assetPixelSize")})
    check("signature.png.photoRegionUnchanged", png_signature.get("photoRegionEqual") is True,
          {"mismatchedPixels": png_signature.get("photoRegionMismatchedPixels")})
    check("signature.text.photoRegionUnchanged", text_signature.get("photoRegionEqual") is True,
          {"mismatchedPixels": text_signature.get("photoRegionMismatchedPixels")})
    check("signature.png.photoRegionMismatchedZero",
          (png_signature.get("photoRegionMismatchedPixels") or 0) == 0)
    check("signature.text.photoRegionMismatchedZero",
          (text_signature.get("photoRegionMismatchedPixels") or 0) == 0)
    for label, item in (("png", png_signature), ("text", text_signature)):
        for key in ("previewFile", "exportFile"):
            path = out_dir / Path(item.get(key) or "").name
            check("signature.%s.%s" % (label, key), path.is_file(),
                  {"file": str(path.name)})
    missing_preview = out_dir / Path(missing_signature.get("previewFile") or "").name
    check("signature.missing.previewFile", missing_preview.is_file())

    # ---- Stage E: edited caption text ----
    text_section = report.get("text") or {}
    check("text.allPassedFlag", text_section.get("allPassed") is True)
    expected_text_ids = ["museumBlack", "trayFrame", "signedEdition", "vermilionSeal",
                         "exhibitionIndex", "archiveRecord", "midnightPlaque"]
    text_cases = text_section.get("cases") or []
    text_case_ids = [case.get("presetID") for case in text_cases]
    check("text.casePresets", sorted(text_case_ids) == sorted(expected_text_ids),
          {"presetIDs": text_case_ids})
    text_failures = []
    for case in text_cases:
        label = str(case.get("presetID"))
        if case.get("status") != "pass":
            text_failures.append(label + ": " + str(case.get("error")))
            continue
        if case.get("photoRegionBitEqual") is not True:
            text_failures.append(label + ": text intrudes into photoRect")
        if (case.get("photoRegionMismatchedPixels") or 0) != 0:
            text_failures.append(label + ": texted preview changed photo pixels")
        if case.get("photoRectEqual") is not True:
            text_failures.append(label + ": caption moved the photo window")
        canvas_blank = case.get("canvasBlank") or [0, 0]
        canvas_text = case.get("canvasText") or [0, 0]
        if not isinstance(canvas_blank, list) or not isinstance(canvas_text, list) \
                or len(canvas_blank) != 2 or len(canvas_text) != 2:
            text_failures.append(label + ": caption canvas sizes missing")
        else:
            if canvas_text[1] < canvas_blank[1]:
                text_failures.append(label + ": texted canvas shrank")
            if case.get("extraBottomGrew") and canvas_text[1] <= canvas_blank[1]:
                text_failures.append(label + ": extraBottom grew but canvas height did not")
        if (case.get("textLineCount") or 0) <= 0:
            text_failures.append(label + ": no resolved text lines")
        if (case.get("textRegionChangedPixels") or 0) <= 50 and \
                (case.get("textInkFraction") or 0) <= 0.01:
            text_failures.append(label + ": no text pixel difference")
        preview = out_dir / Path(case.get("previewFile") or "").name
        if not preview.is_file():
            text_failures.append(label + ": text preview PNG missing")
        else:
            size = png_size(preview)
            if list(size) != list(case.get("textureSize") or []):
                text_failures.append(label + ": text preview PNG size mismatch")
    check("text.casesAllPass", len(text_failures) == 0, {"failures": text_failures[:12]})
    text_exports = text_section.get("exports") or []
    check("text.exportCount", len(text_exports) == 3, {"count": len(text_exports)})
    text_export_failures = []
    for entry in text_exports:
        label = "text-export/" + str(entry.get("presetID"))
        if entry.get("status") != "pass":
            text_export_failures.append(label + ": " + str(entry.get("error")))
            continue
        if (entry.get("textLineCount") or 0) <= 0:
            text_export_failures.append(label + ": no text lines in export")
        if (entry.get("textInkFraction") or 0) <= 0.005:
            text_export_failures.append(label + ": no text ink in exported pixels")
        path = out_dir / Path(entry.get("file") or "").name
        if not path.is_file():
            text_export_failures.append(label + ": export PNG missing")
        else:
            expected = entry.get("expectedCanvas") or [0, 0]
            if list(png_size(path)) != list(expected):
                text_export_failures.append(label + ": export PNG size mismatch")
    check("text.exportsAllPass", len(text_export_failures) == 0,
          {"failures": text_export_failures[:12]})
    seal_vertical = text_section.get("sealVertical") or {}
    check("text.sealVertical08", seal_vertical.get("pass") is True,
          {"sealChanged": seal_vertical.get("sealChanged"),
           "verticalChanged": seal_vertical.get("verticalChanged"),
           "sealText": seal_vertical.get("sealText")})
    series_change = text_section.get("seriesChange") or {}
    check("text.seriesChange12", series_change.get("pass") is True,
          {"changedPixels": series_change.get("seriesRegionChangedPixels")})
    check("text.noExtraDevelop", (text_section.get("developDelta") or 0) == 0,
          {"developDelta": text_section.get("developDelta")})

    # ---- Stage F: persistence + cold start ----
    persistence = report.get("persistence") or {}
    persistence_rows = persistence.get("rows") or []
    check("persistence.rowCount", len(persistence_rows) >= 4, {"count": len(persistence_rows)})
    round_trip = all(row.get("roundTripEqual") is True for row in persistence_rows) \
        and len(persistence_rows) >= 4
    check("persistence.roundTripAll", round_trip,
          {"rows": [{key: row.get(key) for key in
                     ("presetID", "margin", "signatureKind", "roundTripEqual")}
                    for row in persistence_rows]})
    persistence_presets = {row.get("presetID") for row in persistence_rows}
    check("persistence.frames", {"museumBlack", "signedEdition", "acrylicFloat"}
          <= persistence_presets, {"presetIDs": sorted(str(item) for item in persistence_presets)})
    margins = {row.get("presetID"): row.get("margin") for row in persistence_rows}
    check("persistence.margins",
          margins.get("museumBlack") == 60 and margins.get("signedEdition") == 160
          and margins.get("acrylicFloat") == 60, {"margins": margins})
    signature_kinds = {row.get("signatureKind") for row in persistence_rows}
    check("persistence.signatureKinds", {"text", "png"} <= signature_kinds,
          {"kinds": sorted(str(item) for item in signature_kinds)})
    # Only the three configured frame photos need the shared caption; the fourth
    # row deliberately carries the unknown-preset text.
    text_rows = [row for row in persistence_rows
                 if row.get("presetID") in {"museumBlack", "signedEdition", "acrylicFloat"}]
    check("persistence.textOverrides",
          len(text_rows) == 3 and all(
              isinstance(row.get("sharedText"), dict)
              and row["sharedText"].get("title") == "持久化题签"
              and row["sharedText"].get("author") == "持久化作者"
              for row in text_rows),
          {"rows": len(text_rows),
           "titles": [(row.get("presetID"), (row.get("sharedText") or {}).get("title"))
                      for row in text_rows]})
    unknown_rows = [row for row in persistence_rows
                    if str(row.get("presetID", "")).startswith("unknownLegacy")]
    check("persistence.unknownPresetPreserved",
          len(unknown_rows) == 1 and unknown_rows[0].get("roundTripEqual") is True
          and unknown_rows[0].get("enabled") is True,
          {"unknownRows": unknown_rows})
    check("persistence.allPassedFlag", persistence.get("allPassed") is True)

    cold = report.get("coldStart") or {}
    check("coldStart.snapshotsPublished",
          cold.get("galleryPublished") is True and cold.get("editedSnapshotExists") is True
          and cold.get("frameBaseSnapshotExists") is True,
          {"edited": cold.get("editedSnapshotExists"),
           "frameBase": cold.get("frameBaseSnapshotExists"),
           "paths": [cold.get("editedSnapshot"), cold.get("frameBaseSnapshot")]})
    check("coldStart.seededFromEditedSnapshot", cold.get("seededOriginSnapshot") is True,
          {"seedRenderStarts": cold.get("seedRenderStarts")})
    seed_starts = cold.get("seedRenderStarts") or [0, 0]
    check("coldStart.seedNoDevelop", len(seed_starts) == 2 and seed_starts[1] == seed_starts[0],
          {"seedRenderStarts": seed_starts})
    develop_delta = cold.get("frameChangeDevelopDelta")
    starts_after_change = cold.get("renderStartsAfterFrameChange")
    check("coldStart.frameChangeNoDevelop",
          cold.get("frameBaseSnapshotExists") is True
          and develop_delta is not None and develop_delta == 0
          and starts_after_change is not None and starts_after_change == 0,
          {"developDelta": develop_delta,
           "renderStartsAfterChange": starts_after_change,
           "frameBaseExists": cold.get("frameBaseSnapshotExists"),
           "frameBaseSnapshot": cold.get("frameBaseSnapshot")})
    check("coldStart.baseTexturePresent", cold.get("baseTexturePresent") is True)
    check("coldStart.canvasMatchesPlan", cold.get("canvasMatchesPlan") is True,
          {"expectedCanvas": cold.get("expectedCanvas"), "actualCanvas": cold.get("actualCanvas")})
    check("coldStart.allPassedFlag", cold.get("allPassed") is True)
    cold_preview = out_dir / Path(cold.get("previewFile") or "").name
    check("coldStart.previewFile", cold_preview.is_file(), {"file": cold_preview.name})

    # ---- Stage D: editor screenshot ----
    ui = report.get("ui") or {}
    check("ui.editorShown", ui.get("shown") is True and (ui.get("heldSeconds") or 0) >= 19.5,
          {"shown": ui.get("shown"), "heldSeconds": ui.get("heldSeconds")})
    screenshot_size = png_size(screenshot)
    check("ui.screenshotExists", screenshot.is_file() and screenshot_size[0] > 0,
          {"file": str(screenshot), "size": screenshot_size, "bytes": file_bytes(screenshot)})
    check("ui.screenshotResolution", screenshot_size[0] >= 1000 and screenshot_size[1] >= 1000,
          {"size": screenshot_size})

    failed = [item["name"] for item in checks if not item["passed"]]
    return checks, failed


def build_evidence(report: dict) -> dict:
    """Condensed machine-readable pixel/size evidence for the summary."""
    preview = report.get("preview") or {}
    preview_entries = preview.get("entries") or []
    preview_rows = []
    max_develop_delta = 0
    checksums = set()
    for entry in preview_entries:
        max_develop_delta = max(max_develop_delta, abs(entry.get("developDelta") or 0))
        if entry.get("histogramBaseAfterChecksum"):
            checksums.add(entry.get("histogramBaseAfterChecksum"))
        outside = entry.get("outside") if isinstance(entry.get("outside"), dict) else {}
        preview_rows.append({
            "presetID": entry.get("presetID"),
            "presetNumber": entry.get("presetNumber"),
            "margin": entry.get("margin"),
            "baseSize": entry.get("baseSize"),
            "textureSize": entry.get("textureSize"),
            "expectedCanvas": entry.get("expectedCanvas"),
            "expectedPhotoRect": entry.get("expectedPhotoRect"),
            "planCanvasDesign": entry.get("planCanvasDesign"),
            "histogramChecksum": entry.get("histogramBaseAfterChecksum"),
            "histogramSame": entry.get("histogramSame"),
            "developDelta": entry.get("developDelta"),
            "renderStarts": [entry.get("renderStartsBefore"), entry.get("renderStartsAfter")],
            "outside": {key: outside.get(key) for key in
                        ("opaqueFraction", "nonBlackFraction", "meanLuma", "distinctLumaLevels")},
            "previewFile": entry.get("previewFile"),
            "previewFileBytes": entry.get("previewFileBytes"),
            "status": entry.get("status"),
        })
    export_rows = []
    for entry in (report.get("export") or {}).get("entries") or []:
        export_rows.append({
            "presetID": entry.get("presetID"),
            "format": entry.get("format"),
            "canvas": entry.get("canvas"),
            "expectedCanvas": entry.get("expectedCanvas"),
            "photoRect": entry.get("photoRect"),
            "photoRegionBitEqual": entry.get("photoRegionBitEqual"),
            "photoRegionBitEqual16": entry.get("photoRegionBitEqual16"),
            "photoRegionMismatchedPixels": entry.get("photoRegionMismatchedPixels"),
            "decorationInkFraction": entry.get("decorationInkFraction"),
            "textInkFraction": entry.get("textInkFraction"),
            "tiffStructure": entry.get("tiffStructure"),
            "sixteenBitPrecision": entry.get("sixteenBitPrecision"),
            "sixteenBitPrecisionVerified": entry.get("sixteenBitPrecisionVerified"),
            "imageIOHasAlphaProperty": entry.get("imageIOHasAlphaProperty"),
            "file": entry.get("file"),
            "fileBytes": entry.get("fileBytes"),
            "status": entry.get("status"),
        })
    signature = report.get("signature") or {}
    signature_evidence = {}
    for label in ("png", "text", "missing"):
        item = signature.get(label) or {}
        signature_evidence[label] = {key: item.get(key) for key in (
            "pass", "previewSignatureUnavailable", "signatureRect", "signatureMismatchedPixels",
            "signatureChangedFraction", "textVersusPngMismatchedPixels", "photoRegionEqual",
            "previewFile", "exportFile", "warnings")}
    return {
        "preview": preview_rows,
        "previewHistogram": {
            "uniqueChecksums": len(checksums),
            "checksums": sorted(checksums)[:10],
            "identicalBeforeAfterMountChange": all(
                entry.get("histogramSame") is True for entry in preview_entries),
        },
        "develop": {
            "firstDevelopStarts": preview.get("firstDevelopStarts"),
            "maxMountChangeDelta": max_develop_delta,
        },
        "exports": export_rows,
        "signature": signature_evidence,
        "persistence": report.get("persistence") or {},
        "coldStart": report.get("coldStart") or {},
        "text": {
            "cases": (report.get("text") or {}).get("cases") or [],
            "exports": (report.get("text") or {}).get("exports") or [],
            "sealVertical": (report.get("text") or {}).get("sealVertical") or {},
            "seriesChange": (report.get("text") or {}).get("seriesChange") or {},
            "diagnostics": (report.get("text") or {}).get("diagnostics") or {},
        },
        "ui": report.get("ui") or {},
    }


KEEP_EXPORT_FILES = {"export-01.png", "export-04-signature-png.png", "export-11.png",
                     "export-01.tiff"}
KEEP_ORIGINAL_PREVIEWS = {"preview-02-museumBlack-100.png",
                          "preview-06-signedEdition-100.png",
                          "preview-13-acrylicFloat-100.png"}
DELIVERY_FILES = {"report.json", "summary.json", "launch-stdout.log",
                  "editor-frame-ui.png", "coldstart-preview-margin160.png"}


def delivery_name_kept(name: str) -> bool:
    # The hand-written validation report is a deliverable and must survive
    # repeated experiment runs; the script only prunes its own generated files.
    if name == "README.md" or name.startswith("seal-") or name.startswith("design-"):
        return True
    if name in DELIVERY_FILES or name in KEEP_EXPORT_FILES:
        return True
    return name.startswith("preview-") or name.startswith("text-preview-")


def downscale_png(src: Path, target: Path, max_edge: int) -> bool:
    """Downscale with the bundled Pillow interpreter; fall back to a copy."""
    if BUNDLED_PYTHON.exists():
        script = ("import sys\n"
                  "from PIL import Image\n"
                  "image = Image.open(sys.argv[1])\n"
                  "image.thumbnail((%d, %d))\n"
                  "image.save(sys.argv[2])\n") % (max_edge, max_edge)
        result = subprocess.run([str(BUNDLED_PYTHON), "-c", script, str(src), str(target)],
                                capture_output=True, text=True)
        if result.returncode == 0 and target.is_file() and target.stat().st_size > 0:
            return True
    shutil.copyfile(src, target)
    return False


def copy_artifacts(report: dict, out_dir: Path, destination: Path, budget_bytes: int):
    """Copy the report and a trimmed set of delivery images.

    Delivery policy (2026-12-06-picture-frames): report/summary/transcript/
    editor screenshot, the 22 stage-A previews (19 downscaled to long edge 768,
    01/04/11 kept full size), text-preview-*.png, cold start preview, the three
    key export PNGs, the framed TIFF16 sample, and the PNG-signature export.
    Unframed references, memory JSON and text-export files stay in the app
    container; their sizes and pixel statistics remain in report/summary.
    """
    copied = []
    skipped = []
    downscaled = []
    used = 0
    destination.mkdir(parents=True, exist_ok=True)

    def copy(src: Path, name: str, *, always=False, max_edge=None):
        nonlocal used
        if not src.is_file():
            skipped.append({"file": name, "reason": "missing"})
            return
        target = destination / name
        source_size = file_bytes(src)
        if max_edge is not None:
            if downscale_png(src, target, max_edge):
                downscaled.append({"file": name, "maxEdge": max_edge,
                                   "sourceBytes": source_size})
        else:
            if not always and used + source_size > budget_bytes:
                skipped.append({"file": name, "reason": "artifact budget", "bytes": source_size})
                return
            shutil.copyfile(src, target)
        size = file_bytes(target)
        used += size
        copied.append({"file": name, "bytes": size, "sourceBytes": source_size})

    copy(experiment_folder_report(out_dir), "report.json", always=True)
    log_path = Path(LAUNCH_LOG_PATH)
    if log_path.is_file():
        copy(log_path, "launch-stdout.log", always=True)
    copy(out_dir / "editor-frame-ui.png", "editor-frame-ui.png", always=True)
    cold_start = report.get("coldStart") or {}
    cold_preview = cold_start.get("previewFile")
    if cold_preview:
        copy(out_dir / Path(cold_preview).name, Path(cold_preview).name, always=True)
    signature = report.get("signature") or {}
    for label in ("png", "text", "missing"):
        item = signature.get(label) or {}
        value = item.get("previewFile")
        if value:
            copy(out_dir / Path(value).name, Path(value).name)
    png_signature_export = (signature.get("png") or {}).get("exportFile")
    if png_signature_export:
        copy(out_dir / Path(png_signature_export).name, Path(png_signature_export).name)
    for entry in (report.get("export") or {}).get("entries") or []:
        value = entry.get("file")
        if not value:
            continue
        name = Path(value).name
        if name in KEEP_EXPORT_FILES:
            copy(out_dir / name, name)
    for case in (report.get("text") or {}).get("cases") or []:
        value = case.get("previewFile")
        if value:
            copy(out_dir / Path(value).name, Path(value).name)
    for entry in (report.get("preview") or {}).get("entries") or []:
        value = entry.get("previewFile")
        if not value:
            continue
        name = Path(value).name
        if name in KEEP_ORIGINAL_PREVIEWS:
            copy(out_dir / name, name)
        else:
            copy(out_dir / name, name, max_edge=768)
    removed = prune_delivery(destination)
    return copied, skipped, used, downscaled, removed


def prune_delivery(destination: Path):
    """Remove earlier-run files that are outside the delivery policy."""
    removed = []
    for path in sorted(destination.iterdir()):
        if not path.is_file() or delivery_name_kept(path.name):
            continue
        size = file_bytes(path)
        path.unlink()
        removed.append({"file": path.name, "bytes": size})
    return removed


def experiment_folder_report(out_dir: Path) -> Path:
    return out_dir.parent / "report.json"


LAUNCH_LOG_PATH = ""

def write_summary(path: Path, summary: dict) -> None:
    path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def main() -> int:
    global LAUNCH_LOG_PATH
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--udid", required=True, help="Booted iOS Simulator device identifier")
    parser.add_argument("--name", default=EXPERIMENT_PREFIX + str(uuid.uuid4()),
                        help="Isolated experiment directory name")
    parser.add_argument("--app", type=Path, default=DEFAULT_APP,
                        help="Built Debug-iphonesimulator FilmSim.app")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT,
                        help="Validation report directory")
    parser.add_argument("--fixture", type=Path,
                        help="Optional test image instead of the synthetic 3000x2000 PNG")
    parser.add_argument("--timeout", type=int, default=300,
                        help="Seconds to wait for report.json")
    parser.add_argument("--screenshot-delay", type=float, default=8.0,
                        help="Seconds after launch for the editor screenshot")
    parser.add_argument("--max-artifact-mb", type=float, default=320.0,
                        help="Budget for copied sample images (incl. the big TIFF)")
    args = parser.parse_args()

    if not args.name.startswith(EXPERIMENT_PREFIX) or Path(args.name).name != args.name:
        parser.error("--name 必须是单个 %s<uuid> 目录名（实际 %s）" % (EXPERIMENT_PREFIX, args.name))
    if not args.udid:
        parser.error("--udid 不能为空")

    started = time.time()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    device = device_description(args.udid)
    log("设备：%s（%s）UDID=%s" % (device["name"], device["runtime"], args.udid))

    simctl("terminate", args.udid, BUNDLE_ID)
    install_app(args.udid, args.app.resolve())
    container = app_container(args.udid, "data")
    if container is None:
        raise SystemExit("无法读取 App 数据容器；确认 App 已安装（%s）" % BUNDLE_ID)
    documents = container / "Documents"
    if "CoreSimulator" not in str(documents):
        raise SystemExit("不是 CoreSimulator Documents 目录：%s" % documents)
    documents.mkdir(parents=True, exist_ok=True)
    experiment_folder = documents / args.name
    if experiment_folder.exists():
        shutil.rmtree(experiment_folder)
    out_dir = experiment_folder / "out"
    out_dir.mkdir(parents=True, exist_ok=True)

    fixture = experiment_folder / "00-frame-fixture.png"
    if args.fixture:
        fixture_source = args.fixture.resolve(strict=True)
        shutil.copyfile(fixture_source, fixture)
        fixture_kind = "provided:" + str(fixture_source)
    else:
        fixture_kind = generate_fixture(fixture)
    fixture_dimensions = png_size(fixture)
    log("测试图：%d bytes %dx%d（%s）"
        % (file_bytes(fixture), fixture_dimensions[0], fixture_dimensions[1], fixture_kind))
    if fixture_dimensions != (3000, 2000):
        if fixture_dimensions not in ((3000, 2000), (2000, 3000)):
            raise SystemExit("测试图必须是 3000x2000（或 2000x3000 竖图），实际 %s" % (fixture_dimensions,))
    large_fixture = experiment_folder / "99-large-fixture.png"
    if generate_large_fixture(large_fixture):
        large_size = png_size(large_fixture)
        log("大图 fixture：%d bytes %dx%d"
            % (file_bytes(large_fixture), large_size[0], large_size[1]))
    else:
        log("大图 fixture：Pillow 不可用，阶段 J 将跳过")

    simctl("terminate", args.udid, BUNDLE_ID)
    launch_command = ["xcrun", "simctl", "launch", "--terminate-running-process",
                      "--console", args.udid, BUNDLE_ID,
                      "--filmsim-frame-experiment", args.name]
    launch_env = dict(os.environ)
    launch_env["SIMCTL_CHILD_SPEKTRAFILM_FIXED_SEEDS"] = "1"
    launch_env["SIMCTL_CHILD_FILMSIM_FRAME_EXPERIMENT_NAME"] = args.name
    log_path = Path(tempfile.mkstemp(prefix="filmsim-frame-", suffix=".log")[1])
    log_path.unlink(missing_ok=True)
    LAUNCH_LOG_PATH = str(log_path)
    log("$ " + " ".join(launch_command))
    log("环境：SIMCTL_CHILD_SPEKTRAFILM_FIXED_SEEDS=1")
    with log_path.open("wb") as launch_stream:
        process = subprocess.Popen(launch_command, stdout=launch_stream,
                                   stderr=subprocess.STDOUT, env=launch_env)
        launch_time = time.time()
        deadline = launch_time + max(30, args.timeout)
        report_path = experiment_folder / "report.json"
        screenshot = out_dir / "editor-frame-ui.png"
        screenshot_done = False
        exit_seen_at = None
        last_progress = 0.0
        while time.time() < deadline:
            now = time.time()
            if not screenshot_done and now - launch_time >= args.screenshot_delay:
                take_screenshot(args.udid, screenshot)
                screenshot_done = True
            if report_path.is_file():
                break
            if process.poll() is not None:
                if exit_seen_at is None:
                    exit_seen_at = now
                    log("App 进程已退出（报告尚未出现），等待 5s 缓冲……")
                elif now - exit_seen_at > 5:
                    break
            if now - last_progress > 15:
                last_progress = now
                images = len(list(out_dir.glob("*.png")))
                report_flag = "有" if report_path.is_file() else "无"
                log("等待中：%.0fs 已写出 out/*.png=%d，report.json=%s，进程=%s"
                    % (now - launch_time, images, report_flag,
                       "运行" if process.poll() is None else "退出"))
            time.sleep(0.25)
        if not screenshot_done:
            take_screenshot(args.udid, screenshot)
        # Give the app a moment to print FRAME_EXPERIMENT PASS after writing the
        # report; --console stdout may otherwise be cut off by the terminate.
        if report_path.is_file():
            for _ in range(20):
                partial = log_path.read_text(encoding="utf-8", errors="replace")
                if "FRAME_EXPERIMENT PASS" in partial or "FRAME_EXPERIMENT FAIL" in partial:
                    break
                time.sleep(0.25)
        if process.poll() is None:
            simctl("terminate", args.udid, BUNDLE_ID)
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
    elapsed = time.time() - started
    stdout_text = log_path.read_text(encoding="utf-8", errors="replace")
    log("启动会话结束：%.1fs，stdout %d 行" % (elapsed, len(stdout_text.splitlines())))

    report = None
    report_error = None
    if report_path.is_file():
        try:
            report = json.loads(report_path.read_text(encoding="utf-8"))
        except Exception as error:  # noqa: BLE001 - report content is data
            report_error = str(error)
    else:
        report_error = "report.json 未在 %ss 内出现" % args.timeout

    if report is None:
        checks = [{"name": "report.present", "passed": False,
                   "detail": {"error": report_error}}]
        failed = ["report.present"]
        log("FAIL: " + str(report_error))
        tail = "\n".join(stdout_text.splitlines()[-25:])
        if tail:
            log("stdout 末尾：\n" + tail)
    else:
        checks, failed = validate_report(report, out_dir, screenshot)
        log("报告校验：%d 项检查，%d 项失败" % (len(checks), len(failed)))
        for item in checks:
            if not item["passed"]:
                log("  失败：" + item["name"] + " " + json.dumps(item["detail"], ensure_ascii=False)[:400])

    stdout_pass = "FRAME_EXPERIMENT PASS" in stdout_text
    stdout_fail = "FRAME_EXPERIMENT FAIL" in stdout_text
    if report is not None and report.get("result") == "PASS" and not stdout_pass:
        REPORT_LIMITATIONS.append("未在 --console 的 stdout 中捕获到 FRAME_EXPERIMENT PASS 行（进程被终止时 stdout 可能仍在缓冲），以 report.json 的 result 为准。")
    if stdout_fail:
        failed = list(dict.fromkeys(list(failed) + ["stdout.FRAME_EXPERIMENT_FAIL"]))
    extra_limitations = []
    text_diagnostics = ((report or {}).get("text") or {}).get("diagnostics") or {}
    if text_diagnostics.get("productionIssue"):
        extra_limitations.append(
            "已发现潜在生产问题（未修改生产代码，已通知 lead）：15 款窄缝浮框在 100% 留白时"
            "通用题签会压到 photoRect（诊断 mismatchedPixels=%s）；本轮题签验证对 15 采用 160%% 留白。"
            % text_diagnostics.get("trayFrameCaptionAt100PercentMismatchedPixels"))

    # Copy report + transcript + samples even when validation failed, so the
    # evidence of a failure is preserved.
    copied, skipped, copied_bytes, downscaled, removed = copy_artifacts(
        report or {}, out_dir, output, int(args.max_artifact_mb * 1024 * 1024))
    if not (output / "launch-stdout.log").is_file():
        shutil.copyfile(log_path, output / "launch-stdout.log")
    summary_result = "PASS" if not failed else "FAIL"
    summary = {
        "schema": 1,
        "date": "2026-12-06",
        "title": "FilmSim 画框功能 iOS Simulator 端到端验证",
        "scope": "20 款画框预览/直方图/显影计数、PNG 与 TIFF16 条带导出、照片像素保护、"
                 "PNG/文字/缺失个人签名、真实编辑器画布截图；CoreSimulator 无 GUI，全部由 App 内 "
                 "--filmsim-frame-experiment 驱动。",
        "environment": {
            "udid": args.udid,
            "deviceName": device["name"],
            "runtime": device["runtime"],
            "bundleIdentifier": BUNDLE_ID,
            "app": str(args.app.resolve()),
            "experimentFolder": str(experiment_folder),
            "launchCommand": " ".join(launch_command),
            "fixedSeedsEnvironment": "SIMCTL_CHILD_SPEKTRAFILM_FIXED_SEEDS=1",
            "durationSeconds": elapsed,
        },
        "fixture": {
            "kind": fixture_kind,
            "width": fixture_dimensions[0],
            "height": fixture_dimensions[1],
            "bytes": file_bytes(experiment_folder / "00-frame-fixture.png"),
        },
        "coverage": {
            "previewPresets": 20,
            "previewCases": len((report or {}).get("preview", {}).get("entries") or []),
            "extraMargins": {"museumBlack": [60, 160]},
            "exports": ["museumBlack:png", "signedEdition:png", "acrylicFloat:png",
                        "museumBlack:tiff16"],
            "unframedReferenceExports": ["museumBlack:png", "signedEdition:png",
                                         "acrylicFloat:png", "museumBlack:tiff16"],
            "signatureCases": ["png", "text", "missingAsset"],
            "textCases": ["museumBlack:genericCaption", "trayFrame:genericCaption@160",
                          "signedEdition", "vermilionSeal", "exhibitionIndex",
                          "archiveRecord", "midnightPlaque"],
            "textExports": ["signedEdition", "exhibitionIndex", "archiveRecord"],
            "persistencePhotos": 4,
            "persistenceSignatureKinds": ["text", "png"],
            "coldStart": "edited snapshot seed + frameBase mount-only repaint",
            "editorScreenshot": True,
        },
        "evidence": build_evidence(report or {}),
        "results": {
            "result": summary_result,
            "reportResult": (report or {}).get("result"),
            "reportFailures": (report or {}).get("failures") or [],
            "reportChecks": len(checks),
            "failedChecks": failed,
            "checks": checks,
            "stdoutPassLine": stdout_pass,
            "stdoutFailLine": stdout_fail,
        },
        "artifacts": {
            "report": "report.json",
            "stdout": "launch-stdout.log",
            "editorScreenshot": "editor-frame-ui.png",
            "copied": copied,
            "skipped": skipped,
            "downscaled": downscaled,
            "removedByDeliveryPolicy": removed,
            "copiedBytes": copied_bytes,
            "deliveryPolicy": "保留 report/summary/launch-stdout.log/editor-frame-ui.png、"
                              "22 张阶段 A 预览（01/04/11 原尺寸，其余长边<=768）、"
                              "preview-04-signature-*.png、text-preview-*.png、coldstart-preview-margin160.png、"
                              "export-01.png、export-04-signature-png.png、export-11.png、export-01.tiff；"
                              "不保留 *-noframe.*、*.memory.json、text-export-*。",
        },
        "limitations": list(dict.fromkeys(extra_limitations + [
            "证据来自 CoreSimulator（本机没有 Simulator GUI），编辑器截图由 App 内自动展示；"
            "不能替代真实 iPhone 的 GPU、内存压力与触控/手势验证。",
            "导出仅验证 sRGB 全分辨率；Display P3、ProPhoto RGB、HEIF、JPEG 的色域标签、"
            "压缩容差与方向元数据未在本轮验证。",
            "像素保护比较在 SPEKTRAFILM_FIXED_SEEDS=1 固定随机颗粒下逐字节进行；"
            "生产随机颗粒下两次物理显影不要求逐字节一致。",
            "合成测试图 3000x2000（非 RAW）；48MP/102MP 高像素、后台/内存压力、取消/恢复未在本轮验证。",
            "交付目录按精简策略保存：仅 framed TIFF16 样张 export-01.tiff（约 70MB）与三张关键导出 PNG 保留；"
            "unframed 参考文件、*.memory.json、text-export-* 留在模拟器容器，"
            "其尺寸与逐样本/逐像素统计保留在 report.json/summary.json 中。"
            "阶段 A 预览除 01/04/11 外已缩到长边<=768，原始分辨率数据见 report.json。",
            "ProPhoto RGB 的 16 位输出上下文与色彩转换未在本轮验证：本轮导出仅 sRGB；"
            "Compositor 的 16 位位图上下文是否可用由 environment.sixteenBitBitmapContext 记录。",
            "本脚本只读取模拟器 App 容器并写入 Validation/；不修改 App、不写系统相册、不申请 Photos 权限。",
        ] + REPORT_LIMITATIONS)),
        "commands": [
            "python3 Tools/gen-project.py",
            "xcodebuild -project FilmSim.xcodeproj -scheme FilmSim -configuration Debug "
            "-destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/FilmSimFrameVerify "
            "CODE_SIGNING_ALLOWED=NO build",
            "python3 Tools/check-frame-simulator.py --udid %s" % args.udid,
        ],
    }
    if report is not None:
        summary["reportSummary"] = {
            "startedAt": report.get("startedAt"),
            "finishedAt": report.get("finishedAt"),
            "durationSeconds": report.get("durationSeconds"),
            "previewFirstDevelopStarts": (report.get("preview") or {}).get("firstDevelopStarts"),
            "previewCases": len((report.get("preview") or {}).get("entries") or []),
            "exportCases": len((report.get("export") or {}).get("entries") or []),
        }
    write_summary(output / "summary.json", summary)
    log("摘要：%s" % (output / "summary.json"))
    log("交付：%d 个文件，%.1f MB；跳过 %d 个（预算/缺失）；"
        "缩略预览 %d 张；清理旧交付 %d 个"
        % (len(copied), copied_bytes / (1024 * 1024), len(skipped),
           len(downscaled), len(removed)))
    if summary_result == "PASS" and report is not None and report.get("result") == "PASS":
        log("PICTURE-FRAME SIMULATOR VERIFICATION PASS")
        return 0
    log("PICTURE-FRAME SIMULATOR VERIFICATION FAIL: " + ", ".join(str(name) for name in failed[:10]))
    return 1


def take_screenshot(udid: str, path: Path) -> None:
    result = subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", str(path)],
                            capture_output=True, text=True)
    if result.returncode != 0:
        log("截图失败：%s" % ((result.stderr or result.stdout or "").strip()[-400:]))
    else:
        log("编辑器截图：%s %s %d bytes"
            % (path.name, png_size(path), file_bytes(path)))


if __name__ == "__main__":
    raise SystemExit(main())
