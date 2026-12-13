---
title: "Apps in the Windows environment"
description: "Add, remove, sync and work on your own Frappe apps from the Windows menu, without editing files or running bench by hand."
---

Every Frappe version in the Windows environment has an app list: `windows\apps\v16.txt` for v16,
`windows\apps\v15.txt` for v15. The menu (`3-start.bat`, option 6 Apps) edits those lists for you and keeps the
benches in step with them. You do not need to open the files or run `bench` commands.

## What the lists contain

One app per line. Each line is anything `bench get-app` accepts:

```
https://github.com/owner/my_app.git            the default branch of a git repository
https://github.com/owner/my_app.git@main       the same, on a branch or tag
my_app                                         an app name bench can find
# lines starting with # are comments
```

The app's folder in the bench is named after the repository (`my_app.git` becomes `my_app`).
The built-in Frappe apps (erpnext, hrms, crm) are not in these lists; they are installed at build time from
`APPS_V16` and `APPS_V15` in `settings.env`.

## The everyday flow

| Task | Menu path |
| --- | --- |
| See the apps of a version, and whether each is installed and clean in git | 6 Apps, 1 |
| Add your app | 6 Apps, 2: enter the git URL and an optional branch. The menu writes the line, then syncs |
| Take an app off the list | 6 Apps, 3: pick its number and type `REMOVE`. The app stays installed, so no data is lost |
| Get, switch and install everything on the list | 6 Apps, 4: fetch missing apps, switch branches, install on the site, migrate |
| Check or change one app | 6 Apps, 5: git status, pull (fast-forward only), commit all changes with a message, push, or open it in VS Code |
| Open a whole bench in VS Code | 6 Apps, 6 |

A sync skips everything that is already in place, so running it again is safe. When an app is already cloned
and its line names another branch, the menu switches it to that branch, but only when it has no uncommitted changes.

## Private repositories

When you sync, pull or push, the menu asks for a GitHub token with hidden input. Press Enter to skip it for
public repositories. The token is passed to git for that one command. It is never written to the list files,
to the logs or to disk.

## Git work from the menu

- **Commit** asks for a message and commits every change in the app. Set your name and email once with
  option 7 of the main menu first.
- **Push** pushes the current branch to its remote (`origin`), setting the upstream the first time.
- **Pull** is fast-forward only. If it refuses, the app has diverged; open the app in VS Code and resolve it.

Before a backup and before the build exports the distro, the menu lists every app with changes that git does
not have yet, or commits that are not pushed. Those changes are inside the distro, so an export keeps them, but
they are not safe until they are pushed.

## Where the code lives

The app clones live in the Linux file system of the distro (inside each bench's `apps` folder), never on `C:`.
Bench is slow and breaks file permissions on a Windows drive, which is why the menu clones there.

To edit an app, either:

- open it from the menu (6 Apps, 5, option 5), which starts VS Code with Remote - WSL; or
- open `\\wsl.localhost\Frappe-Dev\home\frappe\frappe-bench\apps\<app>` in Explorer (replace the names with
  your `DISTRO_NAME`, `LINUX_USER` and `BENCH_NAME_<VERSION>`).

Edits in VS Code are the same files the bench uses. Commit and push them from the menu, or from VS Code.
