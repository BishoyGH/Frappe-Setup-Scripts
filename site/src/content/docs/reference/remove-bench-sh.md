---
title: "remove-bench.sh"
description: "Reference for remove-bench.sh: remove a bench cleanly, with a final backup, databases, services and files."
---

Removes a Frappe bench from this machine, cleanly: a final backup of every site, then the sites' databases and
database users, the bench's supervisor programs and nginx config, its cron jobs, Let's Encrypt certificates,
`/etc/hosts` entries, installer state, and the bench directory itself. Backups are kept unless you ask otherwise.
Nothing is removed before you confirm by typing the bench's name.

```bash
./remove-bench.sh [options] [bench-path]
```

| Option | Meaning |
| --- | --- |
| `--bench PATH` | the bench to remove (asked when there are several) |
| `--no-backup` | skip the final backup of every site |
| `--delete-backups` | also delete the bench's backups and restore points (`~/frappe-backups/<bench>`) |
| `--keep-certs` | keep the sites' Let's Encrypt certificates |
| `--dry-run` | only show what would be removed |
| `--yes --confirm NAME` | do not ask anything; NAME must be the bench's directory name |

`DB_ROOT_PASSWORD` (environment) is the MariaDB root password, used to drop the databases.
