#!/bin/bash
# Build and run live Metal (4/4) and Vulkan (compute + 3D + caps) verification tests
# against the installed /Library/GPUBundles stack.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/nv-maxwell-tests.XXXXXX")
trap 'rm -rf "$TMP_DIR"' EXIT

MODE="all"
TRACE=0
VULKAN_INC="${VULKAN_INC:-}"
GLSLANG="${GLSLANG:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --metal-only) MODE="metal"; shift ;;
    --vk-only)    MODE="vulkan"; shift ;;
    --trace)      TRACE=1; shift ;;
    --vk-inc)     VULKAN_INC="${2:?--vk-inc requires a path}"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 [--metal-only | --vk-only] [--trace] [--vk-inc <vulkan-headers-include-dir>]"
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

run_metal() {
  echo "=== [Metal] Compiling nv950-mtltest ==="
  xcrun clang -arch x86_64 -mmacosx-version-min=12.0 -fobjc-arc -O2 \
    -framework Foundation -framework Metal \
    "$SCRIPT_DIR/nv950-mtltest.m" -o "$TMP_DIR/nv950-mtltest"
  echo "=== [Metal] Running 4-part Metal verification ==="
  "$TMP_DIR/nv950-mtltest"
}

find_vulkan_inc() {
  if [ -n "$VULKAN_INC" ] && [ -f "$VULKAN_INC/vulkan/vulkan.h" ]; then
    echo "$VULKAN_INC"; return 0
  fi
  for cand in \
    "$SCRIPT_DIR/../work/deps/vulkan-headers/include" \
    "$SCRIPT_DIR/../work/src/Vulkan-Headers/include" \
    /usr/local/include \
    /opt/homebrew/include \
    "${VULKAN_SDK:-/nonexistent}/include"; do
    if [ -f "$cand/vulkan/vulkan.h" ]; then
      echo "$cand"; return 0
    fi
  done
  return 1
}

find_glslang() {
  if [ -n "$GLSLANG" ] && [ -x "$GLSLANG" ]; then
    echo "$GLSLANG"; return 0
  fi
  for cand in \
    "$(command -v glslangValidator 2>/dev/null || true)" \
    "$(command -v glslang 2>/dev/null || true)" \
    "$SCRIPT_DIR/../work/tools/bin/glslangValidator" \
    /usr/local/bin/glslangValidator \
    /opt/homebrew/bin/glslangValidator; do
    if [ -n "$cand" ] && [ -x "$cand" ]; then
      echo "$cand"; return 0
    fi
  done
  return 1
}

run_vulkan() {
  local vk_lib="/Library/GPUBundles/nvmtl/libvulkan.1.dylib"
  local icd_json="/Library/GPUBundles/nvmtl/nvk_icd.json"
  if [ ! -f "$vk_lib" ] || [ ! -f "$icd_json" ]; then
    echo "ERROR: Missing $vk_lib or $icd_json. Run scripts/03-install.sh first." >&2
    exit 1
  fi

  local inc glslang_bin
  inc=$(find_vulkan_inc) || {
    echo "ERROR: Could not find <vulkan/vulkan.h>. Pass --vk-inc <dir> or install vulkan-headers." >&2
    exit 1
  }
  glslang_bin=$(find_glslang) || {
    echo "ERROR: Could not find glslangValidator (install glslang via Homebrew or build tools)." >&2
    exit 1
  }

  echo "=== [Vulkan] Compiling GLSL shaders to SPIR-V ==="
  "$glslang_bin" -V "$SCRIPT_DIR/vk-test/add_one.comp" -o "$TMP_DIR/add_one.spv"
  "$glslang_bin" -V "$SCRIPT_DIR/vk-test/tri.vert"     -o "$TMP_DIR/tri.vert.spv"
  "$glslang_bin" -V "$SCRIPT_DIR/vk-test/tri.frag"     -o "$TMP_DIR/tri.frag.spv"

  echo "=== [Vulkan] Compiling Vulkan test binaries ==="
  local cc_flags=( -arch x86_64 -mmacosx-version-min=12.0 -O2 -I"$inc" -L/Library/GPUBundles/nvmtl -lvulkan.1 -Wl,-rpath,/Library/GPUBundles/nvmtl )
  xcrun clang "${cc_flags[@]}" "$SCRIPT_DIR/vk-test/nv950-caps.c"   -o "$TMP_DIR/nv950-caps"
  xcrun clang "${cc_flags[@]}" "$SCRIPT_DIR/vk-test/nv950-vktest.c" -o "$TMP_DIR/nv950-vktest" -lm
  xcrun clang "${cc_flags[@]}" "$SCRIPT_DIR/vk-test/nv950-3dtest.c" -o "$TMP_DIR/nv950-3dtest" -lm

  export VK_DRIVER_FILES="$icd_json"
  export VK_ICD_FILENAMES="$icd_json"
  if [ "$TRACE" = 1 ]; then
    export NVRM_XNU_TRACE=1
    export VK_LOADER_DEBUG=error,warn
  fi

  echo "=== [Vulkan 1/3] Device features probe (nv950-caps) ==="
  "$TMP_DIR/nv950-caps"
  echo "=== [Vulkan 2/3] Compute & transfer verification (nv950-vktest) ==="
  "$TMP_DIR/nv950-vktest" "$TMP_DIR/add_one.spv"
  echo "=== [Vulkan 3/3] 3D graphics + D32F tiled depth verification (nv950-3dtest) ==="
  "$TMP_DIR/nv950-3dtest" "$TMP_DIR/tri.vert.spv" "$TMP_DIR/tri.frag.spv"
}

case "$MODE" in
  metal)  run_metal ;;
  vulkan) run_vulkan ;;
  all)    run_metal; echo ""; run_vulkan ;;
esac
