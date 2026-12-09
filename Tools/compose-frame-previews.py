#!/usr/bin/env python3
"""Compose the 20 website frame previews without touching the photo's grade.

The frame experiment renders the frame design around a synthetic fixture. This
tool replaces only that fixture photo area with the graded photo the simulator
already produced (FrameBaseSnapshots), so the shown photograph keeps the user's
own film, print, light and colour work. Frame captions that contain the engine's
placeholder ("照片标题") are inpainted away.

Inputs (paths can be overridden):
  --landscape DIR   frame experiment output for a 3000x2000 fixture (report.json + preview-*.png)
  --portrait DIR    frame experiment output for a 2000x3000 fixture
  --bases DIR       graded FrameBaseSnapshots copied out of the simulator, named <photoID>.jpg
  --library FILE    the simulator's library.json (photo metadata + orientation)
  --site DIR        Website directory to write assets/img/frames/

The frame <-> photo pairing lives in MAPPING. Every photo is used exactly once.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

MAPPING = {
    "museumBlack": "DSC01970.jpg",
    "naturalOak": "DSC00544.jpg",
    "shadowBox": "DSC00842.jpg",
    "signedEdition": "DSC08096.jpg",
    "silverKeyline": "DSC02103 2.jpg",
    "brushedSilver": "DSC04731.jpg",
    "deckleEdge": "DSC06448.jpg",
    "vermilionSeal": "DSC06205.arw",
    "whiteOnWhite": "DSC03536.jpg",
    "walnutLinen": "DSC00151.jpg",
    "acrylicFloat": "DSC03513.arw",
    "exhibitionIndex": "DSC02099 2.arw",
    "quietMargin": "DSC06125.jpg",
    "antiqueGilt": "DSC06849.jpg",
    "trayFrame": "DSC00511.jpg",
    "archiveRecord": "DSC08098.jpg",
    "bordeauxDouble": "DSC06212.jpg",
    "signalRed": "DSC00158.jpg",
    "photoCorners": "DSC07463.jpg",
    "midnightPlaque": "DSC06225.jpg",
}

# regions that only contain the engine's placeholder caption text
TEXT_BANDS = {
    "signedEdition": (0.02, 0.845, 0.98, 0.955),
    "exhibitionIndex": (0.02, 0.845, 0.98, 0.955),
    "archiveRecord": (0.02, 0.855, 0.98, 0.955),
    "midnightPlaque": (0.30, 0.885, 0.70, 0.980),
    "vermilionSeal": (0.860, 0.05, 0.965, 0.49),
}


def portrait_rect(image: Image.Image) -> tuple[int, int, int, int]:
    hsv = np.asarray(image.convert("HSV"))
    hue = hsv[:, :, 0].astype(np.int16)
    sat = hsv[:, :, 1].astype(np.int16)
    mask = (sat > 70) & (((hue > 55) & (hue < 115)) | ((hue > 165) & (hue < 235)))
    col = mask.mean(axis=0)
    row = mask.mean(axis=1)

    def span(profile: np.ndarray) -> tuple[int, int]:
        threshold = max(profile.max() * 0.4, 0.2)
        indexes = np.flatnonzero(profile > threshold)
        return int(indexes[0]), int(indexes[-1])

    x0, x1 = span(col)
    y0, y1 = span(row)
    grow = 2
    width, height = image.size
    x0, y0 = max(0, x0 - grow), max(0, y0 - grow)
    x1, y1 = min(width - 1, x1 + grow), min(height - 1, y1 + grow)
    return x0, y0, x1 - x0 + 1, y1 - y0 + 1


def inpaint(arr: np.ndarray, x0: int, y0: int, x1: int, y1: int) -> None:
    region = arr[y0:y1, x0:x1].copy()
    luma = region @ np.array([0.299, 0.587, 0.114], dtype=np.float32)
    threshold = np.percentile(luma, 80) - 16
    mask = luma < threshold
    padded = np.pad(mask, 2, mode="edge")
    expanded = mask.copy()
    for dy in range(-2, 3):
        for dx in range(-2, 3):
            expanded |= padded[2 + dy:2 + dy + mask.shape[0], 2 + dx:2 + dx + mask.shape[1]]
    mask = expanded
    for row in range(region.shape[0]):
        columns = np.flatnonzero(~mask[row])
        if len(columns) < 2:
            continue
        for start in range(region.shape[1]):
            if not mask[row, start]:
                continue
            end = start
            while end + 1 < region.shape[1] and mask[row, end + 1]:
                end += 1
            left = columns[columns < start]
            right = columns[columns > end]
            if len(left) and len(right):
                lcol, rcol = left[-1], right[0]
                ratio = (np.arange(start, end + 1) - lcol) / (rcol - lcol)
                region[row, start:end + 1] = (region[row, lcol] * (1 - ratio[:, None]) + region[row, rcol] * ratio[:, None])
            elif len(left):
                region[row, start:end + 1] = region[row, left[-1]]
            elif len(right):
                region[row, start:end + 1] = region[row, right[0]]
    arr[y0:y1, x0:x1] = region


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--landscape", type=Path, default=Path("/tmp/filmsim-site/frames-fjord"))
    parser.add_argument("--portrait", type=Path, default=Path("/tmp/frames-portrait-checker-previews"))
    parser.add_argument("--bases", type=Path, default=Path("/tmp/graded-bases"))
    parser.add_argument("--library", type=Path, default=Path("/tmp/filmsim-site/user-restored/library.json"))
    parser.add_argument("--site", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()

    frames_dir = args.site / "assets" / "img" / "frames"
    thumbs_dir = frames_dir / "thumbs"
    thumbs_dir.mkdir(parents=True, exist_ok=True)

    rows = json.loads(args.library.read_text())
    by_name = {row["filename"]: row for row in rows}

    landscape_report = json.loads((args.landscape / "report.json").read_text())
    landscape_entries = {entry["presetID"]: entry for entry in landscape_report["preview"]["entries"]
                         if entry.get("margin") == 100}
    portrait_files = {}
    for path in sorted(args.portrait.glob("preview-*-100.png")):
        preset = path.name.replace("preview-", "").replace("-100.png", "").split("-")[1]
        portrait_files[preset] = path

    produced = []
    for preset, filename in MAPPING.items():
        row = by_name[filename]
        is_portrait = row["height"] > row["width"]
        if is_portrait:
            canvas = Image.open(portrait_files[preset]).convert("RGB")
            x, y, w, h = portrait_rect(canvas)
        else:
            entry = landscape_entries[preset]
            canvas = Image.open(args.landscape / Path(entry["previewFile"]).name).convert("RGB")
            expected = tuple(entry["expectedCanvas"])
            if canvas.size != expected:
                canvas = canvas.resize(expected, Image.LANCZOS)
            x, y, w, h = entry["expectedPhotoRect"]
        base = Image.open(args.bases / (row["id"] + ".jpg")).convert("RGB")
        canvas.paste(ImageOps.fit(base, (w, h), Image.LANCZOS, centering=(0.5, 0.5)), (x, y))
        arr = np.asarray(canvas).astype(np.float32)
        if preset in TEXT_BANDS:
            fx0, fy0, fx1, fy1 = TEXT_BANDS[preset]
            width, height = canvas.size
            inpaint(arr, int(fx0 * width), int(fy0 * height), int(fx1 * width), int(fy1 * height))
        final = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))
        max_dim = max(final.size)
        if max_dim > 1600:
            scale = 1600 / max_dim
            final = final.resize((round(final.width * scale), round(final.height * scale)), Image.LANCZOS)
        final.save(frames_dir / (preset + ".jpg"), "JPEG", quality=88, optimize=True, progressive=True)
        thumb = final.copy()
        if thumb.width > 320:
            thumb = thumb.resize((320, round(thumb.height * 320 / thumb.width)), Image.LANCZOS)
        thumb.save(thumbs_dir / (preset + ".jpg"), "JPEG", quality=82, optimize=True)
        produced.append({"preset": preset, "photo": filename})
        print("composed", preset, final.size, "<-", filename)

    (args.site / "assets" / "data" / "frame-samples.json").write_text(
        json.dumps(produced, ensure_ascii=False, indent=1))
    print("done", len(produced))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
