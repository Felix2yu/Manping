# 直播只读契约

直播功能已收敛为**仅支持查看**：保留直播流播放、清晰度与 CDN 线路切换、断线重连、只读弹幕与房间信息；不调用任何直播写接口，不展示礼物、醒目留言、上舰、抽奖、红包及互动入口。送礼、发弹幕、点赞等操作请前往官方直播间。

## 只读接口

唯一仍在使用的直播 REST 路由为 `LiveRoute.danmuInfo`：

| 路由 | 方法 | 查询参数 | 签名 | 用途 |
|---|---|---|---|---|
| `/xlive/web-room/v1/index/getDanmuInfo` | GET | `id`（必填）、`type=0`、`web_location=444.8` | WBI 查询签名 | 获取弹幕 WebSocket 地址与 token |

- Host 为 `https://api.live.bilibili.com`，Origin 为 `https://live.bilibili.com`，Referer 为 `https://live.bilibili.com/`。
- `BiliService.liveRequest(_:fields:expectedIdentity:)` 在准备、签名、发送与响应各阶段校验 `AuthSnapshot` 身份；身份变化会中止在途请求。
- `LiveEnvelope` 保留原始响应字节、未知业务字段与精确 `Int64`；`checkedData(for:)` 仅校验 `code == 0`。HTTP 412/429 与 API -352 属风控，不重试。

## 聊天协议

`LiveChatPacket.event(_:)` 仅解码观看相关命令：

| 命令 | 事件 |
|---|---|
| `DANMU_MSG` | `.danmaku(LiveDanmaku)`，保留 uid、用户名、粉丝勋章、房间表情、服务端弹幕 ID |
| `WATCHED_CHANGE` | `.watched(Int64)` |
| `ONLINE_RANK_COUNT` | `.online(Int64)` |
| `LIVE` / `PREPARING` / `ROOM_CHANGE` | `.liveStarted` / `.liveEnded` / `.titleChanged(String)` |
| 心跳人气包 | `.popularity(Int64)` |

`SEND_GIFT`、`SEND_GIFT_V2`、`SUPER_CHAT_MESSAGE`、`GUARD_BUY`、`INTERACT_WORD`、`LIKE_INFO_V3_*`、`ROOM_SILENT_*`、`ANCHOR_LOT_*`、`POPULARITY_RED_POCKET_*` 等互动命令一律忽略。

`LiveChatHistory` 保存有界弹幕与通知历史，并按服务端 `danmakuID` 去重（上限 4096 条），避免重连后重复上屏；`inlineEmotes` 仅用于展示房间表情。

## 诊断与验证

- `python3 scripts/live_readonly_check.py --dry-run` 打印独立的匿名 GET 允许列表；不带 `--dry-run` 时仅发出固定 GET、拒绝重定向、限制响应体、只输出字段名与数组长度，不加载 Cookie、不发送写入。
- `python3 scripts/live_check.py` 用于从现有 Debug 构建捕获只读页面截图，不重建、不重签名。
- 相关测试：`Tests/ManpingCoreTests/LiveTests.swift`（命令解析与非观看事件忽略、聊天历史去重）、`Tests/ManpingCoreTests/LiveChatClientTests.swift`（重连重复投递）。
