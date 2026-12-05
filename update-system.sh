#!/usr/bin/env bash
# update-system.sh — Full Arch update: out-of-tree module check, news check, snapshot,
# pacman + AUR, NVIDIA DKMS check, pinned-driver check, Flatpak, NVIDIA Flatpak
# runtime check, and reboot reminder.
#
# Usage:
#   update-system                    full update (NVIDIA stays pinned via IgnorePkg)
#   update-system --modules          only check/rebuild out-of-tree kernel modules
#                                    (run this after rebooting into a new kernel)
#   update-system --nvidia           deliberately upgrade the pinned NVIDIA driver
#                                    to the repo version (run a full update first)
#   update-system --nvidia <ver>     switch the NVIDIA driver to <ver> from the
#                                    pacman cache, e.g. --nvidia 620.73.04
set -euo pipefail

bold=$'\e[1m'; green=$'\e[32m'; yellow=$'\e[33m'; red=$'\e[31m'; reset=$'\e[0m'
step() { echo; echo "${bold}${green}==>${reset}${bold} $*${reset}"; }
warn() { echo "${yellow}  ! $*${reset}"; }
fail() { echo "${red}  ✗ $*${reset}"; }

# Packages whose update means a reboot (and possibly game issues) is coming
WATCH_PKGS="linux linux-headers nvidia-open-dkms nvidia-utils lib32-nvidia-utils mesa lib32-mesa linux-firmware"

# NVIDIA packages that must always move together, at the same version
NVIDIA_PKGS=(nvidia-open-dkms nvidia-utils lib32-nvidia-utils)
PKG_CACHE=/var/cache/pacman/pkg

# Non-DKMS AUR packages that ship kernel modules built for ONE kernel version.
# Format: "package:module" — module is checked for the running kernel and the
# package is rebuilt when it's missing.
MODULE_PKGS=("linux-switch2:hid-switch2")

# AUR helper: paru preferred, yay supported
if command -v paru >/dev/null; then
  AUR_HELPER=paru;  AUR_REBUILD=(--rebuild)
elif command -v yay >/dev/null; then
  AUR_HELPER=yay;   AUR_REBUILD=(--rebuildall)
else
  AUR_HELPER="";    AUR_REBUILD=()
fi

pkg_versions() {
  for p in $WATCH_PKGS; do pacman -Q "$p" 2>/dev/null || true; done
}

take_snapshot() {
  step "Creating Timeshift snapshot"
  if command -v timeshift >/dev/null; then
    sudo timeshift --create --comments "$1 $(date +%F_%H%M)" --tags O \
      || warn "Snapshot failed — continuing anyway"
  else
    warn "Timeshift not installed — no snapshot taken"
  fi
}

# Rebuild out-of-tree modules that are missing for the running kernel.
# These packages build against the RUNNING kernel, so this only works
# after you've rebooted into the new one.
check_kernel_modules() {
  local kver; kver=$(uname -r)
  step "Checking out-of-tree kernel modules for ${kver}"

  if [[ ! -d "/usr/lib/modules/${kver}" ]]; then
    warn "Running kernel ${kver} was replaced by an update — reboot first,"
    warn "then run: update-system --modules"
    return 0
  fi

  local entry pkg mod
  for entry in "${MODULE_PKGS[@]}"; do
    pkg=${entry%%:*}; mod=${entry##*:}
    pacman -Q "$pkg" >/dev/null 2>&1 || continue

    if modinfo -k "$kver" "$mod" >/dev/null 2>&1; then
      echo "  ✓ ${pkg}: ${mod} present for ${kver}"
    else
      warn "${pkg}: ${mod} missing for ${kver} — rebuilding"
      if [[ -z "$AUR_HELPER" ]]; then
        fail "No AUR helper (paru/yay) found — rebuild ${pkg} manually"
        continue
      fi
      if "$AUR_HELPER" -S "${AUR_REBUILD[@]}" --noconfirm "$pkg"; then
        sudo depmod -a "$kver"
        sudo modprobe "$mod" || warn "modprobe ${mod} failed — check dmesg"
        echo "  ✓ ${pkg} rebuilt — replug the device"
      else
        fail "Rebuild of ${pkg} failed"
      fi
    fi
  done
}

# The NVIDIA driver is pinned but the kernel is not: a new kernel can be too
# new for the pinned driver. Make sure DKMS built nvidia for every installed
# kernel, otherwise rebooting may leave you without a graphical session.
check_nvidia_dkms() {
  pacman -Q nvidia-open-dkms >/dev/null 2>&1 || return 0
  step "Checking NVIDIA DKMS module for installed kernels"
  local kdir kver ok=1
  for kdir in /usr/lib/modules/*/; do
    kver=$(basename "$kdir")
    [[ -f "${kdir}vmlinuz" ]] || continue          # skip leftover dirs
    if dkms status -m nvidia -k "$kver" 2>/dev/null | grep -q 'installed'; then
      echo "  ✓ nvidia built for ${kver}"
    else
      fail "nvidia is NOT built for ${kver}"
      ok=0
    fi
  done
  if ((ok == 0)); then
    fail "${bold}Do not reboot yet.${reset}${red} Check: sudo dkms autoinstall  (and that linux-headers is installed)"
    fail "If the pinned driver doesn't support the new kernel, upgrade it with: update-system --nvidia"
  fi
}

# Tell you when the repo has a newer driver than the pinned one (never installs it)
check_pinned_nvidia() {
  pacman -Q nvidia-utils >/dev/null 2>&1 || return 0
  pacman-conf IgnorePkg | grep -qx nvidia-utils || return 0
  step "Checking pinned NVIDIA driver"
  local inst repo
  inst=$(pacman -Q nvidia-utils | awk '{print $2}')
  repo=$(pacman -Si nvidia-utils 2>/dev/null | awk '/^Version/{print $3; exit}')
  if [[ -n "$repo" ]] && (( $(vercmp "$repo" "$inst") > 0 )); then
    warn "Pinned: ${inst}   Available: ${repo}"
    warn "Check reports before upgrading, then run: update-system --nvidia"
  else
    echo "  ✓ Pinned ${inst} (no newer driver in the repo)"
  fi
}

# Make sure Flatpak has the NVIDIA runtime matching the system driver
check_flatpak_nvidia() {
  step "Checking NVIDIA Flatpak runtime"
  if pacman -Q nvidia-utils >/dev/null 2>&1; then
    local drv tag rt
    drv=$(pacman -Q nvidia-utils | awk '{print $2}' | cut -d- -f1)   # e.g. 620.73.04
    tag=${drv//./-}                                                    # e.g. 620-73-04
    local missing=()
    for rt in GL GL32; do
      flatpak list --runtime --columns=application | grep -qx "org.freedesktop.Platform.${rt}.nvidia-${tag}" \
        || missing+=("org.freedesktop.Platform.${rt}.nvidia-${tag}")
    done
    if ((${#missing[@]})); then
      warn "Missing Flatpak NVIDIA runtime(s) for driver ${drv} — installing"
      flatpak install -y flathub "${missing[@]}" || fail "Install failed — Flatpak games will use software rendering!"
    else
      echo "  ✓ Flatpak NVIDIA runtimes match driver ${drv}"
    fi
  else
    echo "  (no nvidia-utils installed, skipping)"
  fi
}

# Deliberately change the pinned NVIDIA driver: repo version, or <ver> from cache
switch_nvidia() {
  local ver=${1:-} p
  take_snapshot "pre-nvidia${ver:+-$ver}"

  if [[ -n "$ver" ]]; then
    step "Switching NVIDIA driver to ${ver} from the pacman cache"
    local files=() f
    for p in "${NVIDIA_PKGS[@]}"; do
      f=$(compgen -G "${PKG_CACHE}/${p}-${ver}-*-x86_64.pkg.tar.zst" | head -n1 || true)
      [[ -n "$f" ]] || { fail "${p} ${ver} not in ${PKG_CACHE} — aborting"; exit 1; }
      files+=("$f")
    done
    sudo pacman -U "${files[@]}"
  else
    step "Upgrading NVIDIA driver to the repo version"
    warn "pacman will say these packages are in IgnorePkg — answer Y to install anyway"
    sudo pacman -S "${NVIDIA_PKGS[@]}"
  fi

  check_nvidia_dkms
  check_flatpak_nvidia
  step "Done"
  warn "Reboot, then clear the shader cache: rm -rf ~/.cache/nvidia/*"
  warn "If games break, boot the Timeshift snapshot or run: update-system --nvidia <old version>"
}

case "${1:-}" in
  --modules) check_kernel_modules; exit 0 ;;
  --nvidia)  switch_nvidia "${2:-}"; exit 0 ;;
esac

# 0. Catch modules missing since the last kernel update + reboot
check_kernel_modules

# 1. Arch news — manual intervention notices show up here
step "Checking Arch Linux news"
if [[ -n "$AUR_HELPER" ]]; then
  "$AUR_HELPER" -Pw || true
  read -rp "Read the news above? Continue with the update? [Y/n] " ans
  [[ "${ans,,}" == "n" ]] && { echo "Aborted."; exit 0; }
else
  warn "No AUR helper found — check https://archlinux.org/news/ manually"
fi

# 2. Snapshot before touching anything
take_snapshot "pre-update"

before=$(pkg_versions)

# 3. Repo + AUR packages (pinned NVIDIA packages are skipped by IgnorePkg)
step "Updating repo and AUR packages"
if [[ -n "$AUR_HELPER" ]]; then
  "$AUR_HELPER" -Syu
else
  warn "No AUR helper found — updating repo packages only"
  sudo pacman -Syu
fi

after=$(pkg_versions)

# 4. NVIDIA: module built for every kernel? newer driver available?
check_nvidia_dkms
check_pinned_nvidia

# 5. Flatpak apps and runtimes
step "Updating Flatpaks"
flatpak update -y

# 6. Flatpak NVIDIA runtime matching the system driver
check_flatpak_nvidia

# 7. Leftover config files
step "Checking for .pacnew files"
pacnew=$(find /etc -name "*.pacnew" 2>/dev/null || true)
if [[ -n "$pacnew" ]]; then
  warn "Found .pacnew files — review with: sudo DIFFPROG='diff -u' pacdiff"
  echo "$pacnew" | sed 's/^/    /'
else
  echo "  ✓ None"
fi

# 8. Summary + reboot reminder
step "Summary"
changed=$(diff <(echo "$before") <(echo "$after") | grep '^>' | sed 's/^> /    /' || true)
if [[ -n "$changed" ]]; then
  warn "Kernel/GPU-related packages changed:"
  echo "$changed"
  warn "Reboot before gaming. Expect some shader recompilation stutter on first launch."
  if echo "$changed" | grep -qE '^\s*linux '; then
    warn "Kernel changed — after rebooting, run: ${bold}update-system --modules${reset}${yellow}"
    warn "(rebuilds linux-switch2 so the Switch 2 controller works again)"
  fi
else
  echo "  ✓ No kernel/driver changes — no reboot needed"
fi
