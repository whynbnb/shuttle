import 'dart:convert';

const String pairingPayloadType = 'shuttle-pair';
const int pairingPayloadVersion = 1;

/// Parsed contents of a Shuttle pairing QR code.
class PairingPayload {
  final List<String> addresses;
  final int port;
  final String? name;
  final String? room;

  const PairingPayload({
    required this.addresses,
    required this.port,
    this.name,
    this.room,
  });
}

/// Encode local addresses into a QR pairing payload. `addresses` should be
/// IP literals without ports.
String encodePairingPayload({
  required List<String> addresses,
  required int port,
  String? name,
  String? room,
}) {
  final clean = addresses
      .map((a) => a.trim())
      .where((a) => a.isNotEmpty)
      .toSet()
      .take(16)
      .toList();
  return jsonEncode({
    't': pairingPayloadType,
    'v': pairingPayloadVersion,
    'addresses': clean,
    'port': port,
    if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
    if (room != null && room.trim().isNotEmpty) 'room': room.trim(),
  });
}

/// Format a host and port so IPv4 / bracketed IPv6 parse unambiguously in the
/// Rust `shuttle_add_peer` endpoint parser.
String addressWithPort(String address, int port) {
  final a = address.trim();
  if (a.contains(':') && !a.startsWith('[')) {
    return '[$a]:$port';
  }
  return '$a:$port';
}

/// Parse and validate a scanned pairing QR code. Returns null for unrelated
/// QR codes or malformed payloads.
PairingPayload? parsePairingPayload(String raw, {int defaultPort = 53318}) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  try {
    final decoded = jsonDecode(s);
    if (decoded is! Map) return null;
    if (decoded['t'] != pairingPayloadType) return null;
    if (decoded['v'] != pairingPayloadVersion) return null;
    final rawList = decoded['addresses'];
    if (rawList is! List) return null;
    final addresses = <String>[];
    for (final item in rawList) {
      final a = item.toString().trim();
      if (a.isEmpty || a.length > 128) continue;
      if (!addresses.contains(a)) addresses.add(a);
      if (addresses.length >= 16) break;
    }
    if (addresses.isEmpty) return null;
    final rawPort = decoded['port'];
    var port = defaultPort;
    if (rawPort is num) {
      port = rawPort.toInt();
    } else if (rawPort is String) {
      port = int.tryParse(rawPort) ?? defaultPort;
    }
    if (port <= 0 || port > 65535) return null;
    final name = decoded['name']?.toString().trim();
    final room = decoded['room']?.toString().trim();
    return PairingPayload(
      addresses: addresses,
      port: port,
      name: (name == null || name.isEmpty) ? null : name,
      room: (room == null || room.isEmpty) ? null : room,
    );
  } catch (_) {
    return null;
  }
}
