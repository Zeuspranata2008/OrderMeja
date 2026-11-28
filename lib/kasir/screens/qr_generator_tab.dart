import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/kasir_data_types.dart';
import '../data/qr_pdf_builder.dart';
import '../data/table_generator.dart';
import '../providers/kasir_provider.dart';

/// Tab "QR Meja": jumlah meja (1 sampai 20), grid QR berlabel, dan export PDF
/// siap cetak.
class QrGeneratorTab extends StatefulWidget {
  const QrGeneratorTab({super.key});

  @override
  State<QrGeneratorTab> createState() => _QrGeneratorTabState();
}

class _QrGeneratorTabState extends State<QrGeneratorTab> {
  final TextEditingController _countController = TextEditingController();
  bool _initialized = false;
  bool _generating = false;
  bool _exporting = false;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      final int existing = context.read<KasirProvider>().tables.length;
      _countController.text = (existing > 0 ? existing : 5).toString();
    }
  }

  @override
  void dispose() {
    _countController.dispose();
    super.dispose();
  }

  int? get _count => int.tryParse(_countController.text);

  void _step(int delta) {
    final int next = ((_count ?? 0) + delta).clamp(
      TableGenerator.minTables,
      TableGenerator.maxTables,
    );
    setState(() {
      _countController.text = next.toString();
      _error = null;
    });
  }

  Future<void> _generate() async {
    final int? count = _count;
    if (count == null || !TableGenerator.isValidCount(count)) {
      setState(
        () => _error =
            'Masukkan angka ${TableGenerator.minTables} '
            'sampai ${TableGenerator.maxTables}.',
      );
      return;
    }
    final KasirProvider provider = context.read<KasirProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() {
      _generating = true;
      _error = null;
    });
    String? error;
    try {
      error = await provider.generateTables(count);
    } catch (_) {
      error = 'Gagal membuat QR meja. Coba lagi.';
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _generating = false;
      _error = error;
    });
    if (error == null) {
      messenger.showSnackBar(
        SnackBar(content: Text('$count QR meja dibuat dan disimpan.')),
      );
    }
  }

  Future<void> _export() async {
    final KasirProvider provider = context.read<KasirProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final List<KasirTable> tables = provider.tables;
    if (tables.isEmpty || _exporting) {
      return;
    }
    setState(() => _exporting = true);
    try {
      final Uint8List bytes = await buildQrSheetPdf(
        warungName: provider.warungName ?? 'OrderMeja',
        items: <QrSheetItem>[
          for (final KasirTable table in tables)
            QrSheetItem(
              label: TableGenerator.labelOf(table.tableNumber),
              payload: table.qrPayload,
            ),
        ],
      );
      await Printing.layoutPdf(
        onLayout: (PdfPageFormat format) async => bytes,
        name: 'QR_Meja_${provider.warungId ?? 'warung'}.pdf',
        format: PdfPageFormat.a4,
        dynamicLayout: false,
      );
    } catch (e) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Gagal membuat PDF. Coba lagi.')),
      );
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final KasirProvider provider = context.watch<KasirProvider>();
    final List<KasirTable> tables = provider.tables;
    final ThemeData theme = Theme.of(context);
    return CustomScrollView(
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: Card(
            margin: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    'Jumlah Meja',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Pilih ${TableGenerator.minTables} sampai ${TableGenerator.maxTables} meja.',
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      IconButton.outlined(
                        key: const Key('count_minus'),
                        tooltip: 'Kurangi',
                        onPressed: _generating ? null : () => _step(-1),
                        icon: const Icon(Icons.remove),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 84,
                        child: TextField(
                          key: const Key('table_count'),
                          controller: _countController,
                          enabled: !_generating,
                          textAlign: TextAlign.center,
                          keyboardType: TextInputType.number,
                          inputFormatters: <TextInputFormatter>[
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(2),
                          ],
                          onChanged: (String _) =>
                              setState(() => _error = null),
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      IconButton.outlined(
                        key: const Key('count_plus'),
                        tooltip: 'Tambah',
                        onPressed: _generating ? null : () => _step(1),
                        icon: const Icon(Icons.add),
                      ),
                    ],
                  ),
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      key: const Key('table_error'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    key: const Key('generate_button'),
                    onPressed: _generating ? null : _generate,
                    icon: const Icon(Icons.qr_code_2),
                    label: Text(
                      tables.isEmpty ? 'Generate QR' : 'Generate Ulang',
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('export_pdf_button'),
                    onPressed: tables.isEmpty || _exporting ? null : _export,
                    icon: _exporting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.picture_as_pdf_outlined),
                    label: const Text('Export Semua QR ke PDF'),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (tables.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'Belum ada QR meja.\nTentukan jumlah meja lalu tekan "Generate QR".',
                key: Key('tables_empty'),
                textAlign: TextAlign.center,
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 200,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 0.8,
              ),
              delegate: SliverChildBuilderDelegate(
                (BuildContext context, int index) =>
                    _QrCard(table: tables[index]),
                childCount: tables.length,
              ),
            ),
          ),
      ],
    );
  }
}

class _QrCard extends StatelessWidget {
  const _QrCard({required this.table});

  final KasirTable table;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String label = TableGenerator.labelOf(table.tableNumber);
    return Card(
      key: Key('qr_card_${table.tableNumber}'),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: <Widget>[
            Expanded(
              child: QrImageView(
                data: table.qrPayload,
                version: QrVersions.auto,
                backgroundColor: Colors.white,
                errorCorrectionLevel: QrErrorCorrectLevel.M,
                padding: const EdgeInsets.all(6),
                semanticsLabel: 'QR $label',
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
