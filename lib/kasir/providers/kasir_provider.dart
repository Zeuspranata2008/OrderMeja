import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../shared/constants/p2p_protocol.dart';
import '../../shared/models/menu_model.dart';
import '../../shared/models/order_item_model.dart';
import '../../shared/models/order_model.dart';
import '../../shared/services/nearby_p2p_service.dart';
import '../data/database_helper.dart';
import '../data/firebase_cloud_backend.dart';
import '../data/firebase_sync_service.dart';
import '../data/image_store.dart';
import '../data/kasir_data_types.dart';
import '../data/order_validator.dart';
import '../data/pin_attempt_store.dart';
import '../data/pin_hasher.dart';
import '../data/table_generator.dart';
import '../data/wakelock_controller.dart';

/// Hasil satu percobaan login.
enum PinResult {
  /// PIN benar; login berhasil.
  success,

  /// PIN salah dan belum terkunci.
  wrongPin,

  /// Sedang terkunci (atau percobaan ini memicu kunci); PIN tidak diperiksa.
  locked,

  /// Toko belum disetup.
  notConfigured,

  /// Percobaan sebelumnya masih diproses.
  busy,
}

/// Hasil menyalakan Switch "Buka Warung".
enum WarungOpenResult {
  opened,
  alreadyOpen,
  notLoggedIn,
  permissionDenied,
  advertisingFailed,
  busy,
}

/// State Kasir: konfigurasi toko, login, menu, pesanan hari ini, jeda PIN, dan
/// peran Host P2P (Buka Warung, penerimaan pesanan, status pesanan).
class KasirProvider extends ChangeNotifier {
  KasirProvider({
    required DatabaseHelper database,
    required PinAttemptStore pinStore,
    DateTime Function()? now,
    this.maxPinAttempts = 5,
    this.lockDuration = const Duration(seconds: 30),
    NearbyP2PService? p2p,
    WakelockController? wakelock,
    ImageStore? imageStore,
    String Function()? idGenerator,
    FirebaseSyncService? syncService,
  }) : _db = database,
       // ignore: prefer_initializing_formals
       _pinStore = pinStore,
       _now = now ?? DateTime.now,
       // ignore: prefer_initializing_formals
       _p2p = p2p,
       _wakelock = wakelock ?? const WakelockPlusController(),
       _images = imageStore ?? DocumentsImageStore(),
       _newId = idGenerator ?? (() => const Uuid().v4()),
       _sync =
           syncService ??
           FirebaseSyncService(
             store: DatabaseSyncStore(database),
             backend: FirebaseCloudBackend(),
           ) {
    _menuVersion = _now().millisecondsSinceEpoch;
  }

  final DatabaseHelper _db;
  final PinAttemptStore _pinStore;
  final DateTime Function() _now;
  final WakelockController _wakelock;
  final ImageStore _images;
  final String Function() _newId;
  final FirebaseSyncService _sync;

  /// Jumlah PIN salah berturut-turut yang memicu jeda.
  final int maxPinAttempts;

  /// Lama jeda setelah [maxPinAttempts] kali salah.
  final Duration lockDuration;

  bool _initialized = false;
  String? _initError;
  KasirConfig? _config;
  bool _loggedIn = false;
  bool _busy = false;
  bool _disposed = false;
  List<MenuModel> _menus = const <MenuModel>[];
  List<OrderModel> _orders = const <OrderModel>[];
  int _todayRevenue = 0;
  List<KasirTable> _tables = const <KasirTable>[];
  String? _dataError;
  int _failedAttempts = 0;
  DateTime? _lockedUntil;
  Timer? _lockTimer;

  // ---- Tutup Buku ----
  int _unsyncedCount = 0;
  int _unsyncedTotal = 0;
  int _unsyncedActiveCount = 0;
  List<TopMenu> _topMenus = const <TopMenu>[];
  String? _closingError;
  bool _isSyncing = false;
  SyncProgress? _syncProgress;
  SyncReport? _lastSyncReport;

  // ---- P2P Host ----
  NearbyP2PService? _p2p;
  bool _attached = false;
  StreamSubscription<P2pIncomingMessage>? _messageSub;
  StreamSubscription<P2pConnectionEvent>? _connectionSub;
  StreamSubscription<String>? _errorSub;
  bool _warungOpen = false;
  bool _openBusy = false;
  String? _p2pError;
  int _connectedClients = 0;
  int _menuVersion = 0;
  final Map<String, String> _orderEndpoints = <String, String>{};
  final Set<String> _busyOrders = <String>{};
  Future<void> _taskQueue = Future<void>.value();

  // ===========================================================================
  // State
  // ===========================================================================

  /// True setelah [initialize] selesai (berhasil atau gagal).
  bool get isInitialized => _initialized;

  /// Pesan error bila konfigurasi gagal dibaca. Saat ini terisi, layar login
  /// TIDAK boleh menampilkan Setup Toko agar konfigurasi lama tidak tertimpa.
  String? get initError => _initError;

  KasirConfig? get config => _config;

  /// True bila database terbaca normal tetapi belum ada konfigurasi toko.
  bool get needsSetup => _initialized && _initError == null && _config == null;

  bool get isLoggedIn => _loggedIn;

  String? get warungId => _config?.warungId;

  String? get warungName => _config?.warungName;

  List<MenuModel> get menus => _menus;

  /// Pesanan hari ini (terbaru lebih dulu).
  List<OrderModel> get orders => _orders;

  /// Untuk tampilan: pesanan aktif dulu (terlama di atas, urutan dapur),
  /// lalu pesanan selesai (terbaru di atas).
  List<OrderModel> get displayOrders {
    final List<OrderModel> active =
        _orders
            .where((OrderModel o) => o.status != OrderStatus.completed)
            .toList()
          ..sort(
            (OrderModel a, OrderModel b) => a.createdAt.compareTo(b.createdAt),
          );
    final List<OrderModel> done =
        _orders
            .where((OrderModel o) => o.status == OrderStatus.completed)
            .toList()
          ..sort(
            (OrderModel a, OrderModel b) => b.createdAt.compareTo(a.createdAt),
          );
    return <OrderModel>[...active, ...done];
  }

  /// Meja yang sudah dibuat beserta payload QR-nya.
  List<KasirTable> get tables => _tables;

  /// Path gambar QRIS statis warung (null bila belum diunggah).
  String? get qrisImagePath => _config?.qrisImagePath;

  /// Omzet Hari Ini (status COOKING, READY, COMPLETED).
  int get todayRevenue => _todayRevenue;

  /// Pesan error pembacaan menu/pesanan terakhir (null bila baik).
  String? get dataError => _dataError;

  /// Jumlah PIN salah berturut-turut sejak benar terakhir / jeda berakhir.
  int get failedAttempts => _failedAttempts;

  int get remainingAttempts => maxPinAttempts - _failedAttempts;

  bool get isLocked {
    final DateTime? until = _lockedUntil;
    return until != null && _now().isBefore(until);
  }

  /// Sisa jeda dibulatkan ke atas dalam detik (0 bila tidak terkunci).
  int get lockRemainingSeconds {
    final DateTime? until = _lockedUntil;
    if (until == null) {
      return 0;
    }
    final int ms = until.difference(_now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms + 999) ~/ 1000;
  }

  /// True selama Switch "Buka Warung" ON (sedang beriklan).
  bool get isWarungOpen => _warungOpen;

  /// True saat proses buka warung berjalan (Switch dinonaktifkan sementara).
  bool get isOpenBusy => _openBusy;

  /// Pesan error P2P/izin terakhir untuk ditampilkan di status bar.
  String? get p2pError => _p2pError;

  /// Jumlah pelanggan yang sedang terhubung.
  int get connectedClientCount => _connectedClients;

  /// Jumlah pesanan `is_synced = 0`.
  int get unsyncedCount => _unsyncedCount;

  /// Total nominal pesanan `is_synced = 0`.
  int get unsyncedTotal => _unsyncedTotal;

  /// Pesanan belum sinkron yang statusnya belum COMPLETED.
  int get unsyncedActiveCount => _unsyncedActiveCount;

  /// Top 5 menu terlaris hari ini.
  List<TopMenu> get topMenus => _topMenus;

  /// Pesan error pembacaan ringkasan Tutup Buku (null bila baik).
  String? get closingError => _closingError;

  bool get isSyncing => _isSyncing;

  SyncProgress? get syncProgress => _syncProgress;

  /// Hasil Tutup Buku terakhir (null bila belum ada atau sudah ditutup).
  SyncReport? get lastSyncReport => _lastSyncReport;

  /// True bila pesanan [orderId] sedang diproses perubahan statusnya.
  bool isOrderBusy(String orderId) => _busyOrders.contains(orderId);

  void clearP2pError() {
    if (_p2pError != null) {
      _p2pError = null;
      _notify();
    }
  }

  // ===========================================================================
  // Inisialisasi
  // ===========================================================================

  /// Membaca konfigurasi toko dan status jeda PIN. Aman dipanggil ulang
  /// (mis. tombol "Coba Lagi").
  Future<void> initialize() async {
    _initialized = false;
    _initError = null;
    _notify();
    try {
      _config = await _db.getConfig();
      await _restorePinState();
    } on KasirException catch (e) {
      _initError = e.message;
    } catch (e) {
      _initError = 'Gagal memuat data toko. Mulai ulang aplikasi.';
      developer.log('initialize gagal: $e', name: 'KasirProvider');
    }
    _initialized = true;
    _notify();
  }

  Future<void> _restorePinState() async {
    PinAttemptState state;
    try {
      state = await _pinStore.load();
    } catch (e) {
      developer.log('Gagal membaca status PIN: $e', name: 'KasirProvider');
      state = const PinAttemptState();
    }
    _failedAttempts = state.failedAttempts;
    DateTime? until = state.lockedUntil;
    final DateTime now = _now();
    if (until != null) {
      // Lindungi dari jam perangkat yang dimundurkan: jeda tak melebihi lockDuration.
      final DateTime cap = now.add(lockDuration);
      if (until.isAfter(cap)) {
        until = cap;
      }
      if (!now.isBefore(until)) {
        until = null;
        _failedAttempts = 0;
      }
    }
    _lockedUntil = until;
    if (until != null) {
      _startLockTimer();
    }
  }

  // ===========================================================================
  // Setup Toko dan login
  // ===========================================================================

  static final RegExp _warungIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,32}$');

  /// Setup Toko Baru. Mengembalikan pesan error (Bahasa Indonesia) bila gagal,
  /// atau null bila sukses (pengguna langsung masuk). PIN disimpan sebagai
  /// 'salt:hash'. Menolak bila toko sudah dikonfigurasi.
  Future<String?> setupStore({
    required String warungName,
    required String warungId,
    required String pin,
    required String confirmPin,
  }) async {
    if (_busy) {
      return 'Sedang memproses, mohon tunggu.';
    }
    if (_config != null) {
      return 'Toko sudah dikonfigurasi. Masukkan PIN untuk masuk.';
    }
    final String name = warungName.trim();
    final String id = warungId.trim();
    if (name.isEmpty) {
      return 'Nama warung wajib diisi.';
    }
    if (name.length > 50) {
      return 'Nama warung maksimal 50 karakter.';
    }
    if (!_warungIdPattern.hasMatch(id)) {
      return 'ID warung hanya boleh huruf, angka, _ dan - (maksimal 32 karakter).';
    }
    if (!PinHasher.isValidPin(pin)) {
      return 'PIN harus tepat ${PinHasher.pinLength} digit angka.';
    }
    if (pin != confirmPin) {
      return 'Konfirmasi PIN tidak sama.';
    }

    _busy = true;
    try {
      final KasirConfig config = KasirConfig(
        warungId: id,
        warungName: name,
        pinCode: PinHasher.hash(pin),
      );
      await _db.saveConfig(config);
      _config = config;
      _failedAttempts = 0;
      _lockedUntil = null;
      await _persistPinState();
      _loggedIn = true;
      _notify();
    } on KasirException catch (e) {
      return e.message;
    } catch (e) {
      developer.log('setupStore gagal: $e', name: 'KasirProvider');
      return 'Gagal menyimpan pengaturan toko. Coba lagi.';
    } finally {
      _busy = false;
    }
    await refreshAll();
    return null;
  }

  /// Memeriksa PIN. 5 kali salah berturut-turut memicu jeda 30 detik; selama
  /// jeda PIN tidak diperiksa sama sekali (PIN benar pun ditolak).
  Future<PinResult> login(String pin) async {
    final KasirConfig? config = _config;
    if (config == null) {
      return PinResult.notConfigured;
    }
    if (_busy) {
      return PinResult.busy;
    }
    _expireLockIfNeeded();
    if (isLocked) {
      return PinResult.locked;
    }

    _busy = true;
    try {
      if (PinHasher.verify(pin, config.pinCode)) {
        _failedAttempts = 0;
        _lockedUntil = null;
        _stopLockTimer();
        await _persistPinState();
        _loggedIn = true;
        _notify();
      } else {
        _failedAttempts++;
        if (_failedAttempts >= maxPinAttempts) {
          _lockedUntil = _now().add(lockDuration);
          _failedAttempts = 0;
          _startLockTimer();
        }
        await _persistPinState();
        _notify();
        return isLocked ? PinResult.locked : PinResult.wrongPin;
      }
    } finally {
      _busy = false;
    }
    await refreshAll();
    return PinResult.success;
  }

  /// Kunci kembali aplikasi; PIN diminta lagi. Warung yang sedang buka TIDAK
  /// ditutup: pelanggan tetap dilayani walau layar Kasir terkunci.
  void logout() {
    _loggedIn = false;
    _menus = const <MenuModel>[];
    _orders = const <OrderModel>[];
    _todayRevenue = 0;
    _tables = const <KasirTable>[];
    _unsyncedCount = 0;
    _unsyncedTotal = 0;
    _unsyncedActiveCount = 0;
    _topMenus = const <TopMenu>[];
    _closingError = null;
    _dataError = null;
    _notify();
  }

  // ===========================================================================
  // Data
  // ===========================================================================

  Future<void> refreshAll() async {
    await refreshMenus();
    await refreshOrders();
    await refreshTables();
  }

  Future<void> refreshTables() async {
    try {
      _tables = await _db.getTables();
    } on KasirException catch (e) {
      _dataError = e.message;
    }
    _notify();
  }

  Future<void> refreshMenus() async {
    try {
      _menus = await _db.getMenus();
      _dataError = null;
    } on KasirException catch (e) {
      _dataError = e.message;
    }
    _notify();
  }

  /// Memuat pesanan hari ini dan Omzet Hari Ini.
  Future<void> refreshOrders() async {
    try {
      _orders = await _db.getTodayOrders();
      _todayRevenue = await _db.getTodayRevenue();
      _dataError = null;
    } on KasirException catch (e) {
      _dataError = e.message;
    }
    _notify();
    await refreshClosing();
  }

  Future<void> _refreshOrdersIfLoggedIn() async {
    if (_loggedIn && !_disposed) {
      await refreshOrders();
    }
  }

  // ===========================================================================
  // Menu (CRUD), QRIS, dan meja
  // ===========================================================================

  /// Harga tertinggi yang diterima (7 digit).
  static const int maxPrice = 9999999;

  String? _validateMenu(String name, String category, int price) {
    if (name.trim().isEmpty) {
      return 'Nama menu wajib diisi.';
    }
    if (name.trim().length > 60) {
      return 'Nama menu maksimal 60 karakter.';
    }
    if (category.trim().isEmpty) {
      return 'Kategori wajib diisi.';
    }
    if (category.trim().length > 30) {
      return 'Kategori maksimal 30 karakter.';
    }
    if (price < 1 || price > maxPrice) {
      return 'Harga harus antara Rp 1 dan Rp 9.999.999.';
    }
    return null;
  }

  /// Menambah menu (bila [id] null) atau mengubah menu yang ada. Foto baru
  /// ([newPhotoSourcePath]) dikompres dan disimpan di folder dokumen aplikasi;
  /// [removePhoto] menghapus foto lama. Setiap perubahan otomatis di-broadcast
  /// sebagai MENU_SYNC. Mengembalikan pesan error, atau null bila sukses.
  Future<String?> saveMenu({
    String? id,
    required String name,
    required String category,
    required int price,
    bool isAvailable = true,
    String? newPhotoSourcePath,
    bool removePhoto = false,
  }) async {
    final String? invalid = _validateMenu(name, category, price);
    if (invalid != null) {
      return invalid;
    }
    String? savedPhoto;
    bool committed = false;
    try {
      final MenuModel? existing = id == null ? null : await _db.getMenu(id);
      if (id != null && existing == null) {
        return 'Menu tidak ditemukan.';
      }
      final String menuId = id ?? _newId();
      String? imagePath = existing?.imagePath;
      if (removePhoto) {
        imagePath = null;
      }
      if (newPhotoSourcePath != null) {
        savedPhoto = await _images.saveMenuPhoto(
          newPhotoSourcePath,
          menuId: menuId,
        );
        imagePath = savedPhoto;
      }
      final MenuModel menu = MenuModel(
        id: menuId,
        name: name.trim(),
        category: category.trim(),
        price: price,
        imagePath: imagePath,
        isAvailable: isAvailable,
      );
      if (existing == null) {
        await _db.insertMenu(menu);
      } else if (!await _db.updateMenu(menu)) {
        return 'Menu tidak ditemukan.';
      }
      committed = true;
      // File lama baru dibersihkan setelah database berhasil diperbarui.
      final String? oldPhoto = existing?.imagePath;
      if (oldPhoto != null && oldPhoto != imagePath) {
        await _images.delete(oldPhoto);
      }
    } on KasirException catch (e) {
      return e.message;
    } finally {
      if (!committed) {
        await _images.delete(savedPhoto); // jangan tinggalkan foto yatim
      }
    }
    await _afterMenuChange();
    return null;
  }

  /// Switch cepat Tersedia/Habis. Perubahan langsung di-broadcast ke Client.
  Future<String?> setMenuAvailability(
    String id, {
    required bool isAvailable,
  }) async {
    try {
      final bool found = await _db.setMenuAvailability(
        id,
        isAvailable: isAvailable,
      );
      if (!found) {
        return 'Menu tidak ditemukan.';
      }
    } on KasirException catch (e) {
      return e.message;
    }
    await _afterMenuChange();
    return null;
  }

  /// Menghapus menu beserta fotonya, lalu broadcast MENU_SYNC.
  Future<String?> deleteMenu(String id) async {
    try {
      final MenuModel? existing = await _db.getMenu(id);
      if (existing == null || !await _db.deleteMenu(id)) {
        return 'Menu tidak ditemukan.';
      }
      await _images.delete(existing.imagePath);
    } on KasirException catch (e) {
      return e.message;
    }
    await _afterMenuChange();
    return null;
  }

  Future<void> _afterMenuChange() async {
    await refreshMenus();
    await broadcastMenuSync();
  }

  /// Mengunggah atau mengganti gambar QRIS statis warung: file disalin ke folder
  /// dokumen aplikasi, path disimpan ke kasir_config.qris_image_path, lalu
  /// MENU_SYNC di-broadcast (file QRIS dikirim lebih dulu, lalu JSON dengan
  /// qrisFilePayloadId). Mengembalikan pesan error, atau null bila sukses.
  Future<String?> setQrisImage(String sourcePath) async {
    final KasirConfig? config = _config;
    if (config == null) {
      return 'Toko belum dikonfigurasi.';
    }
    String? saved;
    try {
      saved = await _images.saveQrisImage(sourcePath);
      if (!await _db.updateQrisImagePath(saved)) {
        await _images.delete(saved);
        return 'Gagal menyimpan QRIS: pengaturan toko tidak ditemukan.';
      }
    } on KasirException catch (e) {
      await _images.delete(saved);
      return e.message;
    }
    final String? oldPath = config.qrisImagePath;
    _config = config.copyWith(qrisImagePath: saved);
    if (oldPath != null && oldPath != saved) {
      await _images.delete(oldPath);
    }
    _notify();
    await broadcastMenuSync();
    return null;
  }

  /// Membuat meja 1..[count] (1 sampai 20) dan menyimpannya ke tabel `tables`
  /// (menggantikan daftar lama). Mengembalikan pesan error, atau null bila sukses.
  Future<String?> generateTables(int count) async {
    final String? warungId = _config?.warungId;
    if (warungId == null) {
      return 'Toko belum dikonfigurasi.';
    }
    final List<KasirTable> tables;
    try {
      tables = TableGenerator.generate(warungId: warungId, count: count);
    } on ArgumentError {
      return 'Jumlah meja harus ${TableGenerator.minTables} sampai '
          '${TableGenerator.maxTables}.';
    }
    try {
      await _db.replaceTables(tables);
    } on KasirException catch (e) {
      return e.message;
    }
    _tables = tables;
    _notify();
    return null;
  }

  // ===========================================================================
  // Buka / Tutup Warung (Host P2P)
  // ===========================================================================

  NearbyP2PService _ensureService() {
    final NearbyP2PService service = _p2p ??= NearbyP2PService();
    if (!_attached) {
      _attached = true;
      _messageSub = service.messages.listen(_onMessage);
      _connectionSub = service.connectionEvents.listen(_onConnectionEvent);
      _errorSub = service.errors.listen(_onP2pError);
    }
    return service;
  }

  /// Switch "Buka Warung" ON: periksa izin, aktifkan wakelock, lalu mulai
  /// beriklan dengan nama = warung_id. [ensurePermissions] dipasok UI (dialog
  /// izin memerlukan BuildContext) dan mengembalikan true bila semua izin siap.
  Future<WarungOpenResult> openWarung({
    required Future<bool> Function() ensurePermissions,
  }) async {
    if (_openBusy) {
      return WarungOpenResult.busy;
    }
    if (_warungOpen) {
      return WarungOpenResult.alreadyOpen;
    }
    final KasirConfig? config = _config;
    if (!_loggedIn || config == null) {
      return WarungOpenResult.notLoggedIn;
    }
    _openBusy = true;
    _p2pError = null;
    _notify();
    try {
      bool granted;
      try {
        granted = await ensurePermissions();
      } catch (e) {
        developer.log('Pemeriksaan izin gagal: $e', name: 'KasirProvider');
        granted = false;
      }
      if (!granted) {
        _p2pError =
            'Izin Bluetooth/Wi-Fi/Lokasi diperlukan untuk membuka '
            'warung. Berikan izin lalu coba lagi.';
        return WarungOpenResult.permissionDenied;
      }

      try {
        await _wakelock.enable();
      } catch (e) {
        developer.log('Wakelock gagal: $e', name: 'KasirProvider');
        _p2pError =
            'Layar tidak dapat dijaga tetap menyala. Pastikan layar '
            'Kasir tidak mati sendiri selama warung buka.';
      }

      final NearbyP2PService service = _ensureService();
      final bool advertising = await service.startAdvertising(config.warungId);
      if (!advertising) {
        await _disableWakelockQuietly();
        _p2pError ??= 'Gagal membuka warung. Periksa Bluetooth dan Wi-Fi.';
        return WarungOpenResult.advertisingFailed;
      }
      _warungOpen = true;
      return WarungOpenResult.opened;
    } finally {
      _openBusy = false;
      _notify();
    }
  }

  /// Switch "Buka Warung" OFF: berhenti beriklan dan matikan wakelock.
  /// Pelanggan yang sudah terhubung tetap menerima pembaruan status pesanan
  /// mereka, tetapi tidak bisa membuat pesanan baru.
  Future<void> closeWarung() async {
    _warungOpen = false;
    _notify();
    await _p2p?.stopAdvertising();
    await _disableWakelockQuietly();
    _notify();
  }

  Future<void> _disableWakelockQuietly() async {
    try {
      await _wakelock.disable();
    } catch (e) {
      developer.log('Gagal mematikan wakelock: $e', name: 'KasirProvider');
    }
  }

  // ===========================================================================
  // Sinkronisasi menu ke Client
  // ===========================================================================

  int _nextMenuVersion() {
    _menuVersion = max(_menuVersion + 1, _now().millisecondsSinceEpoch);
    return _menuVersion;
  }

  /// Mengirim MENU_SYNC terbaru ke SEMUA Client yang terhubung. Dipanggil setiap
  /// Kasir mengubah menu, harga, stok, atau QRIS.
  Future<void> broadcastMenuSync() async {
    final NearbyP2PService? service = _p2p;
    final KasirConfig? config = _config;
    if (service == null || config == null || service.connectedClients.isEmpty) {
      return;
    }
    try {
      final List<MenuModel> menus = await _db.getMenus();
      await service.broadcastMenuSync(
        menuVersion: _nextMenuVersion(),
        warungName: config.warungName,
        menus: menus,
        qrisFilePath: config.qrisImagePath,
      );
    } on KasirException catch (e) {
      _setP2pError(e.message);
    }
  }

  Future<void> _sendMenuSyncTo(String endpointId) async {
    final NearbyP2PService? service = _p2p;
    final KasirConfig? config = _config;
    if (service == null || config == null) {
      return;
    }
    try {
      final List<MenuModel> menus = await _db.getMenus();
      await service.sendMenuSync(
        endpointId,
        menuVersion: _menuVersion,
        warungName: config.warungName,
        menus: menus,
        qrisFilePath: config.qrisImagePath,
      );
    } on KasirException catch (e) {
      _setP2pError(e.message);
    }
  }

  // ===========================================================================
  // Pesan masuk dari Client
  // ===========================================================================

  void _onConnectionEvent(P2pConnectionEvent event) {
    _connectedClients = _p2p?.connectedClients.length ?? 0;
    switch (event.status) {
      case P2pConnectionStatus.connected:
        // Client baru terhubung -> kirim katalog menu.
        _enqueue(() => _sendMenuSyncTo(event.endpointId));
        break;
      case P2pConnectionStatus.disconnected:
        _orderEndpoints.removeWhere(
          (String orderId, String endpointId) => endpointId == event.endpointId,
        );
        break;
      case P2pConnectionStatus.rejected:
        break;
    }
    _notify();
  }

  void _onP2pError(String message) => _setP2pError(message);

  void _setP2pError(String message) {
    _p2pError = message;
    _notify();
  }

  void _onMessage(P2pIncomingMessage message) {
    switch (message.type) {
      case P2pMessageType.newOrder:
        _enqueue(() => _handleNewOrder(message));
        break;
      case P2pMessageType.reconnectSession:
        _enqueue(() => _handleReconnect(message));
        break;
      default:
        break;
    }
  }

  /// Memproses pesan satu per satu agar dua NEW_ORDER dengan orderId sama
  /// tidak pernah saling balapan.
  void _enqueue(Future<void> Function() task) {
    _taskQueue = _taskQueue.then((_) async {
      try {
        await task();
      } catch (e, st) {
        developer.log(
          'Gagal memproses pesan P2P: $e',
          name: 'KasirProvider',
          error: e,
          stackTrace: st,
        );
        _setP2pError('Gagal memproses pesan dari pelanggan.');
      }
    });
  }

  /// Menunggu sampai semua pesan masuk yang sudah diterima selesai diproses.
  Future<void> waitUntilIdle() async {
    Future<void> previous;
    do {
      previous = _taskQueue;
      await previous;
    } while (!identical(previous, _taskQueue));
  }

  Future<void> _handleNewOrder(P2pIncomingMessage message) async {
    final NearbyP2PService? service = _p2p;
    if (service == null) {
      await _deleteFile(message.filePath);
      return;
    }
    final Object? rawId = message.data['orderId'];
    final String? ackId = rawId is String && rawId.isNotEmpty ? rawId : null;

    final NewOrderRequest request;
    try {
      request = NewOrderRequest.fromJson(message.data);
    } on FormatException catch (e) {
      developer.log(
        'NEW_ORDER tidak valid: ${e.message}',
        name: 'KasirProvider',
      );
      await _deleteFile(message.filePath);
      if (ackId != null) {
        await _sendAck(
          message.endpointId,
          OrderAck.rejected(orderId: ackId, reason: P2pAckReason.invalid),
        );
      }
      return;
    }

    final OrderModel? existing;
    final Map<String, MenuModel> menusById;
    try {
      existing = await _db.getOrder(request.orderId);
      final List<MenuModel> found = await _db.getMenusByIds(
        request.items.map((OrderLineRequest line) => line.menuId),
      );
      menusById = <String, MenuModel>{for (final MenuModel m in found) m.id: m};
    } on KasirException catch (e) {
      _setP2pError(e.message);
      await _deleteFile(message.filePath);
      await _sendAck(
        message.endpointId,
        OrderAck.rejected(
          orderId: request.orderId,
          reason: P2pAckReason.invalid,
        ),
      );
      return;
    }

    final NewOrderDecision decision = decideNewOrder(
      request: request,
      existingOrder: existing,
      menusById: menusById,
      now: _now(),
      acceptingOrders: _warungOpen,
      expectedTableNumber:
          service.connectedClients[message.endpointId]?.tableNumber,
      proofFilePath: message.filePath,
    );

    switch (decision) {
      case NewOrderDuplicate(existing: final OrderModel order):
        await _answerDuplicate(message, order);
      case NewOrderReject(
        reason: final String reason,
        message: final String why,
      ):
        developer.log(
          'NEW_ORDER ${request.orderId} ditolak: $why',
          name: 'KasirProvider',
        );
        await _deleteFile(message.filePath);
        await _sendAck(
          message.endpointId,
          OrderAck.rejected(orderId: request.orderId, reason: reason),
        );
      case NewOrderAccept(order: final OrderModel order):
        await _saveAcceptedOrder(message, order);
    }
  }

  Future<void> _saveAcceptedOrder(
    P2pIncomingMessage message,
    OrderModel order,
  ) async {
    try {
      await _db.insertOrder(order);
    } on DuplicateOrderException {
      // Balapan langka: pesanan baru saja disimpan oleh proses lain.
      final OrderModel? stored = await _db.getOrder(order.id);
      if (stored != null) {
        await _answerDuplicate(message, stored);
        return;
      }
    } on KasirException catch (e) {
      _setP2pError(e.message);
      await _deleteFile(message.filePath);
      await _sendAck(
        message.endpointId,
        OrderAck.rejected(orderId: order.id, reason: P2pAckReason.invalid),
      );
      return;
    }
    // Bukti hanya disimpan untuk QRIS; file tak terpakai dihapus.
    if (order.paymentProofPath == null) {
      await _deleteFile(message.filePath);
    }
    _orderEndpoints[order.id] = message.endpointId;
    await _sendAck(
      message.endpointId,
      OrderAck.accepted(
        orderId: order.id,
        status: order.status,
        totalAmount: order.totalAmount,
      ),
    );
    await _refreshOrdersIfLoggedIn();
  }

  /// Idempoten: tidak menyimpan ulang; membalas dengan status SAAT INI.
  Future<void> _answerDuplicate(
    P2pIncomingMessage message,
    OrderModel existing,
  ) async {
    await _deleteFile(message.filePath);
    _orderEndpoints[existing.id] = message.endpointId;
    await _sendAck(
      message.endpointId,
      OrderAck.accepted(
        orderId: existing.id,
        status: existing.status,
        totalAmount: existing.totalAmount,
      ),
    );
  }

  Future<void> _handleReconnect(P2pIncomingMessage message) async {
    final NearbyP2PService? service = _p2p;
    final Object? rawId = message.data['orderId'];
    if (service == null || rawId is! String || rawId.isEmpty) {
      return;
    }
    final OrderModel? order;
    try {
      order = await _db.getOrder(
        rawId,
      ); // status dibaca dari SQLite, bukan memori
    } on KasirException catch (e) {
      _setP2pError(e.message);
      return;
    }
    if (order == null) {
      // Pesanan tidak dikenal (mis. data Kasir terhapus): beri tahu Client.
      await _sendAck(
        message.endpointId,
        OrderAck.rejected(orderId: rawId, reason: P2pAckReason.invalid),
      );
      return;
    }
    final String? table =
        service.connectedClients[message.endpointId]?.tableNumber;
    if (table != null && table != order.tableNumber) {
      developer.log(
        'RECONNECT_SESSION ditolak: meja $table bukan pemilik pesanan $rawId.',
        name: 'KasirProvider',
      );
      await _sendAck(
        message.endpointId,
        OrderAck.rejected(orderId: rawId, reason: P2pAckReason.invalid),
      );
      return;
    }
    _orderEndpoints[order.id] = message.endpointId;
    await service.sendMessage(
      message.endpointId,
      P2pMessageType.statusUpdate,
      <String, dynamic>{'orderId': order.id, 'status': order.status},
    );
  }

  Future<void> _sendAck(String endpointId, OrderAck ack) async {
    await _p2p?.sendMessage(endpointId, P2pMessageType.orderAck, ack.toJson());
  }

  Future<void> _deleteFile(String? path) async {
    if (path == null) {
      return;
    }
    try {
      final File file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      developer.log('Gagal menghapus file: $e', name: 'KasirProvider');
    }
  }

  // ===========================================================================
  // Status pesanan
  // ===========================================================================

  /// Memajukan pesanan satu langkah (PENDING, COOKING, READY, COMPLETED).
  /// Mengembalikan pesan error, atau null bila sukses.
  Future<String?> advanceOrder(String orderId) async {
    if (_busyOrders.contains(orderId)) {
      return 'Pesanan sedang diproses.';
    }
    _busyOrders.add(orderId);
    _notify();
    try {
      final String? current = await _db.getOrderStatus(orderId);
      if (current == null) {
        return 'Pesanan tidak ditemukan.';
      }
      final String? next = OrderStatus.next(current);
      if (next == null) {
        return 'Pesanan ini sudah selesai.';
      }
      return await _applyStatus(orderId, next);
    } on KasirException catch (e) {
      return e.message;
    } finally {
      _busyOrders.remove(orderId);
      _notify();
    }
  }

  /// Mengubah status ke [newStatus]. Hanya langkah maju satu tingkat yang sah;
  /// loncat atau mundur ditolak dan tidak mengirim apa pun ke Client.
  Future<String?> updateOrderStatus(String orderId, String newStatus) async {
    try {
      return await _applyStatus(orderId, newStatus);
    } on KasirException catch (e) {
      return e.message;
    }
  }

  Future<String?> _applyStatus(String orderId, String newStatus) async {
    await _db.updateOrderStatus(orderId, newStatus); // melempar bila tidak sah
    await _sendStatusUpdate(orderId, newStatus);
    await _refreshOrdersIfLoggedIn();
    return null;
  }

  /// STATUS_UPDATE ke endpoint yang terkait pesanan (bila sedang terhubung).
  Future<void> _sendStatusUpdate(String orderId, String status) async {
    final String? endpointId = _orderEndpoints[orderId];
    if (endpointId == null) {
      return; // Client terputus; ia menerima status lewat RECONNECT_SESSION.
    }
    await _p2p?.sendMessage(
      endpointId,
      P2pMessageType.statusUpdate,
      <String, dynamic>{'orderId': orderId, 'status': status},
    );
    if (status == OrderStatus.completed) {
      _orderEndpoints.remove(orderId);
    }
  }

  // ===========================================================================
  // Tutup Buku
  // ===========================================================================

  /// Memuat ringkasan belum sinkron dan 5 menu terlaris hari ini.
  Future<void> refreshClosing() async {
    if (_disposed) {
      return;
    }
    try {
      final List<OrderModel> unsynced = await _db.getUnsyncedOrders();
      final List<TopMenu> top = await _db.getTopMenusToday(limit: 5);
      _unsyncedCount = unsynced.length;
      _unsyncedTotal = unsynced.fold<int>(
        0,
        (int sum, OrderModel o) => sum + o.totalAmount,
      );
      _unsyncedActiveCount = unsynced
          .where((OrderModel o) => o.status != OrderStatus.completed)
          .length;
      _topMenus = top;
      _closingError = null;
    } on KasirException catch (e) {
      _closingError = e.message;
    } catch (e) {
      developer.log('refreshClosing gagal: $e', name: 'KasirProvider');
      _closingError =
          'Gagal memuat ringkasan Tutup Buku. Tarik layar untuk '
          'memuat ulang.';
    }
    _notify();
  }

  /// Menjalankan Tutup Buku: sinkronkan semua pesanan belum sinkron ke cloud.
  /// Hasilnya ada di [lastSyncReport]; progres di [syncProgress].
  Future<void> startTutupBuku() async {
    final String? id = _config?.warungId;
    if (_isSyncing || !_loggedIn || id == null) {
      return;
    }
    _isSyncing = true;
    _lastSyncReport = null;
    _syncProgress = null;
    _notify();
    try {
      _lastSyncReport = await _sync.syncUnsynced(
        warungId: id,
        onProgress: (SyncProgress progress) {
          _syncProgress = progress;
          _notify();
        },
      );
    } catch (e) {
      developer.log('Tutup Buku gagal: $e', name: 'KasirProvider');
      _lastSyncReport = SyncReport.fatal(
        totalPending: 0,
        message:
            'Terjadi kesalahan tak terduga saat sinkronisasi. '
            'Data pesanan tetap aman di perangkat ini. Coba lagi.',
        kind: CloudErrorKind.unknown,
      );
    } finally {
      _isSyncing = false;
      _syncProgress = null;
    }
    if (_loggedIn) {
      await refreshClosing();
    } else {
      _notify();
    }
  }

  /// Menutup kartu hasil sinkronisasi.
  void dismissSyncReport() {
    if (_lastSyncReport != null) {
      _lastSyncReport = null;
      _notify();
    }
  }

  // ===========================================================================
  // Jeda PIN
  // ===========================================================================

  Future<void> _persistPinState() async {
    try {
      await _pinStore.save(
        PinAttemptState(
          failedAttempts: _failedAttempts,
          lockedUntil: _lockedUntil,
        ),
      );
    } catch (e) {
      developer.log('Gagal menyimpan status PIN: $e', name: 'KasirProvider');
    }
  }

  void _expireLockIfNeeded() {
    if (_lockedUntil != null && !isLocked) {
      _lockedUntil = null;
      _failedAttempts = 0;
      _stopLockTimer();
      unawaited(_persistPinState());
      _notify();
    }
  }

  void _startLockTimer() {
    _lockTimer?.cancel();
    _lockTimer = Timer.periodic(const Duration(seconds: 1), (Timer timer) {
      if (!isLocked) {
        _expireLockIfNeeded();
        timer.cancel();
        _lockTimer = null;
      } else {
        _notify(); // memperbarui hitung mundur di layar
      }
    });
  }

  void _stopLockTimer() {
    _lockTimer?.cancel();
    _lockTimer = null;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stopLockTimer();
    unawaited(_messageSub?.cancel());
    unawaited(_connectionSub?.cancel());
    unawaited(_errorSub?.cancel());
    if (_warungOpen) {
      unawaited(_disableWakelockQuietly());
    }
    unawaited(_p2p?.dispose());
    super.dispose();
  }
}
