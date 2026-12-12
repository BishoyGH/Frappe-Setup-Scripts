---
title: "WSL notes"
description: "Running the scripts and benches under WSL 2 on Windows, memory and disk limits, and reclaiming space."
---

WSL 2 keeps a distro's files in a virtual disk (`ext4.vhdx`) on a Windows drive, usually C:. The file grows as
WSL writes and does not shrink by itself. Inside WSL, `df` shows the virtual disk's maximum size, not the space
left on C:. A bench with ERPNext needs about 5 to 10 GB while installed.

## What the scripts do on WSL

- check the free space of the Windows drive that holds the virtual disk, before and during an install
- refuse to put a bench on a Windows drive (`/mnt/c/...`): keep benches in the Linux home
- remove Windows folders from `PATH` for the run, so Windows' node, npm or yarn are never used
- hand the Linux file cache back to Windows after each install step
- remove download caches at the end of an install (`FSS_CLEAN_CACHES=0` keeps them)
- offer to create `%UserProfile%\.wslconfig` when there is none

## Settings that help

```ini
[wsl2]
memory=6GB
swap=4GB

[experimental]
autoMemoryReclaim=gradual
sparseVhd=true
```

The file applies after `wsl --shutdown`. An existing `.wslconfig` is never changed by the scripts.

## Giving space back to Windows

In PowerShell:

```powershell
wsl --shutdown
wsl --manage <distro> --set-sparse true   # once; the disk then shrinks as files are deleted
```

Older WSL versions can compact the disk with `Optimize-VHD` (Hyper-V) or `diskpart`'s `compact vdisk`.
`wsl -l -v` lists the distro names.

## The Windows portable image

`1-build.bat` builds in a distro with systemd enabled, then exports `ext4.vhdx`. `2-restore.bat` registers that
file in place. Keep the image on a drive with room to grow, and remember that it contains the build's
passwords until the restore rotates them.
