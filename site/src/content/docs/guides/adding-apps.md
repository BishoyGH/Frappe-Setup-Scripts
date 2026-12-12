---
title: "Adding apps"
description: "Add official Frappe apps to a bench, install them on a site, or fetch a third-party app from git."
---

Use **manage-sites.sh** for all of these:

```bash
./manage-sites.sh install-app --help
```

## Official apps (ERPNext, HRMS, CRM, ...)

1. Choose **get app** in `manage-sites.sh` (or `bench get-app <name>` in the bench).
2. Choose **install app** and pick the site.

The menu fetches the branch that matches your Frappe version. Dependencies are added automatically.

## Apps from git

```bash
./manage-sites.sh new-app --help
```

Give the git URL. For a private repository on GitHub use a token in the environment (`GIT_TOKEN`), not in the
URL you type. A custom app can be any Frappe app that has a `setup.py` or `pyproject.toml`.

## Removing an app

Use **uninstall app** in `manage-sites.sh`. This removes the app's data from the site. Take a backup first
(see [Backups and restore](../backups-and-restore/)).

## After adding an app

Run a migrate, then a build (the menu does both). In development, restart `bench start` when the app adds
new background jobs.
