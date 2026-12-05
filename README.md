# update-system
 
A one-command full update for Arch Linux gaming setups. It updates repo, AUR and Flatpak packages together, keeps a known-good NVIDIA driver pinned, and checks for the problems that tend to break games after an update.
 
## Why
 
On Arch, the system updates fine but games break afterwards in ways that are hard to trace:
 
- **NVIDIA driver regressions** land on day one. A new driver can crash games (for example inside the driver's shader compiler) even though nothing else changed. Pinning a working driver and upgrading it on purpose avoids this.
- **A new kernel can be too new for a pinned driver.** If DKMS fails to build the NVIDIA module for it, rebooting can leave you without a graphical session.
- **Flatpak apps fall back to software rendering** after an NVIDIA driver change. Flatpaks don't use the host driver. They need a matching `GL`/`GL32` NVIDIA runtime at the exact same version, and nothing warns you when it's missing.
- **Out-of-tree kernel modules disappear** after a kernel update. Non-DKMS AUR packages build modules for one kernel version only, so the device (for example a controller) silently stops working.
- **Manual interventions** announced in the Arch news get missed.
- **`.pacnew` files** pile up unnoticed.
 
This script handles all of that in a single run.
 
## What it does
 
| Step | Description |
|------|-------------|
| 0 | Checks that out-of-tree kernel modules exist for the running kernel and rebuilds their packages if they don't |
| 1 | Shows unread Arch Linux news and asks whether to continue |
| 2 | Creates a Timeshift snapshot before any changes |
| 3 | Updates repo and AUR packages (`paru -Syu` or `yay -Syu`). Pinned NVIDIA packages are skipped |
| 4 | Checks that DKMS built the NVIDIA module for every installed kernel, and tells you when the repo has a newer driver than the pinned one (without installing it) |
| 5 | Updates Flatpak apps and runtimes |
| 6 | Verifies Flatpak has the NVIDIA `GL` and `GL32` runtimes matching the system driver, and installs them if missing |
| 7 | Lists `.pacnew` files that need merging |
| 8 | Summarises kernel and GPU package changes and tells you when to reboot and rebuild modules |
 
## Requirements
 
- Arch Linux (or an Arch-based distro)
- An AUR helper: [`paru`](https://github.com/Morganamilo/paru) (preferred) or [`yay`](https://github.com/Jguer/yay). The script detects which one is installed and uses it for AUR updates, news and module rebuilds. Without either, it falls back to `pacman` for repo updates only.
- `flatpak`
- `linux-headers` for your kernel, so DKMS can build the NVIDIA module
- [`timeshift`](https://github.com/linuxmint/timeshift) *(optional)*. Use btrfs mode for fast snapshots.
- `pacman-contrib` *(optional)*, which provides `pacdiff` for merging `.pacnew` files
 
## Installation
 
```bash
git clone https://github.com/<your-user>/update-system.git
cd update-system
install -Dm755 update-system.sh ~/.local/bin/update-system
```
 
Make sure `~/.local/bin` is in your `PATH`:
 
```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc   # or ~/.zshrc
```
 
### Pin the NVIDIA driver
 
Add this under `[options]` in `/etc/pacman.conf`:
 
```ini
IgnorePkg = nvidia-open-dkms nvidia-utils lib32-nvidia-utils
```
 
If you use other NVIDIA packages that must match the driver version (for example `nvidia-settings` or `opencl-nvidia`), add them here and to `NVIDIA_PKGS` in the script.
 
The pinned-driver check only runs when `nvidia-utils` is in `IgnorePkg`. Without the pin, the driver simply updates with everything else.
 
## Usage
 
```bash
update-system                    # full update (NVIDIA stays pinned)
update-system --modules          # only check and rebuild out-of-tree kernel modules
update-system --nvidia           # upgrade the pinned NVIDIA driver to the repo version
update-system --nvidia <ver>     # switch the NVIDIA driver to <ver> from the pacman cache
```
 
### Changing the NVIDIA driver
 
A normal run never touches the pinned driver. When a newer one is available, it tells you:
 
```
! Pinned: 620.73.04-1   Available: 620.90.01-1
! Check reports before upgrading, then run: update-system --nvidia
```
 
`--nvidia` takes a Timeshift snapshot, installs all NVIDIA packages together at the same version, checks the DKMS build and installs the matching Flatpak runtimes. pacman will say the packages are in `IgnorePkg`; answer `Y` to install them anyway. Run a full `update-system` first so the package databases are current.
 
If the new driver breaks something, go back to the previous one from the cache:
 
```bash
ls /var/cache/pacman/pkg/ | grep nvidia-utils    # see which versions are cached
update-system --nvidia 620.73.04
```
 
After any driver change, reboot and clear the shader cache:
 
```bash
rm -rf ~/.cache/nvidia/*
```
 
Keep a few old versions in the cache. If you run `paccache`, use `paccache -rk3` or similar, not `-rk1`.
 
### After a kernel update
 
The script checks that the NVIDIA DKMS module was built for every installed kernel. If one is missing, it tells you **not to reboot yet**:
 
```
✗ nvidia is NOT built for 7.4.1-arch1-1
✗ Do not reboot yet. Check: sudo dkms autoinstall  (and that linux-headers is installed)
```
 
If the pinned driver doesn't support the new kernel, upgrade the driver with `update-system --nvidia`.
 
Out-of-tree module packages build against the **running** kernel, so they can't be rebuilt correctly until you've rebooted into the new one. The script tells you when this applies:
 
```
! Kernel changed — after rebooting, run: update-system --modules
```
 
Running a full `update-system` after the reboot also works, because step 0 runs the module check first.
 
## Configuration
 
Edit the variables at the top of the script.
 
### `WATCH_PKGS`
 
Packages whose changes trigger the reboot reminder:
 
```bash
WATCH_PKGS="linux linux-headers nvidia-open-dkms nvidia-utils lib32-nvidia-utils mesa lib32-mesa linux-firmware"
```
 
If you use another kernel (for example `linux-lts` or `linux-zen`), add it and its headers here, and update the `linux ` pattern in the summary step that triggers the `--modules` reminder.
 
### `NVIDIA_PKGS`
 
NVIDIA packages that `--nvidia` installs together, always at the same version:
 
```bash
NVIDIA_PKGS=(nvidia-open-dkms nvidia-utils lib32-nvidia-utils)
```
 
Keep this list in sync with `IgnorePkg` in `/etc/pacman.conf`.
 
### `MODULE_PKGS`
 
Non-DKMS packages that ship kernel modules, written as `package:module`. The script checks that each module exists for the running kernel and rebuilds the package if it doesn't:
 
```bash
MODULE_PKGS=("linux-switch2:hid-switch2")
```
 
To find the module name for a package, run:
 
```bash
pacman -Ql <package> | grep '\.ko'
```
 
DKMS packages (such as `nvidia-open-dkms`) don't need to be listed here, because DKMS rebuilds them automatically for every installed kernel. The script checks that build separately.
 
## Limitations
 
- **Non-DKMS modules exist for one kernel at a time.** If you boot a fallback kernel (for example LTS), the module is missing there until you run `update-system --modules` on that kernel, which then removes it from the other one. Switching the package to DKMS is the proper long-term fix.
- **A pinned driver eventually falls behind the kernel.** Very new kernels may need a newer driver. The DKMS check catches this before you reboot, but don't leave the driver pinned for months.
- **`--nvidia <ver>` only works with versions still in the pacman cache.** For older versions, use the [Arch Linux Archive](https://archive.archlinux.org/) or the AUR `downgrade` tool.
- **The NVIDIA checks assume `nvidia-open-dkms` and `nvidia-utils`.** Systems without NVIDIA skip these steps.
- **Timeshift snapshots need root**, so you'll be asked for your `sudo` password.
 
## License
 
MIT
 