---
title: "bench-config.sh"
description: "Reference for bench-config.sh: show and change bench-wide and per-site settings, with checks."
---

View and change a bench's settings (`common_site_config.json`, or one site's `site_config.json`): developer mode,
workers, ports, Redis, nginx behaviour, maintenance mode and any other key. Values are checked before they are saved,
and the bench is restarted (production) when needed.

```bash
./bench-config.sh [--plain] [bench-path]                       # menu
./bench-config.sh show  [--bench PATH] [--site NAME] [--all]
./bench-config.sh set   KEY=VALUE... [--bench PATH] [--site NAME] [--no-restart] [--yes]
./bench-config.sh unset KEY...       [--bench PATH] [--site NAME] [--no-restart] [--yes]
```

## Options for show, set and unset

| Option | Meaning |
| --- | --- |
| `--bench PATH` | the bench (asked when there are several; required with `--yes`) |
| `--site NAME` | change one site's `site_config.json` instead of the bench-wide file |
| `--all` | show: also list keys this script does not know (secrets stay hidden) |
| `--no-restart` | set and unset: do not restart or reload a production bench afterwards |
| `-y`, `--yes` | do not ask anything |

## Settings it knows

Scope is "bench" (bench-wide only), "site" (per site only), or both.

| Key | Type | Scope | Meaning |
| --- | --- | --- | --- |
| `developer_mode` | on/off | both | edit DocTypes, full tracebacks (keep off on live servers) |
| `maintenance_mode` | on/off | site | only Administrator can use the site |
| `pause_scheduler` | on/off | both | pause scheduled jobs |
| `disable_scheduler` | on/off | both | turn the scheduler off |
| `server_script_enabled` | on/off | both | allow Server Scripts and API scripts |
| `host_name` | url | site | public URL used in emails, prints and background jobs |
| `skip_setup_wizard` | on/off | site | skip the setup wizard on new sites |
| `mute_emails` | on/off | both | do not send any email (test and staging sites) |
| `mail_server`, `mail_port`, `use_tls`, `use_ssl`, `mail_login`, `mail_password` | | bench | SMTP settings |
| `auto_email_id`, `email_sender_name`, `error_report_email` | | both | sender and report addresses |
| `deny_multiple_sessions`, `deny_multiple_logins` | on/off | both | session limits |
| `allow_cors`, `allowed_referrers` | list | both | origins that may call the API or skip the CSRF check |
| `ignore_csrf` | on/off | both | turn CSRF protection off (tests only) |
| `rate_limit` | json | both | request rate limit, e.g. `{"limit": 600, "window": 3600}` |
| `encryption_key` | secret | site | key that encrypts stored passwords (changing it makes them unreadable) |
| `backup_encryption_key` | secret | bench | key that encrypts backups |
| `install_apps` | list | site | apps installed on new sites and on reinstall and restore |
| `admin_password` | secret | bench | Administrator password used for new sites |

Any other key can be set too: numbers, true/false and JSON (`[..]` or `{..}`) are stored as such, anything else as text.
Run `./bench-config.sh --help` for the complete list.
