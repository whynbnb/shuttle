# Shuttle 跨版本兼容规范（草案，尚未冻结）

[English](COMPATIBILITY.md) | **简体中文**

另见：[功能说明](FEATURES.zh-CN.md) · [架构说明](ARCHITECTURE.zh-CN.md) · [开发指南](DEVELOPMENT.zh-CN.md)

> **当前状态：草案 / 未冻结。**
>
> Shuttle 尚未到 1.0，协议与兼容基线**暂不冻结**；在正式确定兼容基线版本（预计 1.0.0，
> 以实际发布为准）之前，仍允许调整线上字段、帧格式、分块策略与握手流程，也不承诺兼容
> 早期开发版本。
>
> 本文件先作为兼容体系的设计与实现准备：当前代码按这些原则组织（能力协商、宽容解码、
> 基线测试），以便未来冻结时平滑切换；但**在正式冻结并启用之前，本文条款不构成强制
> 兼容承诺**。

本文件描述 Shuttle（齐达）网络协议与本地持久化的兼容性规则。计划在正式启用时冻结一个
兼容基线版本；启用后后续所有版本都必须遵守。

---

## 1. 核心目标（冻结后生效）

1. **基础传输永远可用**：只要能发现彼此，冻结基线的发现、文件/文件夹传输必须成功，
   不因某方缺少文本、聊天室、删除同步等小功能而失败。
2. **新功能可选协商**：附加功能通过 `capabilities` 协商；不支持的功能跳过或给出明确
   错误，绝不阻塞基础文件传输。
3. **向前/向后兼容**：旧版本收到新版本发来的数据时不崩溃、忽略未知字段；新版本遇到
   旧版本时降级到基线能力。
4. **冻结后基线稳定**：冻结后基础帧格式、字段语义、分块算法不再修改；需要改变时走协议
   升级流程。冻结之前可按需要修改并同步更新本文件与测试。

---

## 2. 版本号与变更规则

### 2.1 两个版本号

| 版本号 | 位置 | 含义 |
| --- | --- | --- |
| 应用版本 | `pubspec.yaml`、`rust/shuttle_core/Cargo.toml` | 面向用户发布，独立演进 |
| 协议版本 | `protocol::VERSION`（发现包字段 `v`、`Endpoint.version`、`shuttle_version()` 的 `protocol`） | 线上协议版本标识；当前为草案值 `1`，尚未冻结 |

协议版本是**整数**，不表示应用功能多少。冻结后，同一协议版本内的所有应用版本（即使
功能有差异）必须互相兼容。冻结前协议版本号仅用于标识当前开发协议。

### 2.2 冻结后什么改动可以保持协议版本 v1

冻结后，以下改动**无需升协议版本**，但必须同时满足第 3、4 节规则：

- 新增 JSON 可选字段（必须带默认值，旧端忽略未知字段）；
- 新增能力标识（`capabilities` 中的新字符串），并只在双方都声明支持时启用对应行为；
- 新增帧类型（必须使用新的 `u8` kind 编号，且仅对声明对应能力的对端发送）；
- 修改本地文案、UI、本地配置项；
- 修复不影响线上格式与语义的 bug。

### 2.3 冻结后什么时候必须升协议版本

冻结前可自由调整；冻结后，只有**无法通过可选字段/能力协商保持兼容**的破坏性改动才
允许升级主协议版本（`VERSION = 2`），例如：

- 修改现有字段的类型、名称或语义；
- 修改帧头格式、分块大小（`CHUNK_SIZE = 4 MiB`）、哈希算法；
- 修改握手流程中已有帧的顺序或含义。

冻结后的升级要求：

- 新版本在协议 v2 实现之外，**仍必须保留协议 v1 的收发路径**（至少覆盖基础文件/文件夹
  传输）；
- 通过 `version` 协商选择路径，禁止仅因 `version` 数值不同就拒绝连接；
- 移除 v1 支持必须经过至少一个正式发布周期的废弃公告，并在本文件记录；
- 不得复用已废弃的帧 kind 或字段名。

---

## 3. 线上协议草案（Protocol v1，尚未冻结）

> 以下内容描述当前实现，便于未来冻结时作为基线；冻结前可按需要调整，调整时需同步更新
> 本文与兼容性测试。

### 3.1 帧格式

TCP 控制/数据连接使用 5 字节帧头：

```
byte 0      : kind (u8)
byte 1..4   : payload 长度，u32 大端
byte 5..    : payload（JSON 或原始二进制）
```

- 最大帧长度 `MAX_FRAME = 64 MiB`。
- 接收端会按阶段施加更严格的上限，避免根据不可信帧头分配大块内存：握手 /
  `K_DATA_HELLO` 64 KiB、分块头 16 KiB、文本帧 8 MiB、聊天室删除 64 KiB、
  清单 / `K_NEED` 16 MiB。清单同时限制最多 100,000 个文件与 16 TiB 总量；端点
  元数据、能力、地址及连接/传输数量也有上限。
- 数据分块大小固定 `CHUNK_SIZE = 4 MiB`；每个分块写入顺序固定。
- 已分配帧 kind 常量（不得改号）：
  `K_HELLO=1`, `K_HELLO_ACK=2`, `K_MANIFEST=3`, `K_NEED=4`, `K_COMPLETE=5`,
  `K_DONE=6`, `K_ERROR=7`, `K_DATA_HELLO=8`, `K_CHUNK=9`, `K_CHUNK_ACK=10`,
  `K_CANCEL=11`, `K_TEXT=12`, `K_ROOM_DELETE=13`。
- 新帧 kind 从 14 开始追加。

### 3.2 握手与传输流程（草案，冻结后锁定）

```
Sender                                Receiver
  TCP connect
  -- K_HELLO (Endpoint JSON) ------->
                                        register peer
  <----- K_HELLO_ACK (Endpoint) ------
  -- K_MANIFEST / K_TEXT / K_ROOM_DELETE -->
  <----- K_NEED (for file) -----------  (or K_DONE for text/delete)
  [data connections: K_DATA_HELLO, K_CHUNK + raw bytes, K_CHUNK_ACK ...]
  -- K_COMPLETE ---------------------->
  <----- K_DONE ----------------------
```

文件传输基础字段（冻结后锁定）：

- `Endpoint`：`device_id`, `device_name`, `platform`, `version`, `tcp_port`,
  `discovery_port`, `room`, `capabilities`, `addresses`（可选，默认 `[]`）,
  `pub_key`（可选，默认 `""`；仅在需要 E2EE 的 `K_HELLO`/`K_HELLO_ACK` 中携带
  临时 X25519 公钥 hex，发现包为空）
- `Manifest`：`transfer_id`, `files[]`, `root_name`, `room`, `room_msg_id`
- `FileMeta`：`id`, `name`, `rel`, `size`, `mtime`, `quick`
- `Need`：`transfer_id`, `ranges[]`, `existing[]`
- `Range`：`file`, `offset`, `len`
- `DataHello`：`transfer_id`, `index`
- `ChunkHead`：`transfer_id`, `file`, `offset`, `len`, `hash`
- `ChunkAck`：`ok`, `err`
- `Complete`：`transfer_id`
- `Done`：`ok`, `err`
- `ErrorMsg`：`code`, `message`
- `TextMessage`：`id`, `text`, `room`
- `RoomDelete`：`room`, `id`

### 3.3 JSON 宽容解码规则（冻结后强制）

建议当前即按以下规则实现，冻结后所有线上 JSON 结构体（发现包、握手、清单、文本、删除
等）必须遵守：

1. **不得使用** `serde(deny_unknown_fields)`；收到未知字段必须忽略。
2. 新增字段必须 `#[serde(default)]` 或 `#[serde(default = "...")]`，默认值必须保持旧
   行为；字段缺失时不得导致解析失败（除非是协议基线必需字段）。
3. 不得重命名字段、改变字段类型或改变已有字段语义；不得删除仍被旧版本发送的必填字段。
4. 解析失败应有明确错误响应（如 `K_ERROR`），不得 panic 或崩溃。
5. `capabilities` 为空或缺失表示**基线对端**：只保证发现 + 文件/文件夹传输，不向其发送
   可选功能帧。

### 3.4 发现协议

UDP 发现包为 JSON `Announce`：

```json
{
  "t": "announce",
  "v": 1,
  "id": "device-id",
  "name": "Device",
  "platform": "linux",
  "tcp_port": 53319,
  "discovery_port": 53318,
  "reply": false,
  "room": "shuttle",
  "capabilities": ["folder", "resume", "text", "room", "room_files", "room_delete", "e2ee"],
  "addresses": ["192.168.1.5", "10.0.0.5"]
}
```

- 必需字段：`t`、`id`。
- 其他字段缺失时取默认值：`v=VERSION`、`room="shuttle"`、`discovery_port=53318`、
  `capabilities=[]`、`addresses=[]`。
- 未知字段/未知 `t` 类型：忽略，不得中断发现循环。
- `addresses` 是发送方所有可用本地地址（多网卡/多 IP/IPv6）；接收方需清洗（去重、
  丢弃回环/组播/广播/未指定/无 scope 的链路本地 IPv6、限制数量）并与数据包来源地址
  合并。旧端缺失该字段时继续使用来源地址，不得清空已记住的其他地址；新端收到非空
  `addresses` 时以该完整列表替换过期地址并保留来源地址。
- 发现探测对记住设备的每个地址（IPv4/IPv6/带 scope 的链路本地 IPv6）和各自
  `discovery_port` 进行单播探测。
- `K_HELLO`/`K_HELLO_ACK` 的 `Endpoint.addresses` 与发现包含义相同，用于握手后补全
  多 IP 地址列表。
- 记住的设备 `peers.json` 同样遵守宽容 JSON 规则；新增字段带默认值。
- 发现包不携带 `pub_key`。需要加密时，`K_HELLO`/`K_HELLO_ACK` 先以明文完成能力协商
  与临时公钥交换；双方均声明 `e2ee` 且公钥有效后，从下一帧起（控制连接）以及
  `K_DATA_HELLO` 之后（数据连接）使用 AES-256-GCM 记录加密；任一方缺少 `e2ee` 则保持
  明文。当前草案加密不提供对端身份认证（不防主动 MITM），后续可与配对指纹绑定。

---

## 4. 能力协商（Capabilities）

### 4.1 当前能力表

| 能力 | 含义 | 缺失时行为 |
| --- | --- | --- |
| （无） | 发现 + 文件/文件夹传输基线 | 始终可用，不需要能力位 |
| `folder` | 文件夹相对路径传输 | 仍按基线 `rel` 路径传输 |
| `resume` | 分块断点续传 | 接收端按基线能力尽力处理；不影响能否传输 |
| `text` | 文本/剪贴板消息 `K_TEXT` | 不发送 `K_TEXT`，返回明确错误“peer does not support text messages” |
| `room` | 聊天室成员/历史元数据 | 文件仍按基线传输；不显示聊天室历史 |
| `room_files` | 聊天室文件可靠投递 | 仍可作为普通文件传输 |
| `room_delete` | `K_ROOM_DELETE` 删除同步 | 跳过该对端，不报传输失败 |
| `e2ee` | 握手后 X25519 + HKDF-SHA256 + AES-256-GCM 加密所有控制/数据连接 | 退化为基线明文协议，不影响传输 |

### 4.2 规则（冻结后强制）

以下规则建议当前即遵守，冻结后必须执行：

1. 发送可选功能帧前必须检查对端 `capabilities`（`supports_capability`）。
2. 对端缺少能力时：文件/文件夹传输必须继续；可选功能可跳过或返回明确错误，不能导致
   连接断开或基础传输失败。
3. 接收端必须接受并忽略未知能力字符串；能力列表需清洗（去空、去重、单条 ≤64 字节、
   总数 ≤64）。
4. 能力列表来源于发现包与 `K_HELLO`，两者都应解析并在 `PeerInfo.capabilities` 中暴露。
5. 服务端处理帧时保持“宽容接收”：即使对端未声明某能力，只要收到已知旧帧（如
   `K_TEXT`）仍可正确处理；未知帧返回 `K_ERROR` 而不是崩溃。

---

## 5. 本地持久化兼容

以下文件跨版本升级必须可读，损坏/缺失时安全回退：

- `peers.json`、`manual_peers.json`、`room_outbox.json`、`room_text_outbox.json`、
  `resume/*.json`（Rust 核心）
- `room_messages.json`、`transfers_history.json`、SharedPreferences 配置（Flutter）

要求：

- JSON 结构新增字段必须有默认值；旧版本文件缺少新字段时按默认值加载。
- 读取旧文件后写回时保留兼容字段语义；不要因为新版本写回导致旧版本完全无法读取基础
  数据。
- 未知字段忽略；无法解析时忽略该文件/记录并继续启动，不得导致应用崩溃。
- 本地事件 JSON（Rust → Dart FFI）新增字段时，Dart `fromJson` 必须对缺失/未知字段
  宽容（当前已按此实现）。
- C ABI 只做增量扩展，不删除/改名已有导出函数；`shuttle_version()` 保持包含 `version`
  与 `protocol`（可新增 `min_protocol`、`capabilities`）。

---

## 6. 测试要求（冻结后每次发版前）

> 当前阶段这些测试用于验证兼容体系本身是否可用；冻结前基线测试夹具可随协议调整而更新，
> 冻结后不得修改旧基线夹具，只能追加新夹具。

1. `cargo test --manifest-path rust/shuttle_core/Cargo.toml`
   - 包含协议基线 JSON 宽容解码测试（`protocol.rs` 内 `tests`）；
   - 包含旧版基线对端（无 `capabilities`、带未知字段）完成文件传输的集成测试
     （`server.rs` 内 `legacy_baseline_peer_can_send_file_without_capabilities`）；
   - 包含未来协议版本对端不被拒绝的测试（`future_protocol_version_peer_is_accepted`）。
2. `dart run tool/e2e.dart`：双核心发现 + 文件/文件夹/文本/聊天室/删除同步端到端通过。
3. `dart run tool/e2e_reconnect.dart`：传输中途双端被杀后，持久化 outbox 与接收端分块
   位图断点续传字节级一致。
4. `flutter test`：模型对旧 JSON（缺少 `capabilities`/`version`）与未知字段的解析测试
   通过。
5. `flutter analyze` 无 error/warning。

### 变更检查清单（冻结后提交前逐项确认）

- [ ] 是否改变了已有线上字段的名称/类型/语义/帧 kind/分块大小？若是，停止并走协议升级。
- [ ] 新增 JSON 字段是否带默认值？旧端收到未知字段是否会忽略？
- [ ] 新增功能是否声明了能力位，并且只在双方支持时启用？
- [ ] 对端缺少新能力/能力列表为空时，基础文件传输是否仍然成功？
- [ ] 本地持久化旧文件是否仍可读取？解析失败是否安全回退？
- [ ] 是否补充/更新了兼容性测试并通过第 6 节全部命令？
- [ ] 是否更新了本文件（新增能力、协议变更、废弃计划）？

---

## 7. 维护者快速定位

- 协议常量、结构体与宽容解码：`rust/shuttle_core/src/protocol.rs`
- 发现包能力收发与记住设备：`rust/shuttle_core/src/discovery.rs`
- 握手/能力清洗/兼容集成测试：`rust/shuttle_core/src/server.rs`
- 发送端能力门控：`rust/shuttle_core/src/sender.rs`
- 对端能力快照：`rust/shuttle_core/src/state.rs`（`PeerInfo`）
- Dart 模型宽容解析：`lib/bridge/models.dart`
- 传输加密：`rust/shuttle_core/src/crypto.rs`
