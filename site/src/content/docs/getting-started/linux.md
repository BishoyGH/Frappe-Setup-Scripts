---
title: "Getting started on Linux"
description: "Install a Frappe bench on Ubuntu, Debian, Arch or WSL 2, check it, and create the first site."
---

## 1. Install

Run the one-line installer on a fresh machine. It installs `git` if needed and opens the menu:

```bash
curl -fsSL https://raw.githubusercontent.com/BishoyGH/Frappe-Setup-Scripts/main/get.sh | bash
```

To go straight to the installer with compact output:

```bash
curl -fsSL https://raw.githubusercontent.com/BishoyGH/Frappe-Setup-Scripts/main/get.sh | bash -s -- install --quiet
```

Or clone the repository yourself and run `./install.sh`:

```bash
git clone https://github.com/BishoyGH/Frappe-Setup-Scripts.git
cd Frappe-Setup-Scripts
./install.sh
```

Run as a normal user with `sudo` rights. If you start `install.sh` as **root** (common on a fresh VPS),
it installs `sudo`, creates a user (default `frappe`), copies the scripts into that user's home and
continues as that user, because a bench must not be owned by root.

The installer asks for the mode (development or production), the Frappe branch, the apps, and a site name.
It installs MariaDB, Redis, Python, Node.js, `bench` and the apps, then creates the site. A run that stops
half-way can be run again: finished steps are skipped.

## 2. Check

Before or after an install, check that the machine is ready (memory, disk, ports, network):

```bash
./frappe-setup.sh check
```

After the install, check the bench:

```bash
./ops.sh status
```

`ops.sh status` exits with 0 when all is well, 1 for warnings and 2 for failures.

## 3. First site

Open the bench directory and start it (development):

```bash
cd ~/frappe-bench
bench start
```

Then open `http://<site-name>:8000` in a browser. In development the site name `*.localhost` resolves to
your own machine. Log in as `Administrator` with the password the installer showed you, or the one you
typed. The installer keeps generated passwords in `~/.frappe-credentials/` (see [Security](../../security/)).

To create more sites, see [Creating sites](../../guides/creating-sites/).
