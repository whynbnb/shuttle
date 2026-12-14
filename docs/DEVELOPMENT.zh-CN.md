# Shuttle 开发指南

[English](DEVELOPMENT.md) | **简体中文**

另见：[功能说明](FEATURES.zh-CN.md) · [架构说明](ARCHITECTURE.zh-CN.md) ·
[兼容性草案](COMPATIBILITY.zh-CN.md)

## 依赖

- Flutter SDK
- Rust 工具链
- macOS：Xcode（每次构建前自动执行 `scripts/build_rust.sh`）
- Android：Android SDK + NDK（自动探测，或设置 `ANDROID_NDK_HOME`）

## 构建与运行

### macOS

```bash
flutter pub get
flutter run -d macos          # 构建 Rust 并打包 libshuttle_core.dylib
```

构建脚本默认离线 Cargo 模式（`CARGO_NET_OFFLINE=true`）。如需联网解析依赖，可在首次
运行构建脚本时设置 `CARGO_NET_OFFLINE=false`。

### Android（arm64-v8a）

```bash
CARGO_NET_OFFLINE=true bash scripts/build_rust_android.sh
flutter build apk --release --split-per-abi --target-platform android-arm64
```

Release APK 输出于 `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`。

## 测试

Rust 单元与集成测试（协议宽容性、旧版对端、加密、扫描策略、地址解析）：

```bash
cargo test --manifest-path rust/shuttle_core/Cargo.toml
```

Flutter 测试与静态分析：

```bash
flutter test
flutter analyze
```

端到端测试：在独立端口启动两个核心，互相发现，并逐字节验证文件、嵌套目录、文本、
聊天室与删除同步：

```bash
bash scripts/build_rust.sh
dart run tool/e2e.dart
```

韧性测试：传输中途杀掉接收端（随后在聊天室 outbox 任务待发时杀掉发送端），重启两个
核心，验证持久化 outbox 与分块位图断点续传结果逐字节一致：

```bash
dart run tool/e2e_reconnect.dart
```

## 说明

- Android 运行时行为（前台服务、通知、相机扫码与后台运行）仍需在真机上验证。
- 线上协议尚未冻结；修改线上格式或能力前请先阅读兼容性文档。
- 当前 E2EE 草案尚未认证对端身份（仅临时 X25519 密钥），在绑定配对指纹之前不应视为
  可防御主动中间人攻击。
