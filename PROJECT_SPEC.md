# PROJECT_SPEC.md — OrderMeja (Versi Final)

## PERAN
Kamu Senior Flutter & Android Engineer. Bangun aplikasi 'OrderMeja': Zero-Server Local POS & Self-Order kafe/warung yang beroperasi tanpa internet. 1 codebase, 2 entry point, 2 Android flavor.
- Flavor `kasir` -> `lib/main_kasir.dart` -> 'OrderMeja Kasir' (P2P Host, PIN offline, sqflite, menu & QRIS, PDF QR meja, sync Firebase saat tutup buku).
- Flavor `pelanggan` -> `lib/main_pelanggan.dart` -> 'OrderMeja' (P2P Client, tanpa login, langsung scanner QR, tanpa database kasir, session recovery).

## ATURAN KERJA (WAJIB)
1. Kerjakan HANYA fase yang diminta. Jangan membuat file milik fase lain.
2. Tulis kode lengkap per file, tanpa placeholder, TODO, atau '...dst'. Sebutkan path tiap file.
3. Tambah dependency dengan `flutter pub add` (versi terbaru yang kompatibel), jangan menebak nomor versi. Jangan pakai package yang butuh `build_runner`.
4. Jangan mengarang API. Jika ragu soal signature suatu package, periksa dokumentasi atau kode sumbernya di pub cache sebelum memakainya.
5. Di akhir fase: jalankan `flutter analyze` dan perbaiki sampai 0 isu, lalu tulis ringkasan: file yang dibuat, asumsi yang diambil, cara menjalankan, cara menguji.
6. Jangan menanyakan hal yang sudah diputuskan di spec ini. Jika ada celah, ambil asumsi paling sederhana dan catat di ringkasan.
7. Null-safety penuh, state management hanya `provider`, semua teks UI Bahasa Indonesia, format Rupiah dengan `intl` (locale `id_ID`, panggil `initializeDateFormatting`).
8. Boleh menambah file helper kecil di folder yang sudah ada jika perlu, tetapi jangan mengubah struktur folder di bawah.

## TARGET
Android saja. `minSdk 26`, `targetSdk 34`. Perangkat wajib punya Google Play Services (syarat `nearby_connections`).

## STRUKTUR FOLDER (tetap)
```text
lib/
  main_kasir.dart
  main_pelanggan.dart
  shared/
    constants/app_theme.dart          (Kasir #1E3A5F, Pelanggan #F26419)
    constants/p2p_protocol.dart       (serviceId, prefix QR, tipe pesan, envelope)
    models/menu_model.dart, order_model.dart, order_item_model.dart
    services/permission_service.dart, nearby_p2p_service.dart
  kasir/
    data/database_helper.dart, firebase_sync_service.dart
    providers/kasir_provider.dart
    screens/kasir_login_screen.dart, kasir_main_screen.dart, live_orders_tab.dart,
            menu_crud_tab.dart, qr_generator_tab.dart, tutup_buku_tab.dart
  pelanggan/
    data/session_storage.dart
    providers/pelanggan_provider.dart
    screens/scan_qr_screen.dart, catalog_screen.dart, checkout_screen.dart,
            order_tracking_screen.dart
```

## PACKAGE
`provider`, `nearby_connections`, `permission_handler`, `mobile_scanner` (API `BarcodeCapture`), `image_picker`, `flutter_image_compress`, `qr_flutter`, `pdf`, `printing`, `sqflite`, `path_provider`, `path`, `shared_preferences`, `intl`, `firebase_core`, `cloud_firestore`, `firebase_storage`, `uuid`, `crypto`, `wakelock_plus`, `device_info_plus`.
Dev: `sqflite_common_ffi` (untuk test database).

## ANDROID FLAVOR
- `flavorDimensions += 'role'`.
- `productFlavors`:
  - `kasir` (`applicationIdSuffix '.kasir'`, `resValue string app_name 'OrderMeja Kasir'`)
  - `pelanggan` (`applicationIdSuffix '.pelanggan'`, `resValue string app_name 'OrderMeja'`)
- `applicationId` dasar: `com.ordermeja.pos`.
- `AndroidManifest` memakai `android:label="@string/app_name"`. Kedua APK harus bisa terpasang bersamaan.
- Sesuaikan dengan template Flutter yang terpasang (`build.gradle.kts` atau `build.gradle`, namespace).
- Perintah:
  - `flutter run --flavor kasir -t lib/main_kasir.dart`
  - `flutter run --flavor pelanggan -t lib/main_pelanggan.dart`
  - `flutter build apk --debug --flavor kasir -t lib/main_kasir.dart` (idem untuk pelanggan)
- Firebase HANYA untuk `kasir`. File `google-services.json` ditaruh di `android/app/src/kasir/`. Plugin `google-services` hanya diterapkan saat task build mengandung `'kasir'` (case-insensitive), sehingga flavor pelanggan tetap bisa build tanpa Firebase. Jika file belum ada, flavor kasir tetap harus bisa build.
- `main_pelanggan.dart` tidak boleh mengimpor atau memanggil Firebase. Di Kasir, `Firebase.initializeApp()` dipanggil malas di dalam `firebase_sync_service` dengan try-catch (bukan di `main`), sehingga app tetap jalan walau Firebase belum dikonfigurasi.

## MANIFEST (lengkap, sertakan `xmlns:tools`)
`CAMERA`; `ACCESS_WIFI_STATE`; `CHANGE_WIFI_STATE`; `ACCESS_COARSE_LOCATION`; `ACCESS_FINE_LOCATION`; `BLUETOOTH` dan `BLUETOOTH_ADMIN` (`maxSdkVersion 30`); `BLUETOOTH_SCAN` (`usesPermissionFlags neverForLocation`); `BLUETOOTH_ADVERTISE`; `BLUETOOTH_CONNECT`; `NEARBY_WIFI_DEVICES` (`usesPermissionFlags neverForLocation`).
Jika discovery gagal di perangkat uji, hapus flag `neverForLocation` dari `BLUETOOTH_SCAN` dan catat di ringkasan.

## PERMISSION RUNTIME (`permission_service`, berdasarkan SDK via `device_info_plus`)
- API 30 ke bawah: `location`.
- API 31-32: `bluetoothScan`, `bluetoothAdvertise`, `bluetoothConnect`, plus `location` (layanan lokasi harus aktif; periksa dan minta pengguna menyalakannya).
- API 33+: `bluetoothScan`, `bluetoothAdvertise`, `bluetoothConnect`, `nearbyWifiDevices`.
- Kamera diminta saat dibutuhkan (scanner Pelanggan, foto menu/bukti bayar).
- Tangani status `denied` dan `permanentlyDenied` dengan dialog yang mengarahkan ke pengaturan app.

## DATABASE KASIR (`sqflite`, `DatabaseHelper`, versi 1 dengan `onCreate` dan `onUpgrade`)
1. `kasir_config`: `id` INTEGER PK, `warung_id` TEXT default `'WARUNG_01'`, `warung_name` TEXT, `pin_code` TEXT (isi: `'salt:hash'`, BUKAN plaintext), `qris_image_path` TEXT nullable.
2. `menus`: `id` TEXT PK, `name` TEXT, `category` TEXT, `price` INTEGER, `image_path` TEXT nullable, `is_available` INTEGER 0/1, `updated_at` TEXT.
3. `tables`: `id` TEXT PK, `warung_id` TEXT, `table_number` TEXT, `qr_payload` TEXT.
4. `orders`: `id` TEXT PK, `table_number` TEXT, `total_amount` INTEGER, `payment_method` TEXT (`'CASH'|'QRIS'`), `payment_proof_path` TEXT nullable, `status` TEXT (`'PENDING'|'COOKING'|'READY'|'COMPLETED'`), `created_at` TEXT (ISO 8601), `is_synced` INTEGER 0/1.
5. `order_items`: `id` TEXT PK, `order_id` TEXT FK, `menu_id` TEXT, `menu_name` TEXT, `qty` INTEGER, `price` INTEGER, `notes` TEXT.
- PIN: SHA-256 dengan salt acak. 5 kali salah berturut-turut -> jeda 30 detik.

## SESSION PELANGGAN (`SharedPreferences`)
Key: `active_order_id`, `active_warung_id`, `active_table_number`, `active_order_status`, `active_items_json`. Dihapus saat status `COMPLETED`.

## PROTOKOL P2P
- `Strategy.P2P_STAR`. `serviceId`: `'com.ordermeja.pos.p2p'`.
- QR meja: `ORDERMEJA|<WARUNG_ID>|<TABLE_NUMBER>`, contoh `ORDERMEJA|WARUNG_01|MEJA_04`. Parser ketat: tepat 3 bagian dan prefix cocok, selain itu dianggap tidak valid.
- Host: `startAdvertising` dengan nama `warung_id`. Client: `startDiscovery`, hanya konek ke endpoint bernama sama dengan `warung_id` dari QR. Endpoint name Client: `'PLG|<WARUNG_ID>|<TABLE>|<id acak pendek>'`. Host menolak koneksi jika `warung_id` berbeda.
- Semua pesan BYTES adalah JSON UTF-8 berbentuk `{'v': 1, 'type': '..', ...}`.
- Tipe pesan:
  1. `MENU_SYNC` (Host -> Client): `{menuVersion, warungName, qrisFilePayloadId?, part, totalParts, menus: [{id, name, category, price, isAvailable}]}`. Maks 24 KB per pesan, dipecah menjadi beberapa part bila perlu; Client menggabungkan sampai semua part lengkap. Dikirim saat Client baru terhubung dan di-broadcast tiap Kasir mengubah menu/harga/stok/QRIS. Jika `qris_image_path` ada, kirim file via `sendFilePayload` LEBIH DULU lalu sertakan `qrisFilePayloadId`. Foto menu TIDAK disinkronkan di v1 (Pelanggan memakai ikon kategori).
  2. `NEW_ORDER` (Client -> Host): `{orderId (uuid v4 dari Client), tableNumber, paymentMethod, items: [{menuId, qty, notes}], proofFilePayloadId?}`. Client tidak mengirim harga sebagai sumber kebenaran. Jika QRIS: foto bukti dikompres < 300 KB (`flutter_image_compress`, turunkan kualitas bertahap), dikirim via `sendFilePayload` SEBELUM `NEW_ORDER`.
  3. `ORDER_ACK` (Host -> Client): `{orderId, accepted, reason?, status, totalAmount}`. `reason`: `MENU_UNAVAILABLE`, `MENU_NOT_FOUND`, `PROOF_TIMEOUT`, `WARUNG_MISMATCH`, `INVALID`.
  4. `RECONNECT_SESSION` (Client -> Host): `{orderId}`. Host memperbarui mapping `orderId -> endpointId` baru dan membalas `STATUS_UPDATE` dari SQLite (bukan dariori).
  5. `STATUS_UPDATE` (Host -> Client spesifik): `{orderId, status}`. Dikirim tiap status berubah.
- Validasi Host untuk `NEW_ORDER`: hitung ulang total dari harga di sqflite; tolak menu yang tidak ada atau `is_available = 0`; idempotent: `orderId` yang sudah ada tidak disimpan ganda, cukup balas `ORDER_ACK` dengan status saat ini.

## TRANSFER FILE (wajib akurat untuk Android 10+ scoped storage)
- Di `NearbyP2PService`: `Map<int, String> _incomingFileUris = {}` dan `Map<int, String> _completedFilePaths = {}`.
- Di callback payload diterima (`onPayLoadRecieved`, sesuai nama di package): jika `PayloadType.FILE`, simpan `_incomingFileUris[payload.id] = payload.uri!`.
- Di `onPayloadTransferUpdate`: jika status `SUCCESS` dan `id` ada di `_incomingFileUris`, pindahkan file ke `getApplicationDocumentsDirectory()` dengan `await Nearby().copyFileAndDeleteOriginal(uri, destPath)`, simpan hasilnya ke `_completedFilePaths[id]`. Jika `FAILURE`/`CANCELED`, bersihkan entri.
- RACE CONDITION: file dan JSON bisa tiba tidak berurutan. `NEW_ORDER` yang `proofFilePayloadId`-nya belum ada di `_completedFilePaths` masuk antrean pending dan diproses saat file selesai; timeout 30 detik -> `ORDER_ACK` ditolak dengan `PROOF_TIMEOUT`. Aturan sama untuk `qrisFilePayloadId` di sisi Client.
- Bersihkan entri map dan file sementara yang tidak terpakai.

## KETAHANAN & KEAMANAN
- Host tidak mempercayai harga/total dari Client.
- Kasir: `wakelock_plus` aktif selama 'Buka Warung' ON, dan tampilkan peringatan `'Biarkan layar Kasir menyala dan app tetap terbuka'`.
- Jika Kasir restart, status order selalu dibaca dari sqflite.
- Semua operasi I/O, database, dan P2P dibungkus `try-catch` dengan pesan error Bahasa Indonesia yang informatif. Tidak boleh ada crash tak tertangani.
- Auto-reconnect Client memakai backoff (mis. 2, 4, 8 detik, maks 5 percobaan).

## ATURAN BISNIS
- Omzet Hari Ini = `SUM(total_amount)` order hari ini (tanggal lokal) dengan status `COOKING`, `READY`, atau `COMPLETED`. `PENDING` tidak dihitung.
- Alur status satu arah: `PENDING -> COOKING -> READY -> COMPLETED`. Tidak boleh loncat atau mundur.
- Menu terlaris = `SUM(qty)` dari `order_items` hari ini, urut menurun, top 5.
- Tutup Buku: sinkronkan order `is_synced = 0` ke Firestore `warungs/{warung_id}/orders/{order_id}` (pakai `set`, idempotent) beserta item dan bukti ke Firebase Storage; ubah `is_synced = 1` per order segera setelah sukses (bukan sekaligus di akhir); error per order dicatat dan ditampilkan.
- Asumsi uji: 1 Host + 3 sampai 5 Client bersamaan.
