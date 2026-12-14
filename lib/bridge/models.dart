class PeerInfo {
  final String id;
  final String name;
  final String platform;
  final int tcpPort;
  final List<String> addresses;
  final int lastSeen;
  final bool online;
  final String room;
  final int protocolVersion;
  final List<String> capabilities;

  PeerInfo({
    required this.id,
    required this.name,
    required this.platform,
    required this.tcpPort,
    required this.addresses,
    required this.lastSeen,
    required this.online,
    this.room = '',
    this.protocolVersion = 0,
    this.capabilities = const [],
  });

  bool supportsCapability(String cap) => capabilities.contains(cap);

  factory PeerInfo.fromJson(Map<String, dynamic> j) => PeerInfo(
    id: j['id'] as String? ?? '',
    name: j['name'] as String? ?? 'Unknown',
    platform: j['platform'] as String? ?? '',
    tcpPort: (j['tcp_port'] as num?)?.toInt() ?? 0,
    addresses:
        (j['addresses'] as List?)?.map((e) => e.toString()).toList() ?? [],
    lastSeen: (j['last_seen'] as num?)?.toInt() ?? 0,
    online: j['online'] as bool? ?? false,
    room: j['room'] as String? ?? '',
    protocolVersion: (j['version'] as num?)?.toInt() ?? 0,
    capabilities:
        (j['capabilities'] as List?)?.map((e) => e.toString()).toList() ?? [],
  );
}

class TransferFileInfo {
  final int id;
  final String name;
  final int size;
  final int done;
  final String path;
  final String status;

  TransferFileInfo({
    required this.id,
    required this.name,
    required this.size,
    required this.done,
    required this.path,
    required this.status,
  });

  factory TransferFileInfo.fromJson(Map<String, dynamic> j) => TransferFileInfo(
    id: (j['id'] as num?)?.toInt() ?? 0,
    name: j['name'] as String? ?? '',
    size: (j['size'] as num?)?.toInt() ?? 0,
    done: (j['done'] as num?)?.toInt() ?? 0,
    path: j['path'] as String? ?? '',
    status: j['status'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'size': size,
    'done': done,
    'path': path,
    'status': status,
  };
}

class TransferInfo {
  final String id;
  final String direction;
  final String peerId;
  final String peerName;
  final String status;
  final int totalBytes;
  final int doneBytes;
  final int speed;
  final List<TransferFileInfo> files;
  final String? error;
  final int startedAt;
  final int finishedAt;
  final String room;
  final String roomMsgId;

  TransferInfo({
    required this.id,
    required this.direction,
    required this.peerId,
    required this.peerName,
    required this.status,
    required this.totalBytes,
    required this.doneBytes,
    required this.speed,
    required this.files,
    required this.error,
    required this.startedAt,
    required this.finishedAt,
    this.room = '',
    this.roomMsgId = '',
  });

  bool get isSend => direction == 'send';
  bool get isActive =>
      status == 'active' || status == 'pending' || status == 'waiting';
  bool get isWaiting => status == 'waiting';
  bool get isDone => status == 'done';
  bool get isError => status == 'error' || status == 'cancelled';
  double get progress => totalBytes <= 0
      ? (isDone ? 1 : 0)
      : (doneBytes / totalBytes).clamp(0, 1).toDouble();

  factory TransferInfo.fromJson(Map<String, dynamic> j) => TransferInfo(
    id: j['id'] as String? ?? '',
    direction: j['direction'] as String? ?? 'send',
    peerId: j['peer_id'] as String? ?? '',
    peerName: j['peer_name'] as String? ?? '',
    status: j['status'] as String? ?? 'pending',
    totalBytes: (j['total_bytes'] as num?)?.toInt() ?? 0,
    doneBytes: (j['done_bytes'] as num?)?.toInt() ?? 0,
    speed: (j['speed'] as num?)?.toInt() ?? 0,
    files:
        (j['files'] as List?)
            ?.map((e) => TransferFileInfo.fromJson(e as Map<String, dynamic>))
            .toList() ??
        [],
    error: j['error'] as String?,
    startedAt: (j['started_at'] as num?)?.toInt() ?? 0,
    finishedAt: (j['finished_at'] as num?)?.toInt() ?? 0,
    room: j['room'] as String? ?? '',
    roomMsgId: j['room_msg_id'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'direction': direction,
    'peer_id': peerId,
    'peer_name': peerName,
    'status': status,
    'total_bytes': totalBytes,
    'done_bytes': doneBytes,
    'speed': speed,
    'files': files.map((f) => f.toJson()).toList(),
    'error': error,
    'started_at': startedAt,
    'finished_at': finishedAt,
    'room': room,
    'room_msg_id': roomMsgId,
  };
}

class TextInfo {
  final String id;
  final String direction; // send | receive
  final String peerId;
  final String peerName;
  final String status; // sent | received | error
  final String text;
  final String? error;
  final int at;
  final String room;

  TextInfo({
    required this.id,
    required this.direction,
    required this.peerId,
    required this.peerName,
    required this.status,
    required this.text,
    required this.error,
    required this.at,
    this.room = '',
  });

  bool get isSend => direction == 'send';
  bool get isError => status == 'error';

  factory TextInfo.fromJson(Map<String, dynamic> j) => TextInfo(
    id: j['id'] as String? ?? '',
    direction: j['direction'] as String? ?? 'receive',
    peerId: j['peer_id'] as String? ?? '',
    peerName: j['peer_name'] as String? ?? 'Unknown',
    status: j['status'] as String? ?? '',
    text: j['text'] as String? ?? '',
    error: j['error'] as String?,
    at: (j['at'] as num?)?.toInt() ?? 0,
    room: j['room'] as String? ?? '',
  );
}

class RoomFileInfo {
  final String name;
  final int size;
  final String path;

  RoomFileInfo({required this.name, required this.size, this.path = ''});

  Map<String, dynamic> toJson() => {'name': name, 'size': size, 'path': path};

  factory RoomFileInfo.fromJson(Map<String, dynamic> j) => RoomFileInfo(
    name: j['name'] as String? ?? '',
    size: (j['size'] as num?)?.toInt() ?? 0,
    path: j['path'] as String? ?? '',
  );
}

/// A chat-room timeline entry (text or file message), persisted locally.
class RoomMessage {
  final String id;
  final String room;
  final String kind; // text | file
  final String direction; // send | receive
  final String senderId;
  final String senderName;
  final String text;
  List<RoomFileInfo> files;
  String status;
  String? error;
  final int at;

  RoomMessage({
    required this.id,
    required this.room,
    required this.kind,
    required this.direction,
    required this.senderId,
    required this.senderName,
    this.text = '',
    List<RoomFileInfo>? files,
    this.status = '',
    this.error,
    required this.at,
  }) : files = files ?? [];

  bool get isSend => direction == 'send';

  Map<String, dynamic> toJson() => {
    'id': id,
    'room': room,
    'kind': kind,
    'direction': direction,
    'sender_id': senderId,
    'sender_name': senderName,
    'text': text,
    'files': files.map((f) => f.toJson()).toList(),
    'status': status,
    'error': error,
    'at': at,
  };

  factory RoomMessage.fromJson(Map<String, dynamic> j) => RoomMessage(
    id: j['id'] as String? ?? '',
    room: j['room'] as String? ?? '',
    kind: j['kind'] as String? ?? 'text',
    direction: j['direction'] as String? ?? 'receive',
    senderId: j['sender_id'] as String? ?? '',
    senderName: j['sender_name'] as String? ?? '',
    text: j['text'] as String? ?? '',
    files: ((j['files'] as List?) ?? [])
        .whereType<Map<String, dynamic>>()
        .map(RoomFileInfo.fromJson)
        .toList(),
    status: j['status'] as String? ?? '',
    error: j['error'] as String?,
    at: (j['at'] as num?)?.toInt() ?? 0,
  );
}

class IncomingRequest {
  final String transferId;
  final PeerInfo from;
  final List<TransferFileInfo> files;
  final int totalBytes;

  IncomingRequest({
    required this.transferId,
    required this.from,
    required this.files,
    required this.totalBytes,
  });
}

class LogEntry {
  final String level;
  final String message;
  final DateTime at;

  LogEntry(this.level, this.message) : at = DateTime.now();
}

class CoreConfig {
  final String deviceName;
  final String downloadDir;
  final int tcpPort;
  final int discoveryPort;
  final bool autoAccept;
  final int maxConnections;
  final String dataDir;
  final String platform;
  final String room;
  final String scanMode;
  final List<String> trustedDevices;
  final bool organizeBySender;
  final int maxReceiveBytes;

  CoreConfig({
    required this.deviceName,
    required this.downloadDir,
    this.tcpPort = 53319,
    this.discoveryPort = 53318,
    this.autoAccept = true,
    this.maxConnections = 8,
    required this.dataDir,
    required this.platform,
    this.room = 'shuttle',
    this.scanMode = 'medium',
    this.trustedDevices = const [],
    this.organizeBySender = false,
    this.maxReceiveBytes = 0,
  });

  Map<String, dynamic> toJson() => {
    'device_name': deviceName,
    'download_dir': downloadDir,
    'tcp_port': tcpPort,
    'discovery_port': discoveryPort,
    'auto_accept': autoAccept,
    'max_connections': maxConnections,
    'data_dir': dataDir,
    'platform': platform,
    'room': room,
    'scan_mode': scanMode,
    'trusted_devices': trustedDevices,
    'organize_by_sender': organizeBySender,
    'max_receive_bytes': maxReceiveBytes,
  };
}

const int kMaxTextBytes = 1024 * 1024;

String formatBytes(num? bytes, {int decimals = 1}) {
  final b = (bytes ?? 0).toDouble();
  if (b <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var i = 0;
  var v = b;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i == 0 ? 0 : decimals)} ${units[i]}';
}

String formatSpeed(int bytesPerSec) => '${formatBytes(bytesPerSec)}/s';

String platformLabel(String platform) {
  switch (platform.toLowerCase()) {
    case 'macos':
      return 'macOS';
    case 'ios':
      return 'iOS';
    case 'android':
      return 'Android';
    case 'windows':
      return 'Windows';
    case 'linux':
      return 'Linux';
    default:
      return platform.isEmpty ? 'Device' : platform;
  }
}
