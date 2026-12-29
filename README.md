# nvidia-maxwell-macos

**English** | [简体中文](README_zh-CN.md)

**Hardware-accelerated NVIDIA Maxwell (GTX 950 / GM206) driver stack for macOS 12 Monterey (x86_64) — Direct Display Output + Hardware Cursor + Apple Metal + Vulkan 1.3**

This repository provides clean, reproducible, legally compliant patches and build/install scaffolding that combine **NVIDIA's last macOS WebDriver 387 (`387.10.10.10.40.140`)** low-level hardware initialization and display engine with **NullMoth's `nvidia-macos-driver`** and **Mesa 26.3 NVK / NAK**, enabling direct display output, Vulkan 1.3, and Apple Metal acceleration on **macOS 12 Monterey**.

> **Legal & Compliance Notice**: This repository contains **only original patches, build/install scripts, configuration templates, and test sources** (`GPL-3.0-only`). It contains **zero proprietary NVIDIA WebDriver 387 binaries and zero Apple `IOAcceleratorFamily2` derived headers**. The scripts fetch the official WebDriver 387 `.pkg` directly from NVIDIA's CDN and regenerate macOS 12 ABI headers locally from the user's own running macOS 12 system. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

## Live-Verified Results

- **Platform**: macOS 12.7.6 Monterey (`21H1320`, x86_64) + OpenCore
- **GPU**: NVIDIA GeForce GTX 950 (Maxwell 2.0 / GM206-A / SM 5.2 / PCI ID `10de:1402` / 2 GB VRAM)
- **Verified Capabilities**:
  - **Direct HDMI / DisplayPort Output**: `2256×1504 @ 60Hz`, `Main Display: Yes`, driven via `NVAccel` + 387 `NVDA` `IOAccelDisplayPipe` (`debug.nvaccel_iop_fail = 0`)
  - **Native Hardware Cursor**: `CGCursorIsVisible = True`, `CGCursorIsDrawnInFramebuffer = False` (desktop and `Cmd+Ctrl+Q` lock screen rendered by 387 `NVDA` hardware cursor)
  - **Apple Metal (`Metal GPUFamily macOS 2`)**: `nv950-mtltest` **4/4 PASS** (device enumeration, compute shader, private Texture2D blit, 3D render + Depth32Float, zero stderr noise)
  - **Vulkan 1.3 (Mesa 26.3 NVK + NAK)**: Compute + Transfer + 3D + D32F tiled depth all PASS (SM 5.2, 128 KiB big-page alignment, 0 errors, 186 extensions)
- **Expected Hardware Compatibility**: Maxwell 1.0/2.0 (GM10x / GM20x: GTX 750/750 Ti, GTX 950–980 Ti, TITAN X) and Pascal (GP10x: GTX 1050–1080 Ti) on macOS 12 x86_64. *(Only GTX 950 GM206 has been live-tested end-to-end so far; feedback on other GPUs is welcome.)*

---

## Architecture

```text
+-------------------------------------------------------------------------+
| User Applications (Metal Apps / Vulkan 1.3 Apps)                        |
+-----------------------------------+-------------------------------------+
| Apple Metal Framework             | Khronos Vulkan Loader               |
| -> /Library/GPUBundles/           | -> /Library/GPUBundles/nvmtl/       |
|    NVMTLDriver.bundle             |    libvulkan.1.dylib + nvk_icd.json |
|    ├─ NVMTLDriver (macOS 12 ABI)  |                                     |
|    ├─ libnvmtl_translate.dylib    |                                     |
|    │  (AIR -> SPIR-V)             |                                     |
|    ├─ nvmtl-air-dis + air-runtime |                                     |
|    │  (private libLLVM.dylib)     |                                     |
|    └─ libnvmtl_osver.dylib        |                                     |
+-----------------------------------+-------------------------------------+
| Mesa 26.3 NVK + NAK (/Library/GPUBundles/nvmtl/libvulkan_nouveau.dylib) |
| (SM 5.2, 128 KiB big pages, Maxwell PTE kinds, 387 RM escape backend)   |
+-----------------------------------+-------------------------------------+
| Kernel Extensions (/Library/Extensions/, 6 kexts in Aux KC)             |
| ├─ NVRMLegacy.kext  : User-client bridge -> 387 NVDAResmanWeb RM API    |
| ├─ NVAccel.kext     : macOS 12 IOAcceleratorFamily2 + 387 DisplayPipe   |
| └─ WebDriver 387    : NVDAStartupWeb, NVDAResmanWeb,                    |
|                       NVDAGM100HalWeb, NVDAGP100HalWeb                  |
+-------------------------------------------------------------------------+
```

---

## Patches Overview (`patches/`)

All pinned upstream commits, tags, and SHA-256 checksums are recorded in [`patches/upstream-pins.txt`](patches/upstream-pins.txt). All 4 patches are verified with `git apply --check`:

1. **[`patches/nvrmlegacy-maxwell.patch`](patches/nvrmlegacy-maxwell.patch)** *(target: `nvidia-macos-driver`)*
   - Adapts the `NVRMLegacy` user-client bridge for WebDriver 387 `NVDAResmanWeb` on macOS 12 (RM escape handling, handle management, memory mapping, and `IOProbeScore` tuning) so Maxwell/Pascal GPUs expose stable RM channels to userspace.
2. **[`patches/nvaccel-macos12.patch`](patches/nvaccel-macos12.patch)** *(target: `nvidia-macos-driver`)*
   - Updates `build/legacy/gen_era_headers.py` for macOS 12 (`NM_ERA=1200`): separate `IOAccelLegacy*` inheritance hierarchy, strongly-typed `eLockType`/`eIOAccelSurfaceShapeBits` enums, and `unsigned int` return type on `IOGraphicsAccelerator2::resourceTypeForIOSurface()`.
   - Bridges `NVAccel` (`nvrm-accel.cpp` / `nvaccel_stubs.h`) to 387 `NVDA` DisplayPipe: enables `fLegacyNvda`, `gNvScanout`, and `gNvIop`; exports real BAR1 scanout memory so `pipe->isActive()` becomes ready; adds 16-slot legacy `NVTask` GPUVA fallback and `NVMemoryMap` passthrough; overrides `resourceTypeForIOSurface()` to return SysMem (`0x80`) so `performTransaction()` reliably copies dirty rows into BAR1 while keeping the native 387 `NVDA` hardware cursor.
3. **[`patches/nvmtl-macos12.patch`](patches/nvmtl-macos12.patch)** *(target: `nvidia-macos-driver`)*
   - Adds `plugin/sdk13_metal_compat.h`, stubs macOS 15/26 Metal 4 and MetalFX/DLSS APIs for macOS 12 / SDK 13.1 builds, dynamically selects `featureProfile` by macOS version, guards optional NVDEC `dlopen` probes, adds placed `MTLHeap` MSAA color/depth support (`nvmtl_vk_image_create_ms_placed`, `nvmtl_vk_depth_create_full_placed`, `nvmtl_vk_image_size_align_ms`), and fixes `translator` raw-buffer retry emission (`emit_vulkan_spirv_all_buffers_raw_with_sidecar` / `_with_workgroup_sidecar`) to enable BDA device pointers whenever `requires_device_address_model()` holds — resolving zeroed UBO/material reads in Metal Argument Buffers Tier 2 shaders that combine buffer pointers and samplers (verified on Godot 4 / MoltenVK 8x MSAA 3D + 2D UI rendering).
4. **[`patches/nvk-maxwell.patch`](patches/nvk-maxwell.patch)** *(target: Mesa `26.3.0-rc3` + upstream `REL=3.1` + `nvk-legacy-rm` + `patch_dlss_cache.py`)*
   - Fixes Maxwell (SM 5.0/5.2) requirements in NAK and NVK: restricts hardware predicated `OpLd` (`nak_cg_predload`) to Turing+ (SM 73+), uses 128 KiB big pages & arena alignment on Maxwell (64 KiB on Pascal+), adds Kepler/Maxwell/Pascal MMU PTE kind mappings, handles 387 RM's 132-byte GPU name struct and explicit object handles, and silences verbose diagnostic stderr unless `NVK_VERBOSE=1` is set.

---

## Repository Layout

```text
nvidia-maxwell-macos/
├── LICENSE                      # GPL-3.0-only
├── THIRD_PARTY_NOTICES.md       # Third-party licenses & proprietary component policy
├── README.md                    # English documentation
├── README_zh-CN.md              # 中文文档
├── config/
│   ├── nvmtl-allow.txt          # Metal process allow-list (-WindowServer / *)
│   └── nvk_icd.json             # Vulkan ICD manifest
├── patches/
│   ├── upstream-pins.txt        # Upstream Git commits, WebDriver 387 SHA-256, patch checksums
│   ├── nvrmlegacy-maxwell.patch
│   ├── nvaccel-macos12.patch
│   ├── nvmtl-macos12.patch
│   └── nvk-maxwell.patch
├── scripts/
│   ├── 01-prepare-wd387.sh      # Fetch/verify WebDriver 387, extract 4 RM kexts, patch NVDARequiredOS
│   ├── 02-build.sh              # Clone/reuse upstreams, apply patches, generate macOS 12 headers, build all
│   ├── 03-install.sh            # Offline 6-kext kmutil pre-link gate, atomic GPUBundles install, Aux KC trigger
│   └── uninstall.sh             # Clean rollback (--all or --metal-only)
└── tests/
    ├── nv950-mtltest.m          # Native Apple Metal 4-part verification suite
    ├── run-tests.sh             # Portable build & run harness for Metal + Vulkan tests
    └── vk-test/                 # Vulkan 1.3 Compute / 3D+D32F / Caps sources & GLSL shaders
```

---

## Prerequisites & OpenCore Configuration

### Build Environment *(building directly on the target macOS 12 x86_64 machine is simplest)*
- **macOS 12 Monterey (x86_64)** + **Xcode / Command Line Tools**
- Build tools: `git`, `python3` (Python 3.11+ with `mako` & `pyyaml` for Mesa), `meson`, `ninja`, `cmake`, `pkg-config`, `glslangValidator`
- Rust toolchain: `rustc` / `cargo` + `bindgen` (for Mesa NAK & `libnvmtl_translate.dylib`)
- LLVM 21.1.8 sources (via `LLVM_SRC_DIR`) or local static LLVM 21 archives (to link a private `air-runtime/libLLVM.dylib` with zero Homebrew dylib dependencies)

### OpenCore Configuration
1. **SIP allowing unsigned/third-party kexts**: e.g., `NVRAM -> csr-active-config` set to `03080000` or `67000000`.
2. **`boot-args`**:
   - **Must include**: `nvaccel=1` (enables `NVAccel` attachment).
   - **Must NOT include**: `nv_disable=1`, and ensure no SSDT or `DeviceProperties` disables the NVIDIA PCIe slot.
3. **Recommended safety measure**: Back up your EFI partition beforehand and keep SSH or an iGPU fallback available for recovery.

---

## Quick Start (4 Steps)

### Step 1: Prepare NVIDIA WebDriver 387 Base Kexts
Downloads `WebDriver-387.10.10.10.40.140.pkg` from NVIDIA (or uses `--pkg <local-file>`), verifies SHA-256, extracts the 4 RM kexts, and patches `NVDARequiredOS` to your current macOS 12 build version:

```bash
bash scripts/01-prepare-wd387.sh
# Or with a locally downloaded .pkg:
# bash scripts/01-prepare-wd387.sh --pkg /path/to/WebDriver-387.10.10.10.40.140.pkg
```

### Step 2: Build Kexts, Vulkan (NVK), and Metal (`NVMTLDriver`)
```bash
bash scripts/02-build.sh
```
You can reuse existing local checkouts (read-only; never mutated) and build individual components with `--only`:

```bash
# Example: reuse local repos and rebuild only NVAccel
UPSTREAM_DRIVER_DIR=/path/to/nvidia-macos-driver \
OGKM_DIR=/path/to/open-gpu-kernel-modules \
  bash scripts/02-build.sh --only nvaccel
```

### Step 3: Offline Pre-Link Check & Safe Installation
`03-install.sh` **always runs an offline 6-kext `kmutil create -n aux` pre-link check in `/var/tmp` first** and aborts without touching the system if anything fails. All `GPUBundles` and `.kext` files are installed via **atomic new-inode replacement** (preventing XNU `cs_mtime` `SIGKILL` crashes):

```bash
# Optional read-only pre-link dry run (modifies nothing)
sudo bash scripts/03-install.sh --dry-run

# Full install
sudo bash scripts/03-install.sh
```

After installation:
1. Open **System Preferences → Security & Privacy → General** and click **Allow** for NVIDIA / NullMoth system extensions if prompted.
2. Confirm your OpenCore `boot-args` includes `nvaccel=1`, then reboot macOS 12.

### Step 4: Run Live Metal & Vulkan Verification
```bash
bash tests/run-tests.sh
# Or run individually:
# bash tests/run-tests.sh --metal-only
# bash tests/run-tests.sh --vk-only --trace
```

Expected results:
- Metal: **`ALL 4 METAL TESTS PASSED ON GeForce GTX 950 (...)`**
- Vulkan: Compute + 3D + Depth32Float all `PASS`

---

## Known Limitations, Troubleshooting & Rollback

1. **Cursor hidden on initial LoginWindow after switching from iGPU to dGPU (reappears after login)**:
   - Usually caused by stale display topology cached in `/Library/Preferences/com.apple.windowserver.plist` from a previous iGPU. Both desktop and `Cmd+Ctrl+Q` lock screen hardware cursors work properly once logged in; to clear the initial LoginWindow glitch, back up and remove `/Library/Preferences/com.apple.windowserver.plist` and reboot so WindowServer regenerates it.
2. **Why `nvmtl-allow.txt` defaults to `-WindowServer` + `*`**:
   - `-WindowServer` keeps `WindowServer` on the rock-solid `IOSurface -> NVAccel DisplayPipe (BAR1)` scanout path, while `*` enables full GTX 950 hardware Metal acceleration for all user applications.
3. **Unsupported features on Maxwell**:
   - No hardware ray tracing / Tensor Cores (so no MetalFX / DLSS or Metal 4); NVDEC hardware video decoding and native OpenGL hardware acceleration are not enabled.
4. **Clean Rollback / Uninstall**:
   ```bash
   # Remove all 6 kexts + /Library/GPUBundles components
   sudo bash scripts/uninstall.sh --all

   # Or remove only Metal/NVAccel (keeps 387 RM + NVRMLegacy)
   sudo bash scripts/uninstall.sh --metal-only
   ```
   Then remove `nvaccel=1` from OpenCore `boot-args` and reboot.

---

## Credits & License

- Deep thanks to **[NullMoth Systems (`nvidia-macos-driver`)](https://github.com/vfishv/nvidia-macos-driver)** for pioneering the open-source macOS NVIDIA driver architecture, legacy ABI header reconstruction toolchain, and macOS NVK port.
- Thanks to the **Mesa 3D (NVK / NAK)**, **steelbrain (`metal2vulkan`)**, **Khronos Group (`Vulkan-Loader`)**, and **NVIDIA (`open-gpu-kernel-modules`)** communities.
- Released under the **GNU General Public License v3.0 (`GPL-3.0-only`)**. See [LICENSE](LICENSE).
