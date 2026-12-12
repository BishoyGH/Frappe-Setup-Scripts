---
title: "Configuration"
description: "Every key in examples/install.conf and windows/config/settings.env, explained."
---

## examples/install.conf (Linux)

The answers file for unattended installs: `./install.sh --yes --config examples/install.conf`.
`KEY=value` per line; values are taken literally. Leave a key out to get its default. Command-line flags override values here.

| Key | Default | Meaning |
| --- | --- | --- |
| `MODE` | `production` | `development` or `production` |
| `FRAPPE_BRANCH` | `latest` | `version-16`, `version-15`, `develop`, a tag such as `v15.50.0`, or `latest` |
| `FRAPPE_MAJOR` | | only for a branch or tag with no version in its name |
| `PYTHON_VERSION` | recommended for the Frappe version | e.g. `3.11` |
| `NODE_VERSION` | recommended for the Frappe version | e.g. `18` |
| `APPS` | `erpnext,hrms` | official apps, comma separated (dependencies are added); empty = Frappe only |
| `CUSTOM_APPS` | | your own apps as git URLs, space or comma separated |
| `APP_BRANCHES` | | branch overrides, `app=branch` pairs |
| `BENCH_NAME` | `frappe-bench` | bench directory in the user's home |
| `CREATE_SITE` | yes | `no` skips site creation |
| `SITE_NAME` | `erp.example.com` | the site |
| `SITE_APPS` | `all` | `all`, `none`, or a comma separated subset of `APPS` |
| `DNS_MULTITENANT` | `yes` | production only |
| `LETSENCRYPT_EMAIL` | empty | an email enables a Let's Encrypt certificate (DNS must already point to the machine) |
| `FRAPPE_USER` | `frappe` | owner of the bench when the installer runs as root (created if missing) |
| `DB_ROOT_PASSWORD` | generated | MariaDB root password. Prefer an environment variable |
| `ADMIN_PASSWORD` | generated | Administrator password of the site. Prefer an environment variable |
| `FRAPPE_USER_PASSWORD` | generated | password of the Linux user created when run as root. Prefer an environment variable |

If you put passwords in this file, `chmod 600` it. Left unset, interactive runs ask (Enter generates a strong one).

## windows/config/settings.env (Windows)

Read by `1-build.bat`, `2-restore.bat` and `3-start.bat`. Comment lines start with `#`. Values are literal: no quotes.

| Key | Example | Meaning |
| --- | --- | --- |
| `DISTRO_NAME` | `Frappe-Dev` | name of the WSL distro that holds the bench |
| `UBUNTU_WSL_NAME` | `Ubuntu-26.04` | image name for `wsl --install -d`. Check with `wsl --list --online`; not verified on a real machine yet |
| `UBUNTU_VERSION` | `26.04` | informational |
| `FRAPPE_BRANCH` | `version-16` | Frappe branch for the build |
| `APPS` | `erpnext,hrms,crm` | official apps for the build |
| `BENCH_NAME` | `frappe-bench` | bench directory under the Linux user's home |
| `SITE_NAME` | `erp.localhost` | the site; opened at `http://<SITE_NAME>:8000` |
| `LINUX_USER` | `frappe` | Linux user that owns the bench and becomes the distro's default user |
| `CUSTOM_APPS` | `my_app` | names of folders in `windows\custom-apps\`, comma separated |
| `DB_ROOT_PASSWORD` | empty | MariaDB root password for the restore. Empty means it is asked for at restore time |
| `ADMIN_PASSWORD` | empty | site Administrator password for the restore. Empty means asked |
| `LINUX_USER_PASSWORD` | empty | password of `LINUX_USER` for the restore. Empty means asked |

Leave the three password keys empty. A filled-in value is kept in plain text in this file.
