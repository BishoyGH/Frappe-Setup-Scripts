---
title: "manage-sites.sh"
description: "Reference for manage-sites.sh: create, migrate, back up, restore and remove sites, and manage apps."
---

Interactive site manager for a Frappe bench: list, create, migrate, back up, restore and remove sites; change a
site's Administrator password; install and uninstall apps; fetch new apps; clone a site to a safe staging copy;
create a custom app on a development bench; set the default site; HTTPS for production benches.

```bash
./manage-sites.sh [--plain] [--quiet] [bench-path]        # menu
./manage-sites.sh install-app [options]                    # add apps to an existing site
./manage-sites.sh clone-site [options]                     # copy a site to a staging site
./manage-sites.sh new-app [options]                        # new custom app, development only
```

Run `./manage-sites.sh <command> --help` for the options of a command.

## Global options

| Option | Meaning |
| --- | --- |
| `--plain` | plain text prompts instead of dialog boxes (`FSS_UI=plain`) |
| `--tui` | always use dialog boxes when `whiptail` or `dialog` is installed |
| `--quiet` | a spinner instead of full output (`FSS_QUIET=1`) |
| `-h`, `--help` | show help |

## Examples

```bash
./manage-sites.sh ~/frappe-bench                                  # menu on a bench
./manage-sites.sh install-app --help
./manage-sites.sh clone-site --help
./manage-sites.sh new-app --help
```
