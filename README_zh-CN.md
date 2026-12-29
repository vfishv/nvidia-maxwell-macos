# nvidia-maxwell-macos

[English](README.md) | **简体中文**

**macOS 12 Monterey (x86_64) 硬件加速驱动方案：NVIDIA Maxwell (GTX 950 / GM206) — 显示器直出 + WindowServer Metal 硬件合成 + OpenGL 4.1 + Apple Metal + Vulkan 1.3**

本项目提供一套干净、可复现、合规开源的补丁与脚手架，将 **NVIDIA 官方最后一版 macOS WebDriver 387 (`387.10.10.10.40.140`)** 的底层硬件初始化/显示引擎能力，与 **NullMoth `nvidia-macos-driver`** 以及 **Mesa 26.3 NVK / NAK** 现代图形栈结合，使 NVIDIA Maxwell 显卡在 **macOS 12 Monterey** 上实现完整的显示器直出、**WindowServer Metal 硬件合成**、**OpenGL 4.1 (`AppleMetalOpenGLRenderer`)**、**Apple Metal** 与 **Vulkan 1.3** 硬件加速（显示器插回主板核显时自动回退）。

> **法律与开源合规声明**：本仓库**仅包含原创补丁、构建/安装脚本、配置模板与测试源码**（`GPL-3.0-only`），**不包含任何 NVIDIA WebDriver 387 专有二进制文件，也不包含任何 Apple `IOAcceleratorFamily2` 衍生头文件**。用户需在本地运行脚本，直接从 NVIDIA 官方 CDN 获取 WebDriver 387 安装包，并基于本机 macOS 12 系统内核动态生成 ABI 头文件。详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

---

## 实测验证结果 (Live Verified)

- **验证平台**：macOS 12.7.6 Monterey (`21H1320`, x86_64) + OpenCore
- **验证显卡**：NVIDIA GeForce GTX 950（Maxwell 2.0 / GM206-A / SM 5.2 / PCI ID `10de:1402` / 2 GB VRAM）
- **实测功能清单**：
  - **独立显示器直出（HDMI / DisplayPort）**：`2256×1504 @ 60Hz`，`Main Display: Yes`，`NVAccel` 通过 387 `NVDA` `IOAccelDisplayPipe` 驱动（`debug.nvaccel_iop_fail = 0`）
  - **WindowServer Metal 硬件合成**：`CGDirectDisplayCopyCurrentMetalDevice(CGMainDisplayID())` 指向 **GeForce GTX 950 (`NVMTLDevice`)**，登录界面、鼠标光标与整个桌面完全由 GTX 950 Metal 合成（全部 173/173 个 macOS 12 `QuartzCore` + `SkyLight` 系统着色器全通过），显示器插回主板核显时自动回退至 Intel HD 530
  - **OpenGL 4.1 硬件加速（`AppleMetalOpenGLRenderer`）**：`GL_VENDOR = NVIDIA`、`GL_RENDERER = GeForce GTX 950 (NVMTL over ...)`、`GL_VERSION = 4.1 Metal - 76.3`、`GL_GLSL = 4.10`，实测 GLSL 410 FBO 渲染 + `glReadPixels` 像素精确一致（`(204, 102, 51, 255)`，`glGetError = 0`，零软件回退）
  - **原生硬件光标**：`CGCursorIsVisible = True`、`CGCursorIsDrawnInFramebuffer = False`（登录界面、桌面与 `Cmd+Ctrl+Q` 锁屏界面均正常）
  - **Apple Metal (`Metal GPUFamily macOS 2`)**：`nv950-mtltest` **4/4 PASS**，Godot 4 / MoltenVK 8x MSAA + Argument Buffers Tier 2 实机渲染像素级一致，严格沙盒 `WebKit.WebContent` / Tauri 应用（Safari、Clash Verge、Sourcetree）稳定运行
  - **Vulkan 1.3 (Mesa 26.3 NVK + NAK)**：Compute + Transfer + 3D + D32F Tiled Depth 全部通过（SM 5.2、128 KiB 大页对齐、0 误差）
- **理论适用范围**：Maxwell 1.0/2.0（GM10x / GM20x：GTX 750/750 Ti、GTX 950–980 Ti、TITAN X）及 Pascal（GP10x：GTX 1050–1080 Ti）on macOS 12 x86_64。（目前仅在 GTX 950 GM206 上完成实机全链路验证，欢迎提交其他型号测试反馈。）

---

## 系统架构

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

## 核心补丁说明 (`patches/`)

所有上游精确版本固定在 [`patches/upstream-pins.txt`](patches/upstream-pins.txt) 中，以下 4 个补丁均通过 `git apply --check` 验证：

1. **[`patches/nvrmlegacy-maxwell.patch`](patches/nvrmlegacy-maxwell.patch)**（作用于 `nvidia-macos-driver`）
   - 适配 WebDriver 387 `NVDAResmanWeb` 在 macOS 12 上的 RM Escape / Handle / 内存映射协议与 `IOProbeScore` 优先级，使 Maxwell/Pascal GPU 可被 `NVRMLegacy` 稳定接管并向用户态暴露 RM 通道。
2. **[`patches/nvaccel-macos12.patch`](patches/nvaccel-macos12.patch)**（作用于 `nvidia-macos-driver`）
   - 扩展 `build/legacy/gen_era_headers.py` 以支持 macOS 12 (`NM_ERA=1200`) 的独立 `IOAccelLegacy*` 类继承链、`eLockType`/`eIOAccelSurfaceShapeBits` 强类型枚举及 `IOGraphicsAccelerator2::resourceTypeForIOSurface()` 返回值修正。
   - 在 `NVAccel` (`nvrm-accel.cpp` / `nvaccel_stubs.h`) 中打通 387 `NVDA` DisplayPipe 桥接：激活 `fLegacyNvda` + `gNvScanout` + `gNvIop`、从 BAR1 导出扫描输出内存使 `pipe->isActive()` 就绪、开机即发布 `MetalPluginName` 与 `IOGLBundleName = AppleMetalOpenGLRenderer`（支持 `-nvaccelnogl` 关闭）并通过 `legacyNvdaHasDisplay()` 自动检测无屏状态实现核显自动回退，同时提供 `NVTask` 16-slot legacy GPUVA 回退、`NVMemoryMap` 透传及 SysMem (`0x80`) `resourceTypeForIOSurface()`。
3. **[`patches/nvmtl-macos12.patch`](patches/nvmtl-macos12.patch)**（作用于 `nvidia-macos-driver`）
   - 提供 `plugin/sdk13_metal_compat.h`，为 macOS 12 / SDK 13.1 环境屏蔽 macOS 15/26 专有的 Metal 4 与 MetalFX/DLSS 符号，按系统版本动态选择 `featureProfile`，对可选 NVDEC dylib 增加存在性探测，并补充 `MTLHeap` 放置式 MSAA 颜色/深度纹理支持（`nvmtl_vk_image_create_ms_placed`、`nvmtl_vk_depth_create_full_placed`、`nvmtl_vk_image_size_align_ms`）。
   - 在 `plugin/NVMTLGL.m` 中打通 macOS 12 **OpenGL 4.1 (`AppleMetalOpenGLRenderer`)**：由 `GPUCompiler/32023` + `libGLDPlugin32023.dylib` 自动回落至 macOS 12 的 `31001` 版本，并兼容 macOS 12 `_MTLFunction` 的 `bitcodeData` selector（macOS 13+ 为 `bitcodeDataInternal`）。
   - 保障 **WindowServer 与 WebKit 严格沙盒稳定**：在 387 `NVDA` 模式及拒绝读取 `debug.*` sysctl 的沙盒进程中安全保持 SysMem IOSurface 回写（`nvmtl_legacy_nvda_sysmem`），通过检测 `IODisplayConnect` 支持核显自动回退，将缓存写入由 `writeToFile:atomically:YES`（触发 `SYS_fsctl` 242）改为 POSIX `write + rename`，并跳过 `utimes()`（`SYS_utimes` 138）彻底消除 `com.apple.WebProcess.sb` 对 Safari / Clash Verge / Sourcetree 等 WebView 进程的 `SIGKILL`。
   - 修复 4 处 macOS 12 Rust 着色器翻译器（`translator`）问题：（1）原始缓冲重试路径启用 BDA 设备指针（`emit_tiers.rs`，修复 Godot 4 / MoltenVK Argument Buffers Tier 2 渲染异常）；（2）识别 macOS 12 不带 `section "air.fc_initializer"` 的 `externally_initialized` `.MTL_FC_INIT_*` 函数常量（`meta/globals.rs`，让 `QuartzCore` ubershader 完整折叠 31 个 `FragmentShaderConfig` 字段）；（3）支持标量全局 `%"struct.metal::sampler"` 与单写 sampler 栈槽直通转发（`sampler_table.rs`）；（4）支持 `Float32Bits` 特殊常量（如 `half +qnan`）向 IEEE `Half` 转换（`emitter/types.rs`）。
4. **[`patches/nvk-maxwell.patch`](patches/nvk-maxwell.patch)**（作用于 Mesa `26.3.0-rc3` + 上游 `REL=3.1` + `nvk-legacy-rm`）
   - 修复 Maxwell (SM 5.0/5.2) 在 NAK 与 NVK 中的关键硬件差异：禁用仅限 Turing+ (SM 73+) 的 predicated `OpLd`、按架构区分 128 KiB（Maxwell）与 64 KiB（Pascal+）大页及 Arena 对齐、补充 Kepler/Maxwell/Pascal MMU PTE kind 映射、兼容 387 RM 132 字节设备名结构与显式对象句柄分配、并在默认静默模式下收敛诊断 stderr 输出（可通过 `NVK_VERBOSE=1` 开启）。

---

## 目录结构

```text
nvidia-maxwell-macos/
├── LICENSE                      # GPL-3.0-only
├── THIRD_PARTY_NOTICES.md       # 第三方开源许可与专有组件合规说明
├── README.md                    # English documentation
├── README_zh-CN.md              # 中文文档
├── config/
│   ├── nvmtl-allow.txt          # Metal 进程白名单（默认 *，启用 WindowServer + 全部应用）
│   └── nvk_icd.json             # Vulkan ICD 清单
├── patches/
│   ├── upstream-pins.txt        # 所有上游 Git Commit、WebDriver 387 SHA-256 与补丁校验值
│   ├── nvrmlegacy-maxwell.patch
│   ├── nvaccel-macos12.patch
│   ├── nvmtl-macos12.patch
│   └── nvk-maxwell.patch
├── scripts/
│   ├── 01-prepare-wd387.sh      # 下载/校验 WebDriver 387、提取 4 个 RM kext 并修补 NVDARequiredOS
│   ├── 02-build.sh              # 拉取上游、打补丁、本地生成 macOS 12 ABI 头文件并编译全部组件
│   ├── 03-install.sh            # 离线 6-kext 预链接检查、原子替换 GPUBundles、安装 kext 并触发 Aux KC
│   └── uninstall.sh             # 一键回滚（--all 或 --metal-only）
└── tests/
    ├── nv950-mtltest.m          # 原生 Apple Metal 4 项验证套件
    ├── run-tests.sh             # 一键编译并运行 Metal + Vulkan 验证
    └── vk-test/                 # Vulkan 1.3 Compute / 3D+D32F / Caps 测试源码与着色器
```

---

## 环境与 OpenCore 前置要求

### 构建环境（在目标 macOS 12 x86_64 机器上构建最方便）
- **macOS 12 Monterey (x86_64)** 与 **Xcode / Command Line Tools**
- 构建工具链：`git`、`python3`（Mesa 构建需 Python 3.11+ + `mako` + `pyyaml`）、`meson`、`ninja`、`cmake`、`pkg-config`、`glslangValidator`
- Rust 工具链：`rustc` / `cargo` + `bindgen`（编译 Mesa NAK 与 `libnvmtl_translate.dylib`）
- LLVM 21.1.8 源码（通过 `LLVM_SRC_DIR` 传入）或本机静态 LLVM 21 开发库（用于链接私有 `air-runtime/libLLVM.dylib`，不得依赖 Homebrew 动态库）

### OpenCore 配置要求
1. **SIP 允许第三方 kext 与 AMFI 启动参数**：将 `NVRAM -> csr-active-config` 设为 `430A0000`（`0x0A43`，macOS 12 实测 `csr_check(0x8) == 0`）。
2. **`boot-args`**：
   - **推荐完整参数**：`nvda_drv_vrl=1 nvrmlchan=2 gfxrst=4 agdpmod=pikera nvaccel=1 amfi=0x80 ipc_control_port_options=0`
   - 其中 `amfi=0x80 ipc_control_port_options=0` 允许 Apple 平台签名进程（`WindowServer`、`Safari`/`WebKit`、`CoreDisplay`）加载 ad-hoc 签名的 `NVMTLDriver.bundle`。
   - **必须移除**：`nv_disable=1` 与 `-wegnoegpu`，且确保 SSDT / `DeviceProperties` 中没有禁用 NVIDIA PCIe 插槽。
3. **强烈建议**：操作前完整备份 EFI 分区，并确保有 SSH 或备用核显/单用户模式手段可用于紧急回滚。

---

## 快速开始（4 步构建与安装）

### 第 1 步：准备 NVIDIA WebDriver 387 基础 kext
脚本会自动从 NVIDIA 官方地址下载 `WebDriver-387.10.10.10.40.140.pkg`（或通过 `--pkg` 指定本地包），校验 SHA-256，提取 4 个 RM kext 并自动将 `NVDARequiredOS` 修补为当前系统版本号：

```bash
bash scripts/01-prepare-wd387.sh
# 如本地已下载 pkg：
# bash scripts/01-prepare-wd387.sh --pkg /path/to/WebDriver-387.10.10.10.40.140.pkg
```

### 第 2 步：编译全部内核扩展与图形栈
```bash
bash scripts/02-build.sh
```
支持通过环境变量复用本地已有的 Git 仓库（只读引用，绝不修改原仓库），也支持 `--only <component>` 按组件增量编译：

```bash
# 示例：复用本地仓库，仅重编 NVAccel
UPSTREAM_DRIVER_DIR=/path/to/nvidia-macos-driver \
OGKM_DIR=/path/to/open-gpu-kernel-modules \
  bash scripts/02-build.sh --only nvaccel
```

### 第 3 步：预链接校验与安全安装
安装脚本会**先在 `/var/tmp` 执行离线 6-kext `kmutil create -n aux` 预链接验证**，确认所有符号无误后才写入系统，并以**新 inode 原子替换**方式安装 `GPUBundles`（避免 XNU `cs_mtime` 校验触发 `SIGKILL`）：

```bash
# 可先仅做只读预链接演练（不修改系统）
sudo bash scripts/03-install.sh --dry-run

# 正式安装
sudo bash scripts/03-install.sh
```

安装完成后：
1. 打开 **系统偏好设置 → 安全性与隐私 → 通用**，点击底部系统扩展提示旁的 **“允许 (Allow)”**（如提示需要重启，先确认 OpenCore `boot-args` 已包含 `nvaccel=1`）。
2. 重启进入 macOS 12。

### 第 4 步：运行 Metal + Vulkan 实机验证
```bash
bash tests/run-tests.sh
# 或单独运行 Metal / Vulkan：
# bash tests/run-tests.sh --metal-only
# bash tests/run-tests.sh --vk-only --trace
```

预期输出：
- Metal：**`ALL 4 METAL TESTS PASSED ON GeForce GTX 950 (...)`**
- Vulkan：Compute + 3D + Depth32Float 全部 `PASS`

---

## 已知限制、排错与回滚

1. **初次从核显切到独显时登录界面不显示鼠标，登录后恢复正常**：
   - 原因通常是 `/Library/Preferences/com.apple.windowserver.plist` 仍残留旧核显显示器配置，导致 LoginWindow 阶段主屏幕/光标映射错位。登录桌面后鼠标与 `Cmd+Ctrl+Q` 锁屏光标均正常；如需彻底消除登录界面异常，可备份后删除旧的 `/Library/Preferences/com.apple.windowserver.plist` 并重启让 WindowServer 重新生成显示拓扑。
2. **核显自动后备与安全回退开关**：
   - 默认 `/Library/GPUBundles/nvmtl-allow.txt` 为 `*`：显示器接在 GTX 950 时自动启用 GTX 950 WindowServer Metal 合成 + OpenGL 4.1 硬件加速；若把显示器插回主板核显，`NVAccel` 与 `NVMTLDriver` 会自动进入 headless 模式并让 `WindowServer` 回退到核显（无需改任何配置）。
   - 如需在显示器插独显时手动把 `WindowServer` 切回核显，只需在 `/Library/GPUBundles/nvmtl-allow.txt` 的 `*` 上方加上一行 `-WindowServer`（或在 OpenCore `boot-args` 中加入 `-nvaccelnogl`）。
3. **当前不支持的特性**：
   - Maxwell 架构不包含硬件光线追踪与 Tensor Core，因此不支持 MetalFX / DLSS 及 Metal 4；NVDEC 硬件视频解码暂未启用。
4. **一键回滚 / 卸载**：
   ```bash
   # 完整卸载全部 6 个 kext 与 /Library/GPUBundles 组件
   sudo bash scripts/uninstall.sh --all

   # 或仅卸载 Metal/NVAccel（保留 387 RM + NVRMLegacy）
   sudo bash scripts/uninstall.sh --metal-only
   ```
   随后从 OpenCore `boot-args` 中移除 `nvaccel=1` 并重启。

---

## 致谢与许可证

- 衷心感谢 **[NullMoth Systems (`nvidia-macos-driver`)](https://github.com/vfishv/nvidia-macos-driver)** 开创性的 macOS NVIDIA 开源驱动架构、legacy 时代头文件重建工具链及 macOS NVK 移植工作。
- 感谢 **Mesa 3D (NVK / NAK)**、**steelbrain (`metal2vulkan`)**、**Khronos Group (`Vulkan-Loader`)** 及 **NVIDIA (`open-gpu-kernel-modules`)** 社区。
- 本仓库采用 **GNU General Public License v3.0 (`GPL-3.0-only`)** 许可发布，详见 [LICENSE](LICENSE)。
