# Windows portable environment

Three scripts build Frappe benches inside a WSL 2 distro (Ubuntu 26.04): one bench per version (v15 and v16 by
default) in the same distro. The build exports the distro as one virtual disk, and the restore brings it back on
another Windows machine. Full guide: the docs site, *Getting started / Windows*.

| Script | Run it | What it does |
| --- | --- | --- |
| `1-build.bat` | on the build machine, as Administrator | creates the distro, builds each version's bench with `install.sh`, exports `distro\ext4.vhdx` and its SHA256 |
| `2-restore.bat` | on each other machine, as Administrator | checks the checksum, registers the disk in place, rotates the passwords, syncs every app list |
| `3-start.bat` | any time | menu: start and stop a bench, status, shell, backup, and the apps (list, add, remove, sync, git, VS Code) |

Settings: `config\settings.env`. App lists, one per version: `apps\v16.txt` and `apps\v15.txt`, edited by the
menu (see `apps\README.md`). Logs go to `logs\`, backups to `backups\`.

Tests: `bash windows/tests/test-windows.sh` checks the files, line endings, settings keys and app lists (CI runs it
on Windows). The build itself is not tested automatically.
