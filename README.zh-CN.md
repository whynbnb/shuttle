<p align="center">
  <img src="assets/app_icon_source.png" alt="Shuttle 图标" width="128" height="128">
</p>

# Shuttle · 齐达

[English](README.md) | **简体中文**

> Vibe Coding 而成（DeepSeek V4.1 Flash 1214 / OpenCode / HITL）

Shuttle（齐达）是一个类似 LocalSend 的局域网文件传输与聊天工具，采用
**Rust 网络核心** + **Flutter 界面**。无需云账号或互联网，即可发现同一局域网内的设备，
发送文件、文件夹、文本与聊天室消息。

## 主要特性

- **局域网发现** —— 多网卡 IPv4/IPv6 组播、广播与单播探测，手动添加设备，二维码配对
  以及可配置的扫描模式。
- **可靠传输** —— 并行连接、完整性校验、持久化断点续传、去重、地址故障转移、
  暂停/继续/重试、传输历史、信任设备与接收规则。
- **聊天室与文本** —— 共享房间消息和文件、离线 outbox、未读数、同步删除与历史导出。
- **暂存区与拖拽** —— 在桌面端或 Android 上把文件拖到窗口，暂存确认后再发送到设备或
  聊天室。
- **跨平台** —— 支持 macOS、Windows、Linux、Android 与 iOS；Android arm64-v8a APK；
  界面语言支持跟随系统 / 中文 / English。
- **后台与安全** —— Android 前台服务保障后台传输；可选 X25519 / HKDF-SHA256 /
  AES-256-GCM 传输加密草案。
- **LocalSend 兼容** —— 独立隔离的 Rust LocalSend v2 基础文件传输页面，仅页面打开时运行，
  关闭后彻底停止。

## 快速开始

需要 Flutter 与 Rust。完整的平台配置、测试与打包说明见
[开发指南](docs/DEVELOPMENT.zh-CN.md)。

```bash
# macOS
flutter pub get
flutter run -d macos

# Android arm64-v8a
CARGO_NET_OFFLINE=true bash scripts/build_rust_android.sh
flutter build apk --release --split-per-abi --target-platform android-arm64
```

## 文档

详细功能说明与技术参考以双语维护在 [`docs/`](docs) 中：

| 主题 | English | 简体中文 |
| --- | --- | --- |
| 功能说明 | [`docs/FEATURES.md`](docs/FEATURES.md) | [`docs/FEATURES.zh-CN.md`](docs/FEATURES.zh-CN.md) |
| 架构与 C ABI | [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | [`docs/ARCHITECTURE.zh-CN.md`](docs/ARCHITECTURE.zh-CN.md) |
| 构建与测试 | [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) | [`docs/DEVELOPMENT.zh-CN.md`](docs/DEVELOPMENT.zh-CN.md) |
| 兼容性草案 | [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md) | [`docs/COMPATIBILITY.zh-CN.md`](docs/COMPATIBILITY.zh-CN.md) |

## 项目状态

项目处于 1.0 之前：**线上协议尚未冻结**，当前 E2EE 草案仅防御被动窃听，详见
[兼容性草案](docs/COMPATIBILITY.zh-CN.md)。

> Android 运行时行为（前台服务、通知、相机扫码与后台运行）仍需在真机上验证。

## 许可证

本项目基于 [GNU 通用公共许可证 v3.0](LICENSE) 开源。
