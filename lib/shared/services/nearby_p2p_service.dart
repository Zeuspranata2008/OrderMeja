import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:nearby_connections/nearby_connections.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../constants/p2p_protocol.dart';
import '../models/menu_model.dart';
import '../models/order_model.dart';
import 'menu_sync_codec.dart';
import 'nearby_transport.dart';
import 'pending_file_queue.dart';

/// Peran perangkat pada sesi P2P.
enum P2pRole { none, host, client }

/// Status koneksi sisi Client.
enum P2pClientState {
  idle,
  searching,
  connecting,
  connected,
  reconnecting,
  failed,
}

/// Jenis perubahan koneksi.
enum P2pConnectionStatus { connected, disconnected, rejected }

/// Event perubahan koneksi (Host: per Client; Client: ke Kasir).
class P2pConnectionEvent {
  const P2pConnectionEvent({
    required this.endpointId,
    required this.status,
    this.endpointName,
    this.tableNumber,
    this.reason,
  });

  final String endpointId;
  final P2pConnectionStatus status;
  final String? endpointName;

  /// Hanya di Host: nomor meja yang dibaca dari nama endpoint Client.
  final String? tableNumber;

  /// Alasan penolakan (mis. `P2pAckReason.warungMismatch`).
  final String? reason;
}

/// Pesan P2P yang sudah di-decode. Untuk MENU_SYNC, [data] adalah hasil
/// gabungan semua part (parse dengan `MenuSyncData.fromJson`).
class P2pIncomingMessage {
  const P2pIncomingMessage({
    required this.endpointId,
    required this.type,
    required this.data,
    this.filePath,
  });

  final String endpointId;
  final String type;
  final Map<String, dynamic> data;

  /// Path file pendamping yang sudah selesai (bukti bayar / QRIS), bila ada.
  /// Kepemilikan file berpindah ke penerima pesan.
  final String? filePath;
}

/// Notifikasi bahwa sebuah file sudah selesai diterima dan disimpan.
class P2pFileReceived {
  const P2pFileReceived({
    required this.endpointId,
    required this.payloadId,
    required this.path,
  });

  final String endpointId;
  final int payloadId;
  final String path;
}

class _PendingMessage {
  const _PendingMessage(this.endpointId, this.envelope);

  final String endpointId;
  final P2pEnvelope envelope;
}

class _ConnectAttempt {
  final Completer<bool> completer = Completer<bool>();
  String? requestedEndpointId;
  Timer? timer;
}

/// Engine P2P_STAR yang dipakai Host (Kasir) dan Client (Pelanggan).
class NearbyP2PService {
  NearbyP2PService({
    NearbyTransport? transport,
    Future<Directory> Function()? documentsDirectory,
    this.pendingFileTimeout = P2pProtocol.fileWaitTimeout,
    this.orphanFileTtl = const Duration(minutes: 5),
    this.discoveryTimeout = const Duration(seconds: 15),
    this.reconnectBaseDelay = P2pProtocol.reconnectBaseDelay,
    this.maxReconnectAttempts = P2pProtocol.maxReconnectAttempts,
    Random? random,
  })  : _transport = transport ?? const PluginNearbyTransport(),
        _documentsDirectory =
            documentsDirectory ?? getApplicationDocumentsDirectory,
        _random = random ?? Random.secure();

  /// Subfolder di dalam documents directory untuk file yang diterima.
  static const String incomingFolderName = 'p2p_files';

  /// Batas atas jeda backoff.
  static const Duration maxBackoffDelay = Duration(seconds: 30);

  final NearbyTransport _transport;
  final Future<Directory> Function() _documentsDirectory;
  final Random _random;

  /// Batas tunggu file pendamping sebelum pesan ditolak/dilepas.
  final Duration pendingFileTimeout;

  /// Umur maksimum file yang sudah selesai tetapi tidak pernah dirujuk pesan.
  final Duration orphanFileTtl;

  /// Batas waktu mencari Kasir dalam satu percobaan koneksi.
  final Duration discoveryTimeout;
  final Duration reconnectBaseDelay;
  final int maxReconnectAttempts;

  // ---- Transfer file (persis spec) ----
  final Map<int, String> _incomingFileUris = <int, String>{};
  final Map<int, String> _completedFilePaths = <int, String>{};

  /// Pemilik (endpointId) setiap file, agar satu Client tidak bisa merujuk
  /// file milik Client lain.
  final Map<int, String> _fileOwners = <int, String>{};
  final Map<int, Timer> _orphanTimers = <int, Timer>{};
  late final PendingFileQueue<_PendingMessage> _pending =
      PendingFileQueue<_PendingMessage>(
    timeout: pendingFileTimeout,
    onExpired: _onPendingExpired,
  );
  final MenuSyncAssembler _assembler = MenuSyncAssembler();

  // ---- Stream ----
  final StreamController<P2pConnectionEvent> _connectionController =
      StreamController<P2pConnectionEvent>.broadcast();
  final StreamController<P2pIncomingMessage> _messageController =
      StreamController<P2pIncomingMessage>.broadcast();
  final StreamController<P2pFileReceived> _fileController =
      StreamController<P2pFileReceived>.broadcast();
  final StreamController<String> _errorController =
      StreamController<String>.broadcast();
  final StreamController<P2pClientState> _clientStateController =
      StreamController<P2pClientState>.broadcast();

  // ---- Keadaan umum ----
  P2pRole _role = P2pRole.none;
  bool _disposed = false;

  // ---- Keadaan Host ----
  String? _hostWarungId;
  bool _advertising = false;
  final Map<String, ClientEndpointName> _acceptedClients =
      <String, ClientEndpointName>{};
  final Map<String, ClientEndpointName> _connectedClients =
      <String, ClientEndpointName>{};

  // ---- Keadaan Client ----
  P2pClientState _clientState = P2pClientState.idle;
  String? _targetWarungId;
  String? _clientNick;
  String? _hostEndpointId;
  bool _userDisconnected = false;
  int _sessionToken = 0;
  _ConnectAttempt? _attempt;

  // ===========================================================================
  // Akses publik
  // ===========================================================================

  /// Koneksi berubah (Host: Client masuk/keluar/ditolak; Client: ke Kasir).
  Stream<P2pConnectionEvent> get connectionEvents =>
      _connectionController.stream;

  /// Pesan yang sudah valid envelope-nya, sudah disaring per peran, MENU_SYNC
  /// sudah digabung, dan file pendampingnya (jika ada) sudah selesai.
  Stream<P2pIncomingMessage> get messages => _messageController.stream;

  /// File selesai diterima dan sudah dipindah ke documents directory.
  Stream<P2pFileReceived> get fileEvents => _fileController.stream;

  /// Pesan error Bahasa Indonesia yang aman ditampilkan ke pengguna.
  Stream<String> get errors => _errorController.stream;

  /// Perubahan status koneksi Client.
  Stream<P2pClientState> get clientStates => _clientStateController.stream;

  P2pRole get role => _role;
  P2pClientState get clientState => _clientState;
  bool get isAdvertising => _advertising;
  String? get hostEndpointId => _hostEndpointId;

  /// Host: Client yang terhubung (endpointId -> info dari nama endpoint).
  Map<String, ClientEndpointName> get connectedClients =>
      Map<String, ClientEndpointName>.unmodifiable(_connectedClients);

  /// Endpoint yang sedang terhubung (Host: semua Client; Client: Kasir).
  List<String> get connectedEndpointIds {
    if (_role == P2pRole.host) {
      return List<String>.unmodifiable(_connectedClients.keys);
    }
    final String? host = _hostEndpointId;
    return host == null ? const <String>[] : <String>[host];
  }

  /// Jeda backoff sebelum percobaan ke-[attempt] berikutnya: 2, 4, 8, 16, 30 dst.
  static Duration backoffDelay(
    int attempt, {
    Duration base = P2pProtocol.reconnectBaseDelay,
    Duration max = maxBackoffDelay,
  }) {
    final int exponent = attempt < 1 ? 0 : min(attempt - 1, 10);
    final Duration delay = base * (1 << exponent);
    return delay > max ? max : delay;
  }

  // ===========================================================================
  // HOST
  // ===========================================================================

  /// Host: mulai beriklan dengan nama = [warungId]. Mengembalikan true bila sukses.
  Future<bool> startAdvertising(String warungId) async {
    if (_disposed) {
      return false;
    }
    if (_role == P2pRole.client) {
      _reportError('Perangkat ini sedang berperan sebagai Pelanggan.');
      return false;
    }
    if (warungId.isEmpty || warungId.contains(P2pProtocol.separator)) {
      _reportError('ID warung tidak valid.');
      return false;
    }
    _role = P2pRole.host;
    _hostWarungId = warungId;
    final bool? ok = await _guard<bool>(
      () => _transport.startAdvertising(
        warungId,
        Strategy.P2P_STAR,
        onConnectionInitiated: _onHostConnectionInitiated,
        onConnectionResult: _onHostConnectionResult,
        onDisconnected: _onDisconnected,
        serviceId: P2pProtocol.serviceId,
      ),
      'Gagal membuka warung. Pastikan Bluetooth, Wi-Fi, dan izin sudah aktif.',
    );
    _advertising = ok ?? false;
    if (ok == false) {
      _reportError(
        'Sistem menolak membuka warung. Periksa Bluetooth, Wi-Fi, dan izin.',
      );
    }
    return _advertising;
  }

  /// Host: berhenti beriklan. Koneksi yang sudah ada tidak diputus.
  Future<void> stopAdvertising() async {
    await _guard<void>(
      _transport.stopAdvertising,
      'Gagal menutup siaran warung.',
    );
    _advertising = false;
  }

  /// Host: berhenti beriklan dan putuskan semua Client.
  Future<void> stopHost() async {
    await stopAdvertising();
    await _guard<void>(
      _transport.stopAllEndpoints,
      'Gagal memutus koneksi pelanggan.',
    );
    for (final String endpointId in <String>[
      ..._connectedClients.keys,
      ..._acceptedClients.keys,
    ]) {
      _cleanupEndpoint(endpointId);
    }
    _connectedClients.clear();
    _acceptedClients.clear();
    _hostWarungId = null;
    _role = P2pRole.none;
  }

  /// Host: putuskan satu Client.
  Future<void> disconnectEndpoint(String endpointId) async {
    await _guard<void>(
      () => _transport.disconnectFromEndpoint(endpointId),
      'Gagal memutus koneksi perangkat.',
    );
  }

  void _onHostConnectionInitiated(String endpointId, ConnectionInfo info) {
    unawaited(_handleHostConnectionInitiated(endpointId, info));
  }

  Future<void> _handleHostConnectionInitiated(
    String endpointId,
    ConnectionInfo info,
  ) async {
    final String? warungId = _hostWarungId;
    final ClientEndpointName? client = ClientEndpointName.parse(
      info.endpointName,
    );
    if (warungId == null || client == null || client.warungId != warungId) {
      await _guard<bool>(
        () => _transport.rejectConnection(endpointId),
        'Gagal menolak koneksi.',
      );
      _emitConnection(
        P2pConnectionEvent(
          endpointId: endpointId,
          status: P2pConnectionStatus.rejected,
          endpointName: info.endpointName,
          reason: client == null
              ? P2pAckReason.invalid
              : P2pAckReason.warungMismatch,
        ),
      );
      return;
    }
    _acceptedClients[endpointId] = client;
    final bool? accepted = await _guard<bool>(
      () => _transport.acceptConnection(
        endpointId,
        onPayLoadRecieved: _onPayloadReceived,
        onPayloadTransferUpdate: _onPayloadTransferUpdate,
      ),
      'Gagal menerima koneksi pelanggan.',
    );
    if (accepted != true) {
      _acceptedClients.remove(endpointId);
    }
  }

  void _onHostConnectionResult(String endpointId, Status status) {
    final ClientEndpointName? client = _acceptedClients.remove(endpointId);
    if (client == null) {
      return;
    }
    if (status == Status.CONNECTED) {
      _connectedClients[endpointId] = client;
      _emitConnection(
        P2pConnectionEvent(
          endpointId: endpointId,
          status: P2pConnectionStatus.connected,
          endpointName: client.encode(),
          tableNumber: client.tableNumber,
        ),
      );
    } else {
      _emitConnection(
        P2pConnectionEvent(
          endpointId: endpointId,
          status: P2pConnectionStatus.rejected,
          endpointName: client.encode(),
          tableNumber: client.tableNumber,
        ),
      );
    }
  }

  // ===========================================================================
  // CLIENT
  // ===========================================================================

  /// Client: satu percobaan koneksi ke Kasir ber-nama [warungId].
  Future<bool> connect({
    required String warungId,
    required String tableNumber,
  }) async {
    if (!await _beginClientSession(warungId, tableNumber)) {
      return false;
    }
    final int token = _sessionToken;
    final bool ok = await _attemptConnect(P2pClientState.searching);
    if (!ok && token == _sessionToken) {
      _setClientState(P2pClientState.failed);
    }
    return ok;
  }

  /// Client: koneksi dengan backoff (maks [maxReconnectAttempts] percobaan).
  Future<bool> connectWithRetry({
    required String warungId,
    required String tableNumber,
  }) async {
    if (!await _beginClientSession(warungId, tableNumber)) {
      return false;
    }
    return _retryLoop(_sessionToken, P2pClientState.searching);
  }

  /// Client: putus dari Kasir dan hentikan semua percobaan koneksi ulang.
  Future<void> disconnectClient() async {
    _sessionToken++;
    _userDisconnected = true;
    final _ConnectAttempt? attempt = _attempt;
    if (attempt != null) {
      _finishAttempt(attempt, false);
    }
    final String? host = _hostEndpointId;
    _hostEndpointId = null;
    if (host != null) {
      _cleanupEndpoint(host);
    }
    await _guard<void>(
      _transport.stopDiscovery,
      'Gagal menghentikan pencarian Kasir.',
    );
    if (host != null) {
      await _guard<void>(
        () => _transport.disconnectFromEndpoint(host),
        'Gagal memutus koneksi ke Kasir.',
      );
      _emitConnection(
        P2pConnectionEvent(
          endpointId: host,
          status: P2pConnectionStatus.disconnected,
          endpointName: _targetWarungId,
        ),
      );
    }
    _setClientState(P2pClientState.idle);
  }

  Future<bool> _beginClientSession(String warungId, String tableNumber) async {
    if (_disposed) {
      return false;
    }
    if (_role == P2pRole.host) {
      _reportError('Perangkat ini sedang berperan sebagai Kasir.');
      return false;
    }
    final String nick;
    try {
      nick = ClientEndpointName(
        warungId: warungId,
        tableNumber: tableNumber,
        shortId: _newShortId(),
      ).encode();
    } on ArgumentError {
      _reportError('Data QR meja tidak valid.');
      return false;
    }
    // Batalkan sesi/percobaan sebelumnya.
    _sessionToken++;
    final _ConnectAttempt? previous = _attempt;
    if (previous != null) {
      _finishAttempt(previous, false);
    }
    final String? oldHost = _hostEndpointId;
    if (oldHost != null) {
      _hostEndpointId = null;
      _cleanupEndpoint(oldHost);
      await _guard<void>(
        () => _transport.disconnectFromEndpoint(oldHost),
        'Gagal memutus koneksi lama.',
      );
    }
    _role = P2pRole.client;
    _userDisconnected = false;
    _targetWarungId = warungId;
    _clientNick = nick;
    return true;
  }

  Future<bool> _retryLoop(int token, P2pClientState phase) async {
    for (int attempt = 1; attempt <= maxReconnectAttempts; attempt++) {
      if (token != _sessionToken) {
        return false;
      }
      final bool ok = await _attemptConnect(phase);
      if (token != _sessionToken) {
        return false;
      }
      if (ok) {
        return true;
      }
      if (attempt < maxReconnectAttempts) {
        await Future<void>.delayed(
          backoffDelay(attempt, base: reconnectBaseDelay),
        );
      }
    }
    if (token == _sessionToken) {
      _setClientState(P2pClientState.failed);
      _reportError(
        'Tidak dapat terhubung ke Kasir setelah $maxReconnectAttempts '
        'percobaan. Dekatkan perangkat ke Kasir lalu coba lagi.',
      );
    }
    return false;
  }

  Future<bool> _attemptConnect(P2pClientState phase) async {
    final String? nick = _clientNick;
    if (nick == null) {
      return false;
    }
    final _ConnectAttempt attempt = _ConnectAttempt();
    _attempt = attempt;
    _setClientState(phase);
    attempt.timer = Timer(discoveryTimeout, () {
      _finishAttempt(
        attempt,
        false,
        'Kasir tidak ditemukan. Pastikan Kasir sudah membuka warung dan '
        'perangkat berada di dekatnya.',
      );
    });
    final bool? started = await _guard<bool>(
      () => _transport.startDiscovery(
        nick,
        Strategy.P2P_STAR,
        onEndpointFound: _onEndpointFound,
        onEndpointLost: _onEndpointLost,
        serviceId: P2pProtocol.serviceId,
      ),
      'Gagal mencari Kasir. Periksa Bluetooth, Wi-Fi, dan izin.',
    );
    if (started != true) {
      _finishAttempt(
        attempt,
        false,
        started == false
            ? 'Pencarian Kasir tidak dapat dimulai. Periksa Bluetooth, Wi-Fi, '
                'dan izin.'
            : null,
      );
    }
    final bool ok = await attempt.completer.future;
    attempt.timer?.cancel();
    await _guard<void>(
      _transport.stopDiscovery,
      'Gagal menghentikan pencarian Kasir.',
    );
    if (identical(_attempt, attempt)) {
      _attempt = null;
    }
    return ok;
  }

  void _finishAttempt(_ConnectAttempt attempt, bool success, [String? message]) {
    if (attempt.completer.isCompleted) {
      return;
    }
    attempt.timer?.cancel();
    if (!success) {
      if (message != null) {
        _reportError(message);
      }
      final String? requested = attempt.requestedEndpointId;
      if (requested != null && requested != _hostEndpointId) {
        unawaited(
          _guard<void>(
            () => _transport.disconnectFromEndpoint(requested),
            'Gagal membatalkan permintaan koneksi.',
          ),
        );
      }
    }
    attempt.completer.complete(success);
  }

  void _onEndpointFound(
    String endpointId,
    String endpointName,
    String serviceId,
  ) {
    final _ConnectAttempt? attempt = _attempt;
    final String? target = _targetWarungId;
    if (attempt == null ||
        attempt.completer.isCompleted ||
        attempt.requestedEndpointId != null ||
        target == null) {
      return;
    }
    // Hanya konek ke endpoint bernama sama dengan warung_id dari QR.
    if (serviceId != P2pProtocol.serviceId || endpointName != target) {
      return;
    }
    attempt.requestedEndpointId = endpointId;
    _setClientState(
      _clientState == P2pClientState.reconnecting
          ? P2pClientState.reconnecting
          : P2pClientState.connecting,
    );
    unawaited(_requestConnection(attempt, endpointId));
  }

  void _onEndpointLost(String? endpointId) {
    final _ConnectAttempt? attempt = _attempt;
    if (attempt != null &&
        endpointId != null &&
        endpointId == attempt.requestedEndpointId &&
        endpointId != _hostEndpointId &&
        !attempt.completer.isCompleted) {
      // Kasir menghilang sebelum koneksi jadi; biarkan timeout/percobaan ulang.
      attempt.requestedEndpointId = null;
    }
  }

  Future<void> _requestConnection(
    _ConnectAttempt attempt,
    String endpointId,
  ) async {
    final String? nick = _clientNick;
    if (nick == null) {
      _finishAttempt(attempt, false);
      return;
    }
    final bool? ok = await _guard<bool>(
      () => _transport.requestConnection(
        nick,
        endpointId,
        onConnectionInitiated: _onClientConnectionInitiated,
        onConnectionResult: _onClientConnectionResult,
        onDisconnected: _onDisconnected,
      ),
      'Gagal meminta koneksi ke Kasir.',
    );
    if (ok != true) {
      _finishAttempt(
        attempt,
        false,
        ok == false ? 'Permintaan koneksi ke Kasir ditolak oleh sistem.' : null,
      );
    }
  }

  void _onClientConnectionInitiated(String endpointId, ConnectionInfo info) {
    unawaited(_handleClientConnectionInitiated(endpointId, info));
  }

  Future<void> _handleClientConnectionInitiated(
    String endpointId,
    ConnectionInfo info,
  ) async {
    final _ConnectAttempt? attempt = _attempt;
    if (info.endpointName != _targetWarungId) {
      await _guard<bool>(
        () => _transport.rejectConnection(endpointId),
        'Gagal menolak koneksi.',
      );
      if (attempt != null) {
        _finishAttempt(
          attempt,
          false,
          'Perangkat yang merespons bukan Kasir untuk warung ini.',
        );
      }
      return;
    }
    final bool? accepted = await _guard<bool>(
      () => _transport.acceptConnection(
        endpointId,
        onPayLoadRecieved: _onPayloadReceived,
        onPayloadTransferUpdate: _onPayloadTransferUpdate,
      ),
      'Gagal menerima koneksi dari Kasir.',
    );
    if (accepted != true && attempt != null) {
      _finishAttempt(attempt, false);
    }
  }

  void _onClientConnectionResult(String endpointId, Status status) {
    final _ConnectAttempt? attempt = _attempt;
    if (status == Status.CONNECTED) {
      _hostEndpointId = endpointId;
      _setClientState(P2pClientState.connected);
      _emitConnection(
        P2pConnectionEvent(
          endpointId: endpointId,
          status: P2pConnectionStatus.connected,
          endpointName: _targetWarungId,
        ),
      );
      if (attempt != null) {
        _finishAttempt(attempt, true);
      }
    } else {
      _emitConnection(
        P2pConnectionEvent(
          endpointId: endpointId,
          status: P2pConnectionStatus.rejected,
          endpointName: _targetWarungId,
        ),
      );
      if (attempt != null) {
        _finishAttempt(attempt, false, 'Kasir menolak atau gagal menyambung.');
      }
    }
  }

  // ===========================================================================
  // Disconnect (dipakai bersama Host dan Client)
  // ===========================================================================

  void _onDisconnected(String endpointId) {
    if (_role == P2pRole.host) {
      final ClientEndpointName? client = _connectedClients.remove(endpointId) ??
          _acceptedClients.remove(endpointId);
      _cleanupEndpoint(endpointId);
      if (client != null) {
        _emitConnection(
          P2pConnectionEvent(
            endpointId: endpointId,
            status: P2pConnectionStatus.disconnected,
            endpointName: client.encode(),
            tableNumber: client.tableNumber,
          ),
        );
      }
      return;
    }
    if (_role == P2pRole.client && endpointId == _hostEndpointId) {
      _hostEndpointId = null;
      _cleanupEndpoint(endpointId);
      _emitConnection(
        P2pConnectionEvent(
          endpointId: endpointId,
          status: P2pConnectionStatus.disconnected,
          endpointName: _targetWarungId,
        ),
      );
      if (_userDisconnected || _disposed) {
        _setClientState(P2pClientState.idle);
      } else {
        // Terputus tak terduga: auto-reconnect dengan backoff.
        unawaited(_retryLoop(_sessionToken, P2pClientState.reconnecting));
      }
    }
  }

  /// Bersihkan keadaan milik satu endpoint: rakitan MENU_SYNC, pesan yang
  /// menunggu file, dan file yang belum selesai diterima.
  void _cleanupEndpoint(String endpointId) {
    _assembler.clearEndpoint(endpointId);
    _pending.discardWhere(
      (_PendingMessage message) => message.endpointId == endpointId,
    );
    final List<int> unfinished = <int>[
      for (final MapEntry<int, String> entry in _fileOwners.entries)
        if (entry.value == endpointId && _incomingFileUris.containsKey(entry.key))
          entry.key,
    ];
    for (final int id in unfinished) {
      _incomingFileUris.remove(id);
      _fileOwners.remove(id);
    }
  }

  // ===========================================================================
  // Kirim
  // ===========================================================================

  /// Kirim pesan ber-envelope ke satu endpoint. Mengembalikan false bila gagal.
  Future<bool> sendMessage(
    String endpointId,
    String type, [
    Map<String, dynamic> payload = const <String, dynamic>{},
  ]) async {
    final Uint8List bytes;
    try {
      bytes = encodeEnvelope(type, payload);
    } on ArgumentError catch (e) {
      _reportError('Pesan tidak dapat dikirim: ${e.message}', e);
      return false;
    }
    return _sendBytes(endpointId, bytes);
  }

  /// Client: kirim pesan ke Kasir.
  Future<bool> sendToHost(
    String type, [
    Map<String, dynamic> payload = const <String, dynamic>{},
  ]) async {
    final String? host = _hostEndpointId;
    if (host == null) {
      _reportError('Belum terhubung ke Kasir.');
      return false;
    }
    return sendMessage(host, type, payload);
  }

  Future<bool> _sendBytes(String endpointId, Uint8List bytes) async {
    final bool? ok = await _guard<bool>(() async {
      await _transport.sendBytesPayload(endpointId, bytes);
      return true;
    }, 'Gagal mengirim pesan ke perangkat lain.');
    return ok ?? false;
  }

  /// Kirim file lewat `sendFilePayload`. Mengembalikan payload id, atau null
  /// bila file tidak ada / gagal. Id ini yang dirujuk pesan JSON pendamping
  /// (`proofFilePayloadId` atau `qrisFilePayloadId`).
  Future<int?> sendFile(String endpointId, String filePath) async {
    try {
      if (!await File(filePath).exists()) {
        _reportError('File yang akan dikirim tidak ditemukan.');
        return null;
      }
      return await _transport.sendFilePayload(endpointId, filePath);
    } catch (e, st) {
      _reportError('Gagal mengirim file ke perangkat lain.', e, st);
      return null;
    }
  }

  /// Host: kirim MENU_SYNC ke satu Client. Bila [qrisFilePath] ada, file
  /// dikirim LEBIH DULU, lalu id-nya disertakan sebagai `qrisFilePayloadId`.
  Future<bool> sendMenuSync(
    String endpointId, {
    required int menuVersion,
    required String warungName,
    required List<MenuModel> menus,
    String? qrisFilePath,
  }) async {
    int? qrisId;
    if (qrisFilePath != null && qrisFilePath.isNotEmpty) {
      qrisId = await sendFile(endpointId, qrisFilePath);
    }
    final List<Uint8List> parts;
    try {
      parts = MenuSyncCodec.encodeParts(
        menuVersion: menuVersion,
        warungName: warungName,
        menus: menus,
        qrisFilePayloadId: qrisId,
      );
    } on ArgumentError catch (e) {
      _reportError('Menu tidak dapat disinkronkan: ${e.message}', e);
      return false;
    }
    for (final Uint8List bytes in parts) {
      if (!await _sendBytes(endpointId, bytes)) {
        return false;
      }
    }
    return true;
  }

  /// Host: broadcast MENU_SYNC ke semua Client. Mengembalikan jumlah yang berhasil.
  Future<int> broadcastMenuSync({
    required int menuVersion,
    required String warungName,
    required List<MenuModel> menus,
    String? qrisFilePath,
  }) async {
    int success = 0;
    for (final String endpointId in List<String>.of(_connectedClients.keys)) {
      final bool ok = await sendMenuSync(
        endpointId,
        menuVersion: menuVersion,
        warungName: warungName,
        menus: menus,
        qrisFilePath: qrisFilePath,
      );
      if (ok) {
        success++;
      }
    }
    return success;
  }

  // ===========================================================================
  // Terima
  // ===========================================================================

  // Callback ini didaftarkan lewat acceptConnection. Plugin hanya menyimpan
  // SATU set callback payload (singleton), jadi harus berupa method service
  // yang sama untuk semua endpoint, bukan closure per koneksi.
  void _onPayloadReceived(String endpointId, Payload payload) {
    try {
      switch (payload.type) {
        case PayloadType.BYTES:
          _handleBytes(endpointId, payload.bytes);
          break;
        case PayloadType.FILE:
          _handleFileStart(endpointId, payload);
          break;
        case PayloadType.NONE:
        case PayloadType.STREAM:
          break;
      }
    } catch (e, st) {
      _reportError('Gagal memproses data dari perangkat lain.', e, st);
    }
  }

  bool _isKnownEndpoint(String endpointId) {
    if (_role == P2pRole.host) {
      return _connectedClients.containsKey(endpointId) ||
          _acceptedClients.containsKey(endpointId);
    }
    if (_role == P2pRole.client) {
      return endpointId == _hostEndpointId ||
          endpointId == _attempt?.requestedEndpointId;
    }
    return false;
  }

  bool _isAllowedIncoming(String type) {
    switch (_role) {
      case P2pRole.host:
        return type == P2pMessageType.newOrder ||
            type == P2pMessageType.reconnectSession;
      case P2pRole.client:
        return type == P2pMessageType.menuSync ||
            type == P2pMessageType.orderAck ||
            type == P2pMessageType.statusUpdate;
      case P2pRole.none:
        return false;
    }
  }

  void _handleBytes(String endpointId, Uint8List? bytes) {
    if (!_isKnownEndpoint(endpointId)) {
      developer.log('Pesan dari endpoint tak dikenal diabaikan.', name: _logName);
      return;
    }
    final P2pEnvelope? envelope = decodeEnvelope(bytes ?? Uint8List(0));
    if (envelope == null) {
      _reportError('Menerima pesan yang tidak dapat dibaca dari perangkat lain.');
      return;
    }
    if (!_isAllowedIncoming(envelope.type)) {
      _reportError('Pesan ${envelope.type} tidak diharapkan dan diabaikan.');
      return;
    }

    if (envelope.type == P2pMessageType.menuSync) {
      final MenuSyncData? complete;
      try {
        complete = _assembler.addPart(endpointId, envelope.data);
      } on FormatException catch (e) {
        _reportError('Bagian menu dari Kasir tidak valid: ${e.message}', e);
        return;
      }
      if (complete == null) {
        return; // part belum lengkap
      }
      _dispatch(
        endpointId,
        P2pEnvelope(type: P2pMessageType.menuSync, data: complete.toJson()),
        complete.qrisFilePayloadId,
      );
      return;
    }
    _dispatch(endpointId, envelope, _fileIdOf(envelope));
  }

  /// Payload id file yang dirujuk pesan (hanya bila bertipe int).
  int? _fileIdOf(P2pEnvelope envelope) {
    if (envelope.type != P2pMessageType.newOrder) {
      return null;
    }
    final Object? id = envelope.data['proofFilePayloadId'];
    return id is int ? id : null;
  }

  /// Teruskan pesan; bila merujuk file yang belum selesai, antrekan dulu.
  void _dispatch(String endpointId, P2pEnvelope envelope, int? fileId) {
    if (fileId == null) {
      _emitMessage(endpointId, envelope, null);
      return;
    }
    final String? owner = _fileOwners[fileId];
    if (owner != null && owner != endpointId) {
      // File milik endpoint lain: tolak seperti kedaluwarsa.
      _onPendingExpired(fileId, _PendingMessage(endpointId, envelope));
      return;
    }
    final String? path = _claimCompletedFile(fileId, endpointId);
    if (path != null) {
      _emitMessage(endpointId, envelope, path); // file datang SEBELUM JSON
      return;
    }
    // File belum selesai (atau belum mulai): antrekan, timeout 30 detik.
    _pending.add(fileId, _PendingMessage(endpointId, envelope));
  }

  /// Ambil file selesai milik [endpointId]; kepemilikan pindah ke pemanggil.
  String? _claimCompletedFile(int fileId, String endpointId) {
    final String? path = _completedFilePaths[fileId];
    if (path == null || _fileOwners[fileId] != endpointId) {
      return null;
    }
    _completedFilePaths.remove(fileId);
    _fileOwners.remove(fileId);
    _orphanTimers.remove(fileId)?.cancel();
    return path;
  }

  void _handleFileStart(String endpointId, Payload payload) {
    if (!_isKnownEndpoint(endpointId)) {
      return;
    }
    final String? uri = payload.uri;
    if (uri == null || uri.isEmpty) {
      _reportError('File dari perangkat lain tidak memiliki lokasi yang valid.');
      return;
    }
    _incomingFileUris[payload.id] = uri;
    _fileOwners[payload.id] = endpointId;
  }

  void _onPayloadTransferUpdate(
    String endpointId,
    PayloadTransferUpdate update,
  ) {
    final int id = update.id;
    if (!_incomingFileUris.containsKey(id)) {
      return; // bukan file masuk (mis. BYTES atau file yang kita kirim)
    }
    switch (update.status) {
      case PayloadStatus.SUCCESS:
        unawaited(_finalizeIncomingFile(id, endpointId));
        break;
      case PayloadStatus.FAILURE:
      case PayloadStatus.CANCELED:
        _incomingFileUris.remove(id);
        _fileOwners.remove(id);
        _reportError('Penerimaan file dari perangkat lain gagal atau dibatalkan.');
        _pending.expire(id);
        break;
      case PayloadStatus.NONE:
      case PayloadStatus.IN_PROGRESS:
        break;
    }
  }

  Future<void> _finalizeIncomingFile(int id, String endpointId) async {
    final String? uri = _incomingFileUris.remove(id);
    if (uri == null) {
      return;
    }
    String? destPath;
    try {
      final Directory documents = await _documentsDirectory();
      final Directory folder = Directory(
        p.join(documents.path, incomingFolderName),
      );
      await folder.create(recursive: true);
      destPath = p.join(folder.path, 'p2p_$id');
      final bool copied = await _transport.copyFileAndDeleteOriginal(
        uri,
        destPath,
      );
      if (!copied) {
        throw FileSystemException('Salinan file gagal', destPath);
      }
    } catch (e, st) {
      _reportError('Gagal menyimpan file yang diterima.', e, st);
      await _deleteQuietly(destPath);
      _fileOwners.remove(id);
      _pending.expire(id);
      return;
    }
    if (_disposed) {
      await _deleteQuietly(destPath);
      return;
    }
    _completedFilePaths[id] = destPath;
    _orphanTimers[id] = Timer(orphanFileTtl, () => _discardCompletedFile(id));
    _emitFile(
      P2pFileReceived(endpointId: endpointId, payloadId: id, path: destPath),
    );
    _onFileCompleted(id); // file datang SESUDAH JSON
  }

  void _onFileCompleted(int fileId) {
    for (final _PendingMessage message in _pending.release(fileId)) {
      final String? path = _claimCompletedFile(fileId, message.endpointId);
      if (path != null) {
        _emitMessage(message.endpointId, message.envelope, path);
      } else {
        _onPendingExpired(fileId, message);
      }
    }
  }

  /// Timeout 30 detik, file gagal, atau file milik endpoint lain.
  void _onPendingExpired(int fileId, _PendingMessage message) {
    switch (message.envelope.type) {
      case P2pMessageType.newOrder:
        final Object? orderId = message.envelope.data['orderId'];
        if (orderId is String && orderId.isNotEmpty) {
          final OrderAck ack = OrderAck.rejected(
            orderId: orderId,
            reason: P2pAckReason.proofTimeout,
          );
          unawaited(
            sendMessage(
              message.endpointId,
              P2pMessageType.orderAck,
              ack.toJson(),
            ),
          );
        }
        _reportError('Bukti pembayaran tidak diterima tepat waktu.');
        break;
      case P2pMessageType.menuSync:
        // Tetap berikan menu; gambar QRIS menyusul bila dikirim ulang.
        _reportError('Gambar QRIS dari Kasir belum diterima.');
        final Map<String, dynamic> data = Map<String, dynamic>.of(
          message.envelope.data,
        )..remove('qrisFilePayloadId');
        _emitMessage(
          message.endpointId,
          P2pEnvelope(type: P2pMessageType.menuSync, data: data),
          null,
        );
        break;
      default:
        break;
    }
  }

  void _discardCompletedFile(int fileId) {
    final String? path = _completedFilePaths.remove(fileId);
    _fileOwners.remove(fileId);
    _orphanTimers.remove(fileId)?.cancel();
    if (path != null) {
      unawaited(_deleteQuietly(path));
    }
  }

  Future<void> _deleteQuietly(String? path) async {
    if (path == null) {
      return;
    }
    try {
      final File file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      developer.log('Gagal menghapus file sementara: $e', name: _logName);
    }
  }

  // ===========================================================================
  // Siklus hidup
  // ===========================================================================

  /// Hentikan semua aktivitas, hapus file sementara yang belum terpakai, dan
  /// tutup semua stream.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _sessionToken++;
    _userDisconnected = true;
    final _ConnectAttempt? attempt = _attempt;
    if (attempt != null) {
      _finishAttempt(attempt, false);
    }
    _pending.clear();
    for (final Timer timer in _orphanTimers.values) {
      timer.cancel();
    }
    _orphanTimers.clear();
    final List<String> leftovers = _completedFilePaths.values.toList();
    _completedFilePaths.clear();
    _incomingFileUris.clear();
    _fileOwners.clear();
    _assembler.clear();
    await _guard<void>(_transport.stopAdvertising, 'Gagal menghentikan siaran.');
    await _guard<void>(_transport.stopDiscovery, 'Gagal menghentikan pencarian.');
    await _guard<void>(_transport.stopAllEndpoints, 'Gagal memutus koneksi.');
    for (final String path in leftovers) {
      await _deleteQuietly(path);
    }
    await _connectionController.close();
    await _messageController.close();
    await _fileController.close();
    await _errorController.close();
    await _clientStateController.close();
  }

  // ===========================================================================
  // Util
  // ===========================================================================

  static const String _logName = 'NearbyP2P';

  /// Jalankan [action]; semua error dilaporkan dalam Bahasa Indonesia dan
  /// mengembalikan null (tidak pernah melempar).
  Future<T?> _guard<T>(Future<T> Function() action, String message) async {
    try {
      return await action();
    } catch (e, st) {
      _reportError(message, e, st);
      return null;
    }
  }

  void _reportError(String message, [Object? error, StackTrace? stackTrace]) {
    developer.log(
      error == null ? message : '$message ($error)',
      name: _logName,
      error: error,
      stackTrace: stackTrace,
    );
    if (!_errorController.isClosed) {
      _errorController.add(message);
    }
  }

  void _setClientState(P2pClientState state) {
    if (_clientState == state) {
      return;
    }
    _clientState = state;
    if (!_clientStateController.isClosed) {
      _clientStateController.add(state);
    }
  }

  void _emitConnection(P2pConnectionEvent event) {
    if (!_connectionController.isClosed) {
      _connectionController.add(event);
    }
  }

  void _emitMessage(String endpointId, P2pEnvelope envelope, String? path) {
    if (_messageController.isClosed) {
      return;
    }
    _messageController.add(
      P2pIncomingMessage(
        endpointId: endpointId,
        type: envelope.type,
        data: envelope.data,
        filePath: path,
      ),
    );
  }

  void _emitFile(P2pFileReceived event) {
    if (!_fileController.isClosed) {
      _fileController.add(event);
    }
  }

  String _newShortId() {
    const String alphabet = 'abcdefghjkmnpqrstuvwxyz23456789';
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < 6; i++) {
      buffer.write(alphabet[_random.nextInt(alphabet.length)]);
    }
    return buffer.toString();
  }
}
