# Shuttle 架构说明

[English](ARCHITECTURE.md) | **简体中文**

另见：[功能说明](FEATURES.zh-CN.md) · [开发指南](DEVELOPMENT.zh-CN.md) ·
[兼容性草案](COMPATIBILITY.zh-CN.md)

## 概览

Shuttle 使用 Rust 网络核心（`rust/shuttle_core`），编译为原生库并通过 FFI 由 Flutter
加载。Flutter 负责界面状态、设置以及聊天/传输展示；Rust 侧负责发现、所有 socket、
文件与文本传输、加密、持久化 outbox 与续传元数据。

```
Flutter UI (lib/ui)
  └─ AppState (lib/state/app_state.dart)
       ├─ Dart FFI bridge (lib/bridge/) ── C ABI (rust/shuttle_core/src/lib.rs)
       │                                      └─ Rust core (tokio networking)
       └─ SharedPreferences / local JSON files
```

## 项目结构

```
rust/shuttle_core/        Rust 网络核心（cdylib/staticlib），C ABI 位于 src/lib.rs
  src/discovery.rs        扫描策略、多网卡组播/广播、单播回复
  src/server.rs           TCP 接收端、并行分块写入、续传、接收规则
  src/sender.rs           TCP 发送端、握手、工作窃取分块调度、outbox
  src/state.rs            共享状态、配置、持久化、发往 Dart 的事件
  src/crypto.rs           X25519 + HKDF-SHA256 + AES-256-GCM 加密传输
  src/net.rs              网卡枚举、地址解析与清洗
  src/protocol.rs         线上帧、宽容 JSON 结构体、能力定义
  src/hash.rs             流式 128 位指纹
lib/bridge/               Dart FFI 绑定、模型与配对载荷工具
lib/state/, lib/ui/       Flutter 应用状态与自定义界面
lib/pairing.dart          二维码配对载荷编码/解析
lib/l10n/                 国际化（跟随系统 / 中文 / English）
scripts/build_rust.sh     构建 macOS 核心并暂存 dylib
scripts/build_rust_android.sh  交叉编译 Android arm64-v8a 核心
scripts/generate_app_icons.swift  从 assets/app_icon_source.png 重新生成各平台图标
assets/app_icon_source.png  应用图标正方形源图
tool/e2e.dart             双核心发现 + 传输端到端测试
tool/e2e_reconnect.dart   中途杀进程后持久化 outbox + 断点续传测试
docs/                     中英双语文档
```

## 网络模型

- **发现**：从每个活跃接口向 IPv4/IPv6 组播、接口子网广播与受限广播发送 UDP 公告；
  收到未请求的公告/探测时直接单播回复。对端通告全部本地地址，记住的设备按各地址探测，
  手动/二维码添加的设备每次扫描都会探测。
- **控制连接**：发送端建立 TCP 连接，发送 `K_HELLO`（Endpoint JSON），收到
  `K_HELLO_ACK`，然后发送 `K_MANIFEST`、`K_TEXT` 或 `K_ROOM_DELETE`。入站传输在写入
  任何文件之前需确认（或自动接收/信任设备跳过确认）。
- **数据连接**：4 MiB 分块调度到多条并行 TCP 连接。每条数据连接先以明文发送
  `K_DATA_HELLO` 让接收端定位活动传输，之后传输带分块指纹的 `K_CHUNK` 帧。接收端将
  分块位图持久化到 `resume/*.json`，并通过 `K_NEED` 返回缺失区间，从而支持断点续传。
- **可靠性**：地址健康检查与故障转移在对端多个 IP 间重试；聊天室文件与文本使用持久化
  outbox（`room_outbox.json`、`room_text_outbox.json`）按目标成员重试；删除使用墓碑与
  `K_ROOM_DELETE`。
- **可选加密**：双方声明 `e2ee` 后在 `K_HELLO`/`K_HELLO_ACK` 中交换临时 X25519 公钥；
  HKDF-SHA256 派生每条连接双向独立密钥；AES-256-GCM 记录加密包裹控制与数据流。不支持
  `e2ee` 的对端保持明文基线。

## 本地持久化

Rust 核心数据目录：

- `identity.txt` —— 持久化设备 ID
- `peers.json` —— 记住的设备
- `manual_peers.json` —— 手动添加/配对的对端地址
- `room_outbox.json` —— 待投递聊天室文件任务
- `room_text_outbox.json` —— 待投递聊天室文本任务
- `resume/*.json` —— 按内容派生的会话 ID 对应的分块续传位图

Flutter 侧：

- `room_messages.json` —— 聊天室历史
- `transfers_history.json` —— 传输历史与重试源路径
- SharedPreferences —— 设备/房间/下载设置、语言、扫描模式、自动接收、信任设备、
  接收规则、并行连接数

所有持久化 JSON 遵循宽容解码规则（忽略未知字段，缺失的可选字段使用默认值）。

## C ABI

`rust/shuttle_core/src/lib.rs` 暴露一组精简的 C 接口（`shuttle_init`、`shuttle_start`、
`shuttle_send`、`shuttle_get_peers`、`shuttle_cancel`、`shuttle_respond`、
`shuttle_add_peer`、`shuttle_scan_now`、`shuttle_local_addresses` 等）。事件通过
`NativeCallable.listener` 回调推送给 Dart；Rust 侧将每个 JSON 字符串的所有权转交给
Dart，由 Dart 调用 `shuttle_string_free` 释放。

C ABI 只做增量扩展，不删除或重命名已有导出函数。
