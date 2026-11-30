# Frappe Setup Scripts

Interactive shell scripts that take a **fresh** Linux machine to a working
[Frappe](https://frappe.io/framework) bench with the official Frappe apps, and then help you keep it
updated and manage its sites.

```bash
curl -fsSL https://raw.githubusercontent.com/BishoyGH/Frappe-Setup-Scripts/main/get.sh | bash
```

That one line installs `git` if needed, puts the scripts in `~/Frappe-Setup-Scripts` and opens the
main menu. The questions appear as dialog boxes (arrow keys, Space to tick, Enter to confirm) when
`whiptail` or `dialog` is available, and as plain numbered prompts otherwise.

| Script | What it does |
| --- | --- |
| `frappe-setup.sh` | Main menu: shows the benches already on the machine and launches the scripts below |
| `install.sh` | Checks the machine, installs every prerequisite, creates a bench, fetches the apps you pick and (optionally) creates a site, for **development** or **production** |
| `update-bench.sh` | Updates an existing bench and **all** of its sites, or upgrades it to a new Frappe major version |
| `manage-sites.sh` | Create, migrate, back up, restore and remove sites; install or uninstall apps; get new apps; copy a site to staging; set the default site; HTTPS / developer mode; start a custom app |
| `bench-config.sh` | View and change bench settings (workers, ports, developer mode, maintenance mode, Redis, nginx), bench-wide or per site, and restart when needed |
| `ops.sh` | Production operations: scheduled backups with retention and encrypted offsite copies, restore (also from another server), weekly test restores of the newest backups, update alerts or unattended updates in a maintenance window, rollback of a failed update, health checks with alerts, firewall/fail2ban/MariaDB tuning, custom domains and certificate renewal |
| `bluegreen-upgrade.sh` | Upgrades to a new Frappe major version on a second bench, copies the sites, switches nginx over, and can switch back in seconds |
| `remove-bench.sh` | Removes a bench cleanly: a final backup, then its databases, services, cron jobs, certificates and files |
| `notebook.sh` + [`notebooks/frappe-dev.ipynb`](notebooks/frappe-dev.ipynb) | A throwaway **development** bench in Google Colab or Kaggle: install (or restore a snapshot), your own app from git, `bench start` in the background, a link to the site, snapshots to Google Drive or `/kaggle/working` (see [Notebooks](#notebooks-google-colab-and-kaggle)) |
| `get.sh` | The one-line installer above |

## Supported systems

| OS | Notes |
| --- | --- |
| Ubuntu 24.04, 26.04 (22.04 should work) | 24.04 and 26.04 tested in CI |
| Debian 13 (12 should work, 11 untested) | 13 tested in CI |
| Arch Linux (and derivatives such as Manjaro, EndeavourOS) | tested in CI; Redis is provided by Valkey when available; wkhtmltopdf is unpacked from the official Debian build. Install `libnewt` for dialog boxes |
| Any of the above under **WSL 2** | works with or without systemd; the installer offers to enable systemd in `/etc/wsl.conf` |

x86_64 and arm64 are supported. Recommended: 4 GB RAM (2 GB works with swap) and 15 GB free disk.

## Quick start

One line, as above, or with arguments for the menu:

```bash
# Go straight to the installer, with compact output
curl -fsSL https://raw.githubusercontent.com/BishoyGH/Frappe-Setup-Scripts/main/get.sh | bash -s -- install --quiet

# Only check whether this machine is ready (memory, disk, ports, network)
curl -fsSL https://raw.githubusercontent.com/BishoyGH/Frappe-Setup-Scripts/main/get.sh | bash -s -- check
```

`get.sh` accepts `FSS_DIR` (where to put the scripts) and `FSS_REF` (branch or tag). Running it again
updates the scripts.

Or clone the repository yourself:

```bash
# On a brand-new machine you may need git first:
#   Ubuntu/Debian: sudo apt update && sudo apt install -y git
#   Arch:          sudo pacman -Sy --needed git
git clone https://github.com/BishoyGH/Frappe-Setup-Scripts.git
cd Frappe-Setup-Scripts
./frappe-setup.sh            # or ./install.sh, ./update-bench.sh, ./manage-sites.sh
```

Run the scripts as a normal user with `sudo` rights. If you start `install.sh` as **root** (common on a
fresh VPS or WSL), it installs `sudo`, creates a user (default `frappe`), copies the scripts into that
user's home and continues as that user, because benches must not be owned by root.

## Options for every script

| Option | Environment | Effect |
| --- | --- | --- |
| `--plain` | `FSS_UI=plain` | numbered text prompts instead of dialog boxes (also used automatically without a terminal, or when the window is smaller than 60x15) |
| `--tui` | `FSS_UI=tui` (or `whiptail`, `dialog`) | dialog boxes; with a value, use that program |
| `--quiet` | `FSS_QUIET=1` | compact output: one line per command with a spinner, the elapsed time and the command's latest output line. Everything still goes to the log, and when a command fails its last 25 lines are printed |
| | `NO_COLOR=1` | no colors |

Every run writes a full log to `~/frappe-setup-logs/` (see [Logs](#logs)).

## What `install.sh` does

All questions come first, so once you confirm the summary the install runs without stopping
(except for a couple of production choices such as replacing nginx's default site).

1. **Setup type**: development (`bench start`, developer mode) or production (nginx + supervisor).
2. **System check**: memory and swap, CPU, free disk (home and `/var/lib` for MariaDB), whether the ports
   are free (8000, 9000, 11000, 13000 in development; 80 and 443 in production), whether GitHub, PyPI and
   npm can be reached, WSL 1 vs 2, and systemd. On WSL it also checks the free space of the Windows
   drive that holds WSL's virtual disk, that the bench is not on a Windows drive, and whether
   `.wslconfig` limits WSL's memory (see [WSL](#wsl)). Failed checks ask whether to go on (unattended runs warn and continue; `FSS_STRICT_CHECKS=1` makes them stop, `FSS_SKIP_CHECKS=1` never stops), except
   too little disk space, which stops unattended runs too. Resumed installs check only memory and disk. On a small machine
   without swap it offers to create a 4 GB swap file so asset builds do not run out of memory.
3. **Frappe version**: the newest release branches are read live from GitHub (e.g. `version-16`,
   `version-15`, `version-14`), plus `develop` or any custom branch/tag such as `v15.50.0`.
   The matching Python and Node versions are chosen for you (you can override them):

   | Frappe | Python | Node |
   | --- | --- | --- |
   | v14 | 3.10 | 16 |
   | v15 | 3.11 | 18 |
   | v16 / develop | 3.14 | 24 |

4. **Apps**: tick any of the official apps: ERPNext, HRMS, CRM, Helpdesk, LMS, Insights, Builder,
   Print Designer, Payments, Wiki, Drive, Gameplan, Lending, Healthcare, Education, Webshop,
   Ecommerce Integrations, Telephony, plus any custom app by git URL (checked before it is accepted).
   Dependencies are added automatically (e.g. HRMS → ERPNext, Helpdesk → Telephony, LMS → Payments).
   Each app's branch is matched to the Frappe version (`version-15` with `version-15`, and so on). When an
   app has no such branch (e.g. Builder, Insights), the script falls back to `main`/`master`/`develop` and
   marks it so you can see. You can pick any branch for any app.
5. **Bench** directory name (default `~/frappe-bench`, or the next free name), and the MariaDB root
   password when MariaDB is not installed yet.
6. **Site**: name, Administrator password, which apps to install on it; in production also DNS
   multitenancy and an optional Let's Encrypt certificate (the script checks that the domain resolves to
   this machine).

**Passwords**: you choose the MariaDB root password, the site's Administrator login password and (when
the installer is started as root and creates the bench user) that Linux user's login password. At each
prompt, type your own password, or press Enter to generate a strong one:

- typing is hidden, and you type the password twice to confirm it
- it must be long enough (8 characters for MariaDB root, the Linux user and production sites, 4 for
  development sites) and must not start or end with a space
- a weak password (shorter than 12 characters, fewer than 3 kinds of characters, a common password, a
  simple sequence, or one that contains the user or site name) is accepted only after you confirm it

Generated passwords are shown once at the end (they are never written to the log) and saved, as soon as
they are generated, in `~/.frappe-credentials/<bench>.txt`, readable only by you. A resumed install reads
that file and keeps using the same passwords. Move them to a password manager and delete the file. A
generated Linux user password is shown right away and saved in `~frappe/.frappe-credentials/`.

Answers are checked as you type them: site and bench names, email addresses, Python/Node versions, git
URLs and branches. A bad answer explains what is wrong and asks again.

Then it installs, showing numbered steps with a progress bar and the elapsed time:

```
▶ Step 4/11  Python 3.14  ███████░░░░░░░░░░░░░  27%  3m12s elapsed
  ⠼ uv python install 3.14  41s  Downloading cpython-3.14.0-linux-x86_64-gnu
```

- build tools, git, curl, cron, fonts and libraries (`build-essential`/`base-devel`, `libmariadb-dev`, ...)
- **MariaDB** with the utf8mb4 settings Frappe needs, and a root password (socket login for `sudo mysql` is kept)
- **Redis** (or Valkey on Arch)
- **wkhtmltopdf 0.12.6.1 with patched Qt** (needed for PDFs)
- **Python** through [uv](https://github.com/astral-sh/uv) (so even Python 3.14 works on older distros)
- **Node.js** through [nvm](https://github.com/nvm-sh/nvm), and **yarn**
- the **bench** CLI (`uv tool install frappe-bench`)
- **nginx + supervisor** for production

The bench gets a `.nvmrc` with its Node version, so different benches can use different Node versions.
A full log of each run is written to `~/frappe-setup-logs/` (see [Logs](#logs)).

It ends with a summary of where everything is and how to open it, for example:

```
╭─ Frappe is ready  ·  14m52s ──────────────────────────────────╮
│  Bench       /home/frappe/frappe-bench                         │
│  Frappe      version-15  (Python 3.11, Node 18)                │
│  Apps        frappe erpnext hrms                               │
│                                                                │
│  Site        site1.localhost                                   │
│  Open        http://site1.localhost:8000                       │
│  Login       Administrator  (generated, see below)             │
│  MariaDB     root  (generated, see below)                      │
│                                                                │
│  Start the development server:                                 │
│    source ~/.bashrc                                            │
│    cd /home/frappe/frappe-bench && bench start                 │
╰────────────────────────────────────────────────────────────────╯
```

## Updating a bench (`update-bench.sh`)

- **update**: pull the latest commits on the current branches, install requirements, migrate
  **every site**, rebuild assets and restart. This is `bench update`, with a backup step first.
- **upgrade**: move to another major version (e.g. v15 → v16). The script shows the new branch for
  every app, switches them, rebuilds the Python env with the right Python version (`bench migrate-env`),
  switches Node, then migrates all sites.
- **apps**: update only the apps you choose.
- **migrate** / **build**: run only that step.

Before changing anything it checks the app repositories for uncommitted changes (stash, discard or
abort) and creates a **restore point**: the commit of every app, the Python and Node versions, and a
database dump of every site. If `bench update`, a branch switch or the Python rebuild fails, or a
production site stops answering afterwards, the script rolls the bench back to that restore point
(apps, Python env, requirements, databases, assets) and takes the sites out of maintenance mode.
`FSS_AUTO_ROLLBACK=0` makes it ask instead of rolling back by default. You can also roll back later
with `./ops.sh rollback`. The last 3 restore points are kept.

```bash
./update-bench.sh                     # pick the bench and the action from menus
./update-bench.sh ~/frappe-bench      # use this bench
./update-bench.sh --yes --action upgrade --to version-16 ~/frappe-bench   # upgrade without questions
```

## Managing sites (`manage-sites.sh`)

A menu that loops until you quit (Esc or Cancel also quits). The current sites and their apps are shown
above the menu.

- list sites with their installed apps
- create a site (apps, admin password, default site, `/etc/hosts` entry in development)
- copy a site to a staging site that cannot email customers or run scheduled jobs
- install apps on a site / uninstall an app from a site
- get a new official or custom app into the bench (branch matched to Frappe) and install it on a site
- migrate one site or all sites
- back up one or all sites (with files, compressed)
- restore a site from a backup (database plus public and private files)
- remove (drop) a site, with a final backup and a typed confirmation
- change a site's Administrator password (typed or generated, optionally logging everyone out)
- set the default site
- production: set up HTTPS with Let's Encrypt; development: toggle developer mode, and (once
  developer mode is on) create a custom app

In production, nginx and supervisor are reloaded automatically after a site is added or removed, and
the bench is restarted after apps are installed.

### Adding an app to an existing site

`install-app` does the whole job for one site of one bench: `bench get-app` (only when the app is not
in the bench yet), `bench install-app`, `bench migrate` and, on a production bench, `bench restart`.
Official apps bring the apps they need (HR brings ERPNext), and the branch defaults to the one that
matches the bench's Frappe version. Running it again is safe: apps already fetched or installed are
skipped. Whatever you leave out is asked; with `--yes` nothing is asked, so name the bench and site
when there are several.

```bash
./manage-sites.sh install-app                         # asks for bench, site and app
./manage-sites.sh install-app --bench ~/frappe-bench --site erp.example.com --app hrms --yes
./manage-sites.sh install-app --site dev.localhost --app-url https://github.com/me/my_app --branch main
```

`./manage-sites.sh install-app --help` lists the options (`--no-migrate`, `--no-restart`, ...).

### Copying a site to staging

`clone-site` copies a site's database and uploaded files into a new site on the same bench, to try an
upgrade, a new app or a risky change on real data. The copy is made safe before any data reaches it:

- `mute_emails` is on, so it never sends email (including mail that was still queued on the live site)
- `pause_scheduler` is on and the scheduler is turned off, so no scheduled jobs, syncs or reports run
- `host_name` is the copy's own URL, so links in prints, emails and redirects never lead to the live site
- it keeps the source's encryption key, so saved passwords (email accounts, integrations) still decrypt

The source site is only read: a backup is taken from it, used for the copy, then removed. Users and
passwords are the same as on the source. To refresh a staging copy later, run it again with `--replace`.

```bash
./manage-sites.sh clone-site                          # asks for the source, the new name and host_name
DB_ROOT_PASSWORD=... ./manage-sites.sh clone-site --from erp.example.com --to staging.example.com --yes
./manage-sites.sh clone-site --from erp.example.com --to staging.example.com --replace --no-files --yes
```

In production, point the copy's DNS at the server and use "Set up HTTPS" for it. `--help` lists the
options (`--host-name`, `--no-files`, ...).

### Starting a custom app (development)

On a development bench with developer mode on, `new-app` runs `bench new-app` with your answers (title,
publisher, email, license, branch), installs the app on a site, and can set its git remote and push
the first commit. DocTypes you then create in Desk are saved as files in `apps/<app>`, ready to commit.
It is not offered on production benches: build the app on a development bench, push it, then use
`install-app --app-url` on the server.

```bash
./manage-sites.sh new-app                             # asks for everything
./manage-sites.sh new-app --app my_app --site dev.localhost --remote git@github.com:me/my_app.git --push --yes
```

`./manage-sites.sh new-app --help` lists the options (`--license`, `--branch`, `--github-workflow`, ...).

## Bench settings (`bench-config.sh`)

Every setting on Frappe's [configuration page](https://docs.frappe.io/framework/user/en/basics/site_config)
is in a menu, in groups, with its current value. Pick a group, pick a setting, then choose or type the
new value. It is checked before it is saved. You can work on the bench-wide file
(`common_site_config.json`) or on one site's overrides (`site_config.json`). Settings that only make
sense in one place are only offered there: ports and workers bench-wide, database name and encryption
key per site.

| Group | Settings |
| --- | --- |
| General | developer mode, maintenance mode, pause or turn off the scheduler, server scripts, `host_name`, setup wizard, tests, `install_apps`, default Administrator password |
| Outgoing email | `mute_emails`, SMTP server, port, TLS/SSL, login and password, default sender address and name, error report address |
| Security and sessions | multiple sessions and logins, `allow_cors`, `allowed_referrers`, CSRF, `rate_limit`, encryption keys |
| Website, uploads and data | website, session and search caches, realtime in the browser, `max_file_size`, report and import limits, backup file age, `robots.txt`, extra desk JS/CSS, Google Analytics |
| Workers and performance | background and gunicorn workers, `gunicorn_max_requests`, `http_timeout`, custom `workers` queues, scheduler interval |
| Ports and web server | web, socket.io and file watcher ports, `http_port`, `socketio_backend`, `serve_default_site`, `dns_multitenant` |
| Redis | cache, queue and socket.io URLs, Redis Sentinel for the cache and the queue |
| Database | remote host, port or socket, TLS files, engine, name, user, password, RDS, `local_infile`, admin login |
| Read replica | `read_from_replica` and the replica's host, name and password |
| Logging and debugging | `logging`, request logger, `monitor`, error snapshots |
| Bench | restart after `bench update`, release bench, live reload, `frappe_user`, `extra_config` |

The checks depend on the setting:

- on/off settings are a choice, and a few others pick from a list (`socketio_backend`, `db_type`)
- numbers must be in range
- a port must be 1024 or higher and must not be used by another port or Redis of this bench, by another bench, or by anything already listening
- URLs, host names, email addresses and absolute paths must be well formed
- lists take values separated by commas or a JSON array, and objects (`workers`, `rate_limit`) take JSON
- passwords are typed hidden and never shown

Changing database keys, the encryption key, CSRF, CORS or `frappe_user` asks for confirmation first,
because a wrong value can lock you out of a site.

When you leave, the changes are applied. The cache is cleared when it needs to be, and a production
bench is restarted. nginx and supervisor are regenerated after port, worker and nginx changes. In
development the Procfile is regenerated after a port change and you are told to restart `bench start`.
"Another setting" sets any other key (for example the PayPal or Dropbox integration keys). Numbers,
`true`/`false` and JSON are stored as such, anything else as text. "Remove a setting" deletes a key so
the default (or, for a site, the bench-wide value) applies again. The same menu is under
`./frappe-setup.sh` → config and `./manage-sites.sh` → config.

Without the menu, for scripts and automation:

```bash
./bench-config.sh show --bench ~/frappe-bench               # current values (--all: every key, --site: one site)
./bench-config.sh set background_workers=2 gunicorn_workers=9 --bench ~/frappe-bench --yes
./bench-config.sh set developer_mode=on --site dev.localhost
./bench-config.sh unset http_timeout --yes                  # back to the default
```

`set` checks every value and saves the valid ones; it exits non-zero if any was refused. With `--yes`
nothing is asked (name the bench with `--bench` when there are several), and `--no-restart` saves
without restarting or reloading a production bench. `./bench-config.sh --help` lists all of it.

## Production operations (`ops.sh`)

```bash
./ops.sh                      # menu
./ops.sh status               # health check (exit code 0 ok, 1 warnings, 2 failures)
./ops.sh backup               # back up every site now
./ops.sh schedule             # automatic backups, offsite copies, alerts
./ops.sh restore              # restore a site from a local or offsite backup
./ops.sh rollback             # undo an update
./ops.sh verify               # check the newest backups and test-restore them into a throwaway site
./ops.sh updates              # apps with new upstream commits
./ops.sh auto-update          # update unattended if there is anything new (for a maintenance window)
./ops.sh secure               # firewall, fail2ban, swap, security updates, MariaDB tuning
./ops.sh domain | ssl         # custom domains, certificate expiry and renewal
```

**Backups.** Each run backs up every site (database, public and private files, site config) into
`~/frappe-backups/<bench>/<site>/`, outside the bench so a broken bench does not take its backups
with it. Old sets are deleted after `BACKUP_KEEP_DAYS` (14), but the newest `BACKUP_KEEP_MIN` (7)
sets of each site are always kept, so a server that stopped backing up never loses its last good
backups. `schedule` installs a cron job (daily, every 12 h, 6 h or hourly) guarded by `flock`, and logs
to `~/frappe-backups/<bench>/backup.log`.

**Offsite copies.** `schedule` can copy every backup to S3-compatible storage (AWS S3, Cloudflare R2,
Backblaze B2, Wasabi, DigitalOcean Spaces, MinIO) or to any [rclone](https://rclone.org) remote
(SFTP, Google Drive, ...). Backups can be encrypted on the server before upload (rclone crypt); the
password is shown once and must be kept somewhere safe, because it is needed to restore on another
server. Offsite copies older than `OFFSITE_KEEP_DAYS` (30) are deleted, only right after a successful
upload. Keys are stored in rclone's config (`~/.config/rclone/rclone.conf`, mode 600), not on the
command line.

**Restore.** Pick a site, then a backup from the local folder, the offsite storage, bench's own
backup folder, or any path. Backups of another site can be restored into this one (for example to
copy production into a staging site), and a backup from another server brings its `encryption_key`
along so saved passwords and API keys still decrypt. The current state is backed up first.

**Health check.** `status` checks MariaDB, the bench's Redis, nginx and every supervisor process, that
each site answers `/api/method/ping`, maintenance mode, whether the scheduler is enabled, disk and
memory, the age of the newest backup and the backup schedule, offsite copies and certificate expiry.
With a webhook (Slack, Discord, Mattermost) set in `schedule`, it can run every 10 minutes and alert
when something breaks and when it recovers (repeated every 6 hours while it stays broken). Backup
failures and failed updates are alerted too.

**Backup check.** Backups that exist but cannot be restored are found by `verify`, which looks at the
newest set of every site: each file must be a complete gzip/tar/JSON file, the database dump must
contain Frappe's tables, be at least `VERIFY_MIN_DB_KB` (20) KB and not shrink below
`VERIFY_SHRINK_PCT` (50) % of the previous dump. Then the set (database and files) is restored into a
throwaway site `fss-verify-<time>.localhost`, with the scheduler paused, emails muted and maintenance
mode on so the restored data never sends anything; the check passes when Frappe can read it and it has
(nearly) as many tables as the live site, and the site is dropped again, also when the run is
interrupted. The test restore needs the MariaDB root password: `DB_ROOT_PASSWORD`, the one `install.sh`
generated, or the one `schedule` saves in `~/.frappe-credentials/<bench>-ops.txt` (mode 600); without
it only the files are checked. `schedule` offers it as a weekly job (`--verify-at 'sun 04:30'`), which
alerts the webhook when a backup is broken and when the backups check out again; `status` shows the
result of the last check. `--no-restore` checks only the files, `--site` one site.

**Updates.** `updates` fetches each app's branch and lists apps with new upstream commits. `schedule`
can either check daily and alert the webhook once per batch of new commits (`--updates notify`), or
install updates unattended in a weekly maintenance window (`--updates auto --update-at 'sun 03:00'`).
The unattended job runs only when there is something new and runs `update-bench.sh --yes --action
update`, which takes a restore point first and rolls back automatically if the update or the health
check afterwards fails. It sends one alert saying whether the update worked, failed and was rolled back,
or needs `./ops.sh rollback`. Logs go to `~/frappe-backups/<bench>/update.log`.

**Secure.** One step at a time, each with a question: ufw allowing only SSH (the port you are
connected on is always kept open), HTTP and HTTPS; fail2ban for SSH; unattended security updates
(Debian/Ubuntu); a swap file on small machines plus `vm.overcommit_memory=1` for Redis; MariaDB sized
to the machine's RAM (`innodb_buffer_pool_size`, log file size, slow query log) in a separate
`zz-frappe-tuning.cnf`.

**Domains and certificates.** `domain` adds or removes a custom domain on a site, regenerates the
nginx config and can get a Let's Encrypt certificate for it. `ssl` lists certificate expiry for every
site and domain and adds a renewal job if none exists.

Settings are stored per bench in `<bench>/.frappe-ops.conf` (mode 600). Variables set in the
environment win over the file, for example
`BENCH_PATH=~/frappe-bench BACKUP_KEEP_DAYS=30 ./ops.sh backup --no-offsite`.
The cron jobs run the scripts from where they are, so keep this folder in place (or run `schedule`
again after moving it).

## Several benches on one machine

Run `install.sh` again to add another bench (for example a second Frappe version, or a staging copy
next to production). Each bench gets its own ports, Redis, supervisor programs and nginx config.

- **Ports.** `bench init` gives a new bench the next ports after the benches in the same folder. Right
  after `bench init` the installer also checks the benches of other Linux users, the ports nginx uses
  for production benches, and any other program listening, and moves a port that is taken to the next
  free one (web server, socket.io, file watcher, Redis cache and queue). The main menu shows each
  bench's web port.
- **Host names.** nginx sends a host name to one bench only, so a production site name (or custom
  domain) that another production bench already serves is refused, in `install.sh`,
  `manage-sites.sh` and `ops.sh domain`.
- **Port 80.** Two production benches can both serve port 80: nginx picks the bench by the name in the
  address. Opening a site by IP address then reaches only one of them, so the installer leaves out
  the IP links when another bench has port 80. DNS multitenancy is recommended for every bench.
- **Sites served by port** (no DNS multitenancy). Every site after the first gets its own port
  (8001, 8002, ...). When that port is already used by another bench or by one of this bench's own
  services, the site is moved to the next free port (`nginx_port` in its `site_config.json`), and
  `manage-sites.sh` lists which port each site is on after a change.

## Blue/green upgrades (`bluegreen-upgrade.sh`)

`update-bench.sh` → upgrade changes a bench in place and rolls back from a restore point if something
fails. A blue/green upgrade never touches the old bench: it builds a second bench on the new version,
copies every site into it, and only then switches nginx. Going back is a nginx switch, not a restore.

```bash
./bluegreen-upgrade.sh ~/frappe-bench                       # v15 -> v16 (the next major), switch at the end
./bluegreen-upgrade.sh --no-switch ~/frappe-bench           # build and copy only; try it on its own ports
./bluegreen-upgrade.sh switch --bench ~/frappe-bench-v16    # copy the sites again, then switch
./bluegreen-upgrade.sh back   --bench ~/frappe-bench-v16    # back to the old bench
./bluegreen-upgrade.sh status --bench ~/frappe-bench-v16
```

Also `update-bench.sh` → bluegreen. Options: `--to BRANCH` (default: the next major version),
`--name NAME` (default `<old>-v<major>`), `--yes` (with `DB_ROOT_PASSWORD` set).

1. **New bench** `~/<old>-v16`: Python and Node for the new version, `bench init`, its own free ports
   (see [Several benches](#several-benches-on-one-machine)), the old bench's settings (workers, DNS
   multitenancy, mail, ...; not its ports or Redis), and every app on the branch that matches the new
   version. An app without a git remote is cloned from the old bench. If a step fails, run the same
   command again: it continues where it stopped.
2. **Copy** (production: with the old bench in maintenance mode): every site is backed up with its
   files, restored into the new bench under a **new database** (the old database is never changed),
   with the same `site_config.json` (encryption key, domains, certificates), then migrated and
   checked. On a bench that serves sites by port, each site keeps its port.
3. **Switch** (production): the new bench starts under supervisor and must answer on its own web port,
   then nginx is pointed at it and every site must answer through nginx. If anything fails, nginx goes
   back to the old bench, which leaves maintenance mode and is live again. Once the new bench answers,
   the old one is stopped (its files stay) and the `ops.sh` jobs (backups, health checks) move to the
   new bench with its settings.

The downtime is the time to back up, restore and migrate the sites; try first with `--no-switch` to
know how long that takes. `back` switches nginx back to the old bench (after backing up the new
bench's sites): changes made on the new version since the switch are not carried back, because a newer
Frappe database cannot be loaded into the older version. When you are happy with the new bench, remove
the old one with `./remove-bench.sh --bench ~/frappe-bench`; it keeps the certificates, backups and
names the new bench uses. Development benches are copied but not switched: both keep their own ports,
so run `bench start` in whichever you want.

The disk needs room for a second bench and a copy of each database.

## Removing a bench (`remove-bench.sh`)

```bash
./remove-bench.sh                                  # pick the bench, see what goes, type its name to confirm
./remove-bench.sh --bench ~/frappe-bench --dry-run # only show what would be removed
DB_ROOT_PASSWORD='…' ./remove-bench.sh --bench ~/old-bench --yes --confirm old-bench
```

It first shows everything it is about to remove, and nothing happens until you type the bench's name
(or pass `--confirm <name>` with `--yes`). Then:

1. **Final backup** of every site (database, files, `site_config.json` with its encryption key) into
   `~/frappe-backups/<bench>/`. If a backup fails, nothing is removed (`--no-backup` skips it).
2. **Databases**: each site's database and its database user are dropped (MariaDB root password needed).
3. **Services**: the bench's supervisor programs are stopped and removed and its nginx config is
   unlinked (production); in development, `bench start`, its Redis and workers running from the
   bench are stopped. Your shell is never touched, even if it is in the bench directory.
4. **Certificates** of its sites and custom domains are deleted with certbot (`--keep-certs` keeps them).
5. **Cron jobs** that `ops.sh` added for this bench are removed; other cron lines that mention the
   bench's path are shown and removed only if you say so.
6. **`/etc/hosts`** entries added for its sites, the installer's saved state, and the bench directory.

Kept: the backups and restore points (`--delete-backups` deletes them too), the saved passwords in
`~/.frappe-credentials/` unless you agree to delete them (they can hold the MariaDB root password
other benches still use), MariaDB, Redis, nginx and everything else other benches need. Other benches
are not touched. When the last production bench of the user goes, it offers to remove the sudoers
file that `bench setup sudoers` added. Restore a removed site into another bench with `./ops.sh restore`.

## Notebooks (Google Colab and Kaggle)

[![Open In Colab](https://colab.research.google.com/assets/colab-badge.svg)](https://colab.research.google.com/github/BishoyGH/Frappe-Setup-Scripts/blob/main/notebooks/frappe-dev.ipynb)
On Kaggle: **File > Import Notebook > GitHub**, then `BishoyGH/Frappe-Setup-Scripts`, `notebooks/frappe-dev.ipynb`
(and turn on **Settings > Internet**).

**For development only.** The notebook gives you a bench to try Frappe or work on an app without a machine
of your own. The VM is deleted when the session ends, the site runs on the development server, and a tunnel
address is public.

The notebook is a thin layer over `notebook.sh`, which you can also run yourself in any root shell without
systemd (a container, a CI job):

```bash
./notebook.sh up --app-url https://github.com/me/my_app --app-branch develop   # install or restore, app, start, tunnel
./notebook.sh save                    # snapshot to persistent storage
./notebook.sh app --app-url URL       # add another app (GIT_TOKEN for private repositories)
./notebook.sh bench --site dev.localhost migrate
./notebook.sh status | stop | restart | logs | tunnel --stop | autosave --every 30 | credentials
```

What it does:

- **Install**: `install.sh` in development mode, unattended (MariaDB, Redis, uv Python and nvm Node matched to
  the Frappe version, `bench init`, the site in developer mode, your app). Colab and Kaggle run as root, so the
  bench belongs to a user `frappe`, as on a VPS. Ports already taken (Colab's Jupyter listens on 9000, the
  default socket.io port) are moved automatically.
- **Your app**: `bench get-app` + `install-app` through `manage-sites.sh install-app`. For a private
  repository, store an access token as the notebook secret `GIT_TOKEN` (Colab: Secrets; Kaggle: Add-ons >
  Secrets). It goes to git's credential store of the `frappe` user (so `git pull`/`git push` in the app work
  too), is masked in the output and logs, and is never written into a remote URL or a snapshot.
- **Start**: `bench start` in the background with its own Procfile: Redis started separately, the web server
  pinned to the site (so it answers on the proxy's or tunnel's host name), `bench watch` optional (`--no-watch`).
- **Open**: on Colab, the notebook prints Colab's built-in proxy link (works only in your browser). Elsewhere,
  or with `TUNNEL = "cloudflare"`, a Cloudflare quick tunnel (`*.trycloudflare.com`, no account), and the
  site's `host_name` is set to it. Live updates (socket.io) do not pass through either.
- **Snapshots**: the `frappe` user's home (the bench and your uncommitted work, Python, Node, the bench CLI,
  generated passwords) plus the MariaDB data, copied while it runs with `mariadb-backup`, and an SQL dump of
  each site as a fallback. Colab: `MyDrive/frappe-notebook` on Google Drive; Kaggle: `/kaggle/working/frappe-notebook`
  (kept when you save a version or with **Settings > Persistence > Files**; snapshots in an attached dataset,
  `/kaggle/input/*/`, are found too). `up` restores the newest snapshot on a new VM: the system packages are
  installed again (a few minutes), then everything is unpacked. Two snapshots are kept (`save --keep N`);
  `autosave --every MINUTES` saves in the background.

Limits and terms: Colab sessions last up to 12 hours (often less on the free tier) and end after about 90 idle
minutes; Kaggle sessions up to 12 hours. Colab's free tier does not allow web services unrelated to interactive
use or connecting to remote proxies (see the [Colab FAQ](https://research.google.com/colaboratory/faq.html)),
which is why the notebook uses Colab's own proxy there by default. Cloudflare quick tunnels are meant for
testing and development, with no uptime guarantee. Check the terms that apply to you, and stop the tunnel when
you are done (`./notebook.sh tunnel --stop`).

## Unattended installs

Every question can be answered in advance, with flags or with an answers file
([`examples/install.conf`](examples/install.conf)); `--yes` takes the default for anything not
answered. Secrets come from the environment (or the answers file), never from flags, and are masked
in the output and the log.

```bash
# Development bench with ERPNext + HR, site dev.localhost, no questions asked
DB_ROOT_PASSWORD='…' ADMIN_PASSWORD='…' ./install.sh --yes --apps erpnext,hrms --site dev.localhost

# Production server from an answers file (works when started as root on a fresh VPS, too)
DB_ROOT_PASSWORD='…' ADMIN_PASSWORD='…' ./install.sh --yes --config my-server.conf
```

| Variable | Password |
|---|---|
| `DB_ROOT_PASSWORD` | MariaDB root (also read by `manage-sites.sh` and `ops.sh`) |
| `ADMIN_PASSWORD` | Administrator login of the site the installer creates |
| `FRAPPE_USER_PASSWORD` | login password of the Linux user created when started as root |

Unattended runs use these as given and only warn when one looks weak.

`./install.sh --help` lists every flag. Flags win over the answers file. When started as root with
`--yes`, the bench user is created without a password if `FRAPPE_USER_PASSWORD` is not set, and is
given passwordless sudo only while the installer runs.

`update-bench.sh` takes `--yes --action update|upgrade|apps|migrate|build [--to BRANCH] [bench-path]`, e.g. for cron:
`./update-bench.sh --yes --action update ~/frappe-bench`. Other variables: `BENCH_PATH` (bench used by
the update/site/ops scripts), `FSS_LOG_DIR`, `FSS_AUTO_ROLLBACK=0`, `NO_COLOR=1`. For `ops.sh schedule`:
`S3_ENDPOINT`, `S3_REGION`, `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, `S3_BUCKET`, `OFFSITE_CRYPT_PASSWORD`.
`ops.sh schedule` also takes `--verify-at 'DAY HH:MM'` or `--no-verify`, `--updates none|notify|auto` and
`--update-at 'DAY HH:MM'` (DAY is `sun`..`sat` or `daily`), so with `ASSUME_DEFAULTS=1` it needs no
questions: `ASSUME_DEFAULTS=1 DB_ROOT_PASSWORD='…' ./ops.sh schedule --updates auto --update-at 'sun 03:00'`.

## Re-running and resuming

The installer records each finished step in `~/.local/state/frappe-setup-scripts/`. If a run stops
(network failure, a full disk, Ctrl+C), fix the cause and run the same command again: it offers to
resume with the saved answers (automatically with `--yes`) and skips the steps that already finished.
`--resume` forces resuming, `--fresh` starts over. Re-running a finished unattended install does nothing
and exits successfully, so the command is safe to repeat from provisioning tools.

## Logs

Every run of `install.sh`, `update-bench.sh` and `manage-sites.sh` writes a log to
`~/frappe-setup-logs/` (or `$FSS_LOG_DIR`): the full output without colour codes, readable only by you,
with passwords replaced by `****`. The newest 20 logs per script are kept. When a command fails the
error message names the log file.

## Testing

[CI](.github/workflows/ci.yml) runs shellcheck and the offline unit tests (`tests/run-tests.sh`), then
a full unattended install in fresh containers of the newest release of each distro (Ubuntu 24.04 and 26.04,
the two newest LTS releases; Debian 13; Arch Linux), in development and production mode. Each install is
stopped half-way on purpose, resumed, re-run, and then checked by pinging the site.

The update jobs (`tests/container-update.sh`, Ubuntu 24.04 production and Debian 13 development) install
Frappe v15 and run `update-bench.sh --action upgrade --to version-16` with a database trigger that makes
the migration fail half-way, after the code, Python and Node were already switched. The automatic rollback
must bring back the v15 code, Python 3.11, Node 18 and the database (a ToDo created before the upgrade
must still be there) with the site answering again. The same upgrade then runs without the failure and
must leave the bench on v16.

The blue/green jobs (`tests/container-bluegreen.sh`, Ubuntu 24.04 production and Ubuntu 26.04
development) install v15, add a ToDo, and run `bluegreen-upgrade.sh --to version-16`. The new bench must
hold the ToDo in its own database on v16 with the same encryption key, while the old database stays on
v15. In production nginx must serve the new bench (checked with a file only that bench has), then
`back` must bring the old bench back out of maintenance mode, `switch` must go to v16 again, and after
`remove-bench.sh` removes the old bench the new one must still answer. Every install job also ends by
removing its bench with `remove-bench.sh` and checking that its database, services, cron lines and
files are gone.

The notebook jobs (`tests/container-notebook.sh`, Ubuntu 24.04 like Colab and 22.04 like Kaggle, as root without
systemd) runs `notebook.sh up`, checks the site (also with a foreign host name, as through a tunnel), adds a
custom app from a local git repository and calls its whitelisted method, writes a value to the database and
saves a snapshot. A second, brand-new container must then restore that snapshot with `notebook.sh up`
(not install again) and serve the app's code and the value. It also tries a real Cloudflare tunnel, without
failing when that outside service is unreachable. Google Drive, the Colab/Kaggle secrets and Colab's proxy can
only be tried on Colab and Kaggle themselves.

To keep CI fast, the install jobs cache what apt/pacman, uv, pip and yarn download (one cache per distro,
renewed monthly and when `lib/prereqs.sh` or `lib/apps.sh` change); every package is still installed and
every bench still built from scratch. The weekly run uses no cache, so it also catches upstream changes
(Frappe, distro packages, mirrors) the way a fresh machine would. Draft pull requests and changes that
only touch Markdown run no install tests.

To run the same shellcheck and `bash -n` checks on each commit: `pipx install pre-commit && pre-commit install`
(see [.pre-commit-config.yaml](.pre-commit-config.yaml)).

## Layout

```
get.sh              one-line installer (clone or update, then open the menu)
frappe-setup.sh     main menu
install.sh          new bench
update-bench.sh     update / upgrade a bench
manage-sites.sh     site management
bench-config.sh     bench settings (common_site_config.json / site_config.json)
ops.sh              backups, backup checks, restore, rollback, updates, health checks, hardening, domains
bluegreen-upgrade.sh  major upgrade on a second bench, then switch nginx (and back)
remove-bench.sh     remove a bench (final backup, databases, services, cron, certificates, files)
notebook.sh         development bench in a Colab/Kaggle notebook: install/restore, app, background bench start, tunnel, snapshots
notebooks/          the Colab/Kaggle notebook (frappe-dev.ipynb)
lib/common.sh       prompts, OS detection, services, bench helpers
lib/ui.sh           dialog boxes (whiptail/dialog) with plain fallback, validation, passwords, progress, summary box
lib/preflight.sh    system checks (memory, disk, ports, network, DNS) and swap file
lib/prereqs.sh      packages, MariaDB, wkhtmltopdf, uv/Python, nvm/Node, bench, nginx/supervisor
lib/benchconfig.sh  known bench settings, reading/writing the config JSON, value checks
lib/multibench.sh   ports and host names that must not clash between benches
lib/bluegreen.sh    blue/green pairs: pair file, copying configs, moving cron jobs
lib/apps.sh         official app catalog, dependencies, branch matching
lib/ops.sh          backup sets and checks, offsite (rclone), restore points and rollback, upstream commits, health checks, cron
lib/unattended.sh   preset answers (flags / answers file) and resumable steps
lib/resources.sh    disk/memory watchdog, Windows drive checks and other WSL helpers
lib/notebook.sh     notebook helpers: platform, storage, git tokens, Procfile, tunnel, snapshots
examples/           sample answers file for unattended installs
tests/              unit tests and the container install test used by CI
```

## Safety limits

While `install.sh`, `update-bench.sh` and `manage-sites.sh` run, a watchdog checks every 5 seconds:

| Limit | Default | Stops the run when |
| --- | --- | --- |
| `FSS_MIN_FREE_MB` | 2048 | free disk space in the home directory, or on WSL on the Windows drive, drops below it |
| `FSS_MIN_MEM_MB` | 150 | free memory plus free swap stays below it for 15 seconds |
| `FSS_LOG_MAX_MB` | 500 | the run's log grows past it (a command printing the same thing over and over) |

It stops the running command, explains what happened and how to free space, and exits; run the same
command again afterwards and finished steps are skipped. Every minute it also writes a
`# resources ...` line (free disk, memory, swap) to the log, so a log shows how resources changed step
by step. `FSS_GUARD=0` turns the watchdog off.

## WSL

WSL 2 keeps a distro's files in a virtual disk (`ext4.vhdx`) on a Windows drive, usually C:. The file
grows as WSL writes and does not shrink by itself when files are deleted, and inside WSL `df` shows the
virtual disk's maximum size (often 1 TB) instead of the space left on C:. A Frappe bench with ERPNext
needs about 5 to 10 GB while it is installed (packages, node_modules, Python env, download caches, the
database). WSL also uses up to half of Windows' memory by default, and the Linux file cache fills that
up during big downloads and builds. So on WSL the scripts:

- check the free space of the Windows drive that holds the virtual disk (found through `reg.exe`,
  C: if Windows cannot be asked), both before the install and during it (see [Safety limits](#safety-limits))
- refuse to put a bench on a Windows drive (`/mnt/c/...`): keep benches in the Linux home (`/home/<user>`)
- remove Windows folders (`/mnt/c/...`) from `PATH` for the run, so Windows' node, npm or yarn are never
  used and command lookups stay fast
- hand the Linux file cache back to Windows after every install step
- remove the download caches at the end of the install (yarn, uv, npm, pip, apt/pacman), which frees
  a few GB inside WSL (`FSS_CLEAN_CACHES=0` keeps them; `FSS_CLEAN_CACHES=1` cleans on other systems too)
- offer to create `%UserProfile%\.wslconfig` when there is none:

  ```ini
  [wsl2]
  # Most memory WSL may use (the installer picks 4 to 6 GB); Windows keeps the rest.
  memory=6GB
  swap=4GB

  [experimental]
  # Give memory WSL no longer needs (file cache) back to Windows.
  autoMemoryReclaim=gradual
  # Let new virtual disks shrink when files are deleted.
  sparseVhd=true
  ```

  An existing `.wslconfig` is never changed; the installer shows the settings to add instead. The file
  applies after `wsl --shutdown` (in PowerShell), so the installer offers to stop there first.

To give space that WSL no longer uses back to Windows, run in PowerShell (a recent WSL; `wsl --update` updates it):

```powershell
wsl --shutdown
wsl --manage <distro> --set-sparse true   # once; the disk then shrinks as files are deleted
```

Older WSL versions can compact the disk with `Optimize-VHD` (Hyper-V) or `diskpart`'s `compact vdisk`.
`wsl -l -v` lists the distro names.

## Troubleshooting

| Problem | What to do |
| --- | --- |
| Dialog boxes look broken or keys do not work | run with `--plain` |
| A step failed | the error names the step and the log file; with `--quiet` the last lines of output are shown. Fix the cause and run the script again |
| `bench build` is killed / runs out of memory | add swap (the installer offers it when RAM < 4 GB) or more RAM; on WSL set `memory` and `swap` in `.wslconfig` (see [WSL](#wsl)) |
| "Safety stop" | the disk (on WSL the Windows drive) or memory ran low, or a command printed endlessly; the message says which. Free space, then run the same command again (see [Safety limits](#safety-limits)) |
| WSL filled C: | see [WSL](#wsl): clean caches, then `wsl --manage <distro> --set-sparse true` |
| `bench start` says a port is in use | another bench or service uses one of the bench's ports; `./frappe-setup.sh` lists each bench's web port, `./frappe-setup.sh check` shows what listens, and `./bench-config.sh` changes the bench's ports (see [Several benches](#several-benches-on-one-machine)) |
| Let's Encrypt fails | the domain must resolve to this server and ports 80/443 must be open; retry from `manage-sites.sh` → https |

## Notes

- Production on WSL works, but WSL is not meant to host a public server.
- Let's Encrypt needs a public domain whose DNS already points to the machine, and ports 80/443 open.
- Frappe supports upgrading one major version at a time (v14 → v15 → v16).
