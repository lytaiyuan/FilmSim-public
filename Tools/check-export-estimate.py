#!/usr/bin/env python3
"""Check the export-duration policy in isolation.

The production policy must lower the default for a compact 48/60 MP full
resolution export, keep a performance device's 48 MP full resolution, lower a
12 GB device's 102 MP full resolution, and stay under a minute at 4096. A
deliberate mutation makes the compact device look fast enough to keep full
resolution; that build must fail the 48 MP assertion before production passes.
The gate checks arithmetic and copy only: it decodes no pixels and measures no
device.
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
    policy = project / "FilmSim/Model/MobileExportEstimate.swift"
    regression = project / "FilmSimTests/MobileExportEstimateRegression.swift"
    source = policy.read_text()
    anchor = "static let compactSecondsPerMegapixel = 2.0"
    assert source.count(anchor) == 1, "compact duration mutation anchor changed"
    sheet = (project / "FilmSim/Views/WorkflowSheets.swift").read_text()
    assert "仍要完整分辨率" not in sheet, "the removed full-resolution override reappeared"
    assert "confirmationDialog" not in sheet, "the export sheet reintroduced a confirmation override"
    assert "if !lowersFullResolution" in sheet, "the full-resolution picker is no longer conditional"
    assert "已停用" in sheet, "the disabled full-resolution warning is missing"
    with tempfile.TemporaryDirectory(prefix="FilmSimExportEstimateCheck-") as directory:
        root = Path(directory)
        fast_compact = root / "MobileExportEstimate-CompactLooksFast.swift"
        fast_compact.write_text(source.replace(anchor, "static let compactSecondsPerMegapixel = 0.5"))
        cases = [
            ("negative_compact_looks_fast", fast_compact,
             "4GB 48MP full resolution should exceed one minute"),
            ("production", policy, None),
        ]
        results = []
        for name, implementation, expected_failure in cases:
            executable = root / name
            command = ["xcrun", "swiftc", "-swift-version", "5",
                       "-D", "MOBILE_EXPORT_ESTIMATE_REGRESSION", "-parse-as-library",
                       "-target", "arm64-apple-macos15.0", "-warnings-as-errors",
                       "-strict-concurrency=complete", "-module-cache-path", str(root / "ModuleCache"),
                       str(implementation), str(regression), "-o", str(executable)]
            subprocess.run(command, check=True)
            outcome = subprocess.run([str(executable)], capture_output=True, text=True)
            print(outcome.stdout, end="")
            if outcome.stderr:
                print(outcome.stderr, end="")
            expected = (outcome.returncode != 0 and expected_failure in outcome.stdout) if expected_failure \
                else outcome.returncode == 0
            results.append({"name": name, "exitCode": outcome.returncode,
                            "expectedOutcome": expected, "stdout": outcome.stdout,
                            "stderr": outcome.stderr})
            if not expected:
                raise SystemExit(f"{name} did not produce the required "
                                 f"{'failure' if expected_failure else 'success'}")
        report = {
            "scope": "production MobileExportDurationPolicy arithmetic and copy, plus the sheet's hard full-resolution policy; no decode, render, device or timing measurement claim",
            "hardPolicy": {"fullResolutionOptionRemoved": True, "overrideRemoved": True},
            "cases": results,
            "passed": all(case["expectedOutcome"] for case in results),
        }
        if args.output:
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print("PASS export estimate gate: compact devices lower the default; production keeps 4096 under a minute")


if __name__ == "__main__":
    main()
