# AGENTS.md（Manping）

跨仓库契约以 `Felix2yu/.github` 为准，尤其是 `docs/repo-baseline.md`、`docs/makefile.md`、
`docs/dependabot.md`。本仓从 Bili.Copilot 移植而来，属 fork / 第三方来源仓，除 apprise 外
也按本仓群契约治理。

## 项目概览

满屏（Manping）是原生 macOS 第三方哔哩哔哩客户端（Swift 6.4 / SwiftUI / AppKit，
需要 macOS 27 + Apple 芯片）：mpv 播放、Metal 弹幕、小窗、直播、可选 AI 摘要，
设置经 iCloud 云盘按条目合并。Swift Package 管理，GitHub 上为自建 xcode-27 runner 的
构建 / 隐私检查 / 发布 workflow；无 Go 后端、无 Docker 镜像。

## 目录

- `Package.swift` / `Package.resolved` / `Dependencies.lock.json`：依赖声明与锁定
- `Sources/ManpingApp`：SwiftUI 应用外壳；`Sources/ManpingCore`：播放、弹幕、同步等核心
- `Sources/BiliProtocol`、`Protocols/`：protobuf 定义与生成代码
- `Sources/CMpv`、`Sources/CSQLite`：mpv / sqlite 系统库桥接
- `Tests/ManpingCoreTests`、`Tests/ManpingAppTests`：单元测试
- `scripts/`：打包（`bundle.py`）、安装（`install_local_app.py`）、隐私与性能检查等
- `Resources/`、`docs/`、`ThirdPartyNotices/`：图标、截图文档与第三方许可
- `.github/workflows/build.yml`：CI（含原 `privacy.yml` 的隐私检查）；`.github/dependabot.yml`：依赖更新

## 命令

```bash
make build   # swift build
make dev     # swift run Manping
make test    # swift test（只用离线样本，不访问账号）
make lint    # swift build（编译期类型检查）
make fmt     # swift-format 格式化（未安装时跳过）
make clean   # swift package clean

python3 scripts/bundle.py --output "dist/release/满屏.app"   # 发布打包
python3 scripts/privacy_check.py --app "dist/release/满屏.app"  # 发布前隐私检查
```

本仓无 Dockerfile，`docker` 目标按 `NO_DOCKER` 登记豁免；安装与调试脚本细节见 README。

## 约定与自查

- `.gitattributes` 保留本仓自有的 `linguist-vendored` / `linguist-generated` 标记
  （`format_keep` 登记，不由模板覆盖）；`.editorconfig` 与模板一致。
- 依赖更新由 `.github/dependabot.yml` 管理（swift + github-actions，labels: dependencies）。
- `.gitignore` 覆盖完整基线块（AI/编辑器目录、系统垃圾、本地密钥）。
- 生成代码（`*.pb.swift`、`*.grpc.swift`）不要手改；改 proto 后重新生成。
- 改动后自查：`swift build` → `swift test`；涉及打包或发布流程时跑对应 `scripts/` 检查。

## 不要做

- 不要提交真实账号凭据、Cookie、设备信息或含个人数据的截图。
- 不要破坏离线样本测试与 `privacy_check.py` 的校验口径。
- 不要改动 `Sources/BiliProtocol` 的 protobuf 定义而不重新生成并更新许可/文档。
- 不要把本仓的 `.gitattributes` 换成通用模板（会丢掉语言统计规则）。
