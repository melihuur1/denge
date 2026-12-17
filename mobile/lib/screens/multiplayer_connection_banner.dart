import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../design/denge_theme.dart';
import '../multiplayer/multiplayer_controller.dart';
import '../network/denge_connection.dart' show ConnectionFailureKind;

/// Son bağlantı denemesinin nedeni kullanıcıya açıklanmalı mı (Aşama 8.5).
String? _reasonOf(MultiplayerController c) => switch (c.connectionFailureKind) {
      ConnectionFailureKind.offline => 'İnternet bağlantısı yok gibi görünüyor; bağlantı gelince yeniden denenir.',
      ConnectionFailureKind.tls => 'Güvenli bağlantı kurulamadı; cihazın tarih ve saatini kontrol et.',
      _ => null,
    };

/// Bağlantı durumu bandı (Aşama 3.4B): kendi bağlantımızın kurtarılması ve
/// diğer oyuncunun bağlantı kaybı.
///
/// Diğer oyuncu için gösterilen kalan süre yalnızca yaklaşık bir yerel
/// tahmindir (sunucunun `reconnectWindowMs` değeri ve olayın alındığı an);
/// sıfıra inmesi hiçbir şeyi sonlandırmaz. Kesin süre dolumunu sunucu
/// bildirir (`game_aborted`, `room_closed`, `RESUME_FAILED`).
class ConnectionStateBanner extends StatefulWidget {
  const ConnectionStateBanner({super.key, required this.controller});

  final MultiplayerController controller;

  @override
  State<ConnectionStateBanner> createState() => _ConnectionStateBannerState();
}

class _ConnectionStateBannerState extends State<ConnectionStateBanner> {
  Timer? _ticker;

  MultiplayerController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ConnectionStateBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// Geri sayımlar yalnızca gösterilirken saniyede bir yenilenir.
  void _syncTicker() {
    final needed = _c.isPeerOffline || _c.isReconnecting;
    if (needed && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (!(_c.isPeerOffline || _c.isReconnecting)) {
          _ticker?.cancel();
          _ticker = null;
        }
        setState(() {});
      });
    } else if (!needed && _ticker != null) {
      _ticker!.cancel();
      _ticker = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    _syncTicker();
    final c = _c;
    if (c.isReconnecting) {
      final next = c.nextReconnectIn;
      final reason = _reasonOf(c);
      final attempt = next != null && next > Duration.zero
          ? 'Deneme ${c.reconnectAttempt} · sonraki deneme ${(next.inMilliseconds / 1000).ceil()} sn sonra'
          : 'Deneme ${c.reconnectAttempt == 0 ? 1 : c.reconnectAttempt}';
      return _Panel(
        key: const Key('mp-reconnect-banner'),
        color: DengeColors.warning,
        busy: true,
        title: 'Bağlantı kesildi. Yeniden bağlanılıyor…',
        detail: reason == null ? attempt : '$reason\n$attempt',
        actions: [
          TextButton(
            key: const Key('mp-reconnect-cancel'),
            onPressed: c.abandonSession,
            child: const Text('Vazgeç'),
          ),
        ],
      );
    }
    if (c.reconnectFailed) {
      return _Panel(
        key: const Key('mp-reconnect-failed'),
        color: DengeColors.danger,
        title: 'Sunucuya yeniden bağlanılamadı.',
        detail: [
          ?_reasonOf(c),
          'Oda oturumu bellekte; sunucu yerinizi kısa bir süre daha tutuyor olabilir.',
        ].join('\n'),
        actions: [
          FilledButton.tonal(
            key: const Key('mp-reconnect-retry'),
            onPressed: c.retryReconnect,
            child: const Text('Tekrar Dene'),
          ),
          TextButton(
            key: const Key('mp-reconnect-cancel'),
            onPressed: c.abandonSession,
            child: const Text('Vazgeç'),
          ),
        ],
      );
    }
    final loss = c.peerConnectionLoss;
    if (loss != null) {
      final left = c.peerReconnectRemaining;
      return _Panel(
        key: const Key('mp-peer-offline-banner'),
        color: DengeColors.warning,
        title: 'Diğer oyuncunun bağlantısı kesildi.',
        detail: left == null
            ? 'Dönmesi bekleniyor.'
            : left > Duration.zero
                ? 'Dönmesi için yaklaşık ${(left.inMilliseconds / 1000).ceil()} sn kaldı.'
                : 'Süre doluyor; sunucunun kararı bekleniyor.',
        detailKey: const Key('mp-peer-remaining'),
      );
    }
    return const SizedBox.shrink();
  }
}

class _Panel extends StatelessWidget {
  const _Panel({
    super.key,
    required this.color,
    required this.title,
    required this.detail,
    this.detailKey,
    this.busy = false,
    this.actions = const [],
  });

  final Color color;
  final String title;
  final String detail;
  final Key? detailKey;
  final bool busy;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (busy)
                const Padding(
                  padding: EdgeInsets.only(top: 2, right: 8),
                  child: SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Icon(Icons.wifi_off_rounded, size: 20, color: color),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: TextStyle(color: color, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text(detail, key: detailKey, style: const TextStyle(fontSize: 13)),
                  ],
                ),
              ),
            ],
          ),
          if (actions.isNotEmpty)
            Wrap(alignment: WrapAlignment.end, spacing: 6, children: actions),
        ],
      ),
    );
  }
}
