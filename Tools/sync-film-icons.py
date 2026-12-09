#!/usr/bin/env python3
"""Sync the shared film SVG artwork into the iOS asset catalog; no packages.

Only film_<preset-id>.imageset is owned by this command. Unrecognised existing
film_* entries are reported rather than deleted, so other artwork is preserved.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET


PROJECT = Path(__file__).resolve().parents[1]
SOURCE = PROJECT / "Design/film-icons"
ASSETS = PROJECT / "FilmSim/Assets.xcassets"


def inventory() -> dict[Path, bytes]:
    manifest = json.loads((SOURCE / "manifest.json").read_text())
    catalog = json.loads((PROJECT / manifest["catalogSource"]).read_text())
    films = {stock["id"]: stock for stock in catalog["stocks"] if stock["stage"] == "filming"}
    icons = manifest["icons"]
    if len({icon["id"] for icon in icons}) != len(icons):
        raise ValueError("Shared icon manifest contains duplicate film IDs")
    if {icon["id"] for icon in icons} != set(films):
        raise ValueError("Shared icon inventory must match every filming preset in StockCatalog.json")

    result: dict[Path, bytes] = {}
    for icon in icons:
        stock_id = icon["id"]
        asset_name = icon["assetName"]
        if not re.fullmatch(r"[a-z0-9_]+", stock_id) or asset_name != "film_" + stock_id:
            raise ValueError("Unexpected film asset name: " + str(asset_name))
        if icon["name"] != films[stock_id]["name"]:
            raise ValueError("Catalog name mismatch: " + stock_id)
        source = (SOURCE / icon["svg"]).resolve()
        if not source.is_relative_to(SOURCE.resolve()) or source.suffix != ".svg":
            raise ValueError("Unexpected SVG source: " + str(source))
        svg = source.read_bytes()
        document = ET.fromstring(svg)
        if document.tag != "{http://www.w3.org/2000/svg}svg" or document.attrib.get("viewBox") != "0 0 256 256":
            raise ValueError("Unexpected SVG dimensions: " + stock_id)
        if any(node.tag.rsplit("}", 1)[-1] in {"image", "text", "script", "foreignObject"} for node in document.iter()):
            raise ValueError("Film artwork must use outlined vector shapes: " + stock_id)
        folder = ASSETS / (asset_name + ".imageset")
        contents = {
            "images": [{"filename": stock_id + ".svg", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1},
            "properties": {
                "preserves-vector-representation": True,
                "template-rendering-intent": "original",
            },
        }
        result[folder / (stock_id + ".svg")] = svg
        result[folder / "Contents.json"] = (json.dumps(contents, indent=2, sort_keys=True) + "\n").encode()

    expected_folders = {file.parent for file in result}
    unexpected = set(ASSETS.glob("film_*.imageset")) - expected_folders
    if unexpected:
        raise ValueError("Unexpected film assets were preserved; review them manually: " + ", ".join(path.name for path in sorted(unexpected)))
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Check all SVGs/configuration without writing files")
    args = parser.parse_args()
    try:
        expected = inventory()
        changes = [file for file, data in expected.items() if not file.is_file() or file.read_bytes() != data]
        for folder in {file.parent for file in expected}:
            extras = set(folder.iterdir()) - set(expected) if folder.is_dir() else set()
            if extras:
                raise ValueError("Unexpected files were preserved in " + folder.name + ": " + ", ".join(path.name for path in sorted(extras)))
        if args.check and changes:
            print("Film SVG assets are stale; run python3 Tools/sync-film-icons.py", file=sys.stderr)
            for file in changes:
                print("  " + str(file.relative_to(PROJECT)), file=sys.stderr)
            return 1
        if not args.check:
            for file in changes:
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_bytes(expected[file])
        print(f"Film SVG assets {'verified' if args.check else 'synced'}: {len(expected) // 2} catalog presets, original color, preserved vectors")
        return 0
    except (OSError, ValueError, KeyError, ET.ParseError) as error:
        print("Film icon sync failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
