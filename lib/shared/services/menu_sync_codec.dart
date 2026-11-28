import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../constants/p2p_protocol.dart';
import '../models/menu_model.dart';
import '../models/model_parsing.dart';

/// Isi MENU_SYNC yang sudah lengkap (semua part digabung).
class MenuSyncData {
  const MenuSyncData({
    required this.menuVersion,
    required this.warungName,
    required this.menus,
    this.qrisFilePayloadId,
  });

  final int menuVersion;
  final String warungName;
  final List<MenuModel> menus;

  /// ID payload FILE gambar QRIS yang dikirim lebih dulu (jika Kasir punya QRIS).
  final int? qrisFilePayloadId;

  /// Bentuk gabungan (tanpa `part`/`totalParts`).
  factory MenuSyncData.fromJson(Map<String, Object?> json) {
    return MenuSyncData(
      menuVersion: readInt(json, 'menuVersion'),
      warungName: readStringAllowEmpty(json, 'warungName'),
      qrisFilePayloadId: readOptionalInt(json, 'qrisFilePayloadId'),
      menus: readMapList(json, 'menus')
          .map(MenuModel.fromJson)
          .toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'menuVersion': menuVersion,
      'warungName': warungName,
      if (qrisFilePayloadId != null) 'qrisFilePayloadId': qrisFilePayloadId,
      'menus': menus.map((MenuModel menu) => menu.toJson()).toList(),
    };
  }
}

/// Memecah daftar menu menjadi pesan MENU_SYNC <= 24 KB per pesan.
///
/// Penomoran `part` dimulai dari 1 (1..totalParts). Daftar menu kosong tetap
/// menghasilkan satu part (menus: []) agar Client bisa mengosongkan katalognya.
class MenuSyncCodec {
  MenuSyncCodec._();

  /// Batas aman jumlah part yang diterima Assembler (24 KB x 200 ~ 4,8 MB).
  static const int maxTotalParts = 200;

  /// Mengembalikan pesan-pesan bytes (envelope lengkap) siap kirim.
  ///
  /// [maxBytes] dibatasi ke [P2pProtocol.maxMessageBytes]. Melempar
  /// [ArgumentError] bila satu menu saja tidak muat dalam satu pesan.
  static List<Uint8List> encodeParts({
    required int menuVersion,
    required String warungName,
    required List<MenuModel> menus,
    int? qrisFilePayloadId,
    int maxBytes = P2pProtocol.maxMessageBytes,
  }) {
    final int limit = min(maxBytes, P2pProtocol.maxMessageBytes);

    // Ukuran dasar envelope tanpa menu, dengan digit part/totalParts terburuk.
    final int baseSize = utf8
        .encode(
          jsonEncode(<String, dynamic>{
            'v': P2pProtocol.protocolVersion,
            'type': P2pMessageType.menuSync,
            'menuVersion': menuVersion,
            'warungName': warungName,
            'qrisFilePayloadId': ?qrisFilePayloadId,
            'part': 99999,
            'totalParts': 99999,
            'menus': const <Object?>[],
          }),
        )
        .length;
    final int room = limit - baseSize;
    if (room <= 0) {
      throw ArgumentError.value(
        warungName,
        'warungName',
        'Metadata MENU_SYNC sudah melebihi batas ukuran pesan.',
      );
    }

    final List<List<MenuModel>> groups = <List<MenuModel>>[];
    List<MenuModel> current = <MenuModel>[];
    int currentSize = 0;
    for (final MenuModel menu in menus) {
      // +1 untuk koma pemisah; sedikit berlebih, tidak pernah kurang.
      final int size = utf8.encode(jsonEncode(menu.toJson())).length + 1;
      if (size > room) {
        throw ArgumentError.value(
          menu.id,
          'menus',
          'Menu "${menu.name}" terlalu besar untuk satu pesan P2P.',
        );
      }
      if (current.isNotEmpty && currentSize + size > room) {
        groups.add(current);
        current = <MenuModel>[];
        currentSize = 0;
      }
      current.add(menu);
      currentSize += size;
    }
    groups.add(current); // part terakhir (atau satu-satunya, mungkin kosong)

    final int total = groups.length;
    return <Uint8List>[
      for (int i = 0; i < total; i++)
        encodeEnvelope(P2pMessageType.menuSync, <String, dynamic>{
          'menuVersion': menuVersion,
          'warungName': warungName,
          'qrisFilePayloadId': ?qrisFilePayloadId,
          'part': i + 1,
          'totalParts': total,
          'menus': groups[i].map((MenuModel m) => m.toJson()).toList(),
        }),
    ];
  }
}

class _PartialSync {
  _PartialSync({
    required this.menuVersion,
    required this.totalParts,
    required this.warungName,
    required this.qrisFilePayloadId,
  });

  final int menuVersion;
  final int totalParts;
  final String warungName;
  final int? qrisFilePayloadId;
  final Map<int, List<MenuModel>> parts = <int, List<MenuModel>>{};
}

/// Menggabungkan part MENU_SYNC per endpoint.
///
/// - Part boleh datang tidak berurutan dan boleh duplikat.
/// - Versi yang lebih baru membuang rakitan versi lama yang belum lengkap.
/// - Part dari versi lebih lama dari yang sudah terlihat diabaikan.
class MenuSyncAssembler {
  final Map<String, _PartialSync> _partials = <String, _PartialSync>{};
  final Map<String, int> _latestVersion = <String, int>{};

  /// Jumlah rakitan yang belum lengkap (untuk pengujian/diagnostik).
  int get incompleteCount => _partials.length;

  /// Menerima isi satu pesan MENU_SYNC (tanpa 'v'/'type'). Mengembalikan data
  /// lengkap bila semua part sudah ada, selain itu null.
  ///
  /// Melempar [FormatException] bila part tidak valid.
  MenuSyncData? addPart(String endpointId, Map<String, Object?> data) {
    final int menuVersion = readInt(data, 'menuVersion');
    final String warungName = readStringAllowEmpty(data, 'warungName');
    final int? qrisId = readOptionalInt(data, 'qrisFilePayloadId');
    final int part = readInt(data, 'part');
    final int totalParts = readInt(data, 'totalParts');
    if (totalParts < 1 || totalParts > MenuSyncCodec.maxTotalParts) {
      throw const FormatException(
        'Field "totalParts" harus 1..${MenuSyncCodec.maxTotalParts}.',
      );
    }
    if (part < 1 || part > totalParts) {
      throw const FormatException('Field "part" di luar rentang 1..totalParts.');
    }
    final List<MenuModel> menus = readMapList(data, 'menus')
        .map(MenuModel.fromJson)
        .toList(growable: false);

    final int? latest = _latestVersion[endpointId];
    if (latest != null && menuVersion < latest) {
      return null; // basi
    }

    _PartialSync? partial = _partials[endpointId];
    if (partial == null ||
        partial.menuVersion != menuVersion ||
        partial.totalParts != totalParts) {
      partial = _PartialSync(
        menuVersion: menuVersion,
        totalParts: totalParts,
        warungName: warungName,
        qrisFilePayloadId: qrisId,
      );
      _partials[endpointId] = partial;
    }
    _latestVersion[endpointId] = menuVersion;
    partial.parts[part] = menus;

    if (partial.parts.length < partial.totalParts) {
      return null;
    }
    _partials.remove(endpointId);
    return MenuSyncData(
      menuVersion: partial.menuVersion,
      warungName: partial.warungName,
      qrisFilePayloadId: partial.qrisFilePayloadId,
      menus: <MenuModel>[
        for (int i = 1; i <= partial.totalParts; i++) ...partial.parts[i]!,
      ],
    );
  }

  /// Buang semua keadaan milik [endpointId] (saat terputus).
  void clearEndpoint(String endpointId) {
    _partials.remove(endpointId);
    _latestVersion.remove(endpointId);
  }

  void clear() {
    _partials.clear();
    _latestVersion.clear();
  }
}
