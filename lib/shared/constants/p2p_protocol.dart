import 'dart:convert';
import 'dart:typed_data';

/// Konstanta protokol P2P OrderMeja (dipakai Kasir/Host dan Pelanggan/Client).
class P2pProtocol {
  P2pProtocol._();

  /// Service ID Nearby Connections.
  static const String serviceId = 'com.ordermeja.pos.p2p';

  /// Prefix payload QR meja.
  static const String qrPrefix = 'ORDERMEJA';

  /// Prefix nama endpoint Client.
  static const String clientEndpointPrefix = 'PLG';

  /// Pemisah bagian pada QR dan nama endpoint.
  static const String separator = '|';

  /// Versi envelope JSON.
  static const int protocolVersion = 1;

  /// Warung ID bawaan.
  static const String defaultWarungId = 'WARUNG_01';

  /// Batas ukuran satu pesan BYTES (24 KB).
  static const int maxMessageBytes = 24 * 1024;

  /// Batas tunggu file pendamping (bukti bayar / QRIS).
  static const Duration fileWaitTimeout = Duration(seconds: 30);

  /// Batas ukuran foto bukti pembayaran setelah dikompres.
  static const int maxProofBytes = 300 * 1024;

  /// Jeda dasar auto-reconnect Client (2, 4, 8, ... detik).
  static const Duration reconnectBaseDelay = Duration(seconds: 2);

  /// Maksimum percobaan auto-reconnect.
  static const int maxReconnectAttempts = 5;
}

/// Nama tipe pesan.
class P2pMessageType {
  P2pMessageType._();

  static const String menuSync = 'MENU_SYNC';
  static const String newOrder = 'NEW_ORDER';
  static const String orderAck = 'ORDER_ACK';
  static const String reconnectSession = 'RECONNECT_SESSION';
  static const String statusUpdate = 'STATUS_UPDATE';

  static const Set<String> all = <String>{
    menuSync,
    newOrder,
    orderAck,
    reconnectSession,
    statusUpdate,
  };
}

/// Alasan penolakan pada ORDER_ACK.
class P2pAckReason {
  P2pAckReason._();

  static const String menuUnavailable = 'MENU_UNAVAILABLE';
  static const String menuNotFound = 'MENU_NOT_FOUND';
  static const String proofTimeout = 'PROOF_TIMEOUT';
  static const String warungMismatch = 'WARUNG_MISMATCH';
  static const String invalid = 'INVALID';
}

/// Hasil decode envelope: tipe pesan dan isinya (tanpa kunci 'v' dan 'type').
class P2pEnvelope {
  const P2pEnvelope({required this.type, required this.data});

  final String type;
  final Map<String, dynamic> data;
}

/// Encode pesan ke bytes JSON UTF-8: {'v':1,'type':'...', ...payload}.
///
/// Melempar [ArgumentError] jika tipe tidak dikenal, payload memakai kunci
/// 'v'/'type', atau ukuran melebihi [P2pProtocol.maxMessageBytes].
Uint8List encodeEnvelope(
  String type, [
  Map<String, dynamic> payload = const <String, dynamic>{},
]) {
  if (!P2pMessageType.all.contains(type)) {
    throw ArgumentError.value(type, 'type', 'Tipe pesan P2P tidak dikenal.');
  }
  if (payload.containsKey('v') || payload.containsKey('type')) {
    throw ArgumentError.value(
      payload.keys.toList(),
      'payload',
      "Kunci 'v' dan 'type' dicadangkan untuk envelope.",
    );
  }
  final Map<String, dynamic> map = <String, dynamic>{
    'v': P2pProtocol.protocolVersion,
    'type': type,
    ...payload,
  };
  final Uint8List bytes = Uint8List.fromList(utf8.encode(jsonEncode(map)));
  if (bytes.length > P2pProtocol.maxMessageBytes) {
    throw ArgumentError.value(
      bytes.length,
      'payload',
      'Ukuran pesan melebihi ${P2pProtocol.maxMessageBytes} byte.',
    );
  }
  return bytes;
}

/// Decode bytes menjadi [P2pEnvelope]. Mengembalikan null (tidak pernah
/// melempar) jika bukan JSON UTF-8 valid, versi bukan 1, atau tipe tidak dikenal.
P2pEnvelope? decodeEnvelope(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > P2pProtocol.maxMessageBytes) {
    return null;
  }
  try {
    final Object? decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    final Object? version = decoded['v'];
    final Object? type = decoded['type'];
    if (version is! int || version != P2pProtocol.protocolVersion) {
      return null;
    }
    if (type is! String || !P2pMessageType.all.contains(type)) {
      return null;
    }
    final Map<String, dynamic> data = Map<String, dynamic>.of(decoded)
      ..remove('v')
      ..remove('type');
    return P2pEnvelope(type: type, data: data);
  } catch (_) {
    return null;
  }
}

bool _isValidField(String value) => value.isNotEmpty && value == value.trim();

/// Payload QR meja: `ORDERMEJA|<WARUNG_ID>|<TABLE_NUMBER>`.
class TableQrPayload {
  const TableQrPayload({required this.warungId, required this.tableNumber});

  final String warungId;
  final String tableNumber;

  /// Parser ketat: tepat 3 bagian, prefix cocok, bagian tidak kosong dan tanpa
  /// spasi di tepi. Selain itu mengembalikan null.
  static TableQrPayload? parse(String? raw) {
    if (raw == null) {
      return null;
    }
    final List<String> parts = raw.split(P2pProtocol.separator);
    if (parts.length != 3 || parts[0] != P2pProtocol.qrPrefix) {
      return null;
    }
    if (!_isValidField(parts[1]) || !_isValidField(parts[2])) {
      return null;
    }
    return TableQrPayload(warungId: parts[1], tableNumber: parts[2]);
  }

  /// Menghasilkan string QR. Melempar [ArgumentError] bila field tidak valid.
  String encode() {
    for (final String field in <String>[warungId, tableNumber]) {
      if (!_isValidField(field) || field.contains(P2pProtocol.separator)) {
        throw ArgumentError.value(field, 'field', 'Isi QR meja tidak valid.');
      }
    }
    return <String>[P2pProtocol.qrPrefix, warungId, tableNumber]
        .join(P2pProtocol.separator);
  }
}

/// Nama endpoint Client: `PLG|<WARUNG_ID>|<TABLE>|<id acak pendek>`.
class ClientEndpointName {
  const ClientEndpointName({
    required this.warungId,
    required this.tableNumber,
    required this.shortId,
  });

  final String warungId;
  final String tableNumber;
  final String shortId;

  /// Mengembalikan null bila format tidak tepat 4 bagian berprefix 'PLG'.
  static ClientEndpointName? parse(String? raw) {
    if (raw == null) {
      return null;
    }
    final List<String> parts = raw.split(P2pProtocol.separator);
    if (parts.length != 4 || parts[0] != P2pProtocol.clientEndpointPrefix) {
      return null;
    }
    if (!parts.skip(1).every(_isValidField)) {
      return null;
    }
    return ClientEndpointName(
      warungId: parts[1],
      tableNumber: parts[2],
      shortId: parts[3],
    );
  }

  String encode() {
    final List<String> fields = <String>[warungId, tableNumber, shortId];
    for (final String field in fields) {
      if (!_isValidField(field) || field.contains(P2pProtocol.separator)) {
        throw ArgumentError.value(field, 'field', 'Nama endpoint tidak valid.');
      }
    }
    return <String>[P2pProtocol.clientEndpointPrefix, ...fields]
        .join(P2pProtocol.separator);
  }
}
