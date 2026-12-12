---
title: "Updating and upgrading"
description: "Update a bench's apps and sites, upgrade to a new Frappe major version, and roll back if it fails."
---

`update-bench.sh` updates an existing bench and all of its sites.

```bash
./update-bench.sh --help
./update-bench.sh ~/frappe-bench
```

| Action | What it does |
| --- | --- |
| `update` | pulls the newest commits of the current branches, migrates every site, rebuilds assets and restarts |
| `upgrade` | moves the bench to another Frappe major version (for example `version-15` to `version-16`) |
| `apps` | updates only some apps |
| `migrate` / `build` | runs just that step |

Unattended, for cron or a maintenance window:

```bash
./update-bench.sh --yes --action update ~/frappe-bench
```

## Upgrading a major version

Frappe supports one major version at a time (v14, then v15, then v16). For a production bench, prefer
the blue/green upgrade: `bluegreen-upgrade.sh` builds the new bench next to the old one, copies the sites,
and switches nginx. Going back takes seconds. See the [bluegreen-upgrade.sh reference](../../reference/bluegreen-upgrade-sh/).

`update-bench.sh --action upgrade` upgrades in place. If a migration fails half-way, the script rolls back
to the restore point it took before the upgrade.

## Before you update

Back up first (`./ops.sh backup`). `ops.sh updates` lists apps with new upstream commits without changing
anything.
