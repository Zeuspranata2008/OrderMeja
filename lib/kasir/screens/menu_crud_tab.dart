import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../shared/constants/currency_format.dart';
import '../../shared/models/menu_model.dart';
import '../../shared/services/permission_service.dart';
import '../providers/kasir_provider.dart';
import 'image_viewer_screen.dart';

/// Mengambil gambar dari [source]; mengembalikan path file, atau null bila batal/gagal.
typedef PickImageCallback = Future<String?> Function(ImageSource source);

/// Tab "Menu": kartu QRIS di atas, lalu daftar menu dengan pencarian, filter
/// kategori, switch cepat Tersedia/Habis, serta tambah/edit/hapus menu.
class MenuCrudTab extends StatefulWidget {
  const MenuCrudTab({super.key, this.permissionService, this.imagePicker});

  /// Untuk pengujian; bawaan membuat [PermissionService] sendiri.
  final PermissionService? permissionService;

  /// Untuk pengujian; bawaan membuat [ImagePicker] sendiri.
  final ImagePicker? imagePicker;

  @override
  State<MenuCrudTab> createState() => _MenuCrudTabState();
}

class _MenuCrudTabState extends State<MenuCrudTab> {
  late final PermissionService _permissions =
      widget.permissionService ?? PermissionService();
  late final ImagePicker _picker = widget.imagePicker ?? ImagePicker();
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String? _category;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<String?> _pickImage(ImageSource source) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    if (source == ImageSource.camera) {
      bool granted;
      try {
        granted = await _permissions.ensureCamera(context);
      } catch (_) {
        granted = false;
      }
      if (!granted || !mounted) {
        return null;
      }
    }
    try {
      final picked = await _picker.pickImage(
        source: source,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 90,
      );
      return picked?.path;
    } catch (e) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Gagal membuka kamera atau galeri.')),
      );
      return null;
    }
  }

  Future<void> _toggleAvailability(MenuModel menu, bool value) async {
    final KasirProvider provider = context.read<KasirProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    String? error;
    try {
      error = await provider.setMenuAvailability(menu.id, isAvailable: value);
    } catch (_) {
      error = 'Gagal mengubah ketersediaan menu. Coba lagi.';
    }
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  Future<void> _confirmDelete(MenuModel menu) async {
    final KasirProvider provider = context.read<KasirProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('Hapus Menu?'),
          content: Text('"${menu.name}" akan dihapus dari daftar menu.'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            TextButton(
              key: const Key('confirm_delete'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Hapus'),
            ),
          ],
        );
      },
    );
    if (!(confirmed ?? false)) {
      return;
    }
    String? error;
    try {
      error = await provider.deleteMenu(menu.id);
    } catch (_) {
      error = 'Gagal menghapus menu. Coba lagi.';
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          error ?? 'Menu dihapus dan daftar menu dikirim ke pelanggan.',
        ),
      ),
    );
  }

  Future<void> _openForm(MenuModel? menu, List<String> categories) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return _MenuFormSheet(
          menu: menu,
          categories: categories,
          pickImage: _pickImage,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final KasirProvider provider = context.watch<KasirProvider>();
    final List<MenuModel> menus = provider.menus;
    final List<String> categories =
        <String>{for (final MenuModel m in menus) m.category}.toList()..sort(
          (String a, String b) => a.toLowerCase().compareTo(b.toLowerCase()),
        );
    final String? selected = categories.contains(_category) ? _category : null;
    final String query = _query.trim().toLowerCase();
    final List<MenuModel> filtered = menus.where((MenuModel m) {
      final bool categoryOk = selected == null || m.category == selected;
      final bool queryOk =
          query.isEmpty ||
          m.name.toLowerCase().contains(query) ||
          m.category.toLowerCase().contains(query);
      return categoryOk && queryOk;
    }).toList();

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('add_menu_button'),
        onPressed: () => _openForm(null, categories),
        icon: const Icon(Icons.add),
        label: const Text('Tambah Menu'),
      ),
      body: CustomScrollView(
        slivers: <Widget>[
          SliverToBoxAdapter(child: _QrisCard(pickImage: _pickImage)),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: TextField(
                key: const Key('menu_search'),
                controller: _searchController,
                onChanged: (String value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: 'Cari menu atau kategori',
                  prefixIcon: const Icon(Icons.search),
                  border: const OutlineInputBorder(),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Hapus pencarian',
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Row(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      key: const Key('category_all'),
                      label: const Text('Semua'),
                      selected: selected == null,
                      onSelected: (bool _) => setState(() => _category = null),
                    ),
                  ),
                  for (final String category in categories)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        key: Key('category_$category'),
                        label: Text(category),
                        selected: selected == category,
                        onSelected: (bool _) =>
                            setState(() => _category = category),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (filtered.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  menus.isEmpty
                      ? 'Belum ada menu.\nKetuk "Tambah Menu" untuk memulai.'
                      : 'Tidak ada menu yang cocok.',
                  key: const Key('menu_empty'),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            SliverList(
              delegate: SliverChildBuilderDelegate((
                BuildContext context,
                int index,
              ) {
                final MenuModel menu = filtered[index];
                return _MenuTile(
                  key: ValueKey<String>(menu.id),
                  menu: menu,
                  onToggle: (bool value) => _toggleAvailability(menu, value),
                  onEdit: () => _openForm(menu, categories),
                  onDelete: () => _confirmDelete(menu),
                );
              }, childCount: filtered.length),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 96)),
        ],
      ),
    );
  }
}

// =============================================================================
// Kartu QRIS
// =============================================================================

class _QrisCard extends StatefulWidget {
  const _QrisCard({required this.pickImage});

  final PickImageCallback pickImage;

  @override
  State<_QrisCard> createState() => _QrisCardState();
}

class _QrisCardState extends State<_QrisCard> {
  bool _busy = false;

  Future<ImageSource?> _chooseSource() {
    return showModalBottomSheet<ImageSource>(
      context: context,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                key: const Key('qris_source_gallery'),
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Pilih dari Galeri'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(ImageSource.gallery),
              ),
              ListTile(
                key: const Key('qris_source_camera'),
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('Ambil dengan Kamera'),
                onTap: () => Navigator.of(sheetContext).pop(ImageSource.camera),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _upload() async {
    final KasirProvider provider = context.read<KasirProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final ImageSource? source = await _chooseSource();
    if (source == null || !mounted) {
      return;
    }
    final String? path = await widget.pickImage(source);
    if (path == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    String? error;
    try {
      error = await provider.setQrisImage(path);
    } catch (_) {
      error = 'Gagal menyimpan QRIS. Coba lagi.';
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          error ?? 'QRIS tersimpan dan dikirim ke pelanggan yang terhubung.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String? qrisPath = context.select<KasirProvider, String?>(
      (KasirProvider p) => p.qrisImagePath,
    );
    return Card(
      key: const Key('qris_card'),
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                if (qrisPath != null)
                  GestureDetector(
                    key: const Key('qris_thumb'),
                    onTap: () => ImageViewerScreen.open(
                      context,
                      qrisPath,
                      'QRIS Warung',
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(
                        File(qrisPath),
                        width: 72,
                        height: 72,
                        fit: BoxFit.cover,
                        cacheWidth: 216,
                        errorBuilder:
                            (
                              BuildContext context,
                              Object error,
                              StackTrace? stack,
                            ) => const SizedBox(
                              width: 72,
                              height: 72,
                              child: Icon(Icons.broken_image_outlined),
                            ),
                      ),
                    ),
                  )
                else
                  Icon(
                    Icons.qr_code_2,
                    size: 56,
                    color: theme.colorScheme.primary,
                  ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'QRIS Warung',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        qrisPath == null
                            ? 'Belum ada QRIS. Pelanggan yang memilih pembayaran QRIS akan melihat gambar ini.'
                            : 'QRIS terpasang. Ketuk gambar untuk memperbesar.',
                        key: const Key('qris_status'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('qris_upload_button'),
              onPressed: _busy ? null : _upload,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.upload_file),
              label: Text(qrisPath == null ? 'Upload QRIS' : 'Ganti QRIS'),
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// Baris menu
// =============================================================================

class _MenuTile extends StatelessWidget {
  const _MenuTile({
    super.key,
    required this.menu,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  final MenuModel menu;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      key: Key('menu_card_${menu.id}'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 0, 8),
        child: Row(
          children: <Widget>[
            _MenuThumb(imagePath: menu.imagePath),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    menu.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text('${menu.category}  \u2022  ${formatRupiah(menu.price)}'),
                ],
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Switch(
                  key: Key('available_${menu.id}'),
                  value: menu.isAvailable,
                  onChanged: onToggle,
                ),
                Text(
                  menu.isAvailable ? 'Tersedia' : 'Habis',
                  key: Key('availability_label_${menu.id}'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: menu.isAvailable ? null : theme.colorScheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            PopupMenuButton<String>(
              key: Key('menu_actions_${menu.id}'),
              tooltip: 'Aksi menu',
              onSelected: (String action) {
                if (action == 'edit') {
                  onEdit();
                } else {
                  onDelete();
                }
              },
              itemBuilder: (BuildContext context) =>
                  const <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(value: 'edit', child: Text('Edit')),
                    PopupMenuItem<String>(
                      value: 'delete',
                      child: Text('Hapus'),
                    ),
                  ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MenuThumb extends StatelessWidget {
  const _MenuThumb({required this.imagePath});

  final String? imagePath;

  @override
  Widget build(BuildContext context) {
    final String? path = imagePath;
    const double size = 56;
    final Widget placeholder = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Icon(Icons.restaurant),
    );
    if (path == null) {
      return placeholder;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.file(
        File(path),
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: 168,
        errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
            placeholder,
      ),
    );
  }
}

// =============================================================================
// Form tambah / edit menu
// =============================================================================

class _MenuFormSheet extends StatefulWidget {
  const _MenuFormSheet({
    required this.menu,
    required this.categories,
    required this.pickImage,
  });

  final MenuModel? menu;
  final List<String> categories;
  final PickImageCallback pickImage;

  @override
  State<_MenuFormSheet> createState() => _MenuFormSheetState();
}

class _MenuFormSheetState extends State<_MenuFormSheet> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController = TextEditingController(
    text: widget.menu?.name ?? '',
  );
  late final TextEditingController _categoryController = TextEditingController(
    text: widget.menu?.category ?? '',
  );
  late final TextEditingController _priceController = TextEditingController(
    text: widget.menu?.price.toString() ?? '',
  );
  late bool _isAvailable = widget.menu?.isAvailable ?? true;
  String? _newPhotoPath;
  bool _removePhoto = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _categoryController.dispose();
    _priceController.dispose();
    super.dispose();
  }

  String? get _previewPath {
    if (_newPhotoPath != null) {
      return _newPhotoPath;
    }
    return _removePhoto ? null : widget.menu?.imagePath;
  }

  Future<void> _pick(ImageSource source) async {
    final String? path = await widget.pickImage(source);
    if (path == null || !mounted) {
      return;
    }
    setState(() {
      _newPhotoPath = path;
      _removePhoto = false;
    });
  }

  Future<void> _save() async {
    if (_saving || !(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    final KasirProvider provider = context.read<KasirProvider>();
    final NavigatorState navigator = Navigator.of(context);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    String? error;
    try {
      error = await provider.saveMenu(
        id: widget.menu?.id,
        name: _nameController.text,
        category: _categoryController.text,
        price: int.tryParse(_priceController.text) ?? 0,
        isAvailable: _isAvailable,
        newPhotoSourcePath: _newPhotoPath,
        removePhoto: _removePhoto,
      );
    } catch (_) {
      error = 'Gagal menyimpan menu. Periksa foto yang dipilih lalu coba lagi.';
    }
    if (!mounted) {
      return;
    }
    if (error != null) {
      setState(() {
        _saving = false;
        _error = error;
      });
      return;
    }
    navigator.pop();
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Menu tersimpan dan dikirim ke pelanggan yang terhubung.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isEdit = widget.menu != null;
    final String? preview = _previewPath;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Form(
          key: _formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                isEdit ? 'Edit Menu' : 'Tambah Menu',
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('menu_name'),
                controller: _nameController,
                enabled: !_saving,
                textInputAction: TextInputAction.next,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Nama Menu',
                  border: OutlineInputBorder(),
                ),
                validator: (String? value) {
                  final String text = value?.trim() ?? '';
                  if (text.isEmpty) {
                    return 'Nama menu wajib diisi';
                  }
                  return text.length > 60 ? 'Maksimal 60 karakter' : null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('menu_category'),
                controller: _categoryController,
                enabled: !_saving,
                textInputAction: TextInputAction.next,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Kategori',
                  border: OutlineInputBorder(),
                ),
                validator: (String? value) {
                  final String text = value?.trim() ?? '';
                  if (text.isEmpty) {
                    return 'Kategori wajib diisi';
                  }
                  return text.length > 30 ? 'Maksimal 30 karakter' : null;
                },
              ),
              if (widget.categories.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: <Widget>[
                    for (final String category in widget.categories)
                      ActionChip(
                        label: Text(category),
                        onPressed: _saving
                            ? null
                            : () => setState(
                                () => _categoryController.text = category,
                              ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('menu_price'),
                controller: _priceController,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                inputFormatters: <TextInputFormatter>[
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(7),
                ],
                decoration: const InputDecoration(
                  labelText: 'Harga',
                  prefixText: 'Rp ',
                  border: OutlineInputBorder(),
                ),
                validator: (String? value) {
                  final int? price = int.tryParse(value ?? '');
                  if (price == null || price < 1) {
                    return 'Harga wajib diisi (minimal Rp 1)';
                  }
                  return null;
                },
              ),
              SwitchListTile(
                key: const Key('menu_available'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Tersedia'),
                subtitle: const Text('Matikan bila stok habis'),
                value: _isAvailable,
                onChanged: _saving
                    ? null
                    : (bool value) => setState(() => _isAvailable = value),
              ),
              const SizedBox(height: 4),
              Row(
                children: <Widget>[
                  _MenuThumbLarge(path: preview),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: <Widget>[
                        OutlinedButton.icon(
                          key: const Key('photo_camera'),
                          onPressed: _saving
                              ? null
                              : () => _pick(ImageSource.camera),
                          icon: const Icon(Icons.photo_camera_outlined),
                          label: const Text('Kamera'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('photo_gallery'),
                          onPressed: _saving
                              ? null
                              : () => _pick(ImageSource.gallery),
                          icon: const Icon(Icons.photo_library_outlined),
                          label: const Text('Galeri'),
                        ),
                        if (preview != null)
                          TextButton(
                            key: const Key('photo_remove'),
                            onPressed: _saving
                                ? null
                                : () => setState(() {
                                    _newPhotoPath = null;
                                    _removePhoto = true;
                                  }),
                            child: const Text('Hapus Foto'),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  key: const Key('menu_form_error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('menu_save'),
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Simpan'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuThumbLarge extends StatelessWidget {
  const _MenuThumbLarge({required this.path});

  final String? path;

  @override
  Widget build(BuildContext context) {
    final String? imagePath = path;
    final Widget placeholder = Container(
      width: 80,
      height: 80,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Icon(Icons.image_outlined, size: 32),
    );
    if (imagePath == null) {
      return placeholder;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.file(
        File(imagePath),
        key: const Key('photo_preview'),
        width: 80,
        height: 80,
        fit: BoxFit.cover,
        cacheWidth: 240,
        errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
            placeholder,
      ),
    );
  }
}
