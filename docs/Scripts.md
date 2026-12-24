# 脚本说明

本目录的脚本是开发、打包、验证和诊断工具，不是满屏 App 的运行组件，也不会随
`满屏.app` 分发。应用本体为纯 Swift/AppKit/SwiftUI；这些 Python 脚本保留了 Python
实现，主要因为它们涉及 JSON/plist 解析、哈希校验、进程与超时管理、本地 HTTP
服务、数值对比和单元测试，用 shell 改写会明显增加维护成本且更容易出错。

- 运行前提：Python 3 与 Xcode/Swift 工具链（`swift`、`xcrun`、`codesign`、`otool` 等）。
- 多数脚本仅使用 Python 标准库；渲染器/着色器验证脚本使用 `numpy`。
- 原始日志、截图和测量结果均写入 `.build/` 或明确指定的临时输出目录，不写入 App 包。
- 使用入口和完整命令见 [README](../README.md) 与 [Development.md](Development.md)。

## 构建、打包与安装

| 脚本 | 用途 |
|---|---|
| `scripts/app_identity.py` | 公共常量模块：正式版/调试版/性能测试版的 Bundle ID、应用名、可执行文件名、URL Scheme 和签名配置目录。供其他脚本导入，不单独运行。 |
| `scripts/build_mpv.py` | 在 `.build/` 的隔离环境里构建固定版本、应用了锁定补丁的 arm64 `libmpv`，不会安装或覆盖 Homebrew 中的 mpv。 |
| `scripts/bundle.py` | 发布打包入口：校验 `Dependencies.lock.json` 和 mpv 源码补丁，收集并重写动态库闭包、复制资源/CA 证书/图标/第三方许可、生成 SBOM 与清单，并按固定证书顺序签名 `满屏.app`。 |
| `scripts/build_debug_app.py` | 复用已封装的 Release 运行时闭包生成 `.build/ui/满屏 Debug.app`，不重新构建 libmpv。 |
| `scripts/debug_build_fingerprint.py` | 计算源码与构建输入的指纹，把 Debug 包绑定到其 Swift 构建和已验证的输入，供构建、安装和截图脚本核对。 |
| `scripts/install_local_app.py` | 校验并原子安装 `满屏.app`；支持 `--build` 重新构建、`--debug` 开发包、`--replace` 覆盖安装、`--restart` 重启以及已验证 bundle 缓存。 |
| `scripts/resource_bundles.py` | `bundle.py` 的资源 bundle 白名单模块：只复制产品需要的 SwiftPM bundle，并改写为不依赖 checkout 目录名的稳定 CFBundleIdentifier。 |
| `scripts/make_app_icon.py` | 从 `Resources/AppIcon/AppIcon.icon` 生成满屏图标资源（`.icns`、侧栏图标、菜单栏模板、调试角标等），使用 macOS 原生工具，无 pip 依赖。 |
| `scripts/collect_licenses.py` | 依据 `Dependencies.lock.json` 收集所有随附动态库的许可全文到 `ThirdPartyNotices/Libraries`；发现缺失许可会失败。 |
| `scripts/generate_bili_protocol.py` | 按 `Protocols/codegen.lock.json` 重新生成锁定的 BiliKernel Swift 协议代码和独立 fake wire fixtures，校验 protoc 与生成器版本/SHA；`--check` 只比较不修改。 |
| `scripts/generate_artcnn.py` | 使用官方 ArtCNN 片段生成器重新导出固定的 ArtCNN 权重和着色器片段，不依赖机器学习库；保留原始 MIT 文件头。 |
| `scripts/import_ai_provider_logos.py` | 从 LobeHub 的 `@lobehub/icons-static-svg` 包导入 AI 服务图标 SVG，统一为 24×24 并修正 CoreSVG 不接受的数据。 |

## 发布校验与隐私检查

| 脚本 | 用途 |
|---|---|
| `scripts/privacy_check.py` | 检查受版本控制的文件（以及可选传入的已构建 App）是否包含主目录路径、邮箱、Cookie/令牌、API 密钥、代理链接、公网 IPv4 等个人信息；`--authors` 还会检查 Git 提交作者是否为 noreply 地址。 |
| `scripts/verify_bundle.py` | 重新计算 `BundleManifest.json` 中的最终哈希，校验应用身份和资源 bundle，并用仅包含系统路径的 `PATH` 验证打包后的运行时依赖闭包；支持 `--static-only`。 |

## 性能、内存与网络稳定性诊断

| 脚本 | 用途 |
|---|---|
| `scripts/performance_check.py` | 串行运行离线 Release 诊断：可生成测试媒体，测量滚动、播放、播放器开关和页面切换，并与本机独立 mpv 对比；结果只写入 `.build/perf*`。 |
| `scripts/memory_check.py` | 对关闭状态的播放器做多轮创建/渲染/关闭，采集 `vmmap` 摘要和 `leaks` 结果；支持分配栈图对比，不使用 sudo。 |
| `scripts/scroll_fps_check.py` | 在隔离的 `--perf-fixture` 运行中通过 `CADisplayLink` 测量网格滚动帧间隔和主线程忙碌时间，输出 JSON 到 `.build/`。 |
| `scripts/scroll_fps_compare.py` | 交替运行两个版本 App 的 `scroll_fps_check.py`（A/B/A/B…），让机器负载对两边尽可能公平。 |
| `scripts/anonymous_playback_check.py` | 运行一次安静的匿名播放诊断：子进程使用 fixture 设置、拒绝读取保存的凭据，只允许公开 GET 接口；结果仅保留标量 PERF 行。 |
| `scripts/net_fault_server.py` | 仅监听本机回环的 HTTP Range 媒体源，按时间注入有界故障（超时、断流、403 等），不读取真实凭据、不修改系统网络；也提供 `FaultOrigins` 给其他诊断脚本导入。 |
| `scripts/net_fault_selftest.py` | `net_fault_server.py` 的标准库回归测试，只向 `.build/` 写入合成字节。 |
| `scripts/network_stability_check.py` | 使用本地故障源串行运行隔离 fixture App，验证超时回收、失败传播和日志脱敏；只终止本次启动的子进程，产物限制在 `.build/`。 |
| `scripts/network_stability_suite.py` | 复现 20 个回环稳定性用例矩阵，可选运行 8 个恢复扩展用例；`--plan-only` 只输出标量计划，性能分析用例不计入 CPU 对比。 |
| `scripts/media_isolation_check.py` | 验证 mpv 媒体隔离选项为 fail-closed，并执行一次本地回环持续 403 的性能负载；`--self-test` 会把 C 桥接编译到内存中的假 mpv API。 |
| `scripts/live_check.py` | 从已有的 Debug 构建捕获只读页面（不改动、不重建、不重新签名）；用于离线样本页面截图和只读验收，支持 `--fixture` 和实网只读模式。 |
| `scripts/live_readonly_check.py` | 匿名检查直播只读契约，使用固定 GET 允许列表，从不加载登录数据。 |

### 诊断公共模块

| 脚本 | 用途 |
|---|---|
| `scripts/diagnostic_audio.py` | 播放诊断共享的音频与对齐 CPU 数据的标量汇总函数；被性能/网络/媒体隔离脚本导入，不单独运行。 |
| `scripts/diagnostic_privacy.py` | 清理开发者测量文本中的本机路径和凭据；被多个诊断脚本导入，不单独运行。 |
| `scripts/diagnostic_terminal.py` | 稳定性诊断共享的终止恢复判定逻辑（确认在规定预算内进入并保持在失败状态）；不单独运行。 |

## 渲染器与着色器验证

这些脚本用于对比生产 `VideoSurface`/CGL、原始 `gpu-next`、参考 CPU 计算和不同预设的输出，
多数依赖 `numpy` 以及本机 Homebrew 的 `mpv`/`ffmpeg`，并读取 `.build/` 中的测试媒体或
`dist/integration/`、`dist/renderer/` 等已构建 App。它们是实验性/证据生成工具，不是常规
`swift test` 的替代品。

| 脚本 | 用途 |
|---|---|
| `scripts/verify_artcnn_golden.py` | 用 `gpu-next` 渲染每个 ArtCNN 着色器并与兼容版本逐像素比较，输出偏差统计到金样本证据文件；可传着色器文件名只测指定项。 |
| `scripts/verify_color_controls.py` | 生成 `None` 色彩管线的两组对照结果，比较生产 CGL 输出与独立参考解码结果，写回色彩对照证据。 |
| `scripts/verify_full_pipeline.py` | 比较生产 `VideoSurface`/CGL 与原始 `gpu-next` 的完整管线输出，要求像素一致、不做缩放或 ROI 裁剪。 |
| `scripts/verify_renderer_compatibility.py` | 验证生产渲染器与原始 `gpu-next` 金样本在选定预设下的像素与属性兼容性。 |
| `scripts/verify_renderer_linear.py` | 将原始 CGL 中性 SDR 色条与独立的 libplacebo CPU EOTF 参考结果比较，覆盖多种峰值/对比度设置。 |
| `scripts/verify_renderer_production.py` | 对 Release 版本的 `VideoSurface` 运行本地探针，检查未修改的 RGBA16F 捕获、线性目标、HDR fallback 与暂停/主线程阻塞等行为。 |
| `scripts/verify_renderer_regressions.py` | 运行聚焦的 CGL pass、元数据、字幕、几何和 HDR fallback 回归探针，并记录捕获哈希和呈现属性。 |
| `scripts/verify_shader_runtime.py` | 逐个加载 Anime4K、ArtCNN、RAVU、nnedi3 等画质预设运行 App 诊断，收集渲染统计、着色器错误和耗时矩阵。 |
| `scripts/verify_sigmoid_controls.py` | 运行一次 `None`-only sigmoid 对照实验，保留现有 fixture 与原始像素并输出差异指标。 |

## 测试与可移植性检查

| 脚本 | 用途 |
|---|---|
| `scripts/diagnostic_checks_test.py` | 回归测试诊断脚本的失败传播、路径脱敏和可移植输出。 |
| `scripts/install_local_app_test.py` | 回归测试安装脚本的构建/安装顺序、bundle 缓存复用及 Release 与开发版目录隔离。 |
| `scripts/live_check_test.py` | 回归测试只读截图脚本的源码新鲜度检查与原生捕获失败处理。 |
| `scripts/portable_core_check.py` | 在 `.build/` 中建立无外部依赖的隔离 SwiftPM 包，原样复制生产 Swift 算法文件和测试文件，在 Linux/macOS 上验证可移植核心，可选与 Git 基线做基准对比；不构建 macOS App 或模拟渲染器。 |

## 离线 Fixture 与第三方生成器

| 脚本 | 用途 |
|---|---|
| `scripts/fixtures/mock_mpv.py` | 只读的 mpv JSON IPC 假服务，供测试生产外部 mpv IPC 路径使用；不联网、不解码媒体、不访问账号。 |
| `scripts/fixtures/ai_mock_server.py` | 仅监听本机回环的流式 AI 协议假服务，用于测试 AI 请求格式，不连接上游或付费接口。 |
| `scripts/vendor/artcnn_fragment_generator.py` | 来自官方 ArtCNN 的片段生成器代码，供 `generate_artcnn.py` 使用；保留原始 MIT 许可说明。 |

## 非 Python 配套脚本

| 脚本 | 用途 |
|---|---|
| `scripts/live_check.sh` | `live_check.py` 的薄 shell 入口，解析项目根目录后原样转交参数，便于文档和 CI 直接调用。 |
| `scripts/render_app_icon.swift` | `make_app_icon.py` 的图标渲染配套程序，生成调试角标、侧栏图标和菜单栏模板图标。 |
