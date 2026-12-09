#!/usr/bin/env python3
"""Check that functionality code is shared and only UI layout is split.

Ordinary-iPhone work must not depend on anything hinge-shaped: no reserved
regions, no occlusion regions, no system toolbar availability. The Duo keeps
those in `FilmSim/Views/Duo/`; the phone presets and phone-only views live in
`FilmSim/Views/Phone/`; the iPad scheme, which began as a copy of the phone
scheme, lives in `FilmSim/Views/iPad/`. Shared screens receive concrete layout
policies and must not read the device family themselves.

The feature layers (`Camera/`, `Model/`, `Rendering/`, `Storage/`,
`Export/`) are device-agnostic by contract: they may not name a layout family,
a hinge, a reserved region or a size class. Only the app root resolves the
family and injects policies.

Usage: python3 Tools/check-layout-boundary.py [--root DIR]
Exit status 1 lists every violation.
"""
import argparse
import sys
from pathlib import Path

VIEWS = Path("FilmSim/Views")
FEATURE_DIRS = ("Camera", "Model", "Rendering", "Storage", "Export")
DUO_DIR = VIEWS / "Duo"
PHONE_DIR = VIEWS / "Phone"
IPAD_DIR = VIEWS / "iPad"
ROOT_FILES = {
    VIEWS / "MobileLayoutFamily.swift",
    VIEWS / "MobileLayoutPolicies.swift",
    VIEWS / "MobileCameraOrientation.swift",
    Path("FilmSim/FilmSimApp.swift"),
}

# System APIs that only a family-specific UI implementation may touch.
DUO_APIS = (
    "reservedRegions",
    "UIHingeInteraction",
    "toolbarVerticalEdge",
    "MobileOcclusionInsets",
    "DuoInterfaceOrientationAnchor",
)

# Family-owned view types. A scheme may not name another scheme's types:
# that is what keeps the three layouts independently editable.
PHONE_TYPES = ("PhoneEditorPanes", "PhoneOrientationPolicyProbe")
DUO_TYPES = ("DuoEditorPanes", "DuoPhotoGrid", "DuoLibraryToolbar", "DuoInterfaceOrientationAnchor")
IPAD_TYPES = ("IPadEditorPanes", "IPadOrientationPolicyProbe")

# The editor's pane implementation is selected by the policy mapping. Shared
# screens must read `EditorLayoutPolicy.panesProvider`, never a concrete
# family pane type.
EDITOR_PANE_TYPES = ("PhoneEditorPanes", "IPadEditorPanes", "DuoEditorPanes")

# These names identify the split itself. Feature code may not know them.
FAMILY_NAMES = ("MobileLayoutFamily", "mobileLayoutFamily", "layoutFamily", "MobileLayoutResolver")

# Shared screens receive policy values; they must not query the system or the
# family directly. `MobileCameraOrientation` is the root composition point and
# is therefore in ROOT_FILES, not here.
SHARED_SCREENS = (
    "PhotoLibraryView.swift",
    "PhotoEditorView.swift",
    "MobileCameraView.swift",
    "MobileRootView.swift",
    "MobilePhotoGrid.swift",
    "ImportControls.swift",
    "MobileSystemNavigation.swift",
)
# `toolbarVerticalEdge` is read by the Duo-only diagnostic probe, which is
# itself guarded by `mobileNavigationLayout`; it is not a screen query.
FORBIDDEN_IN_SHARED = FAMILY_NAMES + (
    "reservedRegions", "UIHingeInteraction", "MobileOcclusionInsets",
    "DuoInterfaceOrientationAnchor",
) + IPAD_TYPES + EDITOR_PANE_TYPES

# The feature layers must not reach into the view layer at all.
FORBIDDEN_IN_FEATURES = FAMILY_NAMES + (
    "reservedRegions",
    "UIHingeInteraction",
    "MobileOcclusionInsets",
    "horizontalSizeClass",
    "verticalSizeClass",
    "mobileUsesExpandedDisplay",
    "DuoEditorPanes",
    "DuoPhotoGrid",
    "DuoInterfaceOrientationAnchor",
    "PhoneEditorPanes",
    "PhoneOrientationPolicyProbe",
) + IPAD_TYPES


def check(root: Path) -> list[str]:
    views = root / VIEWS
    problems: list[str] = []
    if (views / "Phone").is_dir():
        for path in sorted((views / "Phone").rglob("*.swift")):
            text = path.read_text()
            for api in DUO_APIS + FAMILY_NAMES + ("usesExpandedDisplay", "mobileUsesExpandedDisplay") + IPAD_TYPES:
                if api in text:
                    problems.append(f"{path.relative_to(root)}: phone layout references {api}")
    if (views / "iPad").is_dir():
        for path in sorted((views / "iPad").rglob("*.swift")):
            text = path.read_text()
            for api in DUO_APIS + FAMILY_NAMES + ("usesExpandedDisplay", "mobileUsesExpandedDisplay") + PHONE_TYPES + DUO_TYPES:
                if api in text:
                    problems.append(f"{path.relative_to(root)}: iPad layout references {api}")
    for name in SHARED_SCREENS:
        path = views / name
        if not path.exists():
            continue
        text = path.read_text()
        for api in FORBIDDEN_IN_SHARED:
            if api in text:
                problems.append(f"{path.relative_to(root)}: shared screen queries {api}")
    for directory in FEATURE_DIRS:
        folder = root / "FilmSim" / directory
        if not folder.is_dir():
            continue
        for path in sorted(folder.rglob("*.swift")):
            text = path.read_text()
            for api in FORBIDDEN_IN_FEATURES:
                if api in text:
                    problems.append(f"{path.relative_to(root)}: feature code references {api}")
    # Family resolution belongs to the app root, not to a screen.
    root_files = {(root / path).resolve() for path in ROOT_FILES}
    for path in sorted((root / "FilmSim").rglob("*.swift")):
        if path.resolve() in root_files:
            continue
        text = path.read_text()
        for name in FAMILY_NAMES:
            if name in text:
                problems.append(f"{path.relative_to(root)}: layout family used outside the app root ({name})")
    # The three UI implementations stay independent.
    # A scheme may not reuse another family's policy preset either.
    scheme_checks = (
        ("Duo", PHONE_TYPES + IPAD_TYPES, FAMILY_NAMES + ("LayoutPolicy.phone", "LayoutPolicy.ipad")),
        ("Phone", DUO_TYPES + IPAD_TYPES, FAMILY_NAMES + ("LayoutPolicy.duo", "LayoutPolicy.ipad")),
        ("iPad", PHONE_TYPES + DUO_TYPES, FAMILY_NAMES + ("LayoutPolicy.phone", "LayoutPolicy.duo")),
    )
    for folder, cross_types, cross_presets in scheme_checks:
        if not (views / folder).is_dir():
            continue
        for path in sorted((views / folder).rglob("*.swift")):
            text = path.read_text()
            for other in cross_types + cross_presets:
                if other in text:
                    problems.append(f"{path.relative_to(root)}: {folder} layout references {other}")
    # Family-only helpers must stay in their family folder.
    family_helpers = (
        ("PhoneEditorPanes.swift", PHONE_DIR),
        ("PhoneOrientationPolicyProbe.swift", PHONE_DIR),
        ("MobileOcclusionInsets.swift", DUO_DIR),
        ("DuoPhotoGrid.swift", DUO_DIR),
        ("DuoEditorPanes.swift", DUO_DIR),
        ("DuoInterfaceOrientationAnchor.swift", DUO_DIR),
        ("IPadEditorPanes.swift", IPAD_DIR),
        ("IPadOrientationPolicyProbe.swift", IPAD_DIR),
    )
    for name, expected in family_helpers:
        for stray in sorted(views.rglob(name)):
            if stray.parent != root / expected:
                problems.append(f"{stray.relative_to(root)} must live under {expected}")
    return problems


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    problems = check(args.root.resolve())
    if problems:
        print("\n".join(problems), file=sys.stderr)
        print(f"FAIL {len(problems)} layout-boundary violations", file=sys.stderr)
        return 1
    print("PASS feature code is device-agnostic; only Phone/, Duo/ and iPad/ own layout")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
