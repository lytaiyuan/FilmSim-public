#!/usr/bin/env python3
"""Render the 25 film-stock samples used by the website's film section.

Each run patches one photo's edit in the simulator's FilmSim library (filmStock +
its paired print stock, no frame, no film edge), launches the Debug app's export
experiment against that photo, and copies the exported JPEG to /tmp/films.

Usage:
  python3 Tools/site-films.py --udid <iPad-or-iPhone-UDID> \
      --photo-id <MobilePhoto UUID> --fixture DSC00511.jpg --output /tmp/films

The source photograph is one from the app's own library (the Meili photo used on
the site); it is imported and exported through the production renderer, so every
sample is a real FilmSim development, not a colour-mapped mock.
"""
from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_APP = Path("/tmp/FilmSimWebsiteDerived/Build/Products/Debug-iphonesimulator/FilmSim.app")
BUNDLE = "com.liyang.FilmSim"
STOCK_CATALOG = ROOT / "Resources" / "StockCatalog.json"


def simctl(*args: str, capture: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(["xcrun", "simctl", *args], capture_output=capture, text=True)


def container(udid: str) -> Path:
    return Path(simctl("get_app_container", udid, BUNDLE, "data").stdout.strip())


def patch_library(udid: str, photo_id: str, film: dict) -> None:
    root = container(udid) / "Documents" / "FilmSim"
    path = root / "library.json"
    rows = json.loads(path.read_text())
    for row in rows:
        if row["id"] == photo_id:
            edit = row["edit"]
            edit["filmStock"] = film["id"]
            edit["printStock"] = film.get("targetPrint") or "kodak_portra_endura"
            edit["pictureFrame"] = None
            edit["edgeEnabled"] = False
            edit["dateEnabled"] = False
            break
    else:
        raise SystemExit("photo row %s not found" % photo_id)
    path.write_text(json.dumps(rows, ensure_ascii=False, indent=1))
    shutil.copyfile(path, root / "library.json.bak")


def latest_export(folder: Path) -> Path | None:
    results = sorted(folder.glob("Results/Run-*/*.jpg"), key=lambda p: p.stat().st_mtime)
    return results[-1] if results else None


def render(udid: str, photo_id: str, fixture: str, film: dict, output: Path) -> bool:
    name = "FilmSimExportExperiment-" + str(uuid.uuid4()).upper()
    folder = container(udid) / "Documents" / name
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True, exist_ok=True)
    patch_library(udid, photo_id, film)
    simctl("terminate", udid, BUNDLE)
    simctl("launch", udid, BUNDLE, "--filmsim-export-experiment", name,
           "--library-fixture", fixture, "--copy-library-edit", "--no-edge")
    target = None
    for _ in range(90):
        time.sleep(1)
        found = latest_export(folder)
        if found is not None:
            target = found
            break
    simctl("terminate", udid, BUNDLE)
    if target is None:
        print("FAIL", film["id"])
        return False
    shutil.copyfile(target, output / (film["id"] + ".jpg"))
    shutil.rmtree(folder, ignore_errors=True)
    print("OK", film["id"], (output / (film["id"] + ".jpg")).stat().st_size)
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--udid", required=True)
    parser.add_argument("--photo-id", required=True)
    parser.add_argument("--fixture", default="DSC00511.jpg")
    parser.add_argument("--output", type=Path, default=Path("/tmp/films"))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    films = [s for s in json.loads(STOCK_CATALOG.read_text())["stocks"] if s["stage"] == "filming"]
    ok = 0
    for film in films:
        if render(args.udid, args.photo_id, args.fixture, film, args.output):
            ok += 1
    print("rendered %d / %d" % (ok, len(films)))
    return 0 if ok == len(films) else 1


if __name__ == "__main__":
    raise SystemExit(main())
