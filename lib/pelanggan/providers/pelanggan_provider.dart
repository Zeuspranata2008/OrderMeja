import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../shared/constants/p2p_protocol.dart';
import '../../shared/models/menu_model.dart';
import '../../shared/models/order_item_model.dart';
import '../../shared/models/order_model.dart';
import '../../shared/services/menu_sync_codec.dart';
import '../../shared/services/nearby_p2p_service.dart';
import '../data/cart.dart';
import '../data/order_messages.dart';
import '../data/proof_compressor.dart';
import '../data/session_storage.dart';

/// Tahap menghubungkan Pelanggan ke Kasir.
enum ConnectPhase {
  /// Belum/tidak sedang menghubungkan.
  idle,

  /// Mencari dan menyambung ke Kasir.
  connecting,

  /// Sudah tersambung; menunggu daftar menu lengkap (semua part MENU_SYNC).
  waitingMenu,

  /// Siap: tersambung dan menu sudah diterima.
  ready,

  /// Gagal; lihat [PelangganProvider.connectError].
  failed,
}

/// Tahap pengiriman pesanan.
enum SubmitPhase { idle, sending, failed }

/// Hasil satu percobaan kirim pesanan.
enum SubmitResult {
  /// Kasir menerima pesanan (ORDER_ACK accepted).
  accepted,

  /// Kasir menolak (ORDER_ACK rejected); lihat pesan error.
  rejected,

  /// Tidak ada balasan dalam batas waktu. Mengirim ulang memakai orderId yang
  /// sama sehingga tidak pernah menghasilkan pesanan ganda.
  noResponse,

  /// Gagal mengirim (tidak terhubung, file bukti gagal terkirim).
  sendFailed,

  /// Data pesanan tidak memenuhi syarat (keranjang kosong, menu habis, ...).
  invalid,

  /// Pengiriman sebelumnya masih berjalan.
  busy,
}

/// Pesanan yang sedang dilacak.
class ActiveOrder {
  const ActiveOrder({
    required this.orderId,
    required this.warungId,
    required this.tableNumber,
    required this.status,
    required this.items,
    required this.totalAmount,
    this.paymentMethod,
  });

  factory ActiveOrder.fromSession(ActiveSession session) {
    return ActiveOrder(
      orderId: session.orderId,
      warungId: session.warungId,
      tableNumber: session.tableNumber,
      status: session.status,
      items: session.items,
      totalAmount: session.totalAmount,
    );
  }

  final String orderId;
  final String warungId;
  final String tableNumber;
  final String status;
  final List<OrderItemModel> items;
  final int totalAmount;

  /// Hanya diketahui untuk pesanan yang dibuat pada sesi aplikasi ini.
  final String? paymentMethod;

  bool get isCompleted => status == OrderStatus.completed;

  bool get isQris => paymentMethod == PaymentMethod.qris;

  ActiveOrder copyWith({String? status}) {
    return ActiveOrder(
      orderId: orderId,
      warungId: warungId,
      tableNumber: tableNumber,
      status: status ?? this.status,
      items: items,
      totalAmount: totalAmount,
      paymentMethod: paymentMethod,
    );
  }

  ActiveSession toSession() {
    return ActiveSession(
      orderId: orderId,
      warungId: warungId,
      tableNumber: tableNumber,
      status: status,
      items: items,
    );
  }
}

class _PendingSubmission {
  _PendingSubmission(this.orderId, this.signature);

  final String orderId;
  final String signature;
}

/// State Pelanggan: koneksi ke Kasir (Client P2P), menu, QRIS, keranjang,
/// pesanan aktif, dan pemulihan sesi. Tidak mengimpor modul Kasir maupun Firebase.
class PelangganProvider extends ChangeNotifier {
  PelangganProvider({
    required NearbyP2PService service,
    SessionStorage? storage,
    ProofCompressor? compressor,
    String Function()? idGenerator,
    this.menuWaitTimeout = const Duration(seconds: 20),
    this.ackTimeoutCash = const Duration(seconds: 15),
    this.ackTimeoutQris = const Duration(seconds: 40),
  }) : // ignore: prefer_initializing_formals
       _service = service,
       _storage = storage ?? const SessionStorage(),
       _compressor = compressor ?? ProofCompressor(),
       _newId = idGenerator ?? (() => const Uuid().v4()) {
    _messageSub = _service.messages.listen(_onMessage);
    _connectionSub = _service.connectionEvents.listen(_onConnectionEvent);
    _stateSub = _service.clientStates.listen((_) => _notify());
  }

  final NearbyP2PService _service;
  final SessionStorage _storage;
  final ProofCompressor _compressor;
  final String Function() _newId;

  /// Batas tunggu daftar menu lengkap setelah tersambung.
  final Duration menuWaitTimeout;

  /// Batas tunggu ORDER_ACK untuk pembayaran tunai.
  final Duration ackTimeoutCash;

  /// Batas tunggu ORDER_ACK untuk QRIS (Kasir menunggu file bukti sampai 30 detik).
  final Duration ackTimeoutQris;

  late final StreamSubscription<P2pIncomingMessage> _messageSub;
  late final StreamSubscription<P2pConnectionEvent> _connectionSub;
  late final StreamSubscription<P2pClientState> _stateSub;

  bool _disposed = false;

  // ---- Koneksi dan menu ----
  ConnectPhase _phase = ConnectPhase.idle;
  String? _connectError;
  String? _warungId;
  String? _tableNumber;
  String _warungName = '';
  List<MenuModel> _menus = const <MenuModel>[];
  String? _qrisPath;
  bool _menuReceived = false;
  Completer<void>? _menuWaiter;

  // ---- Keranjang dan pesanan ----
  final Cart _cart = Cart();
  ActiveOrder? _activeOrder;
  ActiveSession? _savedSession;
  SubmitPhase _submitPhase = SubmitPhase.idle;
  String? _submitError;
  _PendingSubmission? _pending;
  final Map<String, Completer<OrderAck>> _ackWaiters =
      <String, Completer<OrderAck>>{};
  bool _recovering = false;

  // ===========================================================================
  // State
  // ===========================================================================

  ConnectPhase get phase => _phase;

  /// Pesan error koneksi terakhir (Bahasa Indonesia).
  String? get connectError => _connectError;

  String? get warungId => _warungId;

  String? get tableNumber => _tableNumber;

  /// Nama warung dari MENU_SYNC (kosong bila belum diterima).
  String get warungName => _warungName;

  List<MenuModel> get menus => _menus;

  /// Path file gambar QRIS yang diterima dari Kasir (null bila belum ada).
  String? get qrisPath => _qrisPath;

  Cart get cart => _cart;

  ActiveOrder? get activeOrder => _activeOrder;

  /// Sesi tersimpan yang belum selesai (untuk tombol "Lanjutkan Pesanan Terakhir").
  ActiveSession? get savedSession => _savedSession;

  SubmitPhase get submitPhase => _submitPhase;

  String? get submitError => _submitError;

  /// True bila percobaan kirim berikutnya akan memakai orderId yang sama.
  bool get canRetrySubmit => _pending != null;

  /// Status tautan P2P ke Kasir.
  P2pClientState get linkState => _service.clientState;

  bool get isConnected => linkState == P2pClientState.connected;

  // ===========================================================================
  // Inisialisasi dan sesi
  // ===========================================================================

  /// Membaca sesi tersimpan (bila ada) agar layar scan dapat menawarkan
  /// "Lanjutkan Pesanan Terakhir".
  Future<void> init() async {
    try {
      _savedSession = await _storage.load();
    } catch (e) {
      developer.log('Gagal membaca sesi: $e', name: 'PelangganProvider');
      _savedSession = null;
    }
    _notify();
  }

  /// Menghapus sesi tersimpan dan pelacakan pesanan.
  Future<void> forgetSession() async {
    try {
      await _storage.clear();
    } catch (e) {
      developer.log('Gagal menghapus sesi: $e', name: 'PelangganProvider');
    }
    _savedSession = null;
    _activeOrder = null;
    _notify();
  }

  /// Mengakhiri pelacakan setelah pesanan selesai (tetap tersambung).
  void finishOrder() {
    _activeOrder = null;
    _savedSession = null;
    _notify();
  }

  // ===========================================================================
  // Menghubungkan ke Kasir
  // ===========================================================================

  /// Menyambung ke meja dari QR yang valid. [ensurePermissions] dipasok UI
  /// (dialog izin butuh BuildContext). Mengembalikan true bila tersambung dan
  /// daftar menu lengkap sudah diterima.
  Future<bool> connectToTable(
    String warungId,
    String tableNumber, {
    required Future<bool> Function() ensurePermissions,
  }) async {
    if (_phase == ConnectPhase.connecting ||
        _phase == ConnectPhase.waitingMenu) {
      return false;
    }
    final bool sameTable = _warungId == warungId && _tableNumber == tableNumber;
    _warungId = warungId;
    _tableNumber = tableNumber;
    if (!sameTable) {
      await _clearTableData();
    }
    return _connectFlow(ensurePermissions, waitForMenu: true);
  }

  /// Mencoba lagi menyambung ke meja yang sama (tombol "Coba Lagi").
  Future<bool> retryConnect({
    required Future<bool> Function() ensurePermissions,
  }) async {
    if (_warungId == null || _tableNumber == null) {
      return false;
    }
    if (_phase == ConnectPhase.connecting ||
        _phase == ConnectPhase.waitingMenu) {
      return false;
    }
    final bool resuming = _activeOrder != null && !_activeOrder!.isCompleted;
    return _connectFlow(ensurePermissions, waitForMenu: !resuming);
  }

  /// Melanjutkan pesanan dari sesi tersimpan: menyambung ke Kasir lalu
  /// mengirim RECONNECT_SESSION (dikirim otomatis saat tersambung).
  Future<bool> resumeSavedSession({
    required Future<bool> Function() ensurePermissions,
  }) async {
    final ActiveSession? session = _savedSession;
    if (session == null) {
      return false;
    }
    if (_phase == ConnectPhase.connecting ||
        _phase == ConnectPhase.waitingMenu) {
      return false;
    }
    final bool sameTable =
        _warungId == session.warungId && _tableNumber == session.tableNumber;
    _warungId = session.warungId;
    _tableNumber = session.tableNumber;
    if (!sameTable) {
      await _clearTableData();
    }
    _activeOrder ??= ActiveOrder.fromSession(session);
    return _connectFlow(ensurePermissions, waitForMenu: false);
  }

  Future<bool> _connectFlow(
    Future<bool> Function() ensurePermissions, {
    required bool waitForMenu,
  }) async {
    _setPhase(ConnectPhase.connecting);
    bool granted;
    try {
      granted = await ensurePermissions();
    } catch (e) {
      developer.log('Pemeriksaan izin gagal: $e', name: 'PelangganProvider');
      granted = false;
    }
    if (!granted) {
      _fail(
        'Izin Bluetooth, Wi-Fi, dan Lokasi diperlukan untuk terhubung ke '
        'Kasir. Berikan izin lalu coba lagi.',
      );
      return false;
    }

    _menuReceived = false;
    final bool connected = await _service.connect(
      warungId: _warungId!,
      tableNumber: _tableNumber!,
    );
    if (_disposed) {
      return false;
    }
    if (!connected) {
      _fail(
        'Kasir belum membuka warung atau terlalu jauh. Pastikan Kasir sudah '
        'menyalakan "Buka Warung" dan dekatkan HP Anda, lalu coba lagi.',
      );
      return false;
    }

    if (waitForMenu && !_menuReceived) {
      _setPhase(ConnectPhase.waitingMenu);
      final Completer<void> waiter = _menuWaiter = Completer<void>();
      try {
        await waiter.future.timeout(menuWaitTimeout);
      } on TimeoutException {
        await _service.disconnectClient();
        _fail('Daftar menu dari Kasir belum diterima. Silakan coba lagi.');
        return false;
      } finally {
        if (identical(_menuWaiter, waiter)) {
          _menuWaiter = null;
        }
      }
    }
    _connectError = null;
    _setPhase(ConnectPhase.ready);
    return true;
  }

  /// Membatalkan percobaan menyambung yang sedang berjalan.
  Future<void> cancelConnect() async {
    await _service.disconnectClient();
    final Completer<void>? waiter = _menuWaiter;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
    _menuWaiter = null;
    _connectError = null;
    _setPhase(ConnectPhase.idle);
  }

  /// Keluar dari meja (kembali ke layar scan). Sesi pesanan tidak dihapus.
  Future<void> leaveTable() async {
    await _service.disconnectClient();
    await _clearTableData();
    _warungId = _activeOrder?.warungId;
    _tableNumber = _activeOrder?.tableNumber;
    _connectError = null;
    _setPhase(ConnectPhase.idle);
  }

  Future<void> _clearTableData() async {
    _menus = const <MenuModel>[];
    _warungName = '';
    _cart.clear();
    _pending = null;
    _submitError = null;
    _submitPhase = SubmitPhase.idle;
    final String? oldQris = _qrisPath;
    _qrisPath = null;
    await _deleteFile(oldQris);
  }

  void _fail(String message) {
    _connectError = message;
    _setPhase(ConnectPhase.failed);
  }

  // ===========================================================================
  // Keranjang
  // ===========================================================================

  /// Menambah satu porsi. False bila menu habis atau sudah mencapai batas.
  bool addToCart(MenuModel menu) {
    final bool added = _cart.add(menu);
    _notify();
    return added;
  }

  void removeFromCart(String menuId) {
    _cart.remove(menuId);
    _notify();
  }

  void removeCartLine(String menuId) {
    _cart.removeLine(menuId);
    _notify();
  }

  void setNotes(String menuId, String notes) {
    _cart.setNotes(menuId, notes);
    _notify();
  }

  // ===========================================================================
  // Kirim pesanan
  // ===========================================================================

  /// Mengompres foto bukti pembayaran hingga < 300 KB. Melempar
  /// [ProofCompressionException] berpesan Bahasa Indonesia bila gagal.
  Future<String> prepareProof(String sourcePath) =>
      _compressor.compress(sourcePath);

  /// Mengirim pesanan: foto bukti dulu (bila QRIS), lalu NEW_ORDER. Sesi baru
  /// disimpan SETELAH ORDER_ACK diterima. Bila balasan tidak datang, mengirim
  /// ulang memakai orderId yang sama (idempoten di Kasir).
  Future<SubmitResult> submitOrder({
    required String paymentMethod,
    String? proofPath,
  }) async {
    if (_submitPhase == SubmitPhase.sending) {
      return SubmitResult.busy;
    }
    final String? warungId = _warungId;
    final String? table = _tableNumber;
    if (_cart.isEmpty) {
      return _submitFail('Keranjang masih kosong.', SubmitResult.invalid);
    }
    if (_cart.hasBlockedLines) {
      return _submitFail(
        'Ada menu di keranjang yang sedang habis atau sudah tidak tersedia. '
        'Hapus dulu dari keranjang.',
        SubmitResult.invalid,
      );
    }
    if (!PaymentMethod.isValid(paymentMethod)) {
      return _submitFail(
        'Metode pembayaran tidak valid.',
        SubmitResult.invalid,
      );
    }
    final bool isQris = paymentMethod == PaymentMethod.qris;
    if (isQris && (proofPath == null || proofPath.isEmpty)) {
      return _submitFail(
        'Foto bukti pembayaran wajib dilampirkan untuk QRIS.',
        SubmitResult.invalid,
      );
    }
    final String? host = _service.hostEndpointId;
    if (warungId == null || table == null || host == null || !isConnected) {
      return _submitFail(
        'Tidak terhubung ke Kasir. Dekatkan HP Anda ke Kasir lalu coba lagi.',
        SubmitResult.sendFailed,
      );
    }

    _submitPhase = SubmitPhase.sending;
    _submitError = null;
    _notify();
    try {
      return await _sendOrder(
        warungId: warungId,
        table: table,
        host: host,
        paymentMethod: paymentMethod,
        proofPath: proofPath,
      );
    } catch (e, st) {
      // Jangan biarkan fase "sending" menggantung: layar Checkout terkunci.
      developer.log(
        'submitOrder gagal tak terduga: $e',
        name: 'PelangganProvider',
        error: e,
        stackTrace: st,
      );
      final String? orderId = _pending?.orderId;
      if (orderId != null) {
        _ackWaiters.remove(orderId);
      }
      return _submitFail(
        'Terjadi kesalahan saat mengirim pesanan. Silakan coba lagi; pesanan '
        'tidak akan ganda.',
        SubmitResult.sendFailed,
      );
    }
  }

  Future<SubmitResult> _sendOrder({
    required String warungId,
    required String table,
    required String host,
    required String paymentMethod,
    String? proofPath,
  }) async {
    final bool isQris = paymentMethod == PaymentMethod.qris;
    final String signature =
        '${_cart.signature}#$paymentMethod#${proofPath ?? ''}';
    final _PendingSubmission pending =
        (_pending != null && _pending!.signature == signature)
        ? _pending!
        : _PendingSubmission(_newId(), signature);
    _pending = pending;

    // 1. File bukti lebih dulu (QRIS).
    int? proofId;
    if (isQris) {
      proofId = await _service.sendFile(host, proofPath!);
      if (proofId == null) {
        return _submitFail(
          'Foto bukti pembayaran gagal dikirim ke Kasir. Coba lagi.',
          SubmitResult.sendFailed,
        );
      }
    }

    // 2. NEW_ORDER.
    final NewOrderRequest request = NewOrderRequest(
      orderId: pending.orderId,
      tableNumber: table,
      paymentMethod: paymentMethod,
      items: _cart.toRequestLines(),
      proofFilePayloadId: proofId,
    );
    final Completer<OrderAck> waiter = Completer<OrderAck>();
    _ackWaiters[pending.orderId] = waiter;
    final bool sent = await _service.sendToHost(
      P2pMessageType.newOrder,
      request.toJson(),
    );
    if (!sent) {
      _ackWaiters.remove(pending.orderId);
      return _submitFail(
        'Pesanan gagal dikirim ke Kasir. Coba lagi.',
        SubmitResult.sendFailed,
      );
    }

    // 3. Tunggu ORDER_ACK.
    final OrderAck ack;
    try {
      ack = await waiter.future.timeout(
        isQris ? ackTimeoutQris : ackTimeoutCash,
      );
    } on TimeoutException {
      _ackWaiters.remove(pending.orderId);
      return _submitFail(
        'Kasir belum merespons. Pesanan Anda mungkin belum diterima; tekan '
        '"Kirim Ulang" (tidak akan membuat pesanan ganda).',
        SubmitResult.noResponse,
      );
    }
    if (_disposed) {
      return SubmitResult.sendFailed;
    }

    if (!ack.accepted) {
      _pending =
          null; // Kasir tidak menyimpan; percobaan berikutnya pakai id baru.
      return _submitFail(
        ackRejectionMessage(
          ack.reason,
          unavailableNames: <String>[
            for (final CartLine line in _cart.blockedLines) line.menu.name,
          ],
        ),
        SubmitResult.rejected,
      );
    }
    await _onOrderAccepted(
      ack,
      pending.orderId,
      paymentMethod,
      warungId: warungId,
      table: table,
    );
    return SubmitResult.accepted;
  }

  SubmitResult _submitFail(String message, SubmitResult result) {
    _submitPhase = SubmitPhase.failed;
    _submitError = message;
    _notify();
    return result;
  }

  Future<void> _onOrderAccepted(
    OrderAck ack,
    String orderId,
    String paymentMethod, {
    required String warungId,
    required String table,
  }) async {
    final List<OrderItemModel> items = <OrderItemModel>[
      for (int i = 0; i < _cart.lines.length; i++)
        OrderItemModel(
          id: '${orderId}_$i',
          orderId: orderId,
          menuId: _cart.lines[i].menu.id,
          menuName: _cart.lines[i].menu.name,
          qty: _cart.lines[i].qty,
          price: _cart.lines[i].menu.price,
          notes: _cart.lines[i].notes,
        ),
    ];
    final ActiveOrder order = ActiveOrder(
      orderId: orderId,
      warungId: warungId,
      tableNumber: table,
      status: ack.status,
      items: items,
      totalAmount: ack.totalAmount,
      paymentMethod: paymentMethod,
    );
    // Sesi disimpan SETELAH ORDER_ACK diterima.
    try {
      await _storage.save(order.toSession());
    } catch (e) {
      developer.log('Gagal menyimpan sesi: $e', name: 'PelangganProvider');
    }
    _activeOrder = order;
    _savedSession = order.isCompleted ? null : order.toSession();
    _cart.clear();
    _pending = null;
    _submitPhase = SubmitPhase.idle;
    _submitError = null;
    _notify();
  }

  // ===========================================================================
  // Pesan dari Kasir
  // ===========================================================================

  void _onMessage(P2pIncomingMessage message) {
    switch (message.type) {
      case P2pMessageType.menuSync:
        _runGuarded(() => _handleMenuSync(message), 'MENU_SYNC');
        break;
      case P2pMessageType.orderAck:
        _runGuarded(() => _handleAck(message), 'ORDER_ACK');
        break;
      case P2pMessageType.statusUpdate:
        _runGuarded(() => _handleStatusUpdate(message), 'STATUS_UPDATE');
        break;
      default:
        break;
    }
  }

  /// Menjalankan penanganan pesan tanpa menunggu, tetapi error-nya tidak
  /// pernah lolos sebagai exception tak tertangani.
  void _runGuarded(Future<void> Function() task, String label) {
    unawaited(() async {
      try {
        await task();
      } catch (e, st) {
        developer.log(
          'Gagal memproses $label: $e',
          name: 'PelangganProvider',
          error: e,
          stackTrace: st,
        );
      }
    }());
  }

  Future<void> _handleMenuSync(P2pIncomingMessage message) async {
    final MenuSyncData data;
    try {
      data = MenuSyncData.fromJson(message.data);
    } on FormatException catch (e) {
      developer.log(
        'MENU_SYNC tidak valid: ${e.message}',
        name: 'PelangganProvider',
      );
      return;
    }
    _menus = data.menus;
    if (data.warungName.isNotEmpty) {
      _warungName = data.warungName;
    }
    final String? newQris = message.filePath;
    if (newQris != null) {
      final String? old = _qrisPath;
      _qrisPath = newQris;
      if (old != null && old != newQris) {
        await _deleteFile(old);
      }
    }
    _cart.syncWith(_menus);
    _menuReceived = true;
    final Completer<void>? waiter = _menuWaiter;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
    _notify();
  }

  Future<void> _handleAck(P2pIncomingMessage message) async {
    final OrderAck ack;
    try {
      ack = OrderAck.fromJson(message.data);
    } on FormatException {
      return;
    }
    final Completer<OrderAck>? waiter = _ackWaiters.remove(ack.orderId);
    if (waiter != null) {
      if (!waiter.isCompleted) {
        waiter.complete(ack);
      }
      return;
    }
    final ActiveOrder? order = _activeOrder;
    if (order == null || order.orderId != ack.orderId) {
      return;
    }
    if (!ack.accepted) {
      // Jawaban RECONNECT_SESSION untuk pesanan yang tidak dikenal Kasir.
      developer.log(
        'Kasir tidak mengenal pesanan ${order.orderId}',
        name: 'PelangganProvider',
      );
      await forgetSession();
      return;
    }
    await _applyStatus(ack.status);
  }

  Future<void> _handleStatusUpdate(P2pIncomingMessage message) async {
    final Object? orderId = message.data['orderId'];
    final Object? status = message.data['status'];
    final ActiveOrder? order = _activeOrder;
    if (order == null ||
        orderId != order.orderId ||
        status is! String ||
        !OrderStatus.isValid(status)) {
      return;
    }
    await _applyStatus(status);
  }

  /// Menerapkan status baru; status tidak boleh mundur.
  Future<void> _applyStatus(String status) async {
    final ActiveOrder? order = _activeOrder;
    if (order == null) {
      return;
    }
    if (OrderStatus.flow.indexOf(status) <
        OrderStatus.flow.indexOf(order.status)) {
      return;
    }
    if (status != order.status) {
      _activeOrder = order.copyWith(status: status);
      try {
        await _storage.updateStatus(status); // COMPLETED menghapus sesi
      } catch (e) {
        developer.log('Gagal memperbarui sesi: $e', name: 'PelangganProvider');
      }
      _savedSession = _activeOrder!.isCompleted
          ? null
          : _activeOrder!.toSession();
    }
    _notify();
  }

  // ===========================================================================
  // Pemulihan koneksi (kembali dari MBanking / E-Wallet)
  // ===========================================================================

  bool get _shouldRecoverOrder {
    final ActiveOrder? order = _activeOrder;
    return order != null &&
        !order.isCompleted &&
        order.warungId == _warungId &&
        order.tableNumber == _tableNumber;
  }

  void _onConnectionEvent(P2pConnectionEvent event) {
    if (event.status == P2pConnectionStatus.connected && _shouldRecoverOrder) {
      unawaited(_sendReconnectSession());
    }
    _notify();
  }

  Future<void> _sendReconnectSession() async {
    final ActiveOrder? order = _activeOrder;
    if (order == null) {
      return;
    }
    await _service.sendToHost(
      P2pMessageType.reconnectSession,
      <String, dynamic>{'orderId': order.orderId},
    );
  }

  /// Dipanggil saat aplikasi kembali ke latar depan (AppLifecycleState.resumed):
  /// menyambung ulang P2P ke warung_id bila terputus, lalu mengirim
  /// RECONNECT_SESSION agar status pesanan diperbarui dari Kasir.
  Future<void> onAppResumed() async {
    final ActiveOrder? order = _activeOrder;
    if (_recovering || order == null || order.isCompleted) {
      return;
    }
    _recovering = true;
    try {
      _warungId = order.warungId;
      _tableNumber = order.tableNumber;
      if (isConnected && _service.hostEndpointId != null) {
        await _sendReconnectSession();
      } else {
        // RECONNECT_SESSION dikirim otomatis saat event tersambung.
        await _service.connectWithRetry(
          warungId: order.warungId,
          tableNumber: order.tableNumber,
        );
      }
    } finally {
      _recovering = false;
      _notify();
    }
  }

  // ===========================================================================
  // Util
  // ===========================================================================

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
      developer.log('Gagal menghapus file: $e', name: 'PelangganProvider');
    }
  }

  void _setPhase(ConnectPhase phase) {
    _phase = phase;
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_messageSub.cancel());
    unawaited(_connectionSub.cancel());
    unawaited(_stateSub.cancel());
    for (final MapEntry<String, Completer<OrderAck>> entry
        in _ackWaiters.entries) {
      if (!entry.value.isCompleted) {
        // Membebaskan submitOrder yang masih menunggu (ia mengecek _disposed).
        entry.value.complete(
          OrderAck.rejected(orderId: entry.key, reason: P2pAckReason.invalid),
        );
      }
    }
    _ackWaiters.clear();
    unawaited(_service.dispose());
    super.dispose();
  }
}
