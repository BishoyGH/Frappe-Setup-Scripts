---
title: "Changelog"
description: "What changed in Frappe Setup Scripts, newest first."
---

The full history is in the [commit log](https://github.com/BishoyGH/Frappe-Setup-Scripts/commits/main).
This page lists the changes that users need to know about.

## Unreleased

- **Windows portable environment** in `windows/`: `1-build.bat` builds a WSL 2 distro with Frappe and exports it,
  `2-restore.bat` registers it on another PC and rotates the passwords, `3-start.bat` is a menu for daily use.
- **Documentation site** in `site/` (Astro Starlight), published to GitHub Pages by `.github/workflows/docs.yml`.
- **CI for Windows** (`.github/workflows/ci-windows.yml`): file, line-ending, settings and shell checks on `windows-latest`.
- `.gitattributes` keeps CRLF line endings in `.bat`, `.ps1` and the Windows settings file, and LF in `.sh`.

The Linux scripts' behaviour is unchanged.
