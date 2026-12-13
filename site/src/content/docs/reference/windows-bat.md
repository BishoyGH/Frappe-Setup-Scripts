---
title: "Windows .bat files"
description: "Reference for 1-build.bat, 2-restore.bat, 3-start.bat and the helpers behind them in the windows folder."
---

The `windows` folder holds three batch files and the helpers they use. `1-build.bat` and `2-restore.bat` must be
run as Administrator; `3-start.bat` does not need it. Settings come from `windows\config\settings.env`
(see [Configuration](../../configuration/)). App lists come from `windows\apps\<version>.txt`.

| File | Purpose |
| --- | --- |
| `1-build.bat` | build the distro and one bench per version, export it to `distro\ext4.vhdx` |
| `2-restore.bat` | register that image on another PC, rotate passwords, sync every app list |
| `3-start.bat` | menu for everything you do day to day |
| `lib\common.bat` | admin and WSL checks, settings reader, logging, SHA256 |
| `lib\prompt-secret.ps1` | hidden prompts for passwords and the GitHub token; output goes straight into the distro |
| `lib\inside.sh` | the Linux side, called through `wsl`; every command is idempotent |
| `apps\v15.txt`, `apps\v16.txt` | the app list of each version (edited by the menu) |
| `tests\test-windows.sh` | checks files, line endings, settings keys, app lists and the commands the batch files call |

## 1-build.bat

1. Checks Administrator rights and WSL 2. If WSL is missing it stops and tells you to run `wsl --install` and reboot.
2. If a distro named `DISTRO_NAME` exists, asks: **R** rebuilds it (you then type the name to confirm) or **S** stops.
3. Installs `UBUNTU_WSL_NAME` as `DISTRO_NAME` with `wsl --install --name`, without launching it.
4. Enables systemd in `/etc/wsl.conf` and restarts the distro.
5. For each version in `VERSIONS`, runs `inside.sh build`: `install.sh --yes` with an answers file made from
   settings (`MODE=development`, that version's `FRAPPE_BRANCH_*`, `APPS_*`, `BENCH_NAME_*`, `SITE_NAME_*`,
   `FRAPPE_USER=LINUX_USER`), then the service sudo rule, the default user and a sync of that version's app list.
   A bench that already exists is not rebuilt. Generated passwords are printed on the console only.
6. `inside.sh git-warn` lists app changes that git does not have yet.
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
6. Asks once, hidden, for an optional GitHub token and runs `inside.sh sync-all`: every version's app list is
   fetched, switched, installed and migrated.

## 3-start.bat

The menu. The first line of each option says what it does; the table lists the commands it runs.

| Option | Action |
| --- | --- |
| 1 Start a bench | asks the version; `services start` (MariaDB, Redis), then `bench start` in its own window. Prints the address |
| 2 Stop a bench | `bench-stop` for that version; when `bench-idle` says no bench runs, `services stop` and terminate the distro |
| 3 Status | `services status`, and for each version: bench state, address and folder |
| 4 Shell in a bench | asks the version; a login shell in the bench folder, in a new window |
| 5 Backup a site | asks the version; `git-warn`, then `backup` into `backups\<version>-<timestamp>\` |
| 6 Apps | submenu below |
| 7 Git identity | `git-identity`: name and email for commits made from the menu |
| 8 Exit | |

Apps submenu (6):

| Option | Action |
| --- | --- |
| 1 List | `list`: numbered apps with the site state and git state (branch, uncommitted files, unpushed commits) |
| 2 Add | `add-app` writes the line to `apps\<version>.txt`, then `sync` (asks for the optional GitHub token) |
| 3 Remove | `remove-app` takes the numbered line off the list; the app stays installed |
| 4 Sync | `sync` for one version, or `sync-all` (Enter), with the optional GitHub token |
| 5 Work on one app | `app-git` with `status`, `pull`, `commit` (message asked), `push` (token asked for pull and push), or VS Code |
| 6 Open a bench in VS Code | `code --remote wsl+<distro>` on the bench folder |
| 7 Back | |

Every option checks that the distro exists first and tells you to run `2-restore.bat` if it does not. Options that
work on a bench check that the version is built, and tell you to run `1-build.bat` if it is not.

## Secrets

The GitHub token and the passwords come from `lib\prompt-secret.ps1` through a pipe. `inside.sh` reads them from
its standard input and passes the token to git through the environment of one command. Nothing secret is put on
a command line that is logged, written to a file, or printed.

## Logs

Every step writes `logs\<yyyymmdd-hhmmss>-<step>.log`. Passwords, the GitHub token, encryption keys and site
configuration are never written there.
