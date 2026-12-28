# Third-Party Notices & Legal Compliance

This repository contains **only original patches, build/install scaffold scripts, configuration templates, and verification test sources** licensed under **GNU General Public License v3.0 (`GPL-3.0-only`)** (see [LICENSE](LICENSE)).

## What Is NOT Included in This Repository

To respect third-party copyrights and licenses, this repository intentionally contains **zero proprietary binaries and zero Apple-derived headers**:

1. **NVIDIA macOS WebDriver 387 (`WebDriver-387.10.10.10.40.140.pkg`)**
   - Copyright (c) NVIDIA Corporation. Proprietary software.
   - **Not redistributed here.** Users download the official package directly from NVIDIA's servers (or let `scripts/01-prepare-wd387.sh` fetch and verify its SHA-256 checksum locally on their own machine).

2. **Apple `IOAcceleratorFamily2` / `IOGraphicsFamily` ABI Headers**
   - Copyright (c) Apple Inc.
   - **Not redistributed here.** During build, `scripts/02-build.sh` runs the patched `gen_era_headers.py` locally against the user's own installed macOS 12 system binaries to regenerate the macOS 12 ABI header layout (`iofam/` and `re/`).

## Upstream Open-Source Projects

This project builds on top of the following upstream open-source projects (pinned revisions recorded in `patches/upstream-pins.txt`):

| Component | Upstream Repository | License | Usage |
| :--- | :--- | :--- | :--- |
| **nvidia-macos-driver** | `https://github.com/vfishv/nvidia-macos-driver` (NullMoth Systems) | `GPL-3.0-only` | Base `NVRMLegacy`, `NVAccel`, `NVMTLDriver`, `gen_era_headers.py`, and macOS NVK patch chain |
| **metal2vulkan** (via `translator/`) | `https://github.com/steelbrain/metal2vulkan` (Anees Iqbal & NullMoth Systems) | `LGPL-3.0-or-later` | Apple AIR to SPIR-V shader translator (`libnvmtl_translate.dylib`) |
| **Mesa 3D (NVK / NAK)** | `https://gitlab.freedesktop.org/mesa/mesa` | `MIT` | Open-source Vulkan 1.3 driver & NAK compiler (`libvulkan_nouveau.dylib`); Rust crates under `MIT` / `Apache-2.0` |
| **NVIDIA open-gpu-kernel-modules** | `https://github.com/NVIDIA/open-gpu-kernel-modules` | `MIT` / `GPL-2.0-only` | RM SDK headers only (compile-time definitions) |
| **Khronos Vulkan-Headers & Vulkan-Loader** | `https://github.com/KhronosGroup/Vulkan-Loader` | `Apache-2.0` | Vulkan ICD loader (`libvulkan.1.dylib`) |
| **LLVM Project** | `https://github.com/llvm/llvm-project` | `Apache-2.0 WITH LLVM-exception` | Private AIR bitcode reader/disassembler runtime (`air-runtime/libLLVM.dylib`) |
