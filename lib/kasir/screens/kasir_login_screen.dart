import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/pin_hasher.dart';
import '../providers/kasir_provider.dart';

/// Layar awal Kasir: Setup Toko Baru (bila belum ada konfigurasi) atau keypad PIN.
class KasirLoginScreen extends StatelessWidget {
  const KasirLoginScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final KasirProvider provider = context.watch<KasirProvider>();
    final Widget body;
    if (!provider.isInitialized) {
      body = const _LoadingView();
    } else if (provider.initError != null) {
      body = _ErrorView(
        message: provider.initError!,
        onRetry: provider.initialize,
      );
    } else if (provider.needsSetup) {
      body = const _SetupForm();
    } else {
      body = const _PinEntry();
    }
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: body,
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      children: <Widget>[
        Icon(Icons.storefront, size: 56, color: theme.colorScheme.primary),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        if (subtitle != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            subtitle!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ],
        const SizedBox(height: 24),
      ],
    );
  }
}

class _LoadingView extends StatelessWidget {
  const _LoadingView();

  @override
  Widget build(BuildContext context) {
    return const Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        CircularProgressIndicator(),
        SizedBox(height: 16),
        Text('Memuat data toko...'),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const _Header(title: 'OrderMeja Kasir'),
        Icon(
          Icons.error_outline,
          size: 40,
          color: Theme.of(context).colorScheme.error,
        ),
        const SizedBox(height: 12),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 16),
        FilledButton(onPressed: onRetry, child: const Text('Coba Lagi')),
      ],
    );
  }
}

// =============================================================================
// Setup Toko Baru
// =============================================================================

class _SetupForm extends StatefulWidget {
  const _SetupForm();

  @override
  State<_SetupForm> createState() => _SetupFormState();
}

class _SetupFormState extends State<_SetupForm> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _idController = TextEditingController(
    text: 'WARUNG_01',
  );
  final TextEditingController _pinController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _idController.dispose();
    _pinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving || !(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    final KasirProvider provider = context.read<KasirProvider>();
    setState(() {
      _saving = true;
      _error = null;
    });
    final String? error = await provider.setupStore(
      warungName: _nameController.text,
      warungId: _idController.text,
      pin: _pinController.text,
      confirmPin: _confirmController.text,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _saving = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<TextInputFormatter> pinFormatters = <TextInputFormatter>[
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(PinHasher.pinLength),
    ];
    return Form(
      key: _formKey,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const _Header(
            title: 'Setup Toko Baru',
            subtitle:
                'Isi data warung dan buat PIN untuk membuka aplikasi Kasir.',
          ),
          TextFormField(
            key: const Key('setup_name'),
            controller: _nameController,
            enabled: !_saving,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Nama Warung',
              border: OutlineInputBorder(),
            ),
            validator: (String? value) {
              final String text = value?.trim() ?? '';
              if (text.isEmpty) {
                return 'Nama warung wajib diisi';
              }
              if (text.length > 50) {
                return 'Maksimal 50 karakter';
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('setup_id'),
            controller: _idController,
            enabled: !_saving,
            textInputAction: TextInputAction.next,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_-]')),
              LengthLimitingTextInputFormatter(32),
            ],
            decoration: const InputDecoration(
              labelText: 'ID Warung',
              helperText: 'Dipakai pada QR meja. Huruf, angka, _ dan - saja.',
              border: OutlineInputBorder(),
            ),
            validator: (String? value) {
              if (value == null || value.trim().isEmpty) {
                return 'ID warung wajib diisi';
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('setup_pin'),
            controller: _pinController,
            enabled: !_saving,
            obscureText: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.next,
            inputFormatters: pinFormatters,
            decoration: const InputDecoration(
              labelText: 'Buat PIN (6 digit)',
              border: OutlineInputBorder(),
              counterText: '',
            ),
            validator: (String? value) {
              if (!PinHasher.isValidPin(value ?? '')) {
                return 'PIN harus tepat 6 digit angka';
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('setup_confirm'),
            controller: _confirmController,
            enabled: !_saving,
            obscureText: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: pinFormatters,
            onFieldSubmitted: (String _) => _submit(),
            decoration: const InputDecoration(
              labelText: 'Konfirmasi PIN',
              border: OutlineInputBorder(),
              counterText: '',
            ),
            validator: (String? value) {
              if (value != _pinController.text) {
                return 'Konfirmasi PIN tidak sama';
              }
              return null;
            },
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: 16),
            Text(
              _error!,
              key: const Key('setup_error'),
              textAlign: TextAlign.center,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            key: const Key('setup_submit'),
            onPressed: _saving ? null : _submit,
            child: _saving
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Simpan dan Mulai'),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Keypad PIN
// =============================================================================

class _PinEntry extends StatefulWidget {
  const _PinEntry();

  @override
  State<_PinEntry> createState() => _PinEntryState();
}

class _PinEntryState extends State<_PinEntry> {
  String _pin = '';
  bool _submitting = false;

  Future<void> _onDigit(String digit, KasirProvider provider) async {
    if (_submitting ||
        provider.isLocked ||
        _pin.length >= PinHasher.pinLength) {
      return;
    }
    setState(() => _pin += digit);
    if (_pin.length == PinHasher.pinLength) {
      await _submit(provider);
    }
  }

  void _onBackspace(KasirProvider provider) {
    if (_submitting || provider.isLocked || _pin.isEmpty) {
      return;
    }
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  Future<void> _submit(KasirProvider provider) async {
    setState(() => _submitting = true);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    try {
      await provider.login(_pin);
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Terjadi kesalahan saat memeriksa PIN. Coba lagi.'),
        ),
      );
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _submitting = false;
      _pin = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final KasirProvider provider = context.watch<KasirProvider>();
    final ThemeData theme = Theme.of(context);
    final bool locked = provider.isLocked;
    final bool disabled = locked || _submitting;

    final String? status;
    if (locked) {
      status =
          'Terlalu banyak PIN salah. Coba lagi dalam '
          '${provider.lockRemainingSeconds} detik.';
    } else if (provider.failedAttempts > 0) {
      status = 'PIN salah. Sisa percobaan: ${provider.remainingAttempts}.';
    } else {
      status = null;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _Header(
          title: provider.warungName ?? 'OrderMeja Kasir',
          subtitle: 'Masukkan PIN 6 digit',
        ),
        Semantics(
          label: 'PIN terisi ${_pin.length} dari ${PinHasher.pinLength} digit',
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              for (int i = 0; i < PinHasher.pinLength; i++)
                Container(
                  key: Key('pin_dot_$i'),
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: theme.colorScheme.primary),
                    color: i < _pin.length ? theme.colorScheme.primary : null,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 48,
          child: Center(
            child: status == null
                ? null
                : Text(
                    status,
                    key: const Key('pin_status'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
          ),
        ),
        const SizedBox(height: 8),
        for (final List<String> row in const <List<String>>[
          <String>['1', '2', '3'],
          <String>['4', '5', '6'],
          <String>['7', '8', '9'],
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                for (final String digit in row)
                  _KeyButton(
                    key: Key('pin_key_$digit'),
                    onPressed: disabled
                        ? null
                        : () => _onDigit(digit, provider),
                    child: Text(digit, style: theme.textTheme.headlineSmall),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const SizedBox(width: 88, height: 72),
              _KeyButton(
                key: const Key('pin_key_0'),
                onPressed: disabled ? null : () => _onDigit('0', provider),
                child: Text('0', style: theme.textTheme.headlineSmall),
              ),
              _KeyButton(
                key: const Key('pin_key_backspace'),
                onPressed: disabled ? null : () => _onBackspace(provider),
                child: const Icon(Icons.backspace_outlined),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _KeyButton extends StatelessWidget {
  const _KeyButton({super.key, required this.onPressed, required this.child});

  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: SizedBox(
        width: 72,
        height: 72,
        child: FilledButton.tonal(
          onPressed: onPressed,
          style: FilledButton.styleFrom(shape: const CircleBorder()),
          child: child,
        ),
      ),
    );
  }
}
