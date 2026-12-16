---
title: "Changelog"
description: "What changed in Frappe Setup Scripts, newest first."
---

The full history is in the [commit log](https://github.com/BishoyGH/Frappe-Setup-Scripts/commits/main).
This page lists the changes that users need to know about.

## Unreleased

- **Colab/Kaggle notebook removed.** `notebook.sh` and `notebooks/frappe-dev.ipynb` are gone.
- **Windows: one app list per Frappe version.** `windows/custom-apps/` is gone. Apps are listed in
  `windows/apps/v15.txt` and `windows/apps/v16.txt`, and the `3-start.bat` menu adds, removes, syncs, pulls, commits,
  pushes and opens them in VS Code. The distro now holds a v15 and a v16 bench side by side. `CUSTOM_APPS` is removed from `settings.env`.
- **Windows portable environment** in `windows/`: `1-build.bat` builds a WSL 2 distro with Frappe and exports it,
  `2-restore.bat` registers it on another PC and rotates the passwords, `3-start.bat` is a menu for daily use.
- **Documentation site** in `site/` (Astro Starlight), published to GitHub Pages by `.github/workflows/docs.yml`.
- **CI for Windows** (`.github/workflows/ci-windows.yml`): file, line-ending, settings and shell checks on `windows-latest`.
- `.gitattributes` keeps CRLF line endings in `.bat`, `.ps1` and the Windows settings file, and LF in `.sh`.

The behaviour of the other Linux scripts is unchanged.
