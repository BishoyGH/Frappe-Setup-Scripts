---
title: "Windows .bat files"
description: "Reference for 1-build.bat, 2-restore.bat, 3-start.bat and their shared helpers in the windows folder."
---

The `windows` folder holds three batch files and the helpers they use. `1-build.bat` and `2-restore.bat` must be run as Administrator; `3-start.bat` does not need it itself.
Settings come from `windows\config\settings.env`
(see [Configuration](../../configuration/)).

| File | Purpose |
| --- | --- |
| `1-build.bat` | build the reference distro, export it to `distro\ext4.vhdx` |
| `2-restore.bat` | register that image on another PC, rotate passwords, link custom apps, migrate |
| `3-start.bat` | menu for daily use |
| `lib\common.bat` | admin and WSL checks, settings reader, logging, SHA256 |
| `lib\prompt-secret.ps1` | hidden password prompt; output goes straight into the distro |
| `lib\inside.sh` | the Linux side, called through `wsl`; idempotent |
| `tests\test-windows.sh` | checks the files, line endings and settings keys |

## 1-build.bat

1. Checks Administrator rights and WSL 2. If WSL is missing it stops and tells you to run `wsl --install` and reboot.
2. If a distro named `DISTRO_NAME` exists, asks: **R** rebuilds it (you then type the name to confirm) or **S** stops.
3. Installs `UBUNTU_WSL_NAME` as `DISTRO_NAME` with `wsl --install --name`, without launching it.
4. Enables systemd in `/etc/wsl.conf`, restarts the distro.
5. Runs `install.sh --yes` with an answers file made from settings: `MODE=development`, `FRAPPE_BRANCH`, `APPS`,
   bench name, site name, `FRAPPE_USER=LINUX_USER`. Generated passwords are printed on the console only.
6. Sets the default user, installs the service sudo rule, links the custom apps, runs migrate.
7. Stops services, clears download caches, terminates the distro.
8. Copies `ext4.vhdx` to `distro\ext4.vhdx` and writes its SHA256 to `distro\ext4.vhdx.sha256` and `logs\`.

## 2-restore.bat

1. Checks Administrator rights and WSL 2, that `distro\ext4.vhdx` exists, and that its SHA256 matches.
2. If the distro is registered: **K** keeps it, **R** replaces it (type the name to confirm).
3. `wsl --import-in-place` registers the disk without copying it.
4. Sets the default user and systemd, installs the sudo rule for `systemctl start|stop mariadb` and `redis-server`,
   restarts the distro and starts the services.
5. Rotates the MariaDB root, Administrator and Linux user passwords. Values come from `settings.env` when filled in,
   otherwise from a hidden prompt. They are piped to the distro, not written to disk or to the log.
6. Links and installs the custom apps and runs `migrate`.

## 3-start.bat

| Option | Action |
| --- | --- |
| 1 Start | `systemctl` start of MariaDB and Redis through the sudo rule, then bench in its own window |
| 2 Stop | `bench start` stopped, services stopped, distro terminated |
| 3 Status | services and bench state |
| 4 Shell | a shell in the bench folder, in a new window |
| 5 Backup | `bench backup --with-files` and copy into `backups\<timestamp>\` |
| 6 Relink custom apps | clone or fast-forward each custom app, link it into the bench, install it |
| 7 Exit | |

Every option checks that the distro exists first and tells you to run `2-restore.bat` if it does not.

## Logs

Every step writes `logs\<yyyymmdd-hhmmss>-<step>.log`. Passwords, encryption keys and site configuration are never written there.
