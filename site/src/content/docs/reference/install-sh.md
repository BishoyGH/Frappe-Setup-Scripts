---
title: "install.sh"
description: "Reference for install.sh, the installer for a development or production Frappe bench."
---

Installs the Frappe framework and official apps on Ubuntu, Debian or Arch Linux (also WSL 2). Interactive by default.
Every question can also be answered with a flag or an answers file, and `--yes` accepts the default for anything left unanswered.
If a run stops half-way, run the same command again: finished steps are skipped.

```bash
./install.sh [options]
```

## Options

| Option | Answers | Meaning |
| --- | --- | --- |
| `-y`, `--yes`, `--non-interactive` | | accept the default for every question without a preset answer |
| `-c`, `--config FILE` | | read answers from FILE (see [Configuration](../../configuration/)) |
| `--resume` | | continue an install that did not finish (asked automatically otherwise) |
| `--fresh` | | ignore an unfinished install and start over |
| `--mode development\|production` | `MODE` | |
| `--frappe-branch BRANCH\|latest` | `FRAPPE_BRANCH` | e.g. `version-15`, `develop`, `v15.50.0` |
| `--frappe-major N` | `FRAPPE_MAJOR` | only for a tag or branch with no version in its name |
| `--python VERSION` | `PYTHON_VERSION` | default: recommended for the Frappe version |
| `--node MAJOR` | `NODE_VERSION` | |
| `--apps LIST` | `APPS` | official apps, comma separated (`""` = none) |
| `--custom-app URL` | `CUSTOM_APPS` | repeatable |
| `--app-branch APP=BRANCH` | `APP_BRANCHES` | repeatable |
| `--bench-name NAME` | `BENCH_NAME` | created in `$HOME` |
| `--site NAME` / `--no-site` | `SITE_NAME` / `CREATE_SITE` | |
| `--site-apps LIST\|all\|none` | `SITE_APPS` | apps installed on the new site |
| `--dns-multitenant` / `--no-dns-multitenant` | `DNS_MULTITENANT` | production |
| `--letsencrypt-email EMAIL` | `LETSENCRYPT_EMAIL` | production, DNS multitenant |
| `--user NAME` | `FRAPPE_USER` | owner of the bench when started as root |
| `--plain` | | plain text prompts instead of dialog boxes (`FSS_UI=plain`) |
| `--tui` | | always use dialog boxes when `whiptail` or `dialog` is installed |
| `--quiet` | | one spinner line per command (`FSS_QUIET=1`); the full output still goes to the log |

## Passwords

At each password prompt type your own (hidden, asked twice, checked for strength) or press Enter to generate one.
Unattended runs take them from the environment or the answers file, never from flags, because flags show up in the process list:

| Variable | Use |
| --- | --- |
| `DB_ROOT_PASSWORD` | MariaDB root password |
| `ADMIN_PASSWORD` | Administrator login of the new site |
| `FRAPPE_USER_PASSWORD` | login password of the Linux user created when started as root |

Generated passwords are shown once on the screen and saved to `~/.frappe-credentials/<bench>.txt` (mode 600).

## Environment

| Variable | Default | Meaning |
| --- | --- | --- |
| `FSS_LOG_DIR` | `~/frappe-setup-logs` | log directory |
| `NO_COLOR=1` | | no colour codes |

## Example

```bash
DB_ROOT_PASSWORD=... ADMIN_PASSWORD=... ./install.sh --yes --apps erpnext,hrms --site dev.localhost
```

## What it does

Checks the machine, installs prerequisites (MariaDB, Redis, Python through uv, Node through nvm, `bench`,
and in production nginx and supervisor), creates the bench, fetches the chosen apps, and creates the site.
In production it can also request a Let's Encrypt certificate when DNS is ready. Started as root,
it creates the Linux user (`FRAPPE_USER`), copies itself into that user's home and continues there.
