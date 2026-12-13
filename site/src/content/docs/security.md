---
title: "Security"
description: "Where the scripts save credentials, what must stay out of the repository, and how to verify downloads with SHA256."
---

## Where credentials are saved

| What | Where | Protection |
| --- | --- | --- |
| Generated passwords (install) | `~/.frappe-credentials/<bench>.txt` | folder mode 700, file mode 600, shown once on the screen |
| Site database users | the site's own config | managed by Frappe |
| Logs | `~/frappe-setup-logs/` (or `$FSS_LOG_DIR`) | readable only by you; passwords replaced by `****` |
| Notebook tokens | `~/.git-credentials`, git's credential store | only for private repositories; never in a URL in a file |
| Windows build passwords | distro `~/.frappe-credentials/` inside `distro\ext4.vhdx` | rotated by `2-restore.bat`; the old file is removed after rotation |
| Windows restore passwords | nowhere on disk | typed at a hidden prompt, piped to the distro |
| Backups | `~/frappe-backups/<bench>`, `windows\backups\` | contain site data and secrets: keep them private |

Passwords are never printed in logs, and the Windows scripts never put them on a command line.
One exception: `bench set-admin-password` receives the new Administrator password as an argument for a moment
inside the distro, where other users of that distro could see it in the process list.

## What must stay out of the repository

The repository ignores these in `.gitignore`:

- `windows/distro/` (the exported `ext4.vhdx` and its checksum)
- `windows/logs/` and `windows/backups/`
- Your app code: it lives in its own git repository and is cloned into the distro, never into this repository.
  `windows/apps/*.txt` holds only URLs and branch names. A GitHub token is typed at sync time and is not stored
- `site/node_modules/`, `site/dist/`, `site/.astro/`

Also keep out of git: `DB_ROOT_PASSWORD` and other secrets in `settings.env` or `install.conf`, `.env` files,
and any `.frappe-credentials` file. If you filled in a password in `settings.env`, do not commit that file.

The `ext4.vhdx` from the build contains the build's passwords until a restore rotates them. Treat it like a
password file: do not upload it to a public place.

## Verify downloads with SHA256

Compare a file's checksum with the value the project publishes or the value saved next to it.

```bash
sha256sum file            # Linux
```

```powershell
Get-FileHash -Algorithm SHA256 .\distro\ext4.vhdx      # Windows PowerShell
```

`2-restore.bat` does this check itself against `distro\ext4.vhdx.sha256` and stops when they differ.
A mismatch means the copy is damaged or incomplete: copy it again.

## Reporting a problem

Open an issue on the GitHub repository and leave out passwords, tokens, and site configuration.
