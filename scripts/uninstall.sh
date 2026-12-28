#!/bin/bash
# uninstall.sh — Cleanly remove the Maxwell driver stack and rebuild Aux KC.
set -euo pipefail

if [ "$(id -u)" != 0 ]; then
  echo "ERROR: Must run as root: sudo bash $0 $*" >&2
  exit 1
fi

MODE="all"
while [ $# -gt 0 ]; do
  case "$1" in
    --all)        MODE="all"; shift ;;
    --metal-only) MODE="metal"; shift ;;
    -h|--help)
      cat <<USAGE
Usage: sudo $0 [--all | --metal-only]

Options:
  --all         Remove all 6 kexts + /Library/GPUBundles/{NVMTLDriver.bundle, nvmtl, nvmtl-allow.txt} (default)
  --metal-only  Remove only NVAccel.kext + /Library/GPUBundles/* (keeps 387 RM + NVRMLegacy)
USAGE
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

echo "== Removing /Library/GPUBundles components =="
rm -rf /Library/GPUBundles/NVMTLDriver.bundle \
       /Library/GPUBundles/nvmtl \
       /Library/GPUBundles/nvmtl-allow.txt

if [ "$MODE" = "metal" ]; then
  KEXTS=(NVAccel)
else
  KEXTS=(NVAccel NVRMLegacy NVDAStartupWeb NVDAResmanWeb NVDAGM100HalWeb NVDAGP100HalWeb)
fi

echo "== Removing kexts from /Library/Extensions =="
for k in "${KEXTS[@]}"; do
  if [ -d "/Library/Extensions/${k}.kext" ]; then
    rm -rf "/Library/Extensions/${k}.kext"
    echo "  Removed /Library/Extensions/${k}.kext"
  fi
done

echo "== Rebuilding Auxiliary Kernel Collection =="
kmutil install --update-all --check-rebuild || true

echo ""
echo "DONE ($MODE). Remove 'nvaccel=1' from OpenCore boot-args if no longer needed, then reboot."
