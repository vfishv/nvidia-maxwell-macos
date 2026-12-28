#!/bin/bash
# 02-build.sh — Clone/reuse pinned upstreams, apply all 4 Maxwell/macOS 12 patches,
# regenerate macOS 12 IOAcceleratorFamily2 ABI headers locally, and build the full
# kext + Vulkan (NVK) + Metal (NVMTLDriver) stack into <work>/stage/.
#
# Optional environment variables to reuse existing local checkouts (read-only):
#   UPSTREAM_DRIVER_DIR   path to local nvidia-macos-driver git checkout
#   MESA_GIT_DIR          path to local mesa git repo containing MESA_COMMIT
#   OGKM_DIR              path to local open-gpu-kernel-modules @ OGKM_COMMIT
#   VULKAN_HEADERS_DIR    path to local Vulkan-Headers/include (optional)
#   LLVM_SRC_DIR          path to LLVM 21.1.8 llvm/ source dir (for private libLLVM.dylib)
#   NVK_PATH              extra PATH prepended when running build_nvk.sh (meson/ninja/bindgen/glslang)
set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../patches/upstream-pins.txt
source "$REPO_DIR/patches/upstream-pins.txt"

WORK_DIR="${WORK_DIR:-$REPO_DIR/work}"
ONLY="all"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"

while [ $# -gt 0 ]; do
  case "$1" in
    --only) ONLY="${2:?--only requires a component name}"; shift 2 ;;
    --work) WORK_DIR="${2:?--work requires a directory}"; shift 2 ;;
    --jobs) JOBS="${2:?--jobs requires an integer}"; shift 2 ;;
    -h|--help)
      cat <<USAGE
Usage: $0 [--only <component>] [--work <dir>] [--jobs <N>]

Components for --only:
  all (default), prepare-src, nvrmlegacy, headers, nvaccel, nvk,
  vulkan-loader, osver, xlate, air-runtime, plugin
USAGE
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

SRC_DIR="$WORK_DIR/src"
OUT_DIR="$WORK_DIR/out"
STAGE_KEXTS="$WORK_DIR/stage/kexts"
STAGE_GPU="$WORK_DIR/stage/GPUBundles"
DRV_DIR="$SRC_DIR/nvidia-macos-driver"
OGKM_WORK="$SRC_DIR/ogkm610"
GEN_DIR="$WORK_DIR/gen-1200"

mkdir -p "$SRC_DIR" "$OUT_DIR" "$STAGE_KEXTS" "$STAGE_GPU/nvmtl" "$WORK_DIR/deps"

ensure_upstream_driver() {
  local marker="$DRV_DIR/.maxwell-patched-$UPSTREAM_DRIVER_COMMIT"
  if [ -f "$marker" ]; then
    echo "== [prepare-src] Reusing patched nvidia-macos-driver in $DRV_DIR =="
    return 0
  fi
  rm -rf "$DRV_DIR"
  if [ -n "${UPSTREAM_DRIVER_DIR:-}" ] && [ -d "$UPSTREAM_DRIVER_DIR/.git" ]; then
    echo "== [prepare-src] Cloning local nvidia-macos-driver (read-only) -> $DRV_DIR =="
    git clone --shared -q "$UPSTREAM_DRIVER_DIR" "$DRV_DIR"
  else
    echo "== [prepare-src] Cloning $UPSTREAM_DRIVER_URL -> $DRV_DIR =="
    git clone "$UPSTREAM_DRIVER_URL" "$DRV_DIR"
  fi
  git -C "$DRV_DIR" checkout -q "$UPSTREAM_DRIVER_COMMIT"

  echo "== [prepare-src] Applying 3 nvidia-macos-driver patches =="
  git -C "$DRV_DIR" apply "$REPO_DIR/patches/nvrmlegacy-maxwell.patch"
  git -C "$DRV_DIR" apply "$REPO_DIR/patches/nvaccel-macos12.patch"
  git -C "$DRV_DIR" apply "$REPO_DIR/patches/nvmtl-macos12.patch"
  # Add optional NVK_POST_PATCH hook right after patch_dlss_cache.py in working copy's build_nvk.sh
  python3 - "$DRV_DIR/build/build_nvk.sh" <<'PYHOOK'
import sys
bp = sys.argv[1]
bs = open(bp).read()
anchor = 'python3 "$NVK/dlss/patch_dlss_cache.py" "$S"'
assert anchor in bs, "patch_dlss_cache.py line not found in build_nvk.sh"
hook = anchor + '\n[ -z "${NVK_POST_PATCH:-}" ] || { patch -p1 -s --no-backup-if-mismatch -d "$S" < "$NVK_POST_PATCH" || { echo "STOP: $NVK_POST_PATCH does not apply"; exit 3; }; echo "applied $(basename "$NVK_POST_PATCH")"; }'
open(bp, "w").write(bs.replace(anchor, hook, 1))
PYHOOK
  touch "$marker"
  echo "OK: nvidia-macos-driver @ $UPSTREAM_DRIVER_COMMIT patched cleanly."
}

ensure_ogkm() {
  if [ -n "${OGKM_DIR:-}" ] && [ -d "$OGKM_DIR/src/common/sdk/nvidia/inc" ]; then
    OGKM_WORK="$OGKM_DIR"
    return 0
  fi
  if [ -d "$OGKM_WORK/src/common/sdk/nvidia/inc" ]; then
    return 0
  fi
  rm -rf "$OGKM_WORK"
  echo "== [prepare-src] Cloning open-gpu-kernel-modules @ $OGKM_COMMIT =="
  git clone --filter=blob:none --no-checkout "$OGKM_URL" "$OGKM_WORK"
  git -C "$OGKM_WORK" checkout -q "$OGKM_COMMIT"
}

build_nvrmlegacy() {
  ensure_upstream_driver
  ensure_ogkm
  echo "== [nvrmlegacy] Building NVRMLegacy.kext (x86_64, macOS 12.0) =="
  local sdk khdr out_leg="$OUT_DIR/nvrmlegacy"
  sdk=$(xcrun --show-sdk-path)
  khdr="$sdk/System/Library/Frameworks/Kernel.framework/Headers"
  rm -rf "$out_leg" && mkdir -p "$out_leg/NVRMLegacy.kext/Contents/MacOS"

  local inc=(
    -I"$OGKM_WORK/src/common/sdk/nvidia/inc"
    -I"$OGKM_WORK/src/common/sdk/nvidia/inc/hw"
    -I"$OGKM_WORK/src/nvidia/arch/nvalloc/unix/include"
    -I"$OGKM_WORK/src/common/inc"
    -I"$OGKM_WORK/src/nvidia/inc"
    -I"$OGKM_WORK/src/nvidia/interface"
  )
  local cflags=(
    -arch x86_64 -mmacosx-version-min=12.0 -fapple-kext -mkernel -nostdinc
    -I"$khdr" "${inc[@]}"
    -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE
    -std=c++17 -fno-rtti -fno-exceptions -fno-builtin -fno-common
    -Wall -Wno-unused-parameter -Wno-inconsistent-missing-override -O2
  )
  xcrun clang++ "${cflags[@]}" \
    -c "$DRV_DIR/kexts/NVRMLegacy/NVRMLegacy.cpp" -o "$out_leg/NVRMLegacy.o"
  xcrun clang -arch x86_64 -mmacosx-version-min=12.0 -mkernel -nostdinc -I"$khdr" \
    -DKERNEL -DKERNEL_PRIVATE -c "$DRV_DIR/kexts/NVRMLegacy/kmod_info.c" -o "$out_leg/kmod_info.o"
  xcrun clang++ -arch x86_64 -mmacosx-version-min=12.0 -fapple-kext -nostdlib -Xlinker -kext \
    -lkmodc++ -lkmod -lcc_kext "$out_leg/NVRMLegacy.o" "$out_leg/kmod_info.o" \
    -o "$out_leg/NVRMLegacy.kext/Contents/MacOS/NVRMLegacy"
  cp "$DRV_DIR/kexts/NVRMLegacy/Info.plist" "$out_leg/NVRMLegacy.kext/Contents/Info.plist"
  codesign --force --sign - "$out_leg/NVRMLegacy.kext" 2>/dev/null || true

  rm -rf "$STAGE_KEXTS/NVRMLegacy.kext"
  ditto "$out_leg/NVRMLegacy.kext" "$STAGE_KEXTS/NVRMLegacy.kext"
  echo "OK: Staged $STAGE_KEXTS/NVRMLegacy.kext"
}

build_headers() {
  ensure_upstream_driver
  echo "== [headers] Regenerating macOS 12 IOAcceleratorFamily2 ABI headers locally =="
  local leg="$DRV_DIR/build/legacy"
  local vt="$WORK_DIR/vt"
  local rel
  rel=$(sw_vers -productVersion)
  local kern="/System/Library/Kernels/kernel"
  local fam="/System/Library/Extensions/IOAcceleratorFamily2.kext/Contents/MacOS/IOAcceleratorFamily2"
  local boot_kc="/System/Library/KernelCollections/BootKernelExtensions.kc"
  local sys_kc="/System/Library/KernelCollections/SystemKernelExtensions.kc"

  [ -f "$kern" ] && [ -f "$fam" ] && [ -f "$boot_kc" ] && [ -f "$sys_kc" ] || {
    echo "ERROR: Expected macOS 12 system binaries missing ($kern / $fam / $boot_kc / $sys_kc)" >&2
    exit 1
  }

  rm -rf "$vt" "$GEN_DIR" && mkdir -p "$vt" "$GEN_DIR"
  python3 "$leg/vtdump.py" "$kern" "$vt/kern.json" >/dev/null
  python3 "$leg/vtdump_kc.py" "$sys_kc" com.apple.iokit.IOGraphicsFamily "$vt/gfx.json" "$boot_kc" >/dev/null
  python3 "$leg/vtdump_kc.py" "$sys_kc" com.apple.iokit.IOAcceleratorFamily2 "$vt/fam.json" "$boot_kc" >/dev/null

  local vendor_jsons=()
  for bid in com.apple.kext.AMDRadeonX4000 com.apple.kext.AMDRadeonX5000 com.apple.kext.AMDRadeonX6000 \
             com.apple.driver.AppleIntelBDWGraphics com.apple.driver.AppleIntelHD5000Graphics \
             com.apple.driver.AppleIntelICLGraphics com.apple.driver.AppleIntelKBLGraphics \
             com.apple.driver.AppleIntelSKLGraphics; do
    if python3 "$leg/vtdump_kc.py" "$sys_kc" "$bid" "$vt/kc-${bid}.json" "$boot_kc" >/dev/null 2>&1; then
      vendor_jsons+=("$vt/kc-${bid}.json")
    fi
  done

  python3 "$leg/named.py" "$vt/fam.json" "$vt/named.json" \
    ${vendor_jsons[@]+"${vendor_jsons[@]}"} "$vt/fam.json"
  python3 - "$vt/kern.json" "$vt/gfx.json" "$vt/base.json" <<'PY'
import json, sys
k = json.load(open(sys.argv[1]))
g = json.load(open(sys.argv[2]))
k["IOAccelerator"] = g["IOAccelerator"]
json.dump({c: k[c] for c in ("OSObject", "IOService", "IOUserClient", "IOAccelerator", "IORegistryEntry")}, open(sys.argv[3], "w"))
PY
  nm -arch x86_64 -gU "$fam" | awk '{print $NF}' > "$vt/famsyms.txt"

  # 2 passes so inline-revealed return types propagate between base and subclass headers
  rm -f "$vt/revealed.json"
  python3 "$leg/gen_era_headers.py" "$vt/named.json" "$vt/base.json" "$DRV_DIR/kexts/NVRM/accel" \
    "$GEN_DIR" 1200 "$vt/famsyms.txt" "$fam" "$vt/revealed.json" >/dev/null
  rm -rf "$GEN_DIR" && mkdir -p "$GEN_DIR"
  python3 "$leg/gen_era_headers.py" "$vt/named.json" "$vt/base.json" "$DRV_DIR/kexts/NVRM/accel" \
    "$GEN_DIR" 1200 "$vt/famsyms.txt" "$fam" "$vt/revealed.json"
  echo "OK: Generated macOS $rel (era 1200) headers in $GEN_DIR/{iofam,re}"
}

build_nvaccel() {
  ensure_upstream_driver
  ensure_ogkm
  [ -d "$GEN_DIR/iofam" ] && [ -d "$GEN_DIR/re" ] || build_headers

  echo "== [nvaccel] Building NVAccel.kext (x86_64, NM_ERA=1200) =="
  local sdk khdr res nv kms out_acc="$OUT_DIR/nvaccel"
  sdk=$(xcrun --show-sdk-path)
  khdr="$sdk/System/Library/Frameworks/Kernel.framework/Headers"
  res="$(xcrun clang -print-resource-dir)/include"
  nv="$OGKM_WORK/src/nvidia"
  kms="$OGKM_WORK/src/nvidia-modeset"
  rm -rf "$out_acc" && mkdir -p "$out_acc/NVAccel.kext/Contents/MacOS" "$out_acc/shim/IOKit/graphics"

  # Stage NVRM/accel with locally generated macOS 12 iofam/ + re/ headers
  cp -R "$DRV_DIR/kexts/NVRM" "$out_acc/NVRM-src"
  rm -rf "$out_acc/NVRM-src/accel/iofam" "$out_acc/NVRM-src/accel/re"
  cp -R "$GEN_DIR/iofam" "$GEN_DIR/re" "$out_acc/NVRM-src/accel/"
  cp "$khdr/IOKit/graphics/IOGraphicsTypes.h" "$out_acc/shim/IOKit/graphics/"

  local rminc=(
    -I"$nv/arch/nvalloc/unix/include" -I"$nv/arch/nvalloc/common/inc" -I"$nv/arch/nvalloc/common/inc/gsp"
    -I"$OGKM_WORK/src/common/sdk/nvidia/inc" -I"$OGKM_WORK/src/common/sdk/nvidia/inc/hw"
    -I"$OGKM_WORK/src/common/inc" -I"$OGKM_WORK/src/common/shared/inc"
    -I"$nv/inc" -I"$nv/inc/os" -I"$nv/inc/kernel" -I"$nv/kernel/inc" -I"$nv/interface"
    -I"$OGKM_WORK/src/common/nvlink/interface" -I"$OGKM_WORK/src/common/inc/swref"
    -I"$OGKM_WORK/src/common/inc/swref/published" -I"$nv/inc/libraries" -I"$nv/src/libraries"
    -I"$nv/generated" -I"$nv/src/mm/uvm/interface"
    -I"$OGKM_WORK/src/common/uproc/os/libos-v2.0.0/include"
    -I"$OGKM_WORK/src/common/uproc/os/common/include"
    -I"$OGKM_WORK/src/common/inc/displayport" -I"$OGKM_WORK/src/common/nvlink/inband/interface"
  )
  local kmsinc=(
    -I"$kms/os-interface/include" -I"$kms/kapi/interface" -I"$kms/kapi/include"
    -I"$OGKM_WORK/src/common/unix/nvidia-push/interface" -I"$kms/interface" -I"$kms/include"
    -I"$OGKM_WORK/src/common/unix/common/inc" -I"$OGKM_WORK/src/common/modeset"
    -I"$OGKM_WORK/src/common/unix/common/utils/interface"
  )
  local as="$out_acc/NVRM-src/accel"
  xcrun clang++ -arch x86_64 -mmacosx-version-min=12.0 -fapple-kext -mkernel -nostdinc \
    -I"$out_acc/shim" -I"$khdr" -idirafter "$res" \
    -DNM_ERA=1200 -include "$DRV_DIR/kexts/compat/nm_era.h" \
    -I"$out_acc/NVRM-src" -I"$as/iofam" -I"$as/re" -I"$as" \
    "${rminc[@]}" "${kmsinc[@]}" \
    -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT \
    -std=c++17 -fno-rtti -fno-exceptions -fno-builtin -fno-common \
    -Wall -Wno-unused-parameter -Wno-inconsistent-missing-override -Wno-unused-function -O2 \
    -c "$as/nvrm-accel.cpp" -o "$out_acc/nvrm-accel.o"

  xcrun clang++ -arch x86_64 -mmacosx-version-min=12.0 -fapple-kext -nostdlib -Xlinker -kext \
    -lkmodc++ -lkmod -lcc_kext "$out_acc/nvrm-accel.o" \
    -o "$out_acc/NVAccel.kext/Contents/MacOS/NVAccel"

  local fam="/System/Library/Extensions/IOAcceleratorFamily2.kext/Contents/MacOS/IOAcceleratorFamily2"
  if [ -f "$fam" ]; then
    python3 "$DRV_DIR/build/legacy/inherited_asm.py" "$fam" \
      "$out_acc/NVAccel.kext/Contents/MacOS/NVAccel" "$out_acc/NVAccel-inherited.s" || true
    if [ -f "$out_acc/NVAccel-inherited.s" ] && grep -q globl "$out_acc/NVAccel-inherited.s"; then
      xcrun clang -arch x86_64 -mmacosx-version-min=12.0 -c "$out_acc/NVAccel-inherited.s" -o "$out_acc/NVAccel-inherited.o"
      xcrun clang++ -arch x86_64 -mmacosx-version-min=12.0 -fapple-kext -nostdlib -Xlinker -kext \
        -lkmodc++ -lkmod -lcc_kext "$out_acc/nvrm-accel.o" "$out_acc/NVAccel-inherited.o" \
        -o "$out_acc/NVAccel.kext/Contents/MacOS/NVAccel"
    fi
  fi

  cp "$DRV_DIR/kexts/NVRM/accel/Info.plist" "$out_acc/NVAccel.kext/Contents/Info.plist"
  codesign --force --sign - "$out_acc/NVAccel.kext" 2>/dev/null || true

  rm -rf "$STAGE_KEXTS/NVAccel.kext"
  ditto "$out_acc/NVAccel.kext" "$STAGE_KEXTS/NVAccel.kext"
  echo "OK: Staged $STAGE_KEXTS/NVAccel.kext"
}

build_nvk() {
  ensure_upstream_driver
  ensure_ogkm
  local mesa_git="${MESA_GIT_DIR:-$SRC_DIR/mesa-git}"
  if [ ! -d "$mesa_git" ]; then
    echo "== [nvk] Cloning Mesa @ $MESA_TAG ($MESA_COMMIT) =="
    git clone --bare --depth 1 --branch "$MESA_TAG" "$MESA_URL" "$mesa_git"
  fi
  git -C "$mesa_git" cat-file -e "${MESA_COMMIT}^{commit}" || {
    echo "ERROR: $mesa_git does not contain pinned Mesa commit $MESA_COMMIT ($MESA_TAG)" >&2
    exit 1
  }

  echo "== [nvk] Building libvulkan_nouveau.dylib (Mesa 26.3 + REL=$MESA_NVK_RELEASE + nvk-legacy-rm + nvk-maxwell) =="
  local nvk_out="$OUT_DIR/nvk"
  NVK_FLOOR="$MESA_NVK_FLOOR" \
  NVK_JOBS="$JOBS" \
  NVK_EXTRA_PATCHES="$MESA_NVK_EXTRA_PATCHES" \
  NVK_POST_PATCH="$REPO_DIR/patches/nvk-maxwell.patch" \
  NVK_PATH="${NVK_PATH:-}" \
    bash "$DRV_DIR/build/build_nvk.sh" "$mesa_git" "$OGKM_WORK" "$nvk_out" "$MESA_NVK_RELEASE"

  cp "$nvk_out/libvulkan_nouveau.dylib" "$STAGE_GPU/nvmtl/libvulkan_nouveau.dylib"
  codesign --force --sign - "$STAGE_GPU/nvmtl/libvulkan_nouveau.dylib" 2>/dev/null || true
  if otool -L "$STAGE_GPU/nvmtl/libvulkan_nouveau.dylib" | grep -E '/usr/local/|/opt/homebrew/'; then
    echo "ERROR: libvulkan_nouveau.dylib links against non-system Homebrew/local libraries!" >&2
    exit 1
  fi
  echo "OK: Staged $STAGE_GPU/nvmtl/libvulkan_nouveau.dylib"
}

build_vulkan_loader() {
  echo "== [vulkan-loader] Building Khronos Vulkan-Headers + Vulkan-Loader $VULKAN_TAG (macOS 12.0) =="
  local vk_tmp="$OUT_DIR/vulkan-loader-build"
  rm -rf "$vk_tmp" && mkdir -p "$vk_tmp"
  git clone -q --depth 1 --branch "$VULKAN_TAG" https://github.com/KhronosGroup/Vulkan-Headers "$vk_tmp/Vulkan-Headers"
  git clone -q --depth 1 --branch "$VULKAN_TAG" https://github.com/KhronosGroup/Vulkan-Loader  "$vk_tmp/Vulkan-Loader"
  [ "$(git -C "$vk_tmp/Vulkan-Headers" rev-parse HEAD)" = "$VULKAN_HEADERS_COMMIT" ] || { echo "ERROR: Vulkan-Headers pin mismatch" >&2; exit 1; }
  [ "$(git -C "$vk_tmp/Vulkan-Loader"  rev-parse HEAD)" = "$VULKAN_LOADER_COMMIT" ]  || { echo "ERROR: Vulkan-Loader pin mismatch" >&2; exit 1; }

  local arch_flags=(-DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 -DCMAKE_BUILD_TYPE=Release)
  cmake -S "$vk_tmp/Vulkan-Headers" -B "$vk_tmp/hb" -G Ninja "${arch_flags[@]}" \
    -DCMAKE_INSTALL_PREFIX="$WORK_DIR/deps/vulkan-headers" >/dev/null
  cmake --install "$vk_tmp/hb" >/dev/null

  cmake -S "$vk_tmp/Vulkan-Loader" -B "$vk_tmp/lb" -G Ninja "${arch_flags[@]}" \
    -DUPDATE_DEPS=OFF -DBUILD_TESTS=OFF \
    -DVULKAN_HEADERS_INSTALL_DIR="$WORK_DIR/deps/vulkan-headers" \
    -DCMAKE_INSTALL_PREFIX="$vk_tmp/loader" >/dev/null
  cmake --build "$vk_tmp/lb" --parallel "$JOBS" >/dev/null
  cmake --install "$vk_tmp/lb" >/dev/null

  local lib
  lib=$(ls "$vk_tmp"/loader/lib/libvulkan.1.*.*.dylib | head -n 1)
  cp "$lib" "$STAGE_GPU/nvmtl/libvulkan.1.dylib"
  install_name_tool -id /Library/GPUBundles/nvmtl/libvulkan.1.dylib "$STAGE_GPU/nvmtl/libvulkan.1.dylib"
  codesign --force --sign - "$STAGE_GPU/nvmtl/libvulkan.1.dylib" 2>/dev/null || true
  ln -sf libvulkan.1.dylib "$STAGE_GPU/nvmtl/libvulkan.dylib"
  echo "OK: Staged $STAGE_GPU/nvmtl/libvulkan.1.dylib"
}

build_osver() {
  ensure_upstream_driver
  echo "== [osver] Building libnvmtl_osver.dylib (macOS 12.0) =="
  xcrun clang -arch x86_64 -mmacosx-version-min=12.0 -dynamiclib -fobjc-arc -O2 -Wall -Werror \
    -install_name /Library/GPUBundles/nvmtl/libnvmtl_osver.dylib \
    -I"$DRV_DIR/plugin" \
    -o "$STAGE_GPU/nvmtl/libnvmtl_osver.dylib" \
    "$DRV_DIR/plugin/nvmtl_osver.m" -framework Foundation -framework CoreFoundation
  codesign --force --sign - "$STAGE_GPU/nvmtl/libnvmtl_osver.dylib" 2>/dev/null || true
  echo "OK: Staged $STAGE_GPU/nvmtl/libnvmtl_osver.dylib"
}

build_xlate() {
  ensure_upstream_driver
  echo "== [xlate] Building libnvmtl_translate.dylib (Rust, macOS 12.0) =="
  local xlate_target="$OUT_DIR/xlate-target"
  MACOSX_DEPLOYMENT_TARGET=12.0 \
  RUSTFLAGS="--remap-path-prefix=$DRV_DIR/translator=/src" \
    cargo build --release --manifest-path "$DRV_DIR/translator/wrapper/Cargo.toml" \
    --target-dir "$xlate_target"
  local dylib="$STAGE_GPU/nvmtl/libnvmtl_translate.dylib"
  cp "$xlate_target/release/libnvmtl_translate.dylib" "$dylib"
  strip -S "$dylib"
  install_name_tool -id @rpath/libnvmtl_translate.dylib "$dylib"
  codesign --force --sign - "$dylib" 2>/dev/null || true
  echo "OK: Staged $dylib"
}

build_air_runtime() {
  ensure_upstream_driver
  echo "== [air-runtime] Building nvmtl-air-dis + private air-runtime/libLLVM.dylib =="
  local air_out="$OUT_DIR/air-runtime"
  mkdir -p "$air_out/air-runtime"
  xcrun clang -arch x86_64 -mmacosx-version-min=12.0 -O2 -Wall -Wextra -Werror \
    -o "$air_out/nvmtl-air-dis" "$DRV_DIR/plugin/air_dis.c"
  codesign --force --sign - "$air_out/nvmtl-air-dis" 2>/dev/null || true

  if [ -n "${LLVM_SRC_DIR:-}" ] && [ -d "$LLVM_SRC_DIR" ]; then
    echo "  Building private libLLVM.dylib from LLVM 21.1.8 sources ($LLVM_SRC_DIR)..."
    local exp_sym="$air_out/air_runtime.exports.sym"
    awk 'NF && $1 !~ /^#/ {print "_" $1}' "$DRV_DIR/build/air_runtime.exports" > "$exp_sym"
    cmake -G Ninja -S "$LLVM_SRC_DIR" -B "$air_out/llvm-build" \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 \
      -DLLVM_BUILD_LLVM_DYLIB=ON -DLLVM_LINK_LLVM_DYLIB=OFF \
      '-DLLVM_DYLIB_COMPONENTS=core;irreader;bitreader;bitwriter;passes' \
      -DLLVM_DYLIB_EXPORTED_SYMBOL_FILE="$DRV_DIR/build/air_runtime.exports" \
      -DLLVM_TARGETS_TO_BUILD= -DLLVM_ENABLE_PROJECTS= -DLLVM_ENABLE_BINDINGS=OFF \
      -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF \
      -DLLVM_BUILD_TOOLS=OFF -DLLVM_ENABLE_ASSERTIONS=OFF -DLLVM_ENABLE_ZLIB=ON \
      -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF
    cmake --build "$air_out/llvm-build" --target LLVM --parallel "$JOBS"
    cp "$air_out/llvm-build/lib/libLLVM.dylib" "$air_out/air-runtime/libLLVM.dylib"
  else
    # Fallback: link private libLLVM.dylib from locally installed LLVM static archives (e.g. Homebrew llvm@21)
    local llvm_cfg=""
    for cand in "$(command -v llvm-config 2>/dev/null || true)" /usr/local/opt/llvm/bin/llvm-config /opt/homebrew/opt/llvm/bin/llvm-config; do
      if [ -n "$cand" ] && [ -x "$cand" ]; then llvm_cfg="$cand"; break; fi
    done
    if [ -z "$llvm_cfg" ]; then
      echo "ERROR: Set LLVM_SRC_DIR=<llvm-21.1.8/llvm> or install LLVM static archives (llvm-config)." >&2
      exit 1
    fi
    echo "  Linking private libLLVM.dylib from $llvm_cfg ($("$llvm_cfg" --version))..."
    local exp_sym="$air_out/air_runtime.exports.sym"
    awk 'NF && $1 !~ /^#/ {print "_" $1}' "$DRV_DIR/build/air_runtime.exports" > "$exp_sym"
    local libdir libs
    libdir=$("$llvm_cfg" --libdir)
    libs=$("$llvm_cfg" --libnames core irreader bitreader bitwriter passes)
    local archives=()
    for a in $libs; do archives+=("$libdir/$a"); done
    xcrun clang++ -arch x86_64 -mmacosx-version-min=12.0 -dynamiclib \
      -install_name @loader_path/libLLVM.dylib \
      -Wl,-exported_symbols_list,"$exp_sym" -Wl,-dead_strip \
      "${archives[@]}" -lz -lc++ \
      -o "$air_out/air-runtime/libLLVM.dylib"
  fi

  install_name_tool -id @loader_path/libLLVM.dylib "$air_out/air-runtime/libLLVM.dylib"
  codesign --force --sign - "$air_out/air-runtime/libLLVM.dylib" 2>/dev/null || true
  if otool -L "$air_out/air-runtime/libLLVM.dylib" | grep -E '/usr/local/|/opt/homebrew/'; then
    echo "ERROR: air-runtime/libLLVM.dylib depends on Homebrew/local libraries!" >&2
    exit 1
  fi
  echo "OK: Built $air_out/nvmtl-air-dis and $air_out/air-runtime/libLLVM.dylib"
}

build_plugin() {
  ensure_upstream_driver
  echo "== [plugin] Building NVMTLDriver.bundle (x86_64, macOS 12.0) =="
  local vk_inc="${VULKAN_HEADERS_DIR:-$WORK_DIR/deps/vulkan-headers/include}"
  if [ ! -f "$vk_inc/vulkan/vulkan.h" ]; then
    build_vulkan_loader
    vk_inc="$WORK_DIR/deps/vulkan-headers/include"
  fi
  [ -f "$STAGE_GPU/nvmtl/libnvmtl_translate.dylib" ] || build_xlate
  [ -f "$OUT_DIR/air-runtime/air-runtime/libLLVM.dylib" ] || build_air_runtime

  local bdir="$STAGE_GPU/NVMTLDriver.bundle"
  rm -rf "$bdir" && mkdir -p "$bdir/Contents/MacOS/air-runtime"

  (
    cd "$DRV_DIR/plugin"
    xcrun clang -arch x86_64 -mmacosx-version-min=12.0 -bundle -fobjc-arc -O1 -DNVMTL_RELEASE=1 \
      -include "$DRV_DIR/plugin/sdk13_metal_compat.h" \
      -Wno-protocol -Wno-incomplete-implementation \
      -I"$vk_inc" \
      -o "$bdir/Contents/MacOS/NVMTLDriver" \
      NVMTLDevice.m nvmtl_dlss.c dlss/elfhost.c dlss/lnxlibc.c \
      -framework Foundation -framework Metal -framework IOSurface -framework IOKit \
      -weak_framework MetalFX -liconv
  )

  cp "$STAGE_GPU/nvmtl/libnvmtl_translate.dylib" "$bdir/Contents/MacOS/libnvmtl_translate.dylib"
  cp "$OUT_DIR/air-runtime/nvmtl-air-dis"        "$bdir/Contents/MacOS/nvmtl-air-dis"
  cp "$OUT_DIR/air-runtime/air-runtime/libLLVM.dylib" "$bdir/Contents/MacOS/air-runtime/libLLVM.dylib"

  cat > "$bdir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>English</string>
	<key>CFBundleExecutable</key>
	<string>NVMTLDriver</string>
	<key>CFBundleIdentifier</key>
	<string>com.nullmoth.NVMTLDriver</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>NullMoth NVIDIA Metal Driver</string>
	<key>CFBundlePackageType</key>
	<string>BNDL</string>
	<key>CFBundleShortVersionString</key>
	<string>3.2.0</string>
	<key>CFBundleSignature</key>
	<string>????</string>
	<key>CFBundleVersion</key>
	<string>3.2.0</string>
	<key>NSPrincipalClass</key>
	<string>NVMTLDevice</string>
</dict>
</plist>
PLIST
  plutil -lint "$bdir/Contents/Info.plist" >/dev/null
  codesign --force --deep --sign - "$bdir" 2>/dev/null || codesign --force --sign - "$bdir"

  cp "$REPO_DIR/config/nvk_icd.json"    "$STAGE_GPU/nvmtl/nvk_icd.json"
  cp "$REPO_DIR/config/nvmtl-allow.txt" "$STAGE_GPU/nvmtl-allow.txt"
  echo "OK: Staged $bdir and $STAGE_GPU/nvmtl/"
}

case "$ONLY" in
  prepare-src)   ensure_upstream_driver; ensure_ogkm ;;
  nvrmlegacy)    build_nvrmlegacy ;;
  headers)       build_headers ;;
  nvaccel)       build_nvaccel ;;
  nvk)           build_nvk ;;
  vulkan-loader) build_vulkan_loader ;;
  osver)         build_osver ;;
  xlate)         build_xlate ;;
  air-runtime)   build_air_runtime ;;
  plugin)        build_plugin ;;
  all)
    ensure_upstream_driver
    ensure_ogkm
    build_nvrmlegacy
    build_headers
    build_nvaccel
    build_nvk
    build_vulkan_loader
    build_osver
    build_xlate
    build_air_runtime
    build_plugin
    echo ""
    echo "=== ALL COMPONENTS BUILT & STAGED in $WORK_DIR/stage ==="
    ;;
  *) echo "Unknown --only target: $ONLY" >&2; exit 2 ;;
esac
