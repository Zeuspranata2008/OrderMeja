import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../shared/constants/currency_format.dart';
import '../data/firebase_sync_service.dart';
import '../data/kasir_data_types.dart';
import '../providers/kasir_provider.dart';

/// Tab Tutup Buku: ringkasan belum sinkron, 5 menu terlaris, dan tombol
/// sinkronisasi ke cloud dengan progres serta ringkasan hasil.
class TutupBukuTab extends StatelessWidget {
  const TutupBukuTab({super.key});

  Future<void> _onSyncPressed(BuildContext context) async {
    final KasirProvider provider = context.read<KasirProvider>();
    final int active = provider.unsyncedActiveCount;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('Tutup Buku & Sync?'),
          content: Text(
            active > 0
                ? 'Ada $active pesanan yang belum selesai. Pesanan yang sudah '
                      'tersinkron tidak dikirim ulang, jadi perubahan status '
                      'berikutnya tidak ikut tersinkron. Selesaikan dulu bila '
                      'memungkinkan.\n\nLanjutkan sinkronisasi sekarang?'
                : 'Semua pesanan yang belum tersinkron akan dikirim ke cloud. '
                      'Pastikan perangkat terhubung ke internet.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Sync Sekarang'),
            ),
          ],
        );
      },
    );
    if (confirmed ?? false) {
      await provider.startTutupBuku();
    }
  }

  @override
  Widget build(BuildContext context) {
    final KasirProvider p = context.watch<KasirProvider>();
    final bool canSync = !p.isSyncing && p.unsyncedCount > 0;
    final SyncReport? report = p.lastSyncReport;

    return RefreshIndicator(
      onRefresh: p.refreshClosing,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          _UnsyncedCard(
            count: p.unsyncedCount,
            total: p.unsyncedTotal,
            activeCount: p.unsyncedActiveCount,
          ),
          if (p.closingError != null) ...<Widget>[
            const SizedBox(height: 12),
            _MessageCard(
              key: const Key('closing_error'),
              icon: Icons.error_outline,
              message: p.closingError!,
              kind: _CardKind.error,
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            height: 52,
            child: FilledButton.icon(
              key: const Key('sync_button'),
              onPressed: canSync ? () => _onSyncPressed(context) : null,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: const Text('Tutup Buku & Sync ke Cloud'),
            ),
          ),
          if (p.isSyncing) ...<Widget>[
            const SizedBox(height: 12),
            _ProgressCard(progress: p.syncProgress),
          ],
          if (report != null && !p.isSyncing) ...<Widget>[
            const SizedBox(height: 12),
            _ReportCard(report: report, onDismiss: p.dismissSyncReport),
          ],
          const SizedBox(height: 12),
          _TopMenusCard(menus: p.topMenus),
        ],
      ),
    );
  }
}

class _UnsyncedCard extends StatelessWidget {
  const _UnsyncedCard({
    required this.count,
    required this.total,
    required this.activeCount,
  });

  final int count;
  final int total;
  final int activeCount;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.cloud_off_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  'Belum Disinkronkan',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (count == 0)
              Text(
                'Semua pesanan sudah tersinkron ke cloud.',
                key: const Key('unsynced_empty'),
                style: theme.textTheme.bodyLarge,
              )
            else ...<Widget>[
              Text(
                '$count transaksi',
                key: const Key('unsynced_count'),
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Total ${formatRupiah(total)}',
                key: const Key('unsynced_total'),
                style: theme.textTheme.titleMedium,
              ),
            ],
            if (activeCount > 0) ...<Widget>[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 20,
                    color: theme.colorScheme.tertiary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$activeCount pesanan belum selesai. Sebaiknya selesaikan '
                      'dulu sebelum Tutup Buku.',
                      key: const Key('unsynced_active_warning'),
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.progress});

  final SyncProgress? progress;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final SyncProgress? value = progress;
    final String label = value == null
        ? 'Menyiapkan sinkronisasi...'
        : 'Menyinkronkan ${(value.completed + 1).clamp(1, value.total)} dari '
              '${value.total} pesanan'
              '${value.currentTable != null ? ' (Meja ${value.currentTable})' : ''}...';
    return Card(
      key: const Key('sync_progress'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label, style: theme.textTheme.titleSmall),
            const SizedBox(height: 12),
            LinearProgressIndicator(value: value?.fraction),
            const SizedBox(height: 12),
            Text(
              'Jangan tutup aplikasi dan jaga koneksi internet tetap aktif.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

enum _CardKind { success, warning, error }

class _MessageCard extends StatelessWidget {
  const _MessageCard({
    super.key,
    required this.icon,
    required this.message,
    required this.kind,
  });

  final IconData icon;
  final String message;
  final _CardKind kind;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color background = switch (kind) {
      _CardKind.success => scheme.primaryContainer,
      _CardKind.warning => scheme.tertiaryContainer,
      _CardKind.error => scheme.errorContainer,
    };
    final Color foreground = switch (kind) {
      _CardKind.success => scheme.onPrimaryContainer,
      _CardKind.warning => scheme.onTertiaryContainer,
      _CardKind.error => scheme.onErrorContainer,
    };
    return Card(
      color: background,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(icon, color: foreground),
            const SizedBox(width: 12),
            Expanded(
              child: Text(message, style: TextStyle(color: foreground)),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReportCard extends StatelessWidget {
  const _ReportCard({required this.report, required this.onDismiss});

  final SyncReport report;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;

    final _CardKind kind;
    final IconData icon;
    final String title;
    if (report.hasFatal) {
      kind = _CardKind.error;
      icon = Icons.error_outline;
      title = 'Sinkronisasi gagal';
    } else if (report.failures.isNotEmpty) {
      kind = _CardKind.warning;
      icon = Icons.warning_amber_rounded;
      title = 'Sebagian pesanan gagal disinkronkan';
    } else {
      kind = _CardKind.success;
      icon = Icons.check_circle_outline;
      title = report.nothingToSync
          ? 'Tidak ada pesanan yang perlu disinkronkan'
          : 'Sinkronisasi selesai';
    }
    final Color background = switch (kind) {
      _CardKind.success => scheme.primaryContainer,
      _CardKind.warning => scheme.tertiaryContainer,
      _CardKind.error => scheme.errorContainer,
    };
    final Color foreground = switch (kind) {
      _CardKind.success => scheme.onPrimaryContainer,
      _CardKind.warning => scheme.onTertiaryContainer,
      _CardKind.error => scheme.onErrorContainer,
    };
    final TextStyle body = TextStyle(color: foreground);

    return Card(
      key: const Key('sync_report'),
      color: background,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(icon, color: foreground),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            if (report.totalPending > 0) ...<Widget>[
              const SizedBox(height: 12),
              Text('Berhasil: ${report.succeeded}', style: body),
              Text('Gagal: ${report.failedCount}', style: body),
              if (report.skipped > 0)
                Text('Dilewati: ${report.skipped}', style: body),
            ],
            if (report.fatalMessage != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                report.fatalMessage!,
                key: const Key('sync_fatal_message'),
                style: body,
              ),
            ],
            if (report.failures.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                'Rincian pesanan gagal',
                style: theme.textTheme.titleSmall?.copyWith(color: foreground),
              ),
              const SizedBox(height: 4),
              for (final OrderSyncFailure failure in report.failures)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Meja ${failure.tableNumber} · '
                        '${formatRupiah(failure.totalAmount)}',
                        style: body.copyWith(fontWeight: FontWeight.w600),
                      ),
                      if (failure.message != report.fatalMessage)
                        Text(failure.message, style: body),
                    ],
                  ),
                ),
            ],
            if (report.warnings.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                'Catatan',
                style: theme.textTheme.titleSmall?.copyWith(color: foreground),
              ),
              for (final String warning in report.warnings)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(warning, style: body),
                ),
            ],
            if (report.failures.isNotEmpty || report.skipped > 0) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                'Pesanan yang gagal atau dilewati tetap tersimpan di perangkat '
                'dan akan dicoba lagi pada Tutup Buku berikutnya.',
                style: body,
              ),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const Key('sync_report_dismiss'),
                onPressed: onDismiss,
                child: Text('Tutup', style: TextStyle(color: foreground)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopMenusCard extends StatelessWidget {
  const _TopMenusCard({required this.menus});

  final List<TopMenu> menus;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.emoji_events_outlined,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Menu Terlaris Hari Ini',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            if (menus.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Text(
                  'Belum ada penjualan hari ini.',
                  key: Key('top_menus_empty'),
                ),
              )
            else
              for (int i = 0; i < menus.length; i++)
                ListTile(
                  key: Key('top_menu_$i'),
                  dense: true,
                  leading: CircleAvatar(radius: 14, child: Text('${i + 1}')),
                  title: Text(menus[i].menuName),
                  trailing: Text(
                    '${menus[i].totalQty} terjual',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
