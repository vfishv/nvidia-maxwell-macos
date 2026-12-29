#!/bin/bash
# 03-install.sh — Safely verify, stage, and install all 6 kexts + /Library/GPUBundles
# on macOS 12 Monterey.
#
# Safety guarantees:
#   1. Runs an offline 6-kext `kmutil create -n aux` pre-link check FIRST.
#      If ANY symbol fails to link against the running kernel collections,
#      the script aborts with zero changes to /Library/Extensions or /Library/GPUBundles.
#   2. Installs NVMTLDriver.bundle, nvmtl/*, and every .kext via atomic new-inode
#      replacement (ditto -> .new -> chown/chmod -> rm -> mv) to avoid XNU
#      cs_mtime != mtime SIGKILL crashes.
set -euo pipefail

if [ "$(id -u)" != 0 ]; then
  echo "ERROR: Must run as root: sudo bash $0 $*" >&2
  exit 1
fi

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
STAGE_DIR="${STAGE_DIR:-$REPO_DIR/work/stage}"
DRY_RUN=0
OVERWRITE_ALLOW=0

while [ $# -gt 0 ]; do
  case "$1" in
    --stage)           STAGE_DIR="${2:?--stage requires a directory}"; shift 2 ;;
    --dry-run)         DRY_RUN=1; shift ;;
    --overwrite-allow) OVERWRITE_ALLOW=1; shift ;;
    -h|--help)
      cat <<USAGE
Usage: sudo $0 [--stage <dir>] [--dry-run] [--overwrite-allow]

Options:
  --stage <dir>      Staged artifacts directory (default: '$STAGE_DIR')
  --dry-run          Run ONLY the offline 6-kext kmutil pre-link check; modify nothing
  --overwrite-allow  Replace existing /Library/GPUBundles/nvmtl-allow.txt
USAGE
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

KEXT_SRC="$STAGE_DIR/kexts"
GPU_SRC="$STAGE_DIR/GPUBundles"
KEXTS=(NVDAStartupWeb NVDAResmanWeb NVDAGM100HalWeb NVDAGP100HalWeb NVRMLegacy NVAccel)

for k in "${KEXTS[@]}"; do
  [ -d "$KEXT_SRC/${k}.kext" ] || { echo "ERROR: Missing $KEXT_SRC/${k}.kext" >&2; exit 1; }
done

echo "== 1. Offline 6-kext kmutil pre-link gate (read-only) =="
TL=$(mktemp -d /var/tmp/nv-maxwell-prelink.XXXXXX)
trap 'rm -rf "$TL"' EXIT
mkdir -p "$TL/repo"

for existing in /Library/Extensions/*.kext; do
  [ -d "$existing" ] || continue
  base=$(basename "$existing" .kext)
  skip=0
  for k in "${KEXTS[@]}"; do
    [ "$base" = "$k" ] && skip=1 && break
  done
  [ "$skip" = 0 ] && cp -R "$existing" "$TL/repo/"
done
for k in "${KEXTS[@]}"; do
  cp -R "$KEXT_SRC/${k}.kext" "$TL/repo/"
done
chown -R root:wheel "$TL/repo"
chmod -R go-w "$TL/repo"

TL_ARGS=()
for k in "${KEXTS[@]}"; do
  TL_ARGS+=(-p "$TL/repo/${k}.kext")
done

kmutil create -n aux --volume-root / \
  -B /System/Library/KernelCollections/BootKernelExtensions.kc \
  -S /System/Library/KernelCollections/SystemKernelExtensions.kc \
  --repository "$TL/repo" "${TL_ARGS[@]}" -A "$TL/aux.kc" -z

echo "OK: Offline aux.kc built ($(stat -f %z "$TL/aux.kc") bytes)"
kmutil inspect -a x86_64 -A "$TL/aux.kc" | grep -E "nvidia|nullmoth" || true

if [ "$DRY_RUN" = 1 ]; then
  echo "DRY-RUN complete. No system files were modified."
  exit 0
fi

atomic_install_dir() {
  local src="$1" dst="$2"
  rm -rf "${dst}.new"
  ditto "$src" "${dst}.new"
  chown -R root:wheel "${dst}.new"
  chmod -R go-w "${dst}.new"
  rm -rf "$dst"
  mv "${dst}.new" "$dst"
}

atomic_install_file() {
  local src="$1" dst="$2" mode="$3"
  rm -f "${dst}.new"
  ditto "$src" "${dst}.new"
  chown root:wheel "${dst}.new"
  chmod "$mode" "${dst}.new"
  rm -f "$dst"
  mv "${dst}.new" "$dst"
}

echo "== 2. Installing /Library/GPUBundles (atomic new-inode replacement) =="
mkdir -p /Library/GPUBundles/nvmtl/aircache /Library/GPUBundles/nvmtl/spvcache
chown root:wheel /Library/GPUBundles /Library/GPUBundles/nvmtl
chmod 755 /Library/GPUBundles /Library/GPUBundles/nvmtl
chmod 1777 /Library/GPUBundles/nvmtl/aircache /Library/GPUBundles/nvmtl/spvcache

[ -d "$GPU_SRC/NVMTLDriver.bundle" ] || { echo "ERROR: Missing $GPU_SRC/NVMTLDriver.bundle" >&2; exit 1; }
atomic_install_dir "$GPU_SRC/NVMTLDriver.bundle" "/Library/GPUBundles/NVMTLDriver.bundle"

for f in libvulkan_nouveau.dylib libvulkan.1.dylib libnvmtl_translate.dylib libnvmtl_osver.dylib; do
  [ -f "$GPU_SRC/nvmtl/$f" ] || { echo "ERROR: Missing $GPU_SRC/nvmtl/$f" >&2; exit 1; }
  atomic_install_file "$GPU_SRC/nvmtl/$f" "/Library/GPUBundles/nvmtl/$f" 755
done
ln -sf libvulkan.1.dylib /Library/GPUBundles/nvmtl/libvulkan.dylib
atomic_install_file "$GPU_SRC/nvmtl/nvk_icd.json" "/Library/GPUBundles/nvmtl/nvk_icd.json" 644

if [ ! -f /Library/GPUBundles/nvmtl-allow.txt ] || [ "$OVERWRITE_ALLOW" = 1 ]; then
  atomic_install_file "$GPU_SRC/nvmtl-allow.txt" "/Library/GPUBundles/nvmtl-allow.txt" 644
else
  echo "  Preserving existing /Library/GPUBundles/nvmtl-allow.txt (pass --overwrite-allow to replace)"
fi

echo "== 3. Installing 6 kexts to /Library/Extensions =="
for k in "${KEXTS[@]}"; do
  atomic_install_dir "$KEXT_SRC/${k}.kext" "/Library/Extensions/${k}.kext"
  echo "  Installed /Library/Extensions/${k}.kext"
done

echo "== 4. Triggering Auxiliary Kernel Collection rebuild =="
LOAD_ARGS=()
for k in "${KEXTS[@]}"; do
  LOAD_ARGS+=(-p "/Library/Extensions/${k}.kext")
done
kmutil load "${LOAD_ARGS[@]}" || true

echo "== Auxiliary Kernel Collection status =="
ls -lh /Library/KernelCollections/AuxiliaryKernelExtensions.kc 2>/dev/null || true

cat <<'NEXT'

=== NEXT STEPS ===
1. If System Preferences > Security & Privacy > General shows a prompt that
   system software from NVIDIA / NullMoth was blocked, click "Allow" (允许).
2. Ensure your OpenCore config.plist boot-args includes:
     nvda_drv_vrl=1 nvrmlchan=2 gfxrst=4 agdpmod=pikera nvaccel=1 amfi=0x80 ipc_control_port_options=0
   and does NOT have `nv_disable=1` or `-wegnoegpu` (or SSDT/DeviceProperties disabling the NVIDIA PCIe slot).
   - `amfi=0x80 ipc_control_port_options=0` allows Apple platform processes (WindowServer,
     Safari/WebKit, etc.) to load ad-hoc signed NVMTLDriver.bundle on macOS 12.
   - SIP must permit unsigned kexts & AMFI boot-args (e.g. csr-active-config = 430A0000 / 0x0A43).
   - Escape hatches: add `-nvaccelnogl` to boot-args or `-WindowServer` to
     /Library/GPUBundles/nvmtl-allow.txt to fall back WindowServer to the iGPU.
3. Reboot macOS 12.
4. After reboot, verify Metal & Vulkan with:
     bash tests/run-tests.sh
NEXT
