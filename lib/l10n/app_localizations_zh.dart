// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appName => '齐达';

  @override
  String get settings => '设置';

  @override
  String get thisDevice => '本机';

  @override
  String get deviceName => '设备名称';

  @override
  String get roomName => '房间名称';

  @override
  String get roomNameHint => '使用同一房间名称的设备可以互相聊天和传文件';

  @override
  String get chatRoom => '聊天室';

  @override
  String roomTotalCount(int count) {
    return '共 $count 条';
  }

  @override
  String roomUnreadCount(int count) {
    return '$count 条未读';
  }

  @override
  String get delete => '删除';

  @override
  String roomOnlineMembers(int count) {
    return '房间内 $count 人在线';
  }

  @override
  String get roomEmpty => '暂无消息，打个招呼吧';

  @override
  String get roomEmptyHint => '房间内共享的消息和文件会显示在这里。';

  @override
  String get roomInputHint => '输入房间消息…';

  @override
  String get noRoomMembers => '聊天室暂无其他在线成员';

  @override
  String get roomSendFailed => '发送失败';

  @override
  String get waitingForPeer => '等待设备重连…';

  @override
  String get you => '我';

  @override
  String get downloadFolder => '下载目录';

  @override
  String get autoAccept => '自动接收文件';

  @override
  String get autoAcceptSubtitle => '跳过接收确认';

  @override
  String get parallelConnections => '并行连接数';

  @override
  String get parallelConnectionsHint => '连接数越大越能跑满高速网络，默认 8。';

  @override
  String get save => '保存';

  @override
  String get language => '语言';

  @override
  String get languageSystem => '跟随系统';

  @override
  String get languageChinese => '中文';

  @override
  String get languageEnglish => 'English';

  @override
  String get devicesTab => '设备';

  @override
  String get nearbyDevices => '附近设备';

  @override
  String get noDevicesHint => '请确认对方设备在同一网络，或手动添加设备。';

  @override
  String get scanningLan => '正在搜索局域网设备…';

  @override
  String get searchingDevices => '正在搜索设备…';

  @override
  String get noDevicesFound => '未找到设备';

  @override
  String get scanBackedOff => '未找到设备，已降低后台扫描频率';

  @override
  String get scanNow => '扫描设备';

  @override
  String get scanMode => '设备扫描';

  @override
  String get scanModeAlways => '一直';

  @override
  String get scanModeFast => '快速';

  @override
  String get scanModeMedium => '中';

  @override
  String get scanModeSlow => '慢';

  @override
  String get scanModeAlwaysDesc => '一直扫描（每 1 秒一次）。';

  @override
  String get scanModeFastDesc => '前 1 分钟每 1 秒扫描一次，之后每 5 秒一次。';

  @override
  String get scanModeMediumDesc => '前 30 秒每 1 秒扫描一次，之后每 15 秒一次。';

  @override
  String get scanModeSlowDesc => '前 15 秒每 1 秒扫描一次，之后每 30 秒一次。';

  @override
  String onlineCount(int count) {
    return '在线 $count 台';
  }

  @override
  String get offline => '离线';

  @override
  String get sendFiles => '发送文件';

  @override
  String get sendFolder => '发送文件夹';

  @override
  String get transfers => '传输记录';

  @override
  String get noTransfers => '暂无传输';

  @override
  String get noTransfersHint => '发送和接收的文件会显示在这里。';

  @override
  String completedSize(String size) {
    return '已完成 · $size';
  }

  @override
  String progressLine(String done, String total, String speed) {
    return '$done / $total · $speed';
  }

  @override
  String get transferFailed => '传输失败';

  @override
  String get cancelled => '已取消';

  @override
  String sentTo(String name) {
    return '发送至 $name';
  }

  @override
  String receivedFrom(String name) {
    return '接收自 $name';
  }

  @override
  String get cancel => '取消';

  @override
  String get openFolder => '打开所在文件夹';

  @override
  String filesCount(int count) {
    return '$count 个文件';
  }

  @override
  String incomingTitle(String name) {
    return '来自 $name 的文件';
  }

  @override
  String incomingSummary(int count, String size) {
    return '$count 个文件 · $size';
  }

  @override
  String get decline => '拒绝';

  @override
  String get accept => '接收';

  @override
  String get coreStartFailed => '核心启动失败';

  @override
  String get dropToStage => '松开以加入暂存区';

  @override
  String get dropToStageHint => '文件会先放入暂存区，选择设备或聊天室后开始发送。';

  @override
  String get settingsTooltip => '设置';

  @override
  String get stagingArea => '暂存区';

  @override
  String get stagingEmptySubtitle => '把文件拖到这里，再选择要发送的设备。';

  @override
  String get dropFilesHere => '拖拽文件或文件夹到这里';

  @override
  String get stagingEmptyHint => '可从电脑或手机拖入文件，也可以从本机选择添加。选择接收方之前不会发送。';

  @override
  String get addFiles => '添加文件';

  @override
  String get addFolder => '添加文件夹';

  @override
  String get folder => '文件夹';

  @override
  String get remove => '移除';

  @override
  String get clearStaging => '清空暂存区';

  @override
  String stagedSummary(int count, String size) {
    return '$count 项 · $size';
  }

  @override
  String stagedAdded(int count) {
    return '已添加 $count 项到暂存区';
  }

  @override
  String get stagedNothingAdded => '未添加任何文件——文件可能不可用或已在暂存区';

  @override
  String get sendToDevice => '发送到设备…';

  @override
  String sendToNamedDevice(String name) {
    return '发送到 $name';
  }

  @override
  String get sendToChatRoom => '发送到聊天室';

  @override
  String get about => '关于';

  @override
  String get aboutTitle => '关于 Shuttle';

  @override
  String get aboutSubtitle => '版本、许可证与源代码';

  @override
  String get aboutDescription => '本地优先的局域网文件传输与聊天工具，采用 Rust 网络核心与 Flutter 界面。';

  @override
  String versionLabel(String version) {
    return '版本 $version';
  }

  @override
  String get githubRepository => 'GitHub 仓库';

  @override
  String get licenseLabel => '许可证';

  @override
  String get licenseValue => 'GNU 通用公共许可证 v3.0';

  @override
  String get techStack => '技术栈';

  @override
  String get techStackValue => 'Rust 核心 · Flutter 界面';

  @override
  String get aboutCredit =>
      'Vibe Coding 而成（DeepSeek V4.1 Flash 1214 / OpenCode / HITL）';

  @override
  String get openRepository => '打开 GitHub';

  @override
  String get copyLink => '复制链接';

  @override
  String get linkCopied => '链接已复制';

  @override
  String linkOpenFailed(String url) {
    return '无法打开 $url';
  }

  @override
  String sendingItems(int count, String name) {
    return '正在向 $name 发送 $count 项';
  }

  @override
  String sendingFolder(String folder, String name) {
    return '正在向 $name 发送文件夹「$folder」';
  }

  @override
  String sendingTo(String name) {
    return '正在向 $name 发送';
  }

  @override
  String get noOnlineDevices => '没有在线设备可发送';

  @override
  String sendItemsTo(int count) {
    return '发送 $count 项到…';
  }

  @override
  String get sendText => '发送文本';

  @override
  String get composeText => '写文本';

  @override
  String get edit => '编辑';

  @override
  String get text => '文本';

  @override
  String get pasteAndSend => '粘贴并发送';

  @override
  String get paste => '粘贴';

  @override
  String get copy => '复制';

  @override
  String get copied => '已复制到剪贴板';

  @override
  String get clipboardEmpty => '剪贴板为空';

  @override
  String get textTooLarge => '文本过大（上限 1 MB）';

  @override
  String get noTexts => '暂无文本';

  @override
  String get noTextsHint => '可以向附近设备发送文本或粘贴内容。';

  @override
  String get textHint => '输入或粘贴文本…';

  @override
  String get clear => '清空';

  @override
  String get chooseDevice => '选择设备';

  @override
  String get send => '发送';

  @override
  String sendTextTitle(String name) {
    return '发送文本给 $name';
  }

  @override
  String get addDevice => '手动添加设备';

  @override
  String get addDeviceHint => 'IP 地址，例如 192.168.1.5 或 192.168.1.5:53318';

  @override
  String get addDeviceHelp => '用于跨网段、VPN 等无法通过广播发现的设备；不填端口默认使用 53318。';

  @override
  String addDeviceRequested(String address) {
    return '已向 $address 发送探测';
  }

  @override
  String get addDeviceInvalid => '地址无效';

  @override
  String get add => '添加';

  @override
  String get clearHistory => '清空传输记录';

  @override
  String get retry => '重试';

  @override
  String get transferInterrupted => '传输已中断';

  @override
  String get openFile => '打开文件';

  @override
  String get trustDevice => '信任此设备';

  @override
  String get trustDeviceHint => '以后自动接收来自该设备的文件';

  @override
  String get trustedDevices => '可信设备';

  @override
  String get noTrustedDevices => '暂无受信任的设备';

  @override
  String get organizeBySender => '按发送设备分类保存';

  @override
  String get organizeBySenderSubtitle => '在下载目录下为每台设备创建子文件夹';

  @override
  String get receiveSizeLimit => '单次接收大小上限';

  @override
  String get receiveSizeUnlimited => '不限制';

  @override
  String receiveSizeMb(String size) {
    return '$size';
  }

  @override
  String get roomMenuExport => '导出聊天记录';

  @override
  String get roomMenuClear => '清空聊天记录';

  @override
  String roomExported(String path) {
    return '已导出到 $path';
  }

  @override
  String get roomClearConfirmTitle => '清空聊天记录？';

  @override
  String get roomClearConfirmBody => '将删除本房间的本机记录，并同步删除在线成员中的对应记录。';

  @override
  String get roomCleared => '聊天记录已清空';

  @override
  String get pause => '暂停';

  @override
  String get resume => '继续';

  @override
  String get paused => '已暂停';

  @override
  String get pairDevices => '扫码配对';

  @override
  String get qrHint => '让对方在「扫码配对」中扫描此码，或点击下方按钮扫描对方的二维码。';

  @override
  String get scanQrCode => '扫描二维码';

  @override
  String get noLocalAddresses => '暂无可用局域网地址';

  @override
  String get qrInvalid => '无法识别该二维码';

  @override
  String get qrScanning => '将二维码放入框内';

  @override
  String pairAdded(int count) {
    return '已添加 $count 个地址';
  }

  @override
  String get localsendTitle => 'LocalSend 兼容';

  @override
  String get localsendOpen => 'LocalSend 兼容';

  @override
  String get localsendDescription =>
      '独立隔离的 LocalSend v2 基础文件传输模式。仅在打开此页面时运行；关闭页面后会立即停止服务、设备发现与传输。';

  @override
  String get localsendIsolationNote =>
      '与 Shuttle 完全独立：不会共享或修改 Shuttle 的设备、聊天室、历史记录与设置。';

  @override
  String localsendRunningOnPort(int port) {
    return '运行中 · 端口 $port';
  }

  @override
  String get localsendStopped => '已停止';

  @override
  String get localsendStarting => '正在启动…';

  @override
  String get localsendStartFailed => '无法启动 LocalSend 兼容模式';

  @override
  String get localsendRetry => '重试';

  @override
  String get localsendFingerprint => '指纹';

  @override
  String get localsendDevices => 'LocalSend 设备';

  @override
  String get localsendDevicesHint => '与同一局域网内的 LocalSend v2 设备进行基础文件传输。';

  @override
  String get localsendNoDevices => '未发现 LocalSend 设备';

  @override
  String get localsendNoDevicesHint => '请在同一网络的其他设备上打开 LocalSend，或手动添加其地址。';

  @override
  String get localsendAddByAddress => '手动添加地址';

  @override
  String get localsendAddressHint => 'IP 地址或主机名';

  @override
  String get localsendAdd => '添加';

  @override
  String get localsendInvalidAddress => '请输入有效地址';

  @override
  String localsendAddedAddress(String address) {
    return '正在查找 $address';
  }

  @override
  String get localsendSendFiles => '发送文件';

  @override
  String localsendSendFilesTo(String name) {
    return '向 $name 发送文件';
  }

  @override
  String get localsendNoFiles => '未选择文件';

  @override
  String localsendSendingTo(int count, String name) {
    return '正在向 $name 发送 $count 个文件';
  }

  @override
  String localsendSendFailed(String error) {
    return '无法开始传输：$error';
  }

  @override
  String get localsendIncoming => '收到 LocalSend 传输请求';

  @override
  String localsendIncomingFrom(String name, int count, String size) {
    return '$name 想要发送 $count 个文件（$size）';
  }

  @override
  String localsendIncomingHint(String dir) {
    return '文件将保存到 $dir';
  }

  @override
  String get localsendAccept => '接收';

  @override
  String get localsendDecline => '拒绝';

  @override
  String get localsendTransfers => '传输';

  @override
  String get localsendNoTransfers => '暂无 LocalSend 传输';

  @override
  String get localsendNoTransfersHint => '本次 LocalSend 会话中发送或接收的文件会显示在这里。';

  @override
  String localsendSentTo(String name) {
    return '发送到 $name';
  }

  @override
  String localsendReceivedFrom(String name) {
    return '接收自 $name';
  }

  @override
  String get localsendStatusWaiting => '等待中';

  @override
  String get localsendStatusActive => '传输中';

  @override
  String get localsendStatusCompleted => '已完成';

  @override
  String get localsendStatusCancelled => '已取消';

  @override
  String localsendStatusFailed(String error) {
    return '失败：$error';
  }

  @override
  String get localsendCancel => '取消';

  @override
  String localsendActionFailed(String error) {
    return '操作失败：$error';
  }
}
