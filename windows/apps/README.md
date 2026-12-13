# App lists for the Windows portable environment

Each file here lists the apps one Frappe version should have. The menu in `3-start.bat` edits these files
for you, so you never need to open them by hand.

| File | Used by |
| --- | --- |
| `v16.txt` | the Frappe v16 bench |
| `v15.txt` | the Frappe v15 bench |

Each line is one app. Accepted forms:

```
https://github.com/owner/my_app.git            the default branch of a git repository
https://github.com/owner/my_app.git@main       a branch or tag after the last @ (any https URL)
my_app                                         the name of an app that bench get-app can find
# a comment line                               ignored
```

The app's folder in the bench is named after the repository (`my_app.git` becomes `my_app`).

Rules the menu enforces:

- Adding a line only writes it here and then runs **Sync apps**. Sync clones the app into the bench, switches
  it to the branch on its line, installs it on the site and runs migrate. It skips anything already there.
- Removing a line only takes it off this list. The app stays installed on the site and in the bench, so
  removing never deletes data.
- Frappe's built-in apps (erpnext, hrms, crm) are not listed here: `config\settings.env` (`APPS_V15`,
  `APPS_V16`) installs them at build time.
- Private repositories: the menu asks for a GitHub token (hidden input) when it syncs or pulls or pushes.
  The token is used for that one command and is never written to disk or to the logs.
