---
title: "Getting started on Windows"
description: "Build a portable Frappe environment in WSL 2 with one bench per version, copy it to another PC, restore it and run it."
---

The Windows folder builds Frappe benches inside a WSL 2 distro (Ubuntu 26.04), exports the distro's virtual
disk, and restores it on other PCs. The day-to-day work (starting benches, adding apps, git, backups) is done
from one menu, `3-start.bat`. Settings are in `windows\config\settings.env`; app lists are in `windows\apps\`.

:::caution
The batch files were written without a Windows machine at hand: they have been checked by reading and by
the file tests, not by running them end to end. Run the build once on a test PC before you rely on it.
:::

## Requirements

- Windows 11 (or a recent Windows 10) with virtualisation enabled in the firmware.
- WSL 2. If it is missing, `1-build.bat` stops and tells you to run `wsl --install` in an Administrator
  PowerShell and reboot. The scripts never install WSL themselves.
- [VS Code](https://code.visualstudio.com/) with the Remote - WSL extension, if you want to edit apps in it.
  The menu opens VS Code for you; it needs the `code` command on PATH.
- Free disk: about 30 GB on the build machine per Frappe version, and room for `ext4.vhdx` (several GB) on
  each restore machine.
- Administrator rights for the build and the restore.

## Build (once, on the reference PC)

Run `windows\1-build.bat` as Administrator. It:

1. checks Administrator rights and WSL 2;
2. creates the distro named `DISTRO_NAME` from Ubuntu 26.04. If a distro with that name exists, it asks
   whether to rebuild it (you must type the name) or stop;
3. enables systemd, then builds one bench per version in `VERSIONS` (v15 and v16 by default). Each build runs
   `install.sh` unattended in development mode with that version's branch and built-in apps from settings;
4. syncs each version's app list (see [Apps](../../guides/custom-apps/));
5. warns about any app with changes that git does not have yet;
6. cleans download caches, stops the services and shuts the distro down;
7. copies the distro's `ext4.vhdx` to `windows\distro\ext4.vhdx` and writes its SHA256 checksum next to it.

The generated passwords are printed once on the console during step 3. They are not written to the logs.
Every step writes a timestamped log file to `windows\logs\`.

## Restore (on each other PC)

Copy the whole `windows` folder, including `distro\ext4.vhdx` and `distro\ext4.vhdx.sha256`, to the other
PC. Then run `windows\2-restore.bat` as Administrator. It:

1. checks Administrator rights, WSL 2 and the SHA256 of the image;
2. if a distro with the configured name is already registered, asks whether to keep it or replace it
   (replacing needs you to type the name);
3. registers the disk **in place** with `wsl --import-in-place`, so nothing is copied;
4. sets the default Linux user, the systemd setting and a sudo rule that lets that user start and stop the
   two services without a password, then restarts the distro;
5. asks for new passwords (MariaDB root, site Administrator, Linux user) through a hidden prompt, if
   `settings.env` leaves them empty, and changes them;
6. syncs every app list: it fetches the apps that are missing, installs them on their sites and runs `migrate`.
   A GitHub token for private repositories is asked for once, hidden, and never stored.

## Daily use: `3-start.bat`

Run `windows\3-start.bat`. It shows a menu. Everything you need is in it; you never run `bench` by hand.

| Option | What it does |
| --- | --- |
| 1 Start a bench | starts MariaDB and Redis, then the bench in its own window, and prints its address |
| 2 Stop a bench | stops that bench; when no bench is left running, stops the services and shuts the distro down |
| 3 Status | distro, services, and every version's bench |
| 4 Shell in a bench | a shell in the bench folder |
| 5 Backup a site | backs up the site (database and files) into `windows\backups\<version>-<timestamp>\` |
| 6 Apps | list, add, remove, sync, git work and VS Code for the apps (see [Apps](../../guides/custom-apps/)) |
| 7 Git identity | the name and email used for commits made from the menu |
| 8 Exit | |

Every option first checks that the distro exists, and tells you to run `2-restore.bat` if it does not.
Each bench serves its own address; the menu prints it when you start the bench, for example
`http://erp.localhost:8000` for v16 and the port of the v15 bench for v15.

Full option list and details: [Windows .bat files](../../reference/windows-bat/).
