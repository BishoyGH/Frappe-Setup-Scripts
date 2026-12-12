---
title: "Troubleshooting"
description: "Common problems with the Linux scripts, the notebook and the Windows environment, and what to do."
---

## Linux scripts

| Problem | What to do |
| --- | --- |
| Dialog boxes look broken or keys do not work | run with `--plain` |
| A step failed | the error names the step and the log file; fix the cause and run the same command again |
| `bench build` is killed or runs out of memory | add swap (the installer offers it when RAM is under 4 GB), or more RAM. On WSL set `memory` and `swap` in `.wslconfig` |
| "Safety stop" | the disk (on WSL, the Windows drive) or memory ran low, or a command printed endlessly. Free space, then run the same command again |
| WSL filled C: | clean the caches, then `wsl --manage <distro> --set-sparse true` (see [WSL notes](../guides/wsl/)) |
| `bench start` says a port is in use | another bench or service uses one of the ports. `./frappe-setup.sh check` shows what listens, and `./bench-config.sh` changes the bench's ports |
| Let's Encrypt fails | the domain must resolve to this server, and ports 80 and 443 must be open. Retry from `manage-sites.sh` |
| The site opens with an error after an update | `./ops.sh status`, then `./ops.sh rollback` to the restore point taken before the update |
| An install that stopped will not continue | run the same command again; use `--fresh` only to start over on purpose |

## Windows portable environment

| Problem | What to do |
| --- | --- |
| "WSL is not installed" | in an Administrator PowerShell run `wsl --install`, reboot, then run the script again |
| `1-build.bat` says the new distro is not named as configured | this WSL version lacks `--name` for `wsl --install`. Install the image under its default name, then rename it with `wsl --export` and `wsl --import` |
| `2-restore.bat` says the checksum does not match | the `ext4.vhdx` copy is damaged or incomplete. Copy it again |
| `wsl --import-in-place` fails | update WSL with `wsl --update`, and make sure no other distro uses the same file |
| "Run 2-restore.bat first" from the menu | the distro is missing on this PC. Run `2-restore.bat` |
| The site does not open at `http://<SITE_NAME>:8000` | check the bench window is still running (menu option 3), and that the site name matches the browser address |
| Services do not start | the sudo rule may be missing. Run `2-restore.bat` again (it is safe to repeat) and check `logs\` |
| Custom app not linked | the folder in `windows\custom-apps\` must be a git clone with an `origin` remote. Run option 6 after fixing it |
| Logs | every step has a log in `windows\logs\`. Passwords are never written there |

## Notebook

`./notebook.sh status` shows what runs. `./notebook.sh logs bench` shows the bench's last lines.
