# Windows portable environment

Three scripts build a Frappe bench inside a WSL 2 distro (Ubuntu 26.04), export it as one virtual disk, and
bring it back on another Windows machine. Full guide: the docs site, *Getting started / Windows*.

| Script | Run it | What it does |
| --- | --- | --- |
| `1-build.bat` | on the build machine, as Administrator | creates the distro, runs `install.sh` unattended, exports `distro\ext4.vhdx` and its SHA256 |
| `2-restore.bat` | on each other machine, as Administrator | checks the checksum, registers the disk in place, rotates the passwords, links custom apps, migrates |
| `3-start.bat` | any time | menu: start, stop, status, shell, backup, relink custom apps |

Settings: `config\settings.env`. Custom apps: `custom-apps\README.md`. Logs go to `logs\`, backups to `backups\`.

Tests: `bash windows/tests/test-windows.sh` checks the files, line endings and settings keys (CI runs it on Windows).
The build itself is not tested automatically.
