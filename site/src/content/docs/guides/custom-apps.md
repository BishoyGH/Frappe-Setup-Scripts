---
title: "Custom apps"
description: "Create, install and edit your own Frappe app on a development bench, or link a git clone into a Windows bench."
---

## On a development bench (Linux)

Create a new app with a skeleton, on a development bench only:

```bash
./manage-sites.sh new-app --help
```

Or start from git: `./notebook.sh app` (notebooks) or `./manage-sites.sh` → **get app** with the git URL.
For a private repository use a token in the environment (`GIT_TOKEN`), never in a file in the repo.

Edit the app inside the bench (`~/frappe-bench/apps/<app>`), then:

```bash
cd ~/frappe-bench
bench --site <site> migrate
bench start            # in development; restart after changing hooks
```

Commit and push from the app's own git repository, not from this scripts repository.

## In the Windows portable environment

Each custom app is a git clone in `windows\custom-apps\<app>\`. The distro clones its `origin` remote into
`~/custom-apps/<app>` (on the Linux disk, where bench runs fast) and links it into the bench. Edit the copy in
the distro with VS Code's **Remote - WSL** extension, or in Explorer under
`\\wsl.localhost\<DISTRO_NAME>\home\<LINUX_USER>\custom-apps\<app>`. Push from there, then run
`3-start.bat` → **Relink custom apps** to pull the latest commits in. See
[`windows/custom-apps/README.md`](https://github.com/BishoyGH/Frappe-Setup-Scripts/blob/main/windows/custom-apps/README.md).
