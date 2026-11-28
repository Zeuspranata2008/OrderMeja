import 'dart:typed_data';

import 'package:nearby_connections/nearby_connections.dart';

/// Lapisan tipis di atas plugin `nearby_connections`.
///
/// Tanda tangan method sama persis dengan kelas `Nearby` di package, sehingga
/// [NearbyP2PService] bisa diuji dengan transport palsu tanpa perangkat fisik.
abstract class NearbyTransport {
  Future<bool> startAdvertising(
    String userNickName,
    Strategy strategy, {
    required OnConnectionInitiated onConnectionInitiated,
    required OnConnectionResult onConnectionResult,
    required OnDisconnected onDisconnected,
    required String serviceId,
  });

  Future<void> stopAdvertising();

  Future<bool> startDiscovery(
    String userNickName,
    Strategy strategy, {
    required OnEndpointFound onEndpointFound,
    required OnEndpointLost onEndpointLost,
    required String serviceId,
  });

  Future<void> stopDiscovery();

  Future<void> stopAllEndpoints();

  Future<void> disconnectFromEndpoint(String endpointId);

  Future<bool> requestConnection(
    String userNickName,
    String endpointId, {
    required OnConnectionInitiated onConnectionInitiated,
    required OnConnectionResult onConnectionResult,
    required OnDisconnected onDisconnected,
  });

  Future<bool> acceptConnection(
    String endpointId, {
    required OnPayloadReceived onPayLoadRecieved,
    OnPayloadTransferUpdate? onPayloadTransferUpdate,
  });

  Future<bool> rejectConnection(String endpointId);

  Future<void> sendBytesPayload(String endpointId, Uint8List bytes);

  /// Mengembalikan payload id file yang dikirim.
  Future<int> sendFilePayload(String endpointId, String filePath);

  Future<bool> copyFileAndDeleteOriginal(
    String sourceUri,
    String destinationFilepath,
  );
}

/// Implementasi nyata: meneruskan semua panggilan ke singleton `Nearby()`.
class PluginNearbyTransport implements NearbyTransport {
  const PluginNearbyTransport();

  @override
  Future<bool> startAdvertising(
    String userNickName,
    Strategy strategy, {
    required OnConnectionInitiated onConnectionInitiated,
    required OnConnectionResult onConnectionResult,
    required OnDisconnected onDisconnected,
    required String serviceId,
  }) {
    return Nearby().startAdvertising(
      userNickName,
      strategy,
      onConnectionInitiated: onConnectionInitiated,
      onConnectionResult: onConnectionResult,
      onDisconnected: onDisconnected,
      serviceId: serviceId,
    );
  }

  @override
  Future<void> stopAdvertising() => Nearby().stopAdvertising();

  @override
  Future<bool> startDiscovery(
    String userNickName,
    Strategy strategy, {
    required OnEndpointFound onEndpointFound,
    required OnEndpointLost onEndpointLost,
    required String serviceId,
  }) {
    return Nearby().startDiscovery(
      userNickName,
      strategy,
      onEndpointFound: onEndpointFound,
      onEndpointLost: onEndpointLost,
      serviceId: serviceId,
    );
  }

  @override
  Future<void> stopDiscovery() => Nearby().stopDiscovery();

  @override
  Future<void> stopAllEndpoints() => Nearby().stopAllEndpoints();

  @override
  Future<void> disconnectFromEndpoint(String endpointId) =>
      Nearby().disconnectFromEndpoint(endpointId);

  @override
  Future<bool> requestConnection(
    String userNickName,
    String endpointId, {
    required OnConnectionInitiated onConnectionInitiated,
    required OnConnectionResult onConnectionResult,
    required OnDisconnected onDisconnected,
  }) {
    return Nearby().requestConnection(
      userNickName,
      endpointId,
      onConnectionInitiated: onConnectionInitiated,
      onConnectionResult: onConnectionResult,
      onDisconnected: onDisconnected,
    );
  }

  @override
  Future<bool> acceptConnection(
    String endpointId, {
    required OnPayloadReceived onPayLoadRecieved,
    OnPayloadTransferUpdate? onPayloadTransferUpdate,
  }) {
    return Nearby().acceptConnection(
      endpointId,
      onPayLoadRecieved: onPayLoadRecieved,
      onPayloadTransferUpdate: onPayloadTransferUpdate,
    );
  }

  @override
  Future<bool> rejectConnection(String endpointId) =>
      Nearby().rejectConnection(endpointId);

  @override
  Future<void> sendBytesPayload(String endpointId, Uint8List bytes) =>
      Nearby().sendBytesPayload(endpointId, bytes);

  @override
  Future<int> sendFilePayload(String endpointId, String filePath) =>
      Nearby().sendFilePayload(endpointId, filePath);

  @override
  Future<bool> copyFileAndDeleteOriginal(
    String sourceUri,
    String destinationFilepath,
  ) {
    return Nearby().copyFileAndDeleteOriginal(sourceUri, destinationFilepath);
  }
}
