#!/usr/bin/env python3
"""Check the RAW decode admission policy in isolation.

The production policy must admit a reduced 48 MP RAW decode (preview, cache
package and a 4096 px export) and a file-backed 48 MP full-resolution export
on a 4 GB device budget, while a 102 MP full export still needs the larger
3.28 GiB budget. A deliberate mutation restores the previous whole-frame
48 B/px estimate for the full-resolution branch; that build must fail the
48 MP full-export assertion before production is accepted.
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
    policy = project / "FilmSim/Rendering/MobileMemoryPolicy.swift"
    edit = project / "FilmSim/Model/MobileEdit.swift"
    frameSettings = project / "FilmSim/Model/MobileFrameSettings.swift"
    frameCatalog = project / "FilmSim/Model/MobileFrameCatalog.swift"
    regression = project / "FilmSimTests/MobileMemoryPolicyRegression.swift"
    source = policy.read_text()
    anchor = "decode = min(sourcePixels*48, sourcePixels*4 + pixels*16 + 64*1024*1024)"
    assert source.count(anchor) == 1, "file-backed full-export mutation anchor changed"
    with tempfile.TemporaryDirectory(prefix="FilmSimMemoryPolicyCheck-") as directory:
        root = Path(directory)
        whole_frame = root / "MobileMemoryPolicy-WholeFrame.swift"
        whole_frame.write_text(source.replace(anchor, "decode = sourcePixels*48"))
        cases = [
            ("negative_whole_frame", whole_frame,
             "48MP full-resolution export was refused on a 4GB device budget"),
            ("production", policy, None),
        ]
        results = []
        for name, implementation, expected_failure in cases:
            executable = root / name
            command = ["xcrun", "swiftc", "-swift-version", "5",
                       "-D", "MOBILE_MEMORY_POLICY_REGRESSION", "-parse-as-library",
                       "-target", "arm64-apple-macos15.0", "-warnings-as-errors",
                       "-strict-concurrency=complete", "-module-cache-path", str(root / "ModuleCache"),
                       str(edit), str(frameSettings), str(frameCatalog), str(implementation), str(regression), "-o", str(executable)]
            subprocess.run(command, check=True)
            outcome = subprocess.run([str(executable)], capture_output=True, text=True)
            print(outcome.stdout, end="")
            if outcome.stderr:
                print(outcome.stderr, end="")
            expected = (outcome.returncode != 0 and expected_failure in outcome.stdout) if expected_failure \
                else outcome.returncode == 0
            results.append({"name": name, "exitCode": outcome.returncode, "expectedOutcome": expected,
                            "stdout": outcome.stdout, "stderr": outcome.stderr})
            if not expected:
                raise SystemExit(f"{name} did not produce the required "
                                 f"{'failure' if expected_failure else 'success'}")
        report = {
            "scope": "production MobileMemoryPolicy arithmetic; no decode, render, device or memory measurement claim",
            "cases": results,
            "passed": all(case["expectedOutcome"] for case in results),
        }
        if args.output:
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        print("PASS memory policy gate: production admits scaled/file-backed 48MP RAW; whole-frame full-export regression fails")


if __name__ == "__main__":
    main()