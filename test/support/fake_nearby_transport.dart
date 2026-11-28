import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:nearby_connections/nearby_connections.dart';
import 'package:ordermeja/shared/services/nearby_transport.dart';

class SentBytes {
  const SentBytes(this.endpointId, this.bytes);

  final String endpointId;
  final Uint8List bytes;
}

class SentFile {
  const SentFile(this.endpointId, this.filePath, this.payloadId);

  final String endpointId;
  final String filePath;
  final int payloadId;
}

/// Transport palsu: mencatat panggilan dan memungkinkan tes memicu callback
/// yang biasanya datang dari plugin/perangkat nyata.
class FakeNearbyTransport implements NearbyTransport {
  // ---- Catatan panggilan ----
  final List<String> log = <String>[];
  final List<SentBytes> sentBytes = <SentBytes>[];
  final List<SentFile> sentFiles = <SentFile>[];
  final List<String> accepted = <String>[];
  final List<String> rejected = <String>[];
  final List<String> requested = <String>[];
  final List<String> disconnected = <String>[];
  String? advertisingName;
  Strategy? advertisingStrategy;
  String? advertisingServiceId;
  String? requestNickname;
  int discoveryStarts = 0;
  int discoveryStops = 0;

  // ---- Perilaku yang bisa diatur ----
  bool advertisingResult = true;
  bool discoveryResult = true;
  bool copyResult = true;
  Status connectResult = Status.CONNECTED;

  /// endpointId -> nama endpoint yang "ditemukan" setiap startDiscovery.
  Map<String, String> discoverable = <String, String>{};

  /// Bila diisi, menggantikan nama Kasir pada onConnectionInitiated (Client).
  String? initiatedNameOverride;

  /// Dipanggil setiap startDiscovery (argumen: jumlah start sejauh ini).
  void Function(int count)? onDiscoveryStarted;
  int nextFilePayloadId = 5000;

  // ---- Callback yang ditangkap ----
  OnConnectionInitiated? advInitiated;
  OnConnectionResult? advResult;
  OnDisconnected? advDisconnected;
  OnConnectionInitiated? disInitiated;
  OnConnectionResult? disResult;
  OnDisconnected? disDisconnected;
  OnEndpointFound? endpointFound;
  OnEndpointLost? endpointLost;
  OnPayloadReceived? payloadReceived;
  OnPayloadTransferUpdate? transferUpdate;

  final Set<String> _awaitingResult = <String>{};
  int _payloadCounter = 1;

  @override
  Future<bool> startAdvertising(
    String userNickName,
    Strategy strategy, {
    required OnConnectionInitiated onConnectionInitiated,
    required OnConnectionResult onConnectionResult,
    required OnDisconnected onDisconnected,
    required String serviceId,
  }) async {
    advertisingName = userNickName;
    advertisingStrategy = strategy;
    advertisingServiceId = serviceId;
    advInitiated = onConnectionInitiated;
    advResult = onConnectionResult;
    advDisconnected = onDisconnected;
    return advertisingResult;
  }

  @override
  Future<void> stopAdvertising() async {
    log.add('stopAdvertising');
  }

  @override
  Future<bool> startDiscovery(
    String userNickName,
    Strategy strategy, {
    required OnEndpointFound onEndpointFound,
    required OnEndpointLost onEndpointLost,
    required String serviceId,
  }) async {
    discoveryStarts++;
    requestNickname = userNickName;
    endpointFound = onEndpointFound;
    endpointLost = onEndpointLost;
    onDiscoveryStarted?.call(discoveryStarts);
    if (discoveryResult) {
      final Map<String, String> snapshot = Map<String, String>.of(discoverable);
      scheduleMicrotask(() {
        snapshot.forEach((String id, String name) {
          onEndpointFound(id, name, serviceId);
        });
      });
    }
    return discoveryResult;
  }

  @override
  Future<void> stopDiscovery() async {
    discoveryStops++;
  }

  @override
  Future<void> stopAllEndpoints() async {
    log.add('stopAllEndpoints');
  }

  @override
  Future<void> disconnectFromEndpoint(String endpointId) async {
    disconnected.add(endpointId);
  }

  @override
  Future<bool> requestConnection(
    String userNickName,
    String endpointId, {
    required OnConnectionInitiated onConnectionInitiated,
    required OnConnectionResult onConnectionResult,
    required OnDisconnected onDisconnected,
  }) async {
    requested.add(endpointId);
    disInitiated = onConnectionInitiated;
    disResult = onConnectionResult;
    disDisconnected = onDisconnected;
    _awaitingResult.add(endpointId);
    final String name =
        initiatedNameOverride ?? discoverable[endpointId] ?? 'tidak-dikenal';
    scheduleMicrotask(() {
      onConnectionInitiated(endpointId, ConnectionInfo(name, 'token', false));
    });
    return true;
  }

  @override
  Future<bool> acceptConnection(
    String endpointId, {
    required OnPayloadReceived onPayLoadRecieved,
    OnPayloadTransferUpdate? onPayloadTransferUpdate,
  }) async {
    accepted.add(endpointId);
    payloadReceived = onPayLoadRecieved;
    transferUpdate = onPayloadTransferUpdate;
    if (_awaitingResult.remove(endpointId)) {
      final Status status = connectResult;
      scheduleMicrotask(() => disResult?.call(endpointId, status));
    }
    return true;
  }

  @override
  Future<bool> rejectConnection(String endpointId) async {
    rejected.add(endpointId);
    _awaitingResult.remove(endpointId);
    return true;
  }

  @override
  Future<void> sendBytesPayload(String endpointId, Uint8List bytes) async {
    log.add('sendBytes:$endpointId');
    sentBytes.add(SentBytes(endpointId, bytes));
  }

  @override
  Future<int> sendFilePayload(String endpointId, String filePath) async {
    log.add('sendFile:$endpointId');
    final int id = nextFilePayloadId++;
    sentFiles.add(SentFile(endpointId, filePath, id));
    return id;
  }

  @override
  Future<bool> copyFileAndDeleteOriginal(
    String sourceUri,
    String destinationFilepath,
  ) async {
    if (!copyResult) {
      return false;
    }
    await File(destinationFilepath).writeAsString('isi:$sourceUri');
    return true;
  }

  // ---- Simulasi kejadian dari perangkat lain ----

  void simulateBytes(String endpointId, Uint8List bytes) {
    payloadReceived!(
      endpointId,
      Payload(id: _payloadCounter++, type: PayloadType.BYTES, bytes: bytes),
    );
  }

  void simulateFileStart(String endpointId, int payloadId, String uri) {
    payloadReceived!(
      endpointId,
      Payload(id: payloadId, type: PayloadType.FILE, uri: uri),
    );
  }

  void simulateTransfer(String endpointId, int payloadId, PayloadStatus status) {
    transferUpdate!(
      endpointId,
      PayloadTransferUpdate(
        id: payloadId,
        bytesTransferred: 1,
        totalBytes: 1,
        status: status,
      ),
    );
  }
}
