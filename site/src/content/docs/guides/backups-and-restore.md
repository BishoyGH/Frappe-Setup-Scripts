---
title: "Backups and restore"
description: "Back up sites with ops.sh, check the backups, restore a site, and roll back an update."
---

## Back up

```bash
./ops.sh backup                 # every site: database and files, with retention
./ops.sh backup --site erp.example.com --no-offsite
```

Backups go to `~/frappe-backups/<bench>` and, when configured, to an encrypted offsite copy.
`./ops.sh schedule` sets up automatic backups and health checks with cron.

## Check that backups work

```bash
./ops.sh verify --no-restore    # checks the newest backups are complete
./ops.sh verify                 # also restores them into a throwaway site
```

A backup you have never restored is a guess. Run `verify` regularly.

## Restore

```bash
./ops.sh restore --site erp.example.com
```

The restore can use a local or an offsite backup, including one taken on another server.

## Roll back an update

`update-bench.sh` and `ops.sh` keep restore points taken before an update. To go back:

```bash
./ops.sh rollback
```

## Windows portable environment

`3-start.bat` option 5 writes a site backup into `windows\backups\<timestamp>\`. Keep those folders out of
git: they contain the site's data and secrets.
