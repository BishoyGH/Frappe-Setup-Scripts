# Custom apps (Windows portable environment)

Put your own Frappe apps here. Each app is a **git clone** in its own folder, named after the app:

```
windows\custom-apps\my_app\        ← git clone of your app (must have an "origin" remote)
```

List the folder names in `windows\config\settings.env`:

```ini
CUSTOM_APPS=my_app,another_app
```

## Where the code really lives

The folders in this directory are **not** used by the Linux bench. That is deliberate: bench must not run
from a Windows drive (`/mnt/c`), because it is very slow there and breaks file permissions.

- `1-build.bat`, `2-restore.bat` and the menu's "Relink custom apps" option read each folder's `origin`
  remote and clone it **inside the distro** into `~/custom-apps/<app>`.
- The bench links `~/<bench>/apps/<app>` to that clone, installs the app's Python package and installs it on
  the site.

## Editing from Windows

Edit the copy inside the distro, either:

- in VS Code: **Remote - WSL**, then open `~/custom-apps/<app>`; or
- in Explorer: `\\wsl.localhost\<DISTRO_NAME>\home\<LINUX_USER>\custom-apps\<app>`.

Commit and push from the distro copy (or from this Windows folder after `git pull`). Changes you make in
this Windows folder are **not** copied into the distro by themselves. Run `3-start.bat` → *Relink custom apps*
(or `git pull` inside the distro) to bring the remote's latest commits in.

## What git ignores

The main repository ignores everything in this folder except this README, so your app code is never committed
to Frappe-Setup-Scripts by accident.
