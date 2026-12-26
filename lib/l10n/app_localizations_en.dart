// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appName => 'Shuttle';

  @override
  String get settings => 'Settings';

  @override
  String get thisDevice => 'This device';

  @override
  String get deviceName => 'Device name';

  @override
  String get roomName => 'Room name';

  @override
  String get roomNameHint =>
      'Devices with the same room name chat and share files together';

  @override
  String get chatRoom => 'Chat room';

  @override
  String roomTotalCount(int count) {
    return '$count total';
  }

  @override
  String roomUnreadCount(int count) {
    return '$count unread';
  }

  @override
  String get delete => 'Delete';

  @override
  String roomOnlineMembers(int count) {
    return '$count online in room';
  }

  @override
  String get roomEmpty => 'No messages yet. Say hello!';

  @override
  String get roomEmptyHint =>
      'Messages and files shared in this room will appear here.';

  @override
  String get roomInputHint => 'Message the room…';

  @override
  String get noRoomMembers => 'No one else is online in this room';

  @override
  String get roomSendFailed => 'Failed to send';

  @override
  String get waitingForPeer => 'Waiting for device to reconnect…';

  @override
  String get you => 'You';

  @override
  String get downloadFolder => 'Download folder';

  @override
  String get autoAccept => 'Auto-accept incoming files';

  @override
  String get autoAcceptSubtitle => 'Skip the confirmation prompt';

  @override
  String get parallelConnections => 'Parallel connections';

  @override
  String get parallelConnectionsHint =>
      'More connections can saturate fast networks; 8 is a good default.';

  @override
  String get save => 'Save';

  @override
  String get language => 'Language';

  @override
  String get languageSystem => 'System';

  @override
  String get languageChinese => '中文';

  @override
  String get languageEnglish => 'English';

  @override
  String get devicesTab => 'Devices';

  @override
  String get nearbyDevices => 'Nearby devices';

  @override
  String get noDevicesHint =>
      'Make sure the other device is on the same network, or add it manually.';

  @override
  String get scanningLan => 'Scanning the local network…';

  @override
  String get searchingDevices => 'Searching for devices…';

  @override
  String get noDevicesFound => 'No devices found';

  @override
  String get scanBackedOff =>
      'No devices found. Background scanning is now less frequent.';

  @override
  String get scanNow => 'Scan for devices';

  @override
  String get scanMode => 'Discovery scan';

  @override
  String get scanModeAlways => 'Always';

  @override
  String get scanModeFast => 'Fast';

  @override
  String get scanModeMedium => 'Medium';

  @override
  String get scanModeSlow => 'Slow';

  @override
  String get scanModeAlwaysDesc => 'Keep scanning continuously (every 1 s).';

  @override
  String get scanModeFastDesc =>
      'Scan every 1 s for the first minute, then every 5 s.';

  @override
  String get scanModeMediumDesc =>
      'Scan every 1 s for the first 30 s, then every 15 s.';

  @override
  String get scanModeSlowDesc =>
      'Scan every 1 s for the first 15 s, then every 30 s.';

  @override
  String onlineCount(int count) {
    return '$count online';
  }

  @override
  String get offline => 'Offline';

  @override
  String get sendFiles => 'Send files';

  @override
  String get sendFolder => 'Send a folder';

  @override
  String get transfers => 'Transfers';

  @override
  String get noTransfers => 'No transfers yet';

  @override
  String get noTransfersHint => 'Sent and received files will show up here.';

  @override
  String completedSize(String size) {
    return 'Completed · $size';
  }

  @override
  String progressLine(String done, String total, String speed) {
    return '$done / $total · $speed';
  }

  @override
  String get transferFailed => 'Transfer failed';

  @override
  String get cancelled => 'Cancelled';

  @override
  String sentTo(String name) {
    return 'To $name';
  }

  @override
  String receivedFrom(String name) {
    return 'From $name';
  }

  @override
  String get cancel => 'Cancel';

  @override
  String get openFolder => 'Show in folder';

  @override
  String filesCount(int count) {
    return '$count files';
  }

  @override
  String incomingTitle(String name) {
    return 'Files from $name';
  }

  @override
  String incomingSummary(int count, String size) {
    return '$count files · $size';
  }

  @override
  String get decline => 'Decline';

  @override
  String get accept => 'Accept';

  @override
  String get coreStartFailed => 'Core failed to start';

  @override
  String get dropToStage => 'Drop to add to staging';

  @override
  String get dropToStageHint =>
      'Files are staged first; choose a device or the chat room to start sending.';

  @override
  String get settingsTooltip => 'Settings';

  @override
  String get stagingArea => 'Staging area';

  @override
  String get stagingEmptySubtitle =>
      'Drop files here, then choose a device to send them.';

  @override
  String get dropFilesHere => 'Drop files or folders here';

  @override
  String get stagingEmptyHint =>
      'Drag files in from your computer or phone, or add them from this device. Nothing is sent until you choose a recipient.';

  @override
  String get addFiles => 'Add files';

  @override
  String get addFolder => 'Add folder';

  @override
  String get folder => 'Folder';

  @override
  String get remove => 'Remove';

  @override
  String get clearStaging => 'Clear staging area';

  @override
  String stagedSummary(int count, String size) {
    return '$count item(s) · $size';
  }

  @override
  String stagedAdded(int count) {
    return 'Added $count item(s) to staging';
  }

  @override
  String get stagedNothingAdded =>
      'Nothing was added — the file may be unavailable or already staged';

  @override
  String get sendToDevice => 'Send to device…';

  @override
  String sendToNamedDevice(String name) {
    return 'Send to $name';
  }

  @override
  String get sendToChatRoom => 'Send to chat room';

  @override
  String get about => 'About';

  @override
  String get aboutTitle => 'About Shuttle';

  @override
  String get aboutSubtitle => 'Version, license and source code';

  @override
  String get aboutDescription =>
      'A local-first LAN file transfer and chat app with a Rust networking core and a Flutter UI.';

  @override
  String versionLabel(String version) {
    return 'Version $version';
  }

  @override
  String get githubRepository => 'GitHub repository';

  @override
  String get licenseLabel => 'License';

  @override
  String get licenseValue => 'GNU General Public License v3.0';

  @override
  String get techStack => 'Technology';

  @override
  String get techStackValue => 'Rust core · Flutter UI';

  @override
  String get aboutCredit =>
      'Vibe-coded with DeepSeek V4.1 Flash 1214 / OpenCode / HITL.';

  @override
  String get openRepository => 'Open GitHub';

  @override
  String get copyLink => 'Copy link';

  @override
  String get linkCopied => 'Link copied';

  @override
  String linkOpenFailed(String url) {
    return 'Could not open $url';
  }

  @override
  String sendingItems(int count, String name) {
    return 'Sending $count item(s) to $name';
  }

  @override
  String sendingFolder(String folder, String name) {
    return 'Sending folder \"$folder\" to $name';
  }

  @override
  String sendingTo(String name) {
    return 'Sending to $name';
  }

  @override
  String get noOnlineDevices => 'No online devices to send to';

  @override
  String sendItemsTo(int count) {
    return 'Send $count item(s) to…';
  }

  @override
  String get sendText => 'Send text';

  @override
  String get composeText => 'Write text';

  @override
  String get edit => 'Edit';

  @override
  String get text => 'Text';

  @override
  String get pasteAndSend => 'Paste & send';

  @override
  String get paste => 'Paste';

  @override
  String get copy => 'Copy';

  @override
  String get copied => 'Copied to clipboard';

  @override
  String get clipboardEmpty => 'Clipboard is empty';

  @override
  String get textTooLarge => 'Text is too large (max 1 MB)';

  @override
  String get noTexts => 'No text yet';

  @override
  String get noTextsHint => 'Send text snippets or paste from the clipboard.';

  @override
  String get textHint => 'Type or paste text…';

  @override
  String get clear => 'Clear';

  @override
  String get chooseDevice => 'Choose a device';

  @override
  String get send => 'Send';

  @override
  String sendTextTitle(String name) {
    return 'Send text to $name';
  }

  @override
  String get addDevice => 'Add device manually';

  @override
  String get addDeviceHint =>
      'IP address, e.g. 192.168.1.5 or 192.168.1.5:53318';

  @override
  String get addDeviceHelp =>
      'For routed/VPN peers that broadcast discovery cannot reach. Default port is 53318.';

  @override
  String addDeviceRequested(String address) {
    return 'Probing $address';
  }

  @override
  String get addDeviceInvalid => 'Invalid address';

  @override
  String get add => 'Add';

  @override
  String get clearHistory => 'Clear transfer history';

  @override
  String get retry => 'Retry';

  @override
  String get transferInterrupted => 'Transfer interrupted';

  @override
  String get openFile => 'Open file';

  @override
  String get trustDevice => 'Trust this device';

  @override
  String get trustDeviceHint =>
      'Automatically accept future files from this device';

  @override
  String get trustedDevices => 'Trusted devices';

  @override
  String get noTrustedDevices => 'No trusted devices yet';

  @override
  String get organizeBySender => 'Group files by sender';

  @override
  String get organizeBySenderSubtitle =>
      'Save incoming files into a subfolder named after the sending device';

  @override
  String get receiveSizeLimit => 'Max receive size per transfer';

  @override
  String get receiveSizeUnlimited => 'Unlimited';

  @override
  String receiveSizeMb(String size) {
    return '$size';
  }

  @override
  String get roomMenuExport => 'Export chat history';

  @override
  String get roomMenuClear => 'Clear chat history';

  @override
  String roomExported(String path) {
    return 'Exported to $path';
  }

  @override
  String get roomClearConfirmTitle => 'Clear chat history?';

  @override
  String get roomClearConfirmBody =>
      'This removes local room history and syncs the deletion to online room members.';

  @override
  String get roomCleared => 'Chat history cleared';

  @override
  String get pause => 'Pause';

  @override
  String get resume => 'Resume';

  @override
  String get paused => 'Paused';

  @override
  String get pairDevices => 'Pair with QR';

  @override
  String get qrHint =>
      'Have the other device scan this code from \"Pair with QR\", or scan theirs below.';

  @override
  String get scanQrCode => 'Scan QR code';

  @override
  String get noLocalAddresses => 'No usable local addresses';

  @override
  String get qrInvalid => 'Unrecognized QR code';

  @override
  String get qrScanning => 'Align the QR code within the frame';

  @override
  String pairAdded(int count) {
    return 'Added $count address(es)';
  }

  @override
  String get localsendTitle => 'LocalSend compatibility';

  @override
  String get localsendOpen => 'LocalSend compatibility';

  @override
  String get localsendDescription =>
      'Isolated LocalSend v2 basic file transfer mode. It runs only while this page is open; closing the page stops its server, discovery and transfers completely.';

  @override
  String get localsendIsolationNote =>
      'Independent from Shuttle: Shuttle peers, chat rooms, history and settings are neither shared nor modified.';

  @override
  String localsendRunningOnPort(int port) {
    return 'Running · port $port';
  }

  @override
  String get localsendStopped => 'Stopped';

  @override
  String get localsendStarting => 'Starting…';

  @override
  String get localsendStartFailed => 'Could not start LocalSend compatibility';

  @override
  String get localsendRetry => 'Retry';

  @override
  String get localsendFingerprint => 'Fingerprint';

  @override
  String get localsendDevices => 'LocalSend devices';

  @override
  String get localsendDevicesHint =>
      'Basic file transfer with LocalSend v2 devices on the same LAN.';

  @override
  String get localsendNoDevices => 'No LocalSend devices found';

  @override
  String get localsendNoDevicesHint =>
      'Open LocalSend on another device on the same network, or add its address manually.';

  @override
  String get localsendAddByAddress => 'Add by address';

  @override
  String get localsendAddressHint => 'IP address or host';

  @override
  String get localsendAdd => 'Add';

  @override
  String get localsendInvalidAddress => 'Enter a valid address';

  @override
  String localsendAddedAddress(String address) {
    return 'Looking for $address';
  }

  @override
  String get localsendSendFiles => 'Send files';

  @override
  String localsendSendFilesTo(String name) {
    return 'Send files to $name';
  }

  @override
  String get localsendNoFiles => 'No files selected';

  @override
  String localsendSendingTo(int count, String name) {
    return 'Sending $count file(s) to $name';
  }

  @override
  String localsendSendFailed(String error) {
    return 'Could not start transfer: $error';
  }

  @override
  String get localsendIncoming => 'Incoming LocalSend request';

  @override
  String localsendIncomingFrom(String name, int count, String size) {
    return '$name wants to send $count file(s) ($size)';
  }

  @override
  String localsendIncomingHint(String dir) {
    return 'Files will be saved to $dir';
  }

  @override
  String get localsendAccept => 'Accept';

  @override
  String get localsendDecline => 'Decline';

  @override
  String get localsendTransfers => 'Transfers';

  @override
  String get localsendNoTransfers => 'No LocalSend transfers';

  @override
  String get localsendNoTransfersHint =>
      'Files sent or received in this LocalSend session appear here.';

  @override
  String localsendSentTo(String name) {
    return 'Sent to $name';
  }

  @override
  String localsendReceivedFrom(String name) {
    return 'Received from $name';
  }

  @override
  String get localsendStatusWaiting => 'Waiting';

  @override
  String get localsendStatusActive => 'Transferring';

  @override
  String get localsendStatusCompleted => 'Completed';

  @override
  String get localsendStatusCancelled => 'Cancelled';

  @override
  String localsendStatusFailed(String error) {
    return 'Failed: $error';
  }

  @override
  String get localsendCancel => 'Cancel';

  @override
  String localsendActionFailed(String error) {
    return 'Action failed: $error';
  }
}
