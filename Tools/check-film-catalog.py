#!/usr/bin/env python3
"""Run the Foundation-only catalog, library-guide and artwork identity gate."""
from pathlib import Path
import subprocess
import tempfile

project = Path(__file__).resolve().parents[1]
repo = project
with tempfile.TemporaryDirectory(prefix="filmsim-film-catalog-") as temporary:
    output = Path(temporary)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-D", "FILM_CATALOG_REGRESSION",
        "-parse-as-library", "-warnings-as-errors", "-module-cache-path", str(output / "cache"),
        str(project / "FilmSim/Model/MobileEdit.swift"),
        str(project / "FilmSim/Model/MobileFrameSettings.swift"),
        str(project / "FilmSim/Model/MobileFrameCatalog.swift"),
        str(project / "FilmSim/Model/MobileFilmCatalog.swift"),
        str(project / "FilmSim/Model/MobileFilmIntroduction.swift"),
        str(project / "FilmSimTests/MobileFilmCatalogRegression.swift"),
        "-o", str(output / "catalog-check"),
    ], check=True)
    subprocess.run([
        str(output / "catalog-check"),
        str(repo / "Resources/StockCatalog.json"),
        str(repo / "Design/film-icons/manifest.json"),
    ], check=True)
