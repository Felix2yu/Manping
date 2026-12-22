# Manping 播放增强候选项评估

> 状态：评估兼落地记录 · 2026-12-22  
> 范围：C1 与 C4 已按本文建议落地；其余候选项仍保持评估结论。未执行实网或付费调用，`swift build` 与 `swift test` 已通过。  
> 结论：通用 mpv Lua 脚本体系不适用于 Manping。可推进的增量集中在 6 项；C1/C4 已落地，其余项按原文优先级处理。

## 1. 评估边界

Manping 的播放核心是嵌入式的、经过隔离与补丁修改的 libmpv 0.42.0，不是可加载插件的命令行播放器。以下约束直接决定哪些方案可用。

| 约束 | 代码依据 | 对增强方案的影响 |
|---|---|---|
| `config=no` | `Sources/CMpv/bridge.c` | 不读取 `mpv.conf`、`input.conf`，也不加载用户配置目录 |
| 隔离掩码为 7：`ytdl=no`、`load-scripts=no`、`cookies=no` | `Sources/CMpv/bridge.c`、`Sources/ManpingApp/Player.swift` | 所有 Lua 脚本不可用；取流、鉴权由 Swift 层负责 |
| `input-default-bindings=no`，键位由 `NSEvent` 路由 | `Sources/ManpingApp/M7ExternalMpv.swift`、`PlaybackKeyboardShortcuts.swift` | `input.conf`、`InputEvent`、hold 类脚本不参与 |
| 弹幕由 Metal 在独立线程渲染 | `Sources/ManpingApp/DanmakuRenderer.swift` | `uosc_danmaku` 及同类脚本与本应用无关 |
| UI、控制条、进度条均自绘 | `PlayerChrome.swift`、`MiniPlayerPanel.swift` | `uosc`、`ModernX`、`thumbfast` 不可直接复用 |
| 字幕来自 B 站接口 + `sub-add`，无 `sub-delay` 控制 | `M7DownloadSubtitles.swift`、`Player.swift` | 自动下载脚本无意义；字幕延迟微调是真实缺口 |
| 着色器随包内置，renderer 有 3 份定制 patch | `ShaderCatalog.swift`、`docs/RendererCompatibility.md` | 上游着色器不能按通用说明替换，必须做渲染回归 |
| 外部 mpv 使用 `--config=no` + JSON IPC，仅观察 8 个属性 | `M7ExternalMpv.swift` | 只能靠 IPC 同步能力，不能依赖脚本或配置文件 |

## 2. 候选项总览

评级为相对判断：**高 / 中 / 低**，不是量化打分。

| 编号 | 候选项 | 类型 | 成熟度 | 用户价值 | 适配成本 | 主要风险 | 建议 |
|---|---|---|---|---|---|---|---|
| C1 | 字幕延迟微调 | mpv 属性暴露 | 稳定（mpv 内置，本仓已实现） | 高 | 低 | 换片后状态重置、UI 归零 | 已落地 |
| C2 | 字幕导入前预同步 | 外部工具流程 | 稳定（ffsubsync 活跃） | 中 | 中 | 依赖 Python、隐私边界、不宜随包内置 | 仅作流程建议 |
| C3 | 着色器资产治理 | 随包资源与许可 | 稳定资产，验证有缺口 | 中 | 中 | renderer 回归、商业许可限制 | 采纳清点，不整体替换 |
| C4 | 外部 mpv IPC 对齐 | 自有 IPC 扩展 | 稳定机制 | 中 | 中 | IPC 契约扩大、退出与超时边界 | 已落地 |
| C5 | 分层键位设计 | 设计借鉴 | 实验性 | 中 | 中 | 与现有单键绑定冲突 | 低优先级，先做设计 |
| C6 | Swift 侧条件化 profile | 自有设置策略 | 稳定机制，策略待验证 | 中 | 低—中 | 与省电/画面平滑/着色器自动切档冲突 | 定义优先级后再做 |

## 3. 逐项评估

### C1 · 字幕延迟微调

- **现状**：本地 SRT/ASS 通过 `sub-add ... select` 加入；在线字幕由 B 站接口提供；全仓未出现 `sub-delay`。
- **方案**：在播放器的 mpv 属性设置链路上暴露 `sub-delay`，在字幕菜单或控制条「更多」中提供 +/- 微调与重置。
- **价值**：解决本地字幕与视频整体错位的常见问题，无需外部工具，也不需要新依赖。
- **成本**：低。复用现有 `set(_:_:)` 与设置持久化路径即可。
- **风险与边界**：mpv 的 `sub-delay` 属于播放会话状态，换片/重新加载后需明确归零策略；不要把临时微调写成跨视频的永久设置，除非产品上明确需要。
- **验证口径**：准备一个整体提前/滞后若干秒的本地 SRT，验证调整即时生效、换片后归零、与外部 mpv 路径的行为一致。
- **结论**：建议优先采纳，属于小范围、低风险的真实缺口补齐。

### C2 · 字幕导入前预同步

- **现状**：ffsubsync 0.5.1（2026-07）仍活跃，可用音频活动检测对齐字幕；alass 为同类工具。两者都是命令行或外部程序，不是 mpv 脚本。
- **方案**：不嵌入应用；在文档中说明用户可先用本地工具校正 SRT，再导入 Manping。
- **价值**：处理 ffsubsync 擅长的整体平移与帧率差异；对无人工字幕、只有外挂字幕的场景有用。
- **成本**：中。若要做成应用内功能，需要引入 Python 运行时或外部进程编排，与当前打包边界不符。
- **风险与边界**：本项目 README 明确列出会发送到外部的数据；预同步必须坚持本地运行，不能引入隐式上传。已有 FFmpeg 依赖不能替代 ffsubsync 的 Python 栈。
- **验证口径**：用同一错位字幕对照调整前后时间轴；仅验证本地流程，不新增网络写操作。
- **结论**：不内置。作为用户文档中的可选流程说明即可，优先级低。

### C3 · 着色器资产治理

- **现状**：`ShaderCatalog` 提供 Anime4K、ArtCNN、RAVU、nnedi3 四组预设；Anime4K 资源中 `Restore` 为 v4.0、`Upscale` 为 v3.2，属于 v4 组合；ArtCNN C4F32 预设依赖带坐标去重修复的 libmpv。
- **方案**：核对上游 v4.0.1 的增量（新增 Restore_Soft、命名调整与小修），只评估必要的最小更新；同时清点许可与预设可用性。
- **价值**：维持画质收益，避免因版本混用或许可问题影响分发。
- **成本**：中。涉及资源 SHA、预设清单、许可声明与渲染回归。
- **风险与边界**：`docs/RendererCompatibility.md` 的 shader 证据基于 v0.41.0，未覆盖当前 v0.42.0；renderer 有三份定制 patch，不能按上游通用安装说明替换。ArtCNN 的 Ani4Kv2 权重为 CC BY-NC 4.0，商业分发需移除。
- **验证口径**：以现有 production LINEAR 路径重跑 shader 运行时回归；不据 v0.41 历史证据宣称 v0.42 等价。
- **结论**：采纳资产清点与小版本核对，不整体替换着色器目录。

### C4 · 外部 mpv IPC 对齐

- **现状**：设置中可选择外部 mpv 程序，应用通过 JSON IPC 控制它；当前只观察 `time-pos`、`duration`、`pause`、`idle-active`、`eof-reached`、`speed`、`volume`、`chapter-list` 共 8 个属性，启动参数为 `--config=no` 且关闭默认键位。
- **方案**：扩展 `observe_property` 与 `set_property` 的同步范围，使音量、倍速、音轨、字幕、音频滤镜、着色器等设置尽量与内置播放器一致。
- **价值**：消除「自定义 mpv 路径」与内置播放器体验不一致的问题。
- **成本**：中。主要是 IPC 契约扩展与状态回读。
- **风险与边界**：外部 mpv 进程仍保持隔离，不能通过配置文件或脚本补齐；必须保留现有的有界连接、有界退出、错误上报与非阻塞队列设计。
- **验证口径**：用本地 mock IPC 覆盖属性同步、异常响应、超时退出，再在用户提供的外部 mpv 路径上做只读复验。
- **结论**：建议优先采纳，与 C1 共享播放器设置链路，可一起实现。

### C5 · 分层键位设计

- **现状**：`PlaybackKeyboardRouter` 处理全局键位，已保护文本编辑与输入法组字不触发；播放键位与 B 站互动键位（点赞、投币、三连等）共存。
- **方案**：借鉴 mpv 的 leader key / which-key 思路，在 AppKit 层实现前缀键与二级提示，缓解单键拥挤。
- **价值**：为后续新增操作留出空间，降低误触。
- **成本**：中。属于交互设计改造，不是 mpv 能力复用。
- **风险与边界**：不能套用 mpv 的 `input.conf` 机制；需要重新定义与现有单键绑定的优先级，并保留现有的焦点/输入法保护。
- **验证口径**：以键位冲突表和实际键盘交互复验，不做 fixture 替代。
- **结论**：低优先级。先产出键位层级设计，再决定是否实施。

### C6 · Swift 侧条件化 profile

- **现状**：设置提供 `high-quality` / `fast` 两档；省电策略会在特定条件下切到 fast；启用着色器时 `prepareForShaders()` 会把 fast 切回 high-quality；「画面平滑」对应 `video-sync=display-resample` + `interpolation=yes`。
- **方案**：在 Swift 侧按分辨率、帧率、来源（点播/直播）、省电状态和着色器选择决定引擎档位；不使用 mpv 的 `profile-cond`，因为 `config=no` 时配置条件不可用。
- **价值**：避免低配场景强行跑高质量着色器，也避免高规格内容被不必要地降级。
- **成本**：低—中。主要是策略优先级定义与状态同步。
- **风险与边界**：必须先明确「手动选择」与「自动降级/升级」的优先级；否则会与省电、画面平滑、着色器自动切档互相覆盖。
- **验证口径**：构造不同分辨率/帧率/省电状态的离线样本，核对引擎档位、着色器是否生效、丢帧与内存表现。
- **结论**：策略定义清楚后再做，不建议先写代码。

## 4. 明确不采纳的方案

| 方案 | 不采纳原因 |
|---|---|
| `uosc`、`ModernX`、`thumbfast`、`thumb_engine` | UI 与进度条已自绘；且 `load-scripts=no` |
| `input.conf`、`InputEvent`、`hold-accelerate` | 键位由 AppKit 路由，`input-default-bindings=no` |
| `uosc_danmaku` 及 fork | 弹幕为 Metal 独立线程渲染，不经过 mpv OSD |
| `autosub`、OpenSubtitles 类脚本 | B 站字幕走自有接口；且 `config=no`、`ytdl=no` |
| `CuNNy` dp4a、`autovsr` | 依赖 Vulkan/Windows + NVIDIA，与本应用平台约束不符 |
| IINA、mpv.net、mpv_PlayKit、浏览器扩展 | 是其他应用或 Windows 整合包，不是可复用组件 |

## 5. 建议顺序与验收口径

1. **C1 + C4 已落地**：共用播放器设置链路；新增单元测试覆盖 IPC 属性回读与字幕延迟归一化。
2. **C3 做清点**：核对 v4.0.1 增量、许可与 v0.42 渲染证据，不急于替换资源。
3. **C6 先定策略**：明确手动档位、省电、着色器、画面平滑之间的优先级。
4. **C5 仅先做设计**：键位层级确认后再评估是否实施。
5. **C2 保持外部流程说明**：不引入 Python 运行时，不改变隐私边界。

所有改动完成后至少执行 `swift build` 与 `swift test`；涉及渲染的改动需补充 v0.42 环境下的 shader 运行时回归；外部 mpv 相关改动需先跑 IPC mock，再做用户现场只读复验。自动化测试不得使用真实账号写操作或付费 AI 调用。

## 6. 依据文件

- `Sources/CMpv/bridge.c`
- `Sources/ManpingCore/M7MpvRuntime.swift`
- `Sources/ManpingCore/M7Settings.swift`
- `Sources/ManpingCore/M7DownloadSubtitles.swift`
- `Sources/ManpingApp/ShaderCatalog.swift`
- `Sources/ManpingApp/M7ExternalMpv.swift`
- `Sources/ManpingApp/PlaybackKeyboardShortcuts.swift`
- `Sources/ManpingApp/Player.swift`
- `Sources/ManpingApp/AppModel.swift`
- `docs/RendererCompatibility.md`
- `docs/KnownIssues.md`
- `docs/Parity.md`
