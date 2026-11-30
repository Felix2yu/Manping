# iCloud 同步

## 为什么不是 CloudKit

标准 iCloud 能力——`NSUbiquitousKeyValueStore`、CloudKit、iCloud 云盘的 ubiquity 容器——都需要 `com.apple.developer.ubiquity-*` 这类 entitlement，而这类 entitlement 只能由**带 Team ID 的 provisioning profile** 签发。

这与本项目的签名前提直接冲突：仓库里没有 `.entitlements`，`scripts/bundle.py` 只做 codesign，产物是自签名或 ad-hoc（`TeamIdentifier=not set`），`docs/Signing.md` 也明确写了「本机安装使用自签名证书即可，不需要付费 Apple Developer」。免费 Personal Team 的能力表不含 iCloud，Xcode 会直接拒绝签名。iCloud 钥匙串同步（`kSecAttrSynchronizable`）同理，它需要 keychain access group，来源仍是 provisioning profile。

所以这里换成另一条路：**把 iCloud 云盘当成普通文件夹**。跨设备传输由系统的 iCloud Drive 完成，应用只负责一个文件里的读写与合并。代价是少了官方 API 的增量同步与冲突元数据，收益是零 entitlement、零付费账号、不改签名链路。

同一条路径也顺带兼容任何同步盘（自建 SMB、其他网盘客户端），因为对应用而言它只是一个可写目录。

### 为什么必须让用户选目录

直接读写 `~/Library/Mobile Documents/com~apple~CloudDocs` 在本机实测会被系统拦下：`ls` 返回 `Operation not permitted`，而 `~/Library/Application Support` 与家目录正常。`test -w` 返回的 `yes` 只反映 POSIX 权限位，不代表实际可访问。

用户通过系统目录选择器显式选中文件夹后，访问才被允许。应用把选择结果存成 security-scoped bookmark。注意：非沙盒应用里 `startAccessingSecurityScopedResource()` 常常返回 `false`，这是正常的——没有 scope 需要打开——因此代码在返回 false 时仍然继续执行，否则功能会完全不可用。

## 同步范围

| 数据 | 结论 |
|---|---|
| 应用设置 | 同步，显式白名单 |
| 推荐屏蔽列表 | 同步 |
| 弹幕偏好与本地屏蔽规则（含屏蔽来源） | 同步 |
| 登录账号信息、Cookies | **不同步** |
| AI 密钥、代理密码、bili-history 令牌 | **不同步**（物理上也不在同步路径上） |
| 弹幕内容本体 | 不同步（本来就不落盘，播放时按 cid 实时拉取） |
| 账号屏蔽词缓存 | 不同步（它是 B 站云端数据的只读副本，同步会造成两份真相） |

### 设置的三段分类

`SyncKeyPolicy` 把 `MacSettingKey` 分成三类：

- **同步**：catalog 减去下面两类。
- **仅本机**：`customMpv`、`customLibMpv`、`diskCacheDirectory`、`screenshotDirectory`、`downloadDirectory`、`bbdownPath`。路径在另一台 Mac 上没有意义，过期的路径还会让播放器或下载器初始化失败。
- **禁止**：`historyServer`。用户自建历史服务器的地址，会暴露内网拓扑。

因为同步键是「catalog 减去排除项」，新增设置键默认会自动同步——这有风险。`SyncTests` 因此固定了 catalog 的键数量，并断言「仅本机」集合恰好等于 catalog 中 control 为 `.directory` / `.executable` 的那些键。加新键会让测试失败，被迫做一次分类决定。

### 凭据为什么不同步

1. 现有凭据由 `HKDF(salt=IOPlatformUUID)` 派生密钥加密（`LocalSecretVault`），密文跨机器本来就解不开。
2. `SESSDATA` / `access_token` 是会话凭据，复制到第二台设备会扩大劫持面，而且任一侧被踢下线后另一侧无从感知。
3. 两台设备同时用同一个 `refresh_token` 轮换会互相失效，可能导致双方都被登出。
4. iCloud 云盘默认不是端到端加密（只有「高级数据保护」是用户持钥），不适合承载会话凭据。

换机重新登录的成本极低，收益远小于风险。设置页也写明了这一点。

## 文件格式

用户选的文件夹里只有一个 `Manping.sync.json`：

```jsonc
{
  "schemaVersion": 1,
  "revision": 17,
  "writtenAt": 1796092800123,
  "writer": "3f2a9c1e9b04d7aa",
  "appVariant": "",
  "settings": { "appTheme": { "value": { "type": "text", "value": "深色" }, "updatedAt": 1796092700000 } },
  "recommendationRules": [{ "payload": {...}, "updatedAt": 0, "deleted": false }],
  "hiddenVideos": [],
  "danmakuSource": { "payload": "builtin", "updatedAt": 0, "deleted": false },
  "danmakuFlags": { "hideScrolling": {...}, "level": {...} },
  "danmakuRules": [{ "payload": { "id": "…", "kind": "pattern", "value": "哈{3,}" }, "updatedAt": 0, "deleted": false }]
}
```

- 单文件、三类数据同文提交：否则会出现「设置已提交、列表还是旧的」的中间态。
- 时间戳是 **Unix 毫秒**整数。合并要判断「相等」，浮点相等不可靠。
- `updatedAt = 0` 表示「用户从未改过、值为默认」，任何远端真实时间戳都胜过它——避免新设备用默认值覆盖老设备的真实选择。
- 该格式不复用 `MacSettingsBackup`：备份是单向严格快照（未知键即报错），同步必须宽容未知字段，否则一台新设备会让所有旧设备失效。

## 合并与冲突

### 时间戳从哪来

三个 Store 都没有逐项时间戳，也不打算挨个写入口去加。做法是保存**上次成功发布的基线**，发布前对比：

```
tick = max(now, clockFloor + 1); clockFloor = tick
设置：与基线相同 → 沿用基线时间戳；不同 → tick；无基线时等于默认值 → 0
列表：新增或内容变化 → tick；基线有而现在没有 → 墓碑，时间戳 tick
```

这样三个 Store 的「单点写入」不变量完全不动，只新增整表替换 API。

### 合并规则

- 设置：逐键 LWW。
- 列表：按**业务身份**取并集 —— 推荐规则是 `(kind, valueID)`，隐藏视频是 `bvid:`/`av:`，弹幕规则是 `(kind, 去重后的值)`。刻意不用存储的 UUID：两台 Mac 各自创建「同一条规则」会得到不同 UUID，按 UUID 合并会变成两条。
- 同一身份在两边都有时比时间戳；时间戳相同则**删除优先**；再相同则按 payload 的规范 JSON 字典序取大者。
- tie-break 只用 payload，不用设备 ID：两台设备合并同一对输入必须得到同样的结果，否则会来回改写。

### 墓碑

删除必须留墓碑，否则并集合并会把删掉的规则复活。墓碑保留 180 天，每类最多 1000 条，超期即清理。

已知限制：离线超过 180 天的设备带着旧副本回来，极端组合下可能复活已删项。

### 冲突记录

只有「同一身份、同一时间戳、内容不同」才记为冲突。设置页可以看到最近 50 条，包含被替换的值。绝大多数情况用户不会看到这个区块。

### 幂等与收敛

依赖三点：确定性的 tie-break、输出规范化排序（列表按 `updatedAt` 再 `id`）、修剪幂等。测试直接断言 `merge(merge(a,b), b) == merge(a,b)` 与 `merge(a,b) == merge(b,a)`。

## 读写与并发

- `NSFileCoordinator` 按**文件**协调（读 `.withoutChanges`、写 `.forReplacing`）。协调目录会挡住 Finder 与 iCloud 对整目录的操作。
- 写入先创建 `0600` 临时文件再 `rename`。不用 `Data.write(.atomic)`——临时文件权限依赖 umask，可能落成 `0644`。
- 写前必须核对目标文件的 SHA-256 与合并时读到的一致；不一致抛 `concurrentWrite`，退避 `[0, 50, 150, 400] ms` 重新合并，最多 4 次，耗尽后报「稍后自动重试」且**不覆盖对方内容**。
- 协调块内只做纯 IO：不碰 UserDefaults（cfprefsd 可能阻塞），不碰 `LocalSecretVault`（可能触发 IOKit）。

## 触发点

| 触发 | 策略 |
|---|---|
| 启动 | 挂载后 2.5 秒拉一次 |
| 设置变更 / 导入 | 防抖 3 秒 |
| 屏蔽列表变更 | 同一路防抖 |
| 退出 | `flushAndStop()`，后台发布 + 1 秒硬超时，超时即放弃（数据在本地，下次补发） |
| 外部变更 | kqueue 监听目录 + 60 秒兜底轮询 + 唤醒后拉一次 |

监听目录而不是文件：写入用 rename 替换，inode 会变。自己的写入也会触发事件，所以先比对「上次写出的 digest」，相同就跳过——否则每次发布都会触发下一次发布。

## 首次开启

选好文件夹后先做一次写探测（写 `.manping-write-probe`、读回比对、删除），失败则回滚，不留半开状态。然后看云端是否已有文件：

- **没有**：直接把本机发布为基线。
- **有**：弹一次三选一，附摘要（多少项设置、多少条规则、最近写入时间）。
  - **合并**（默认）：逐项取较新者。
  - **用本机覆盖**：所有值按当前时间戳写入，不做并集——用户要的是替换，不是相加。
  - **用云端覆盖**：把云端应用到本机，只记基线，不写云端。
- 文件存在但解不开：不覆盖，提示后用「用本机覆盖」时把原文件改名成 `Manping.sync.corrupt-<时间戳>.json` 留证。

## 本地兼容

- 未开启时零副作用：不解析书签、不建目录、不起定时器。
- 开关状态存在 `Application Support/im.yufei.manping/Sync<variant>/meta.json`，不进 UserDefaults——写 UserDefaults 会发 `didChangeNotification`，多个模块在监听。
- Debug 与性能测试版用各自的 `Sync-debug` / `Sync-perf` 目录；云端文档还带 `appVariant` 字段做第二道闸，不符即拒写。
- `schemaVersion` 高于本机时只读降级，不写回。
- **关闭同步不删除云端文件**：文件可能正被另一台 Mac 使用，iCloud 删除又是最终一致、无法协调确认。删除需走独立的「删除云端的同步文件…」并二次确认。

## 安全边界

- 不同步任何凭据；它们也不在同步路径上（`LocalSecretVault` 的独立 `.sealed` 文件），这是结构性保证而非黑名单。
- 同步文件 `0600`，本地 `Sync<variant>/` 目录 `0700` 且排除 Time Machine 备份（含书签与设备 ID）。
- **用户选的 iCloud 目录绝不 chmod、绝不排除备份**——排除会阻止上传，等于把功能关死。
- 传输依赖 iCloud Drive 的 TLS 与静态加密，不是端到端加密。因此范围里只有非敏感数据。
