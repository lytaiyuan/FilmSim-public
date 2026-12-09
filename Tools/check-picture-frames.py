#!/usr/bin/env python3
"""Check the pure picture-frame model against Docs/Frame-Implementation-Plan.md.

The gate compiles the production model sources plus the macOS headless
regression in an isolated temporary directory (no app, Metal, Photos, network
or fixtures) and exercises the documented geometry, the 180-scenario layout
grid, the text resolver, signature placements and the MobileEdit compatibility
and copy/wire contracts. Text measurement uses the regression's deterministic
stub instead of Core Text.

Deliberate source mutations must fail before the unmodified production sources
can be reported:
  1. 08 Vermilion Seal extraRight removed (documented 792 px asymmetry lost)
  2. the bottom inset formula replaced by the top inset
  3. an unknown preset silently falling back to 01
  4. hidden text treated as inherited template text
  5. the 64-hex signature digest length guard removed
  6. inherited template default text dropped

Mutations are string replacements applied to temporary copies; the repository
is never modified. The JSON report carries the scope, coverage, every check
result, the production failures and the negative-control evidence.

Usage: python3 Tools/check-picture-frames.py [--output PATH]
Exit status 1 reports a failing production requirement or a negative control
that did not fail.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile


PRODUCTION_SOURCES = [
    "FilmSim/Model/MobileFrameSettings.swift",
    "FilmSim/Model/MobileFrameCatalog.swift",
    "FilmSim/Model/MobileFrameCataloguePreview.swift",
    "FilmSim/Model/MobileSeal.swift",
    "FilmSim/Model/MobileFrameLayout.swift",
    "FilmSim/Model/MobileFrameText.swift",
    "FilmSim/Model/MobileEdit.swift",
    "FilmSim/Rendering/MobileFrameFontRegistry.swift",
    "FilmSim/Rendering/MobileFrameTypography.swift",
    "FilmSim/Rendering/MobileFramePlanBuilder.swift",
    "FilmSimTests/MobileFrameRegression.swift",
]

COVERAGE = [
    "20 stable preset IDs, unique numbers 1...20 and four groups of five",
    "documented rail/treatment/r/s/t/b/backing table for all 20 presets (01/04/08/11/20 spot-checked)",
    "design mockup text defaults on every text-bearing frame: 04 3 / 25 + FilmSim, 08 seal 影 + FilmSim 2026, 12 01 / series / FilmSim / 2026, 16 FS – A / 01, 20 plaque; title placeholder 照片标题",
    "6000x4000 preset 01 reference: 912/876/912/1098 insets, 7824x5974 canvas, first/last photo pixel, disabled identity",
    "08 extraRight contributes 792 px at 6000 wide and stays symmetric for every other preset",
    "limit 4096 gives inner 3141x2094 and framed 4095x3128; 3142x2095 exceeds; 2048/1080 solve monotonically and downward-correct",
    "180 scenarios: 20 presets x 3 aspects x 60/100/160 margins in bounds, integral, continuous and mat-contained",
    "tiny 32x21 and 9:16 / 16:9 / 65:24 / odd-pixel photos keep photo >= 1 px inside a larger canvas",
    "text resolver placements inside the canvas; signature never enters the photo",
    "inherit/custom/hidden/empty-custom semantics, generic-caption default and reset",
    "seal wording shared across frame presets, explicit reset and legacy per-preset migration",
    "generic caption alone bottom-anchored (band grows only for the tight 15 card) and caption+signature stacked below the photo with the signature below the caption",
    "over-long title warns without truncating extended grapheme clusters",
    "08 vertical glyph order, Latin grouping and 1-4 grapheme seal text",
    "12 index number keeps 001 as a string; 16 barcode seed follows the archive ID",
    "signature defaults, system face with adjustable weight, 4-18 / 10-100 / -100...100 clamping, 64 lowercase hex digest and visible bounds",
    "04 right caption slot author replacement/restore/ownLine; 11 acrylic interior; 15 bottom signature band; 20 plaque relation",
    "missing PNG signature keeps settings and reports 签名文件不可用 without a placement",
    "automatic signature ink from mount luminance plus literal colours",
    "legacy JSON without pictureFrame, isolated damaged pictureFrame, unknown preset preserved with nil plan",
    "60...160 step-5 margin clamping and per-preset memory",
    "copy selection independence: frameStyle/frameText/signature; text-only never enables a frame",
    "engine wire payload byte-identical with and without a stored pictureFrame; withoutPictureFrame clears only the mount",
]

MUTATIONS = [
    {
        "name": "negative-extra-right",
        "source": "FilmSim/Model/MobileFrameCatalog.swift",
        "anchor": "    var extraRightDesign: Int { painting == .seal ? 132 : 0 }",
        "replacement": "    var extraRightDesign: Int { painting == .seal ? 0 : 0 }",
        "expectedCheck": "geometry-08-extra-right",
        "intent": "08 loses the documented 132 design-unit right column (792 px at 6000 wide)",
    },
    {
        "name": "negative-bottom-formula",
        "source": "FilmSim/Model/MobileFrameLayout.swift",
        "anchor": "        let bottom = Int(((design.rail + design.foot + design.extraBottom) * u).rounded())",
        "replacement": "        let bottom = Int((design.head * u).rounded())",
        "expectedCheck": "geometry-01-reference",
        "intent": "bottom inset silently becomes the top inset; the 7824x5974 reference must break",
    },
    {
        "name": "negative-unknown-preset-fallback",
        "source": "FilmSim/Model/MobileFrameCatalog.swift",
        "anchor": "all.first { $0.id == id }",
        "replacement": "all.first { $0.id == id } ?? all[0]",
        "expectedCheck": "compat-unknown-preset",
        "intent": "unknown preset IDs silently resolve to 01 museumBlack",
    },
    {
        "name": "negative-hidden-as-inherit",
        "source": "FilmSim/Model/MobileFrameText.swift",
        "anchor": '''            case .hidden:
                content.hidden.insert(field)
                text = ""''',
        "replacement": '''            case .hidden:
                text = preset.templateDefaultTexts[field] ?? ""''',
        "expectedCheck": "text-modes",
        "intent": "hidden text draws the template default instead of nothing",
    },
    {
        "name": "negative-skip-png-digest-length",
        "source": "FilmSim/Model/MobileFrameSettings.swift",
        "anchor": "guard value.count == 64 else { return false }",
        "replacement": "guard true else { return false }",
        "expectedCheck": "signature-png-digest-bounds",
        "intent": "the 64-character lowercase-hex digest guard is removed",
    },
    {
        "name": "negative-inherit-dropped",
        "source": "FilmSim/Model/MobileFrameText.swift",
        "anchor": '''            case .inherit:
                text = preset.templateDefaultTexts[field] ?? ""''',
        "replacement": '''            case .inherit:
                text = ""''',
        "expectedCheck": "catalog-template-defaults",
        "intent": "inherited design-mockup template defaults disappear",
    },
]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def swift_command(root, sources, executable):
    return [
        "xcrun", "swiftc", "-swift-version", "5",
        "-D", "MOBILE_FRAME_REGRESSION",
        "-parse-as-library",
        "-target", "arm64-apple-macos15.0",
        "-warnings-as-errors", "-strict-concurrency=complete",
        "-module-cache-path", str(root / "ModuleCache"),
        *map(str, sources),
        "-o", str(executable),
    ]


def load_report(path):
    try:
        return json.loads(path.read_text())
    except (OSError, json.JSONDecodeError):
        return None


def run_case(root, name, production_sources, regression, expected_check):
    executable = root / name
    command = swift_command(root, [*production_sources, regression], executable)
    compiled = subprocess.run(command, capture_output=True, text=True)
    if compiled.returncode != 0:
        return {
            "name": name,
            "compiled": False,
            "exitCode": None,
            "failedChecks": [],
            "matchedExpectedCheck": False,
            "compileStderrTail": compiled.stderr[-4000:],
            "stdoutTail": "",
            "stderrTail": "",
            "report": None,
        }
    report_path = root / f"{name}.json"
    outcome = subprocess.run([str(executable), "--output", str(report_path)],
                             capture_output=True, text=True)
    report = load_report(report_path)
    failed = []
    if report:
        for item in report.get("failedChecks", []):
            failed.append({"name": item.get("name", ""), "message": item.get("message", "")})
    matched = any(item["name"] == expected_check for item in failed) if expected_check else False
    return {
        "name": name,
        "compiled": True,
        "exitCode": outcome.returncode,
        "failedChecks": failed,
        "failedCheckNames": [item["name"] for item in failed],
        "matchedExpectedCheck": matched,
        "stdoutTail": outcome.stdout[-6000:],
        "stderrTail": outcome.stderr[-4000:],
        "report": report,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1]
    source_paths = {relative: project / relative for relative in PRODUCTION_SOURCES}
    missing = [relative for relative, path in source_paths.items() if not path.exists()]
    if missing:
        raise SystemExit("Missing picture-frame gate sources: " + ", ".join(missing))
    regression = source_paths["FilmSimTests/MobileFrameRegression.swift"]

    with tempfile.TemporaryDirectory(prefix="FilmSimPictureFramesCheck-") as directory:
        root = Path(directory)
        production = run_case(root, "production", [source_paths[r] for r in PRODUCTION_SOURCES[:-1]],
                              regression, None)
        results = [{
            "name": "production",
            "compiled": production["compiled"],
            "exitCode": production["exitCode"],
            "expectedOutcome": "all requirement checks pass",
            "passed": production["compiled"] and production["exitCode"] == 0,
            "failedChecks": production["failedChecks"],
            "stdoutTail": production["stdoutTail"],
            "stderrTail": production["stderrTail"],
        }]

        control_results = []
        for mutation in MUTATIONS:
            relative = mutation["source"]
            original_path = project / relative
            original = original_path.read_text()
            occurrences = original.count(mutation["anchor"])
            if occurrences != 1:
                raise SystemExit(
                    f"Mutation anchor for {mutation['name']} appears {occurrences} times in {relative}; "
                    "update Tools/check-picture-frames.py")
            mutated_path = root / f"{Path(relative).stem}-{mutation['name']}.swift"
            mutated_path.write_text(original.replace(mutation["anchor"], mutation["replacement"]))
            sources = [mutated_path if path == original_path else path
                       for path in [source_paths[r] for r in PRODUCTION_SOURCES[:-1]]]
            case = run_case(root, mutation["name"], sources, regression,
                            mutation["expectedCheck"])
            failed_as_expected = (
                case["compiled"]
                and case["exitCode"] not in (None, 0)
                and case["matchedExpectedCheck"]
            )
            control_results.append({
                "name": mutation["name"],
                "source": relative,
                "intent": mutation["intent"],
                "expectedFailingCheck": mutation["expectedCheck"],
                "compiled": case["compiled"],
                "exitCode": case["exitCode"],
                "matchedExpectedCheck": case["matchedExpectedCheck"],
                "failedCheckNames": case.get("failedCheckNames", []),
                "failedAsExpected": failed_as_expected,
                "stdoutTail": case["stdoutTail"],
                "stderrTail": case["stderrTail"],
            })
            status = "PASS" if failed_as_expected else "FAIL"
            marker = "failed as expected" if failed_as_expected else "did NOT fail as expected"
            print(f"{status} negative control {mutation['name']}: {marker} "
                  f"(expected failing check {mutation['expectedCheck']})")
            if not failed_as_expected:
                print(case["stdoutTail"])
                if case["stderrTail"]:
                    print(case["stderrTail"])

        for item in control_results:
            if item["failedAsExpected"] and item["failedCheckNames"]:
                print(f"  {item['name']} -> {', '.join(item['failedCheckNames'])}")

        production_ok = production["compiled"] and production["exitCode"] == 0
        if production_ok:
            print("PASS production picture-frame model gate")
        else:
            print("FAIL production picture-frame model gate:")
            if not production["compiled"]:
                print(production.get("compileStderrTail", ""))
            else:
                for item in production["failedChecks"]:
                    print(f"  FAILED {item['name']}: {item['message']}")
                summary = None
                if production.get("report"):
                    summary = production["report"].get("summary")
                print(f"  summary: {json.dumps(summary, ensure_ascii=False)}")

        negative_ok = all(item["failedAsExpected"] for item in control_results)
        overall = production_ok and negative_ok
        report = {
            "scope": ("pure picture-frame model compiled headlessly on macOS: catalog, design/pixel "
                      "geometry, long-edge solving, deterministic-stub text resolver, signature "
                      "placement and MobileEdit compatibility/copy/wire; no rendering, Metal, "
                      "device, Photos, network or fixture claim"),
            "results": [
                {
                    "case": "production",
                    "exitCode": production["exitCode"],
                    "passed": production_ok,
                    "failedChecks": production["failedChecks"],
                },
                *[{
                    "case": item["name"],
                    "source": item["source"],
                    "expectedFailingCheck": item["expectedFailingCheck"],
                    "exitCode": item["exitCode"],
                    "failedAsExpected": item["failedAsExpected"],
                    "matchedExpectedCheck": item["matchedExpectedCheck"],
                } for item in control_results],
            ],
            "coverage": COVERAGE,
            "dependencies": {
                relative: digest(project / relative) for relative in PRODUCTION_SOURCES
            },
            "negativeControls": control_results,
            "production": results[0],
            "summary": {
                "negativeControls": len(control_results),
                "negativeControlsFailedAsExpected": sum(
                    1 for item in control_results if item["failedAsExpected"]),
                "productionPassed": production_ok,
                "passed": overall,
            },
            "limitations": [
                "Core Text measurement and drawing are replaced by the regression's deterministic per-grapheme stub; glyph shapes, font fallback and actual drawing are not claimed.",
                "No rendering, pixel, Metal, thumbnail, export or device behaviour is claimed by this gate.",
                "The 20 visual treatments are only checked through catalog identity and layout, not through raster output.",
                "20 plaque-below-signature expectation is checked from the current resolver output; a mismatch is reported, not repaired, because the production sources must not be edited by this gate.",
            ],
        }
        if args.output:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        if not overall:
            raise SystemExit(1)
        print("PASS picture-frame model gate: negative controls failed and production passed")


if __name__ == "__main__":
    main()
