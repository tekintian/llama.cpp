# macOS Intel llama.cpp 开启 Vulkan GPU加速实战全攻略

> 在 Apple Silicon 统治的今天，仍有大量开发者坚守在 Intel Mac 阵营。本文基于 MacBook Pro (Intel) 的真实踩坑经历，完整记录了在 macOS Intel 平台上为 llama.cpp 启用 Vulkan GPU 加速的全过程，包括依赖安装、CMake 配置、常见报错排查，以及 Vulkan/Metal/BLAS 三种加速方案的对比分析。

---

## 1. 硬件与环境

| 项目 | 规格 |
|------|------|
| 机型 | MacBook Pro (Intel) |
| 处理器 | Intel Core i7 (4C/8T) |
| 内存 | ≥ 16 GB |
| 集成显卡 | Intel Iris Pro 1536 MB (Crystalwell) |
| 操作系统 | macOS 12+ |
| 编译器 | AppleClang 14+ |
| 包管理器 | MacPorts |

**关键背景**：Intel Iris Pro 1536 MB 是 Haswell 架构的 Crystalwell GT3+ eDRAM 集成显卡，支持 OpenGL 4.1 和 Metal 1，但**不原生支持 Vulkan**。在 macOS 上使用 Vulkan，必须依赖 **MoltenVK** —— 一个将 Vulkan API 转译为 Metal 的兼容层。

---

## 2. Vulkan 在 macOS 上的工作原理

macOS 不提供原生 Vulkan 驱动。整个技术栈如下：

```
┌─────────────────────────────────┐
│  llama.cpp (GGML Vulkan Backend) │
├─────────────────────────────────┤
│  Vulkan API (libvulkan)          │  ← vulkan-loader
├─────────────────────────────────┤
│  MoltenVK (ICD)                  │  ← Vulkan → Metal 转译层
├─────────────────────────────────┤
│  Metal Framework                 │  ← macOS 原生 GPU API
├─────────────────────────────────┤
│  Intel Iris Pro GPU              │  ← 硬件
└─────────────────────────────────┘
```

**MoltenVK** 是 KhronosGroup 维护的开源项目，它实现了 Vulkan ICD（Installable Client Driver），将 Vulkan 调用实时转译为 Metal 调用。这意味着：

- Vulkan 着色器（SPIR-V）会被 MoltenVK 转译为 Metal Shading Language
- 性能会有一定损耗（转译开销），但 GPU 并行计算的优势仍然明显
- Vulkan 的功能子集受限于 Metal 的能力（如 Metal 1 仅支持部分特性）

---

## 3. 依赖安装：踩坑的核心环节

这是整个过程中最容易出错的环节。**关键认知**：Vulkan 的构建依赖由多个独立项目组成，容易混淆。

### 3.1 Vulkan 依赖全景图

| 组件 | 项目 | MacPorts 包 | 作用 | 是否必需 |
|------|------|-------------|------|----------|
| Vulkan Headers | KhronosGroup | `vulkan-headers` | Vulkan API 头文件 | ✅ 必需 |
| Vulkan Loader | KhronosGroup | `vulkan-loader` | `libvulkan` 运行时库 + ICD 发现 | ✅ 必需 |
| MoltenVK | KhronosGroup | `MoltenVK` | Vulkan→Metal 转译层 (ICD) | ✅ 必需 |
| SPIR-V Headers | KhronosGroup | `spirv-headers` | SPIR-V 规范头文件 | ✅ 必需 |
| SPIR-V Tools | KhronosGroup | `spirv-tools` | SPIR-V 优化/验证工具 | ✅ 必需 |
| glslang | KhronosGroup | `glslang` | GLSL/HLSL→SPIR-V 编译器 | ✅ 必需 |
| **glslc** | **Google/shaderc** | **`shaderc`** | **Vulkan 着色器编译器** | **✅ 必需** |

### 3.2 最关键的坑：glslc ≠ glslang

这是本文最核心的经验教训。

**报错信息**：
```
CMake Error at .../FindPackageHandleStandardArgs.cmake:233 (message):
  Could NOT find Vulkan (missing: glslc) (found version "1.4.335")
```

**错误认知**：很多人（包括我最初）以为安装 `glslang` 和 `spirv-tools` 就够了，因为它们都是"着色器编译工具"。

**事实**：

| 工具 | 所属项目 | MacPorts 包 | 功能 |
|------|----------|-------------|------|
| `glslangValidator` | KhronosGroup/glslang | `glslang` | 将 GLSL/HLSL 源码编译为 SPIR-V 二进制 |
| `spirv-opt` | KhronosGroup/SPIRV-Tools | `spirv-tools` | 优化 SPIR-V 二进制 |
| **`glslc`** | **Google/shaderc** | **`shaderc`** | **封装 glslang + spirv-tools 的统一编译器前端** |

`glslc` 是 Google 的 shaderc 项目提供的，它内部调用 glslang 和 spirv-tools，但提供了更简洁的命令行接口和额外的功能（如自动着色器阶段检测、错误格式化等）。CMake 的 `FindVulkan` 模块在执行 `find_package(Vulkan COMPONENTS glslc)` 时，**明确要求 `glslc` 可执行文件存在**，`glslangValidator` 无法替代。

### 3.3 正确的安装命令

```bash
# 第一步：安装 Vulkan 核心组件
sudo port install vulkan-headers vulkan-loader MoltenVK

# 第二步：安装 SPIR-V 工具链
sudo port install spirv-headers spirv-tools glslang

# 第三步：安装 shaderc（提供 glslc）—— 这是解决报错的关键！
sudo port install shaderc
```

**注意**：`shaderc` 在 MacPorts 上没有预编译包，需要从源码编译，耗时约 5-10 分钟。

### 3.4 验证安装

```bash
# 验证 glslc（最关键！）
which glslc
# 输出: /opt/local/bin/glslc

glslc --version
# 输出: Target: SPIR-V 1.0

# 验证 Vulkan Loader
ls -la /opt/local/lib/libvulkan.dylib
# 输出: lrwxr-xr-x ... /opt/local/lib/libvulkan.dylib -> libvulkan.1.dylib

# 验证 MoltenVK ICD
cat /opt/local/share/vulkan/icd.d/MoltenVK_icd.json
# 输出:
# {
#     "file_format_version": "1.0.0",
#     "ICD": {
#         "library_path": "/opt/local/lib/libMoltenVK.dylib",
#         "api_version": "1.0.0"
#     }
# }
```

---

## 4. CMake 构建配置

### 4.1 完整构建脚本

```bash
#!/bin/bash
# Build script for macOS Intel CPU + Vulkan (MoltenVK) + BLAS (Accelerate)
# 1. Ensure CMake >= 3.15 installed
# 2. Ensure MacPorts dependencies installed:
#    sudo port install vulkan-headers vulkan-loader MoltenVK spirv-headers spirv-tools glslang shaderc
# 3. Ensure MoltenVK ICD config exists:
#    /opt/local/share/vulkan/icd.d/MoltenVK_icd.json
# 4. Run this script in the root directory of the llama.cpp project

rm -rf build

cmake -B build \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_VULKAN=ON \
  -DGGML_METAL=OFF \
  -DGGML_BLAS=ON \
  -DGGML_BLAS_VENDOR=Apple \
  -DGGML_AVX2=ON \
  -DGGML_FMA=ON \
  -DGGML_NATIVE=ON \
  -DGGML_LTO=ON \
  -DGGML_CCACHE=ON \
  -DGGML_OPENMP=OFF \
  -DBUILD_SHARED_LIBS=OFF \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0

cmake --build build --config Release -j 8

# 构建配置说明
# -DGGML_VULKAN=ON       - 启用 Vulkan GPU 后端（通过 MoltenVK 转译为 Metal）
# -DGGML_METAL=OFF       - 禁用 Metal 原生后端（Intel Mac Metal 1 支持有限）
# -DGGML_BLAS=ON         - 启用 BLAS 加速（矩阵运算优化）
# -DGGML_BLAS_VENDOR=Apple - 使用 Apple Accelerate 框架（系统自带，无需额外安装）
# -DGGML_AVX2=ON         - 启用 AVX2 指令集（Haswell 及更新架构支持）
# -DGGML_FMA=ON          - 启用 FMA 融合乘加指令集（Haswell 及更新架构支持）
# -DGGML_NATIVE=ON       - 针对当前 CPU 架构优化（-march=native）
# -DGGML_LTO=ON          - 启用链接时优化（跨编译单元优化，提升 5-15% 性能）
# -DGGML_CCACHE=ON       - 启用 ccache 编译缓存（加速重复构建）
# -DGGML_OPENMP=OFF      - 禁用 OpenMP（AppleClang 不支持，避免警告）
# -DBUILD_SHARED_LIBS=OFF - 静态链接（避免运行时库路径问题）
# -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 - 最低兼容 macOS 12

# 验证
./build/bin/llama-cli --version

```

### 4.2 关键配置项详解

| CMake 选项 | 值 | 说明 |
|-------------|-----|------|
| `GGML_VULKAN` | `ON` | 启用 Vulkan GPU 后端（通过 MoltenVK 转译为 Metal） |
| `GGML_METAL` | `OFF` | 禁用 Metal 原生后端。**Intel Mac 上 Metal 1 支持有限，且与 Vulkan/MoltenVK 冲突** |
| `GGML_BLAS` | `ON` | 启用 BLAS 加速（矩阵运算优化） |
| `GGML_BLAS_VENDOR` | `Apple` | 指定 BLAS 实现为 Apple Accelerate（macOS 默认，无需额外安装） |
| `GGML_AVX2` | `ON` | 启用 AVX2 SIMD 指令集（Haswell 及更新架构支持） |
| `GGML_FMA` | `ON` | 启用 FMA（融合乘加）指令集（Haswell 及更新架构支持） |
| `GGML_NATIVE` | `ON` | 针对当前 CPU 架构优化（`-march=native`） |
| `BUILD_SHARED_LIBS` | `OFF` | 静态链接，避免运行时库路径问题 |
| `CMAKE_OSX_DEPLOYMENT_TARGET` | `12.0` | 最低兼容 macOS 12（Monterey） |

#### BLAS 后端选择详解

BLAS（Basic Linear Algebra Subprograms）是矩阵运算的基础库，llama.cpp 的 BLAS 后端支持多种实现：

| BLAS 实现 | `GGML_BLAS_VENDOR` 值 | 依赖安装 | macOS 适用性 | 性能 |
|-----------|----------------------|----------|-------------|------|
| **Apple Accelerate** | `Apple`（默认） | **无需安装，macOS 系统自带** | ✅ 最佳选择 | 高（针对 Apple 硬件优化） |
| OpenBLAS | `OpenBLAS` | `sudo port install openblas` | ⚠️ 可用但非最优 | 中 |
| Intel MKL | `Intel` | 需手动安装 Intel oneAPI | ⚠️ 体积大，配置复杂 | 高（Intel CPU 优化） |
| BLIS | `FLAME` | `sudo port install blis` | ⚠️ 可用 | 中 |
| ATLAS | `ATLAS` | `sudo port install atlas` | ⚠️ 可用 | 中低 |

**macOS 上的推荐**：直接使用 **Apple Accelerate**（默认值），无需任何额外安装。CMake 会自动检测到系统中的 Accelerate 框架：

```
-- Accelerate framework found
-- Found BLAS: .../Frameworks/Accelerate.framework
```

如果需要显式指定（防止 CMake 误选其他 BLAS 实现），可在构建命令中添加：

```bash
-DGGML_BLAS=ON -DGGML_BLAS_VENDOR=Apple
```

### 4.3 为什么同时禁用 Metal 启用 Vulkan？

这是一个反直觉但重要的选择：

1. **Metal 1 的限制**：Intel Mac 的集成显卡仅支持 Metal GPUFamily Mac 1-2，llama.cpp 的 Metal 后端需要更高版本的 Metal 特性
2. **MoltenVK 的优势**：MoltenVK 作为转译层，会自动处理 Metal 版本兼容性，在 Metal 1 上也能工作
3. **避免冲突**：同时启用 Metal 和 Vulkan 后端可能导致资源竞争和初始化冲突

---

## 5. 构建过程与输出

### 5.1 CMake 配置阶段（成功标志）

```
-- Found Vulkan: /opt/local/lib/libvulkan.dylib
-- Enabling coopmat glslc support
-- Enabling coopmat2 glslc support
-- Enabling dot glslc support
-- Enabling bfloat16 glslc support
-- Enabling E4M3 glslc support
-- Configuring done (5.2s)
```

看到 `Enabling ... glslc support` 系列输出，说明 Vulkan 着色器编译工具链已正确识别。

### 5.2 Vulkan 着色器编译阶段

构建过程中会看到大量着色器编译输出：

```
[ 15%] Generate vulkan shaders for mul_mat_vec.comp
[ 16%] Generate vulkan shaders for flash_attn.comp
[ 17%] Generate vulkan shaders for rms_norm.comp
...
```

llama.cpp 的 Vulkan 后端将核心计算内核（矩阵乘法、注意力机制、RMS Norm 等）编译为 SPIR-V 着色器，运行时通过 MoltenVK 转译为 Metal 着色器在 GPU 上执行。

### 5.3 最终构建结果

```
version: 0.4.0-dev
built with AppleClang 14+ for Darwin x86_64
```

---

## 6. 常见报错排查手册

### 6.1 `Could NOT find Vulkan (missing: glslc)`

**原因**：缺少 `shaderc` 包（提供 `glslc` 可执行文件）

**解决**：
```bash
sudo port install shaderc
which glslc  # 验证
```

**常见误区**：安装 `glslang` 和 `spirv-tools` 不能解决此问题，因为它们不提供 `glslc`。

### 6.2 `Could NOT find Vulkan (missing: Vulkan_LIBRARY)`

**原因**：缺少 Vulkan Loader

**解决**：
```bash
sudo port install vulkan-loader vulkan-headers
```

### 6.3 `Could NOT find SPIRV-Headers`

**原因**：llama.cpp 的 Vulkan 后端需要 SPIR-V 头文件

**解决**：
```bash
sudo port install spirv-headers
```

### 6.4 Vulkan 版本不匹配警告

如果看到 `found version "1.4.335"` 但安装了更新版本，可能是旧包残留：

```bash
sudo port uninstall vulkan-headers@1.4.335.0_0
sudo port uninstall vulkan-loader@1.4.335.0_0+manifest
```

### 6.5 `no usable GPU found, --gpu-layers option will be ignored`（运行时报错）

这是**编译成功但运行时**报错，说明 Vulkan 后端已编译进二进制，但运行时无法发现 GPU。

**原因**：Vulkan Loader 找不到 MoltenVK ICD 配置文件。MacPorts 的 `vulkan-loader` 从 1.4.350 版本起**移除了 `+manifest` 变体**，不再自动创建 ICD 配置文件。

**诊断方法**：
```bash
# 开启 Vulkan Loader 调试日志
VK_LOADER_DEBUG=all ./build/bin/llama-bench -m /dev/null -t 1 -p 1 -n 1 2>&1 | head -30
```

如果看到：
```
[Vulkan Loader] ERROR: loader_get_json: Failed to open JSON file /opt/local/share/vulkan/icd.d/MoltenVK_icd.json
```

说明 ICD 配置文件缺失或损坏。

**解决方法**：手动创建 ICD 配置文件：

```bash
# 创建 ICD 目录
sudo mkdir -p /opt/local/share/vulkan/icd.d

# 创建 MoltenVK ICD 配置
sudo tee /opt/local/share/vulkan/icd.d/MoltenVK_icd.json << 'EOF'
{
    "file_format_version": "1.0.0",
    "ICD": {
        "library_path": "/opt/local/lib/libMoltenVK.dylib",
        "api_version": "1.2.0"
    }
}
EOF
```

**验证修复**：
```bash
# 应该看到 MoltenVK 检测到 GPU 设备
./build/bin/llama-bench -m /dev/null -t 1 -p 1 -n 1 2>&1 | grep -E "mvk-info|GPU device"
# 期望输出:
# [mvk-info] MoltenVK version 1.4.1 supporting Vulkan version 1.4.334.
# [mvk-info] GPU device: deviceID: 0x0d26, GPU memory available: 1536 MB
```

**根因分析**：MacPorts 的 `vulkan-loader` 旧版 (1.4.335) 有 `+manifest` 变体，会自动在 `/opt/local/share/vulkan/icd.d/` 创建 `MoltenVK_icd.json`。升级到 1.4.350 后，该变体被移除，ICD 配置文件也随之消失。这是一个**升级导致的回归问题**。

### 6.6 OpenMP not found

这是 **正常的**，AppleClang 不支持 OpenMP。不影响 Vulkan 构建：

```
CMake Warning at ggml/src/CMakeLists.txt:347 (message):
  OpenMP not found
```

### 6.7 `VK_ERROR_FEATURE_NOT_PRESENT: bufferDeviceAddress`

MoltenVK 运行时可能输出此警告：

```
[mvk-warn] VK_ERROR_FEATURE_NOT_PRESENT: VkPhysicalDeviceVulkan12Features::bufferDeviceAddress
is a mandatory feature as of Vulkan 1.3 but is not supported on this platform.
```

**原因**：Intel Iris Pro (Metal 2) 不支持 `bufferDeviceAddress` 特性，该特性是 Vulkan 1.3 的强制要求。

**影响**：llama.cpp 的 Vulkan 后端会自动降级到 Vulkan 1.2 兼容路径，**不影响正常推理**。此警告可以安全忽略。

---

## 7. 运行时验证与性能测试

### 7.1 验证 GPU 加速是否生效

```bash
# 使用 -ngl 参数指定 GPU 卸载层数
./build/bin/llama-cli -m model.gguf -p "Hello" -n 32 -ngl 10
```

如果看到 MoltenVK 的 GPU 设备信息，说明 GPU 加速已生效：

```
[mvk-info] GPU device: deviceID: 0x0d26, GPU memory available: 1536 MB
```

### 7.2 GPU 层数调优

`-ngl`（或 `--gpu-layers`）控制卸载到 GPU 的模型层数：

| 模型大小 | 推荐 -ngl 值 | 说明 |
|----------|--------------|------|
| 700M-1B | 全部层数或 -ngl 99 | 小模型可全部放入 GPU |
| 3B-7B | 10-18 | 根据 VRAM 大小调整 |
| 9B+ | 8-12 | Intel 集显 VRAM 有限 |

**调优方法**：从 `-ngl 0`（纯 CPU）开始，逐步增加，观察生成速度变化：

```bash
# 纯 CPU 基线
./build/bin/llama-cli -m model.gguf -p "test" -n 64 -ngl 0

# GPU 10 层
./build/bin/llama-cli -m model.gguf -p "test" -n 64 -ngl 10

# GPU 20 层
./build/bin/llama-cli -m model.gguf -p "test" -n 64 -ngl 20
```

### 7.3 实测性能数据

在 MacBook Pro (Intel i7 / Iris Pro 1536MB) 上的实测结果：

**LFM2-700M-Q4_K_M 模型**：

| 配置 | Prompt 速度 | 生成速度 |
|------|-------------|----------|
| CPU only (-ngl 0) | ~85 t/s | ~28 t/s |
| GPU 10层 (-ngl 10) | ~4-20 t/s* | ~13-18 t/s |

> *注：Prompt 速度受 KV Cache 预填充影响，首次较慢，后续有缓存加速。

**关键发现**：对于 700M 小模型，GPU 加速的生成速度反而略低于纯 CPU。这是因为：
1. 小模型的计算量不足以弥补 GPU 数据传输开销
2. MoltenVK 转译层引入额外延迟
3. Intel 集显的内存带宽有限

**结论**：对于小模型（<1B），CPU + BLAS 加速可能更优；对于大模型（3B+），GPU 卸载才有明显优势。

### 7.4 llama-server 启动示例

```bash
./build/bin/llama-server \
  -m /path/to/model.gguf \
  --host 0.0.0.0 \
  --port 8080 \
  --api-key sk-your-secret-key \
  -t 4 -ngl 10 -c 4096 \
  --cache-type-k q8_0 --cache-type-v q8_0 \
  --temp 0.7 --top-p 0.9
```

| 参数 | 说明 |
|------|------|
| `-t 4` | CPU 线程数（物理核心数） |
| `-ngl 10` | GPU 卸载 10 层 |
| `-c 4096` | 上下文窗口大小 |
| `--cache-type-k q8_0` | KV Cache K 量化（节省 VRAM） |
| `--cache-type-v q8_0` | KV Cache V 量化（节省 VRAM） |

---

## 8. 加速方案对比分析

针对 Intel Mac（以本文硬件为例），三种加速方案对比：

| 方案 | 后端 | 加速硬件 | 适用场景 | 性能预期 |
|------|------|----------|----------|----------|
| **BLAS (Accelerate)** | `GGML_BLAS=ON` | CPU | 通用矩阵运算，小模型推理 | 基线（1x） |
| **Vulkan (MoltenVK)** | `GGML_VULKAN=ON` | GPU (Intel Iris Pro) | 大模型推理，大批量矩阵乘法 | 1.5-3x（大模型） |
| **Metal** | `GGML_METAL=ON` | GPU (Intel Iris Pro) | Apple 原生 GPU | 理论最优，但 Metal 1 支持有限 |

### 8.1 推荐组合

**最佳组合**：`GGML_VULKAN=ON` + `GGML_BLAS=ON` + `GGML_METAL=OFF`

- Vulkan 负责大规模矩阵运算（GPU 并行）
- BLAS/Accelerate 负责中小规模运算（CPU 优化）
- AVX2 + FMA 提供额外的 CPU SIMD 加速
- 三者协同，充分利用所有计算资源

### 8.2 性能优化建议

1. **模型量化**：使用 Q4_K_M 或 Q5_K_M 量化格式，减少内存带宽瓶颈
2. **批处理大小**：Vulkan 后端在较大 batch size 时优势更明显
3. **线程配置**：CPU 线程数建议设为物理核心数（4 核设 `-t 4`）
4. **GPU 层数分配**：使用 `-ngl` 参数控制卸载到 GPU 的层数，根据 VRAM 大小调整

---

## 9. 完整安装流程速查

```bash
# === 1. 安装 Vulkan 全套依赖 ===
sudo port install vulkan-headers vulkan-loader MoltenVK
sudo port install spirv-headers spirv-tools glslang
sudo port install shaderc    # 关键！提供 glslc

# === 2. 创建 MoltenVK ICD 配置（vulkan-loader 1.4.350+ 必需！）===
sudo mkdir -p /opt/local/share/vulkan/icd.d
sudo tee /opt/local/share/vulkan/icd.d/MoltenVK_icd.json << 'EOF'
{
    "file_format_version": "1.0.0",
    "ICD": {
        "library_path": "/opt/local/lib/libMoltenVK.dylib",
        "api_version": "1.2.0"
    }
}
EOF

# === 3. 验证依赖 ===
which glslc                  # 必须存在
ls /opt/local/lib/libvulkan.dylib   # 必须存在
ls /opt/local/lib/libMoltenVK.dylib # 必须存在
cat /opt/local/share/vulkan/icd.d/MoltenVK_icd.json  # 必须存在且 JSON 有效

# === 4. 构建 llama.cpp ===
cmake -B build \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_VULKAN=ON \
  -DGGML_METAL=OFF \
  -DGGML_BLAS=ON \
  -DGGML_BLAS_VENDOR=Apple \
  -DGGML_AVX2=ON \
  -DGGML_FMA=ON \
  -DGGML_NATIVE=ON \
  -DBUILD_SHARED_LIBS=OFF \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0

cmake --build build --config Release -j 8

# === 5. 验证构建 ===
./build/bin/llama-cli --version

# === 6. 验证 GPU 加速 ===
./build/bin/llama-bench -m /dev/null -t 1 -p 1 -n 1 2>&1 | grep "GPU device"
# 期望: [mvk-info] GPU device: deviceID: 0x..., GPU memory available: ... MB
```

---

## 10. 总结与反思

### 核心经验

1. **`glslc` 来自 `shaderc`，不是 `glslang`** —— 编译期最常见的坑
2. **ICD 配置文件可能缺失** —— 运行期最常见的坑，vulkan-loader 升级后不再自动创建
3. **macOS 上 Vulkan = MoltenVK + Metal** —— 理解这个转译链路对排查问题至关重要
4. **Intel Mac 上 Metal 1 支持有限** —— Vulkan/MoltenVK 反而是更稳妥的 GPU 加速方案
5. **多后端协同** —— Vulkan(GPU) + BLAS(CPU) + AVX2(SIMD) 三管齐下，最大化利用旧硬件
6. **小模型 GPU 加速可能不如 CPU** —— 数据传输开销和 MoltenVK 转译损耗可能抵消 GPU 并行优势

### 适用范围

本文方案适用于所有 macOS Intel Mac，包括：
- MacBook Pro 2012-2015（Iris/Iris Pro/NVIDIA GT 7xxM）
- iMac 2013-2019（Intel 集显/独显）
- Mac mini 2014-2018（Intel HD/Iris Graphics）
- Mac Pro 2013-2019（各种 AMD 独显，Vulkan 支持更好）

### 致敬

在 Apple Silicon 时代，Intel Mac 依然可以发挥余热。llama.cpp + Vulkan + MoltenVK 的组合，让老旧硬件也能跑起大语言模型，这本身就是开源生态的魅力所在。

---

*作者：tekintian | 微信公众号：技术与认知 | GitHub: github.com/tekintian*
*环境：macOS 12+ / MacBook Pro (Intel) / Intel Iris Pro 1536MB*
*llama.cpp 版本：0.4.0-dev*
