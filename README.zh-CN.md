# Shuttle · 齐达

[English](README.md) | **简体中文**

Shuttle（齐达）是一个类似 LocalSend 的局域网文件传输与聊天工具，采用
**Rust 网络核心** + Flutter 界面。所有发现、socket 与传输 I/O 都在
`rust/shuttle_core` 中实现，Flutter 只负责界面渲染。

## 核心特性

- **双向、多网卡发现** —— 枚举全部活跃 IPv4/IPv6 地址，按接口组播与广播，单播回复，
  记住设备与手动添加，二维码配对，IPv6 链路本地 scope，以及四种扫描模式。
- **快速可靠的传输** —— 并行 TCP 连接、带校验的 4 MiB 分块、持久化断点续传、去重、
  地址故障转移、暂停/继续、重试、传输历史、信任设备与接收规则。
- **聊天室** —— 共享房间文本/文件、未读数、删除同步、导出/清空，以及离线文本与文件的
  持久化 outbox。
- **后台与安全** —— Android 前台服务保障后台传输；可选 X25519 + HKDF-SHA256 +
  AES-256-GCM 传输加密（草案，尚未认证对端身份）。
- **跨平台体验** —— 手机/平板/桌面响应式布局，桌面与 Android 支持拖拽文件到暂存区，
  支持 macOS/Windows/Linux/Android/iOS，Android arm64-v8a APK，界面语言支持跟随系统/
  中文/English。

## 快速开始

```bash
# macOS
flutter pub get
flutter run -d macos

# Android arm64-v8a
CARGO_NET_OFFLINE=true bash scripts/build_rust_android.sh
flutter build apk --release --split-per-abi --target-platform android-arm64
```

运行测试：

```bash
cargo test --manifest-path rust/shuttle_core/Cargo.toml
flutter test && flutter analyze
dart run tool/e2e.dart
dart run tool/e2e_reconnect.dart
```

## 文档

| 主题 | English | 简体中文 |
| --- | --- | --- |
| 功能说明 | [`docs/FEATURES.md`](docs/FEATURES.md) | [`docs/FEATURES.zh-CN.md`](docs/FEATURES.zh-CN.md) |
| 架构与 C ABI | [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | [`docs/ARCHITECTURE.zh-CN.md`](docs/ARCHITECTURE.zh-CN.md) |
| 构建、运行与测试 | [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) | [`docs/DEVELOPMENT.zh-CN.md`](docs/DEVELOPMENT.zh-CN.md) |
| 兼容性草案 | [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md) | [`docs/COMPATIBILITY.zh-CN.md`](docs/COMPATIBILITY.zh-CN.md) |

## 当前状态

项目处于 1.0 之前：**线上协议尚未冻结**，草案兼容规则见兼容性文档。当前 E2EE 草案仅
防御被动窃听，尚未对主动中间人攻击做对端身份认证。

> Android 运行时行为（前台服务、通知、相机扫码与后台运行）仍需在真机上验证。
