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

## 应用图标

所有平台图标由 macOS Swift 脚本从 `assets/app_icon_source.png`（正方形源图）统一生成：

```bash
swift scripts/generate_app_icons.swift
```

生成内容：

- **macOS**（`macos/Runner/Assets.xcassets/AppIcon.appiconset`）：遵循 Big Sur+
  图标网格 —— 1024 画布，824×824 圆角主体（圆角半径 185.4）居中，保留透明边距与
  柔和阴影，并下采样到 16–1024。
- **iOS**（`ios/Runner/Assets.xcassets/AppIcon.appiconset`）：资源目录要求的不透明
  满幅正方形尺寸（无 alpha 通道）。
- **Android**（`android/app/src/main/res`）：旧版方形与圆形 mipmap，自适应图标前景层
  （72/108 安全区）以及 `#000000` 背景 XML。
- **Windows**（`windows/runner/resources/app_icon.ico`）：16–256 多分辨率 PNG 压缩
  ICO。
- **Linux**（`linux/runner/resources/app_icon.png`）：512px 圆角桌面图标，随包安装并
  设置为 GTK 窗口图标。

## 说明

- Android 运行时行为（前台服务、通知、相机扫码与后台运行）仍需在真机上验证。
- 线上协议尚未冻结；修改线上格式或能力前请先阅读兼容性文档。
- 当前 E2EE 草案尚未认证对端身份（仅临时 X25519 密钥），在绑定配对指纹之前不应视为
  可防御主动中间人攻击。
