---
title: "Production setup"
description: "Turn a machine into a production server with a domain, HTTPS, backups, health checks and hardening."
---

## Install in production mode

```bash
./install.sh            # choose "production" when asked
```

Production mode runs the bench under supervisor, serves it through nginx, and can request a Let's Encrypt
certificate. Use a real domain for the site:

- the domain's DNS must already point to the server
- ports 80 and 443 must be open
- set an email for the certificate in the answers file (`LETSENCRYPT_EMAIL`), or choose it later with
  `manage-sites.sh` → HTTPS

## Operations

```bash
./ops.sh status        # services, workers, sites, scheduler, disk, backups, certificates
./ops.sh schedule      # automatic backups, weekly test restores, health checks
./ops.sh secure        # firewall, fail2ban, swap, automatic security updates, MariaDB tuning
./ops.sh domain        # add or remove a custom domain on a site (with HTTPS)
./ops.sh ssl           # certificate expiry and automatic renewal
```

Set alerts with a webhook when you run `schedule`, so a failed backup or a failed health check reaches you.

## Settings

```bash
./bench-config.sh show --all
./bench-config.sh set developer_mode=off maintenance_mode=off
```

Developer mode must be off on a live server. Secrets (mail password, encryption keys) are hidden in `show`.
See the [bench-config.sh reference](../../reference/bench-config-sh/).

## Limits

WSL is not meant to host a public server (see [WSL notes](../wsl/)). Upgrade one major version at a time.
For a major upgrade, use the blue/green method (see [updating](../updating/)).
