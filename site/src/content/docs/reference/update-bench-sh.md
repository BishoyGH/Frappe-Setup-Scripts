---
title: "update-bench.sh"
description: "Reference for update-bench.sh: update a bench and its sites, or upgrade to a new Frappe major version."
---

Interactive updater for an existing Frappe bench and all of its sites.

```bash
./update-bench.sh [--yes] [--action update|upgrade|apps|migrate|build] [--to BRANCH] [--plain] [--quiet] [bench-path]
```

## Actions

| Action | What it does |
| --- | --- |
| `update` | pulls the latest commits on the current branches, migrates every site, rebuilds, restarts |
| `upgrade` | moves the bench to another Frappe major version (e.g. `version-15` to `version-16`) |
| `apps` | updates only some apps |
| `migrate` | runs migrate only |
| `build` | runs the asset build only |

## Options

| Option | Meaning |
| --- | --- |
| `--yes` | accept every default (for cron: `./update-bench.sh --yes --action update ~/frappe-bench`) |
| `--action ACTION` | choose the action without the menu |
| `--to BRANCH` | Frappe branch to upgrade to (e.g. `version-16`); without it, upgrade asks (default: newest release) |
| `--plain` | plain prompts instead of dialog boxes (`FSS_UI=plain`) |
| `--tui` | always use dialog boxes when `whiptail` or `dialog` is installed |
| `--quiet` | a spinner instead of full output (`FSS_QUIET=1`); the full output still goes to the log |
| `-h`, `--help` | show help |

## Notes

- An upgrade that fails half-way is rolled back automatically to the restore point taken before it.
- Logs are in `~/frappe-setup-logs`.
- For a production major upgrade with a short switch-over, use [bluegreen-upgrade.sh](../bluegreen-upgrade-sh/).
