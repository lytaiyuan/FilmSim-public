#!/usr/bin/env python3
"""Check the post-incident export pause, resume and diagnostics contract.

The 2026-12-05 high-resolution export incident produced two Metal command
buffer errors (`Impacting Interactivity`, `BackgroundExecutionNotPermitted`)
that bypassed both the size fallback and the error copy. The production
contract this gate covers is:

  * the foreground gate closes before the driver can refuse a submission, and
    adoption/release of an engine is ordered so a retired handle is never used;
  * a paused batch stays resumable and a resume never repeats a confirmed album
    save, while cancellation and real failures end the resume entry;
  * GPU command-buffer failures are never retried automatically and offer
    descending manual retry targets;
  * the diagnostics report keeps one task id across build, device, scene
    timeline, GPU submissions, actual render/output size and NSError identity.

A deliberate mutation makes the gate ignore the scene phase; that build must
fail the closed-gate assertion before the production gate is accepted.
"""
import argparse
import subprocess
import tempfile
from pathlib import Path

SOURCES = [
    "FilmSim/Model/MobileExportFallback.swift",
    "FilmSim/Model/MobileExportBatchState.swift",
    "FilmSim/Model/MobileExportPageState.swift",
    "FilmSim/Diagnostics/ExportMemoryMetrics.swift",
]
REGRESSION = "FilmSimTests/MobileExportInterruptionRegression.swift"


def compile_and_run(project: Path, root: Path, gate: Path, regression: Path) -> subprocess.CompletedProcess:
    binary = root / "check"
    command = [
        "xcrun", "swiftc", "-swift-version", "5",
        "-D", "MOBILE_EXPORT_INTERRUPTION_REGRESSION",
        "-parse-as-library",
        "-module-cache-path", "/tmp/filmsim-export-interruption-module-cache",
        "-strict-concurrency=complete", "-warnings-as-errors",
        *[str(project / source) for source in SOURCES],
        # The production gate, or a mutated copy of it, is the only gate.
        str(gate),
        str(regression), "-o", str(binary),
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
    gate = project / "FilmSim/Rendering/MobileGPUSubmissionGate.swift"
    regression = project / REGRESSION
    source = gate.read_text()
    anchor = "        foreground = next\n"
    assert source.count(anchor) == 1, "gate scene-phase mutation anchor changed"
    with tempfile.TemporaryDirectory(prefix="FilmSimExportInterruptionCheck-") as directory:
        root = Path(directory)
        production = compile_and_run(project, root, gate, regression)
        if production.returncode:
            print("FAIL production interruption gate: " + (production.stdout + production.stderr).strip())
            return 1
        mutated = root / "MobileGPUSubmissionGate.swift"
        mutated.write_text(source.replace(anchor, "        // mutated: ignore the scene phase\n"))
        negative = compile_and_run(project, root, mutated, regression)
        if negative.returncode == 0:
            print("FAIL negative control: a gate that ignores the scene phase passed the closed-gate assertion")
            return 1
        if "the gate stayed open after the scene left the foreground" not in (negative.stdout + negative.stderr):
            print("FAIL negative control failed for the wrong reason: " + (negative.stdout + negative.stderr).strip())
            return 1
        print(production.stdout.strip())
        print("PASS export interruption gate: foreground admission closes before commit, paused batches resume without duplicate saves, GPU failures stay manual, and the report keeps task/build/scene/GPU/error identity")
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
