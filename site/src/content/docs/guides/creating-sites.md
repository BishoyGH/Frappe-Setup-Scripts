---
title: "Creating sites"
description: "Create a site on a bench with manage-sites.sh, with the installer, or with bench directly."
---

A bench can hold many sites. Each site has its own database, files and Administrator login.

## With manage-sites.sh (menu)

```bash
./manage-sites.sh ~/frappe-bench
```

Choose **create**, give the site name, pick the apps to install on it, and set the Administrator password.
Use a domain name for production (see [Production setup](../production-setup/)) and `*.localhost` for
development.

## With the installer

`install.sh` creates the first site. To skip it, answer no to the site question or use `--no-site`.

## With bench (command line)

The bench command runs as the bench user, inside the bench directory:

```bash
cd ~/frappe-bench
bench new-site erp.example.com --admin-password 'choose-a-strong-one' --db-root-password 'your-root-password'
bench --site erp.example.com install-app erpnext
```

Avoid passwords on the command line on a shared machine: `bench new-site` without `--admin-password`
asks for one instead.

## Check the site

```bash
cd ~/frappe-bench && bench --site erp.example.com list-apps
```

For a development site, `bench start` serves every site on port 8000. Production sites go through nginx.
