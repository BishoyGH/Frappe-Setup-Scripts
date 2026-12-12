---
title: "notebook.sh"
description: "Reference for notebook.sh: a development Frappe bench inside Google Colab or Kaggle."
---

A Frappe **development** bench inside a Google Colab or Kaggle notebook (or any root shell without systemd, such as a
plain container). Not for production: the machine is temporary, and the site is reachable by anyone who has the
tunnel address. `notebooks/frappe-dev.ipynb` runs these commands for you.

```bash
./notebook.sh <command> [options]
```

## Commands

| Command | What it does |
| --- | --- |
| `up` | restore the newest snapshot (or install a new bench), install the custom app, start the bench in the background, open a tunnel |
| `install` | install a development bench with install.sh (MariaDB, Redis, Python, Node, bench, site) |
| `restore` | put a snapshot back on a fresh machine (packages are installed again, then the bench, its tools and the database are unpacked) |
| `save` | snapshot the bench, its tools and the database to persistent storage |
| `autosave` | save every N minutes in the background (`--every N`, `--stop`) |
| `app` | get a custom app from git (private repositories: `GIT_TOKEN`) and install it on the site |
| `start`, `stop`, `restart` | the background `bench start` (logs: `./notebook.sh logs`) |
| `tunnel` | a public https address for the site (Cloudflare quick tunnel); `--stop` closes it |
| `status` | what runs, the addresses, the snapshots |
| `bench ...` | run any bench command as the bench user, e.g. `./notebook.sh bench migrate` |
| `logs [bench\|tunnel\|autosave]` | the last lines of a log |
| `port` | print the bench's web port (for Colab's built-in proxy) |
| `credentials` | print the generated passwords (do not share a notebook with this output) |

## Options

| Option | Meaning |
| --- | --- |
| `--user NAME` | Linux user that owns the bench (default `frappe`; created when missing) |
| `--bench NAME` | bench directory in that user's home (default `frappe-bench`) |
| `--site NAME` | site (default `dev.localhost`) |
| `--frappe-branch REF` | `version-16`, `version-15`, `develop`, a tag, or `latest` (default) |
| `--apps LIST` | official apps, comma separated (e.g. `erpnext,hrms`) |
| `--app-url URL` / `--app-branch BRANCH` | a custom app's git URL and branch or tag |
| `--store DIR` | snapshot folder (default: Google Drive on Colab, `/kaggle/working` on Kaggle, `~/frappe-notebook` elsewhere) |
| `--from FILE` | restore: this snapshot instead of the newest |
| `--keep N` | save: snapshots to keep (default 2) |
| `--fresh`, `--force` | up: new install even when a snapshot exists; restore: replace an existing bench |
| `--no-watch` / `--watch` | start: leave out or include `bench watch` |
| `--no-start`, `--no-tunnel`, `--no-sql` | leave out the start, the tunnel, or the per-site SQL dumps |
| `--every MINUTES` | autosave interval (default 30) |

## Environment

Set these from the notebook's secrets, never as arguments: `GIT_TOKEN` (access token for private app repositories,
with `GIT_TOKEN_USER` to override the user name), `ADMIN_PASSWORD`, `DB_ROOT_PASSWORD` (generated when not set),
and `FSS_NB_STORE` (same as `--store`).
