#!/usr/bin/env python3
"""Check the launch-time UI-family resolution.

The app resolves one of three layout families once per launch, before any
screen is built: ordinary iPhone, hinged Duo, or iPad. This gate compiles the
Foundation-only resolver with a small Swift main and exercises the device-model
and debug-override decisions, including that an explicit override wins on any
device and that an unknown override falls back to the model.

It also checks the source-level family -> policy-preset mapping. A typo such
as `case .ipad: .phone` still compiles, so the five policy properties and the
three editor-pane providers are pinned here.

Usage: python3 Tools/check-layout-families.py [--root DIR]
Exit status 1 reports the failing expectation.
"""
import argparse
import subprocess
import tempfile
from pathlib import Path

MAIN = r"""
import Foundation

func expect(_ actual: MobileLayoutFamily, _ expected: MobileLayoutFamily, _ what: String) {
    guard actual == expected else {
        FileHandle.standardError.write(Data("FAIL \(what): expected \(expected.rawValue), got \(actual.rawValue)\n".utf8))
        exit(1)
    }
}

// Device models resolve without any override.
expect(MobileLayoutResolver.resolve(modelIdentifier: "iPhone19,4"), .duo, "hinged Duo model")
expect(MobileLayoutResolver.resolve(modelIdentifier: "iPhone17,1"), .phone, "ordinary iPhone")
expect(MobileLayoutResolver.resolve(modelIdentifier: "iPad16,3"), .ipad, "iPad Pro")
expect(MobileLayoutResolver.resolve(modelIdentifier: "iPad13,18"), .ipad, "iPad Air")
expect(MobileLayoutResolver.resolve(modelIdentifier: ""), .phone, "unknown model")

// --filmsim-layout wins on any device, for each family.
func launch(_ arguments: [String], _ model: String) -> MobileLayoutFamily {
    MobileLayoutResolver.current(arguments: ["FilmSim"] + arguments,
                                environment: ["SIMULATOR_MODEL_IDENTIFIER": model])
}
expect(launch(["--filmsim-layout", "ipad"], "iPhone17,1"), .ipad, "iPad override on iPhone")
expect(launch(["--filmsim-layout", "phone"], "iPhone19,4"), .phone, "phone override on Duo")
expect(launch(["--filmsim-layout", "duo"], "iPad16,3"), .duo, "Duo override on iPad")

// Without a valid override the device model decides; an unknown or truncated
// override must not select a family.
expect(launch([], "iPad16,3"), .ipad, "iPad via Simulator model")
expect(launch(["--filmsim-layout", "watch"], "iPad16,3"), .ipad, "unknown override falls back")
expect(launch(["--filmsim-layout"], "iPhone19,4"), .duo, "truncated override falls back")

print("PASS layout families resolve phone / duo / ipad from the model and override")
"""

POLICY_FILE = Path("FilmSim/Views/MobileLayoutPolicies.swift")
FAMILY_POLICIES = ("phone", "duo", "ipad")
PANE_PROVIDERS = (("singleColumn", "PhoneEditorPanes"),
                  ("tablet", "IPadEditorPanes"),
                  ("foldPanes", "DuoEditorPanes"))


def check_policy_mapping(root: Path) -> list[str]:
    """Pin the family -> preset and pane -> implementation switches."""
    path = root / POLICY_FILE
    if not path.is_file():
        return [f"missing policy source: {POLICY_FILE}"]
    text = path.read_text()
    problems: list[str] = []
    for family in FAMILY_POLICIES:
        needle = f"case .{family}: .{family}"
        count = text.count(needle)
        if count != 5:
            problems.append(f"{POLICY_FILE}: expected 5 '{needle}' mappings, found {count}")
    for pane, provider in PANE_PROVIDERS:
        needle = f"case .{pane}: {provider}()"
        if text.count(needle) != 1:
            problems.append(f"{POLICY_FILE}: expected one '{needle}' mapping")
    return problems


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    root = args.root.resolve()
    source = root / "FilmSim/Views/MobileLayoutFamily.swift"
    if not source.is_file():
        print(f"FAIL missing resolver source: {source}")
        return 1
    with tempfile.TemporaryDirectory(prefix="filmsim-layout-families-") as folder:
        scratch = Path(folder)
        (scratch / "main.swift").write_text(MAIN)
        executable = scratch / "layout-families"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-warnings-as-errors",
                        str(source), str(scratch / "main.swift"), "-o", str(executable)],
                       check=True, cwd=root)
        subprocess.run([str(executable)], check=True, cwd=root)
    problems = check_policy_mapping(root)
    if problems:
        print("\n".join(problems))
        return 1
    print("PASS family policies and editor pane providers map one-to-one")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
