---
title: "Getting started on Windows"
description: "Build a portable Frappe environment in WSL 2, copy it to another PC, restore it and start it."
---

The Windows folder builds a Frappe bench inside a WSL 2 distro (Ubuntu 26.04), exports the distro's virtual
disk, and restores it on other PCs. Three batch files do the work. Settings are in `windows\config\settings.env`.

:::caution
The batch files were written without a Windows machine at hand: they have been checked by reading and by
the file tests, not by running them end to end. Run the build once on a test PC before you rely on it.
:::

## Requirements

- Windows 11 (or a recent Windows 10) with virtualisation enabled in the firmware.
- WSL 2. If it is missing, `1-build.bat` stops and tells you to run `wsl --install` in an Administrator
  PowerShell and reboot. The scripts never install WSL themselves.
- Free disk: about 30 GB on the build machine, and room for `ext4.vhdx` (several GB) on each restore machine.
- Administrator rights for every script.

## Build (once, on the reference PC)

Double-click or run `windows\1-build.bat` as Administrator. It:

1. checks Administrator rights and WSL 2;
2. creates the distro named `DISTRO_NAME` from Ubuntu 26.04. If a distro with that name exists, it asks
   whether to rebuild it (you must type the name) or stop;
3. enables systemd and runs `install.sh` unattended for Frappe `FRAPPE_BRANCH` with the `APPS` from settings,
   in development mode;
4. links the custom apps (see [Custom apps](../../guides/custom-apps/));
5. cleans download caches, stops the services and shuts the distro down;
6. copies the distro's `ext4.vhdx` to `windows\distro\ext4.vhdx` and writes its SHA256 checksum next to it.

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
6. links the custom apps, installs them and runs `migrate`.

## Start, stop and use (any time)

Run `windows\3-start.bat`. It shows a menu:

| Option | What it does |
| --- | --- |
| 1 Start | starts MariaDB and Redis, starts bench in its own window, prints the address |
| 2 Stop | stops bench, then the services, then shuts the distro down |
| 3 Status | distro, services and bench |
| 4 Shell | opens a shell in the bench folder |
| 5 Backup | backs up the site into `windows\backups\<timestamp>\` |
| 6 Relink custom apps | clones or updates the custom apps and links them into the bench |
| 7 Exit | |

Every option first checks that the distro exists, and tells you to run `2-restore.bat` if it does not.
The site opens at `http://<SITE_NAME>:8000`.

Full option list and details: [Windows .bat files](../../reference/windows-bat/).
