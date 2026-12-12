# Frappe Setup Scripts

Interactive shell scripts that take a **fresh** Linux machine to a working
[Frappe](https://frappe.io/framework) bench with the official Frappe apps, then help you update it,
manage its sites and run it in production. A Windows folder adds a portable WSL 2 environment.

```bash
curl -fsSL https://raw.githubusercontent.com/BishoyGH/Frappe-Setup-Scripts/main/get.sh | bash
```

That one line installs `git` if needed, puts the scripts in `~/Frappe-Setup-Scripts` and opens the main menu.

**Documentation:** <https://bishoygh.github.io/Frappe-Setup-Scripts/>

- [Getting started on Linux](https://bishoygh.github.io/Frappe-Setup-Scripts/getting-started/linux/)
- [Getting started on Windows](https://bishoygh.github.io/Frappe-Setup-Scripts/getting-started/windows/)
- [Reference for every script](https://bishoygh.github.io/Frappe-Setup-Scripts/reference/install-sh/)
- [Configuration, security, troubleshooting](https://bishoygh.github.io/Frappe-Setup-Scripts/configuration/)

| Script | What it does |
| --- | --- |
| `frappe-setup.sh` | main menu: lists the benches on the machine and starts the scripts below |
| `install.sh` | installs prerequisites and a bench, with the apps you pick, for development or production |
| `update-bench.sh` | updates a bench and all its sites, or upgrades it to a new Frappe major version |
| `manage-sites.sh` | creates, migrates, backs up, restores and removes sites; manages apps |
| `bench-config.sh` | views and changes bench and site settings |
| `ops.sh` | production operations: backups, restore, rollback, health checks, hardening, domains |
| `bluegreen-upgrade.sh` | major upgrade on a second bench with a fast switch back |
| `remove-bench.sh` | removes a bench cleanly, after a final backup |
| `notebook.sh` | development bench in Google Colab or Kaggle ([notebook](notebooks/frappe-dev.ipynb)) |
| `windows/1-build.bat`, `2-restore.bat`, `3-start.bat` | build a Frappe image in WSL 2, restore it on another PC, run it |

Supported: Ubuntu 24.04 and 26.04, Debian 13, Arch Linux, and those under WSL 2. Run the scripts as a normal user
with `sudo` rights. Recommended: 4 GB RAM and 15 GB free disk.

## Unattended install

```bash
./install.sh --yes --config examples/install.conf
```

The answers file is described in the [configuration reference](https://bishoygh.github.io/Frappe-Setup-Scripts/configuration/).

## Tests

```bash
tests/run-tests.sh                 # unit tests (run as a normal user)
bash windows/tests/test-windows.sh # Windows files, line endings and settings
```

CI runs shellcheck, the unit tests and full installs on Ubuntu, Debian and Arch
([ci.yml](.github/workflows/ci.yml)), and the Windows checks on `windows-latest`
([ci-windows.yml](.github/workflows/ci-windows.yml)). The documentation site is built and published by
[docs.yml](.github/workflows/docs.yml).

## Layout

```
get.sh, frappe-setup.sh, install.sh, update-bench.sh, manage-sites.sh, bench-config.sh,
ops.sh, bluegreen-upgrade.sh, remove-bench.sh, notebook.sh   the scripts
lib/            shared code used by the scripts
examples/       sample answers file for unattended installs
notebooks/      Colab/Kaggle notebook
windows/        portable WSL 2 environment (batch files, glue, settings, tests)
site/           documentation site (Astro Starlight)
tests/          unit tests and container install tests used by CI
```
