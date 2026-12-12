---
title: "Frappe Setup Scripts"
description: "Shell scripts that take a fresh Linux machine, or a Windows PC with WSL 2, to a working Frappe bench."
---

Frappe Setup Scripts is a set of interactive shell scripts that take a **fresh** machine to a working
[Frappe](https://frappe.io/framework) bench with the official Frappe apps. After that they help you update
the bench, manage its sites, back it up, and run production operations. A Windows folder adds a portable
environment: build once, copy the virtual disk, restore on another PC.

## Install on Linux in one line

```bash
curl -fsSL https://raw.githubusercontent.com/BishoyGH/Frappe-Setup-Scripts/main/get.sh | bash
```

That line installs `git` if needed, puts the scripts in `~/Frappe-Setup-Scripts` and opens the main menu.

## Where to go next

- **Linux** (Ubuntu, Debian, Arch, or WSL 2): [Getting started with Linux](./getting-started/linux/)
- **Windows** (WSL 2 with a portable image): [Getting started with Windows](./getting-started/windows/)
- Day-to-day work: [creating sites](./guides/creating-sites/), [updating](./guides/updating/),
  [backups](./guides/backups-and-restore/), [production setup](./guides/production-setup/)
- Every script and option: the [Reference](./reference/install-sh/) pages
- Settings files: [Configuration](./configuration/)

## Supported systems

| System | Status |
| --- | --- |
| Ubuntu 24.04 and 26.04 | tested in CI |
| Debian 13 | tested in CI |
| Arch Linux (and derivatives) | tested in CI |
| Ubuntu 26.04 under WSL 2 (Windows) | portable environment, see the Windows guide |

x86_64 and arm64 are supported. Recommended: 4 GB RAM and 15 GB free disk.
