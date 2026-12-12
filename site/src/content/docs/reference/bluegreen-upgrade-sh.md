---
title: "bluegreen-upgrade.sh"
description: "Reference for bluegreen-upgrade.sh: a major Frappe upgrade on a second bench, with a fast switch and switch-back."
---

Blue/green major upgrade: build a new bench on the new Frappe version next to the old one, copy every site into it,
migrate them there, then switch nginx over. The old bench is left as it was (stopped, in maintenance mode), so going
back is one command and takes seconds.

```bash
./bluegreen-upgrade.sh [options] [old-bench-path]          # build the new bench, copy, switch
./bluegreen-upgrade.sh switch [--bench NEW] [--yes]         # copy the sites again and switch (after --no-switch)
./bluegreen-upgrade.sh back   [--bench NEW] [--yes]         # switch back to the old bench
./bluegreen-upgrade.sh status [--bench NEW]
```

## Options for the first form

| Option | Meaning |
| --- | --- |
| `--to BRANCH` | Frappe branch of the new bench (default: the next major version) |
| `--name NAME` | directory name of the new bench (default: `<old>-v<major>`) |
| `--no-switch` | build and copy only, to try the new bench on its own ports first |
| `--yes` | do not ask; `DB_ROOT_PASSWORD` must be set |

## Notes

- Development benches are copied but never switched: both benches keep their own ports.
- Use `remove-bench.sh` to remove the old bench once the new one is confirmed.
