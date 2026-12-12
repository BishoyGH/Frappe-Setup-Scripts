---
title: "ops.sh"
description: "Reference for ops.sh: backups, backup checks, restore, rollback, updates, health checks, hardening and domains."
---

Production operations for a Frappe bench.

```bash
./ops.sh [command] [options]          # no command opens a menu
```

## Commands

| Command | What it does |
| --- | --- |
| `backup` | back up every site (database and files) with retention and an optional offsite copy |
| `schedule` | automatic backups and health checks (cron), offsite storage, alerts |
| `restore` | restore a site from a local or offsite backup (also from another server) |
| `rollback` | put the bench back to a restore point taken before an update |
| `status` | health check: services, workers, sites, scheduler, disk, backups, certificates |
| `verify` | check that the newest backups are complete and restore them into a throwaway site |
| `updates` | list apps with new upstream commits (and alert the webhook once per new commit) |
| `auto-update` | update the bench unattended when apps have new commits (for a maintenance window) |
| `secure` | firewall, fail2ban, swap, automatic security updates, MariaDB tuning |
| `domain` | add or remove a custom domain on a site (with HTTPS) |
| `ssl` | certificate expiry and automatic renewal |

## Usage

```bash
./ops.sh backup  [--site SITE] [--no-files] [--no-offsite]
./ops.sh status  [--quiet] [--notify]        # exit 0 = ok, 1 = warnings, 2 = failures
./ops.sh restore [--site SITE] [--yes]
./ops.sh rollback [--yes]
./ops.sh verify  [--site SITE] [--no-restore] [--notify]   # exit code like status
./ops.sh updates [--notify]
./ops.sh auto-update [--always]
./ops.sh schedule [--remove] [--verify-at 'sun 04:30' | --no-verify]
                  [--updates none|notify|auto] [--update-at 'sun 03:00']
```

Set `BENCH_PATH` to pick the bench without a prompt.

## Exit codes

`status` and `verify` exit with 0 when all is well, 1 for warnings and 2 for failures, so they can be used in
monitoring.
