#!/usr/bin/env python3
"""Check the full-resolution export fallback in isolation.

The production policy must stop a full-resolution render at one minute or on a
file-backed plane allocation failure and retry at 4096, while an explicit 4096
selection or a user cancellation is never converted into a retry. A deliberate
mutation makes the full-resolution guard unconditional; that build must fail the
explicit-4096 assertion before the production policy is accepted.
"""
import argparse
import subprocess
import tempfile
from pathlib import Path


def compile_and_run(project: Path, root: Path, policy: Path, regression: Path) -> subprocess.CompletedProcess:
    binary = root / "check"
    command = [
        "xcrun", "swiftc", "-swift-version", "5",
        "-D", "MOBILE_EXPORT_FALLBACK_REGRESSION",
        "-parse-as-library",
        "-module-cache-path", "/tmp/filmsim-export-fallback-module-cache",
        "-strict-concurrency=complete", "-warnings-as-errors",
        str(policy), str(regression), "-o", str(binary),
    ]
    built = subprocess.run(command, text=True, capture_output=True)
    if built.returncode:
        return built
    return subprocess.run([str(binary)], text=True, capture_output=True)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1]
    policy = project / "FilmSim/Model/MobileExportFallback.swift"
    regression = project / "FilmSimTests/MobileExportFallbackRegression.swift"
    source = policy.read_text()
    anchor = "        guard isFullResolution(longEdge) else { return false }\n"
    assert source.count(anchor) == 1, "fallback full-resolution mutation anchor changed"
    with tempfile.TemporaryDirectory(prefix="FilmSimExportFallbackCheck-") as directory:
        root = Path(directory)
        production = compile_and_run(project, root, policy, regression)
        if production.returncode:
            print("FAIL production fallback: " + (production.stdout + production.stderr).strip())
            return 1
        mutated = root / "MobileExportFallback.swift"
        mutated.write_text(source.replace(anchor, "        // mutated: retry every selection\n"))
        negative = compile_and_run(project, root, mutated, regression)
        if negative.returncode == 0:
            print("FAIL negative control: unconditional retry passed the explicit-4096 assertion")
            return 1
        if "explicit 4096" not in (negative.stdout + negative.stderr):
            print("FAIL negative control failed for the wrong reason: " + (negative.stdout + negative.stderr).strip())
            return 1
        print(production.stdout.strip())
        print("PASS export fallback gate: full-resolution deadline/allocation retries at 4096; explicit sizes and cancellation excluded")
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
