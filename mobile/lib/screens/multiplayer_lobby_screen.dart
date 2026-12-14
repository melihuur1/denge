import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/denge_components.dart';
import '../design/denge_theme.dart';
import '../multiplayer/models/room_models.dart';
import '../multiplayer/multiplayer_controller.dart';
import '../multiplayer/multiplayer_sensor_bridge.dart';
import '../sensors/tilt_reading.dart';
import 'calibration_status.dart';
import 'multiplayer_connection_banner.dart';
import 'multiplayer_widgets.dart';

/// Bekleme odası (Aşama 4.1). Tüm bilgiler sunucunun oda ve oyun
/// mesajlarından gelir; sunucudaki değişiklikler (katılma, hazır olma, bölüm)
/// otomatik yansır. Sensör aboneliği burada açılır; hazır olmak için geçerli
/// kalibrasyon gerekir (kural kontrolcü ve köprüdedir, burada değişmez). Tur
/// başlayınca oyun ekranı gösterilir.
class MultiplayerLobbyScreen extends StatelessWidget {
  const MultiplayerLobbyScreen({
    super.key,
    required this.controller,
    required this.bridge,
  });

  final MultiplayerController controller;
  final MultiplayerSensorBridge bridge;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final room = c.room;
    final game = c.game;
    if (room == null || game == null) return const SizedBox.shrink();
    final error = c.error;
    final notice = c.notice;
    final side = MediaQuery.sizeOf(context).width < 360 ? DengeSpacing.md : DengeSpacing.lg - 4;
    final bannerVisible = c.isReconnecting || c.reconnectFailed || c.isPeerOffline;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(side, DengeSpacing.xs, side, DengeSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConnectionStateBanner(controller: c),
          if (bannerVisible) const SizedBox(height: DengeSpacing.sm),
          if (notice != null) ...[
            DengeNotice(
              key: const Key('mp-notice'),
              tone: switch (c.noticeKind) {
                NoticeKind.success => DengeNoticeTone.success,
                NoticeKind.info => DengeNoticeTone.info,
                NoticeKind.warning => DengeNoticeTone.warning,
              },
              message: notice,
              onDismiss: c.dismissNotice,
            ),
            const SizedBox(height: DengeSpacing.sm),
          ],
          _RoomCodeCard(code: room.roomCode, isHost: c.isHost, full: room.status == RoomStatus.full),
          const SizedBox(height: DengeSpacing.lg),
          _PlayersSection(controller: c, room: room, game: game),
          const SizedBox(height: DengeSpacing.lg),
          _LevelSection(controller: c, room: room),
          const SizedBox(height: DengeSpacing.lg),
          _CalibrationCard(controller: c, bridge: bridge),
          const SizedBox(height: DengeSpacing.lg),
          _LobbyActions(controller: c, room: room, game: game),
          if (error != null) ...[
            const SizedBox(height: DengeSpacing.sm),
            DengeNotice(key: const Key('mp-error'), tone: DengeNoticeTone.error, message: error),
          ],
          if (c.isUncertain) ...[
            const SizedBox(height: DengeSpacing.sm),
            OutlinedButton.icon(
              key: const Key('mp-refresh-button'),
              onPressed: c.refreshConnection,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Bağlantıyı Yenile'),
            ),
          ],
          const SizedBox(height: DengeSpacing.md),
          Center(
            child: TextButton.icon(
              key: const Key('mp-leave-button'),
              onPressed: c.canLeave ? c.leaveRoom : null,
              style: TextButton.styleFrom(foregroundColor: DengeColors.textSecondary),
              icon: c.isBusy(MultiplayerAction.leaveRoom)
                  ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.logout_rounded),
              label: const Text('Odadan Ayrıl'),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Oda kodu
// ---------------------------------------------------------------------------

class _RoomCodeCard extends StatelessWidget {
  const _RoomCodeCard({required this.code, required this.isHost, required this.full});

  final String code;
  final bool isHost;
  final bool full;

  Future<void> _copy(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: code));
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Oda kodu kopyalandı.')));
    } on PlatformException {
      messenger.showSnackBar(const SnackBar(content: Text('Kod kopyalanamadı.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final caption = full
        ? 'İki oyuncu odada.'
        : isHost
            ? 'Kodu arkadaşınla paylaş; katıldığında aşağıda görünecek.'
            : 'Ev sahibinin odasındasın.';
    final codeText = Semantics(
      label: 'Oda kodu: ${code.split('').join(' ')}',
      button: true,
      onTapHint: 'kopyala',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(DengeRadii.sm),
        onTap: () => _copy(context),
        child: FittedBox(
          alignment: Alignment.centerLeft,
          fit: BoxFit.scaleDown,
          child: Text(
            code,
            key: const Key('mp-room-code'),
            textScaler: TextScaler.noScaling,
            maxLines: 1,
            style: const TextStyle(
              fontSize: 40,
              fontWeight: FontWeight.w900,
              letterSpacing: 6,
              height: 1.1,
              color: DengeColors.textPrimary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
    final copyButton = OutlinedButton.icon(
      key: const Key('mp-copy-code'),
      onPressed: () => _copy(context),
      icon: const Icon(Icons.copy_rounded, size: 20),
      label: const Text('Kopyala'),
    );
    // Büyütülmüş metinde düğme genişler: kod ve düğme alt alta dizilir.
    final stacked = MediaQuery.textScalerOf(context).scale(10) > 13.5;
    return DengeCard(
      key: const Key('mp-room-code-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DengeOverline('ODA KODU'),
          const SizedBox(height: DengeSpacing.xs),
          if (stacked) ...[
            codeText,
            const SizedBox(height: DengeSpacing.xs),
            copyButton,
          ] else
            Row(
              children: [
                Expanded(child: codeText),
                const SizedBox(width: DengeSpacing.sm),
                copyButton,
              ],
            ),
          const SizedBox(height: DengeSpacing.xs),
          Text(caption, key: const Key('mp-room-caption'), style: text.bodySmall),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Oyuncular
// ---------------------------------------------------------------------------

String _axisText(PlayerRole role) =>
    role == PlayerRole.x ? 'Yatay eksen · sağa-sola eğ' : 'Dikey eksen · öne-arkaya eğ';

/// Oyuncu kartı durumu: renge ek olarak metin ve simgeyle ayırt edilir.
enum LobbyPlayerStatus {
  waiting('Bekleniyor', DengeColors.textMuted, Icons.hourglass_empty_rounded),
  online('Çevrimiçi', DengeColors.textPrimary, Icons.wifi_rounded),
  calibration('Kalibrasyon gerekli', DengeColors.warning, Icons.explore_rounded),
  ready('Hazır', DengeColors.goal, Icons.check_circle_rounded),
  reconnecting('Yeniden bağlanıyor', DengeColors.warning, Icons.wifi_off_rounded),
  offline('Bağlantı yok', DengeColors.danger, Icons.wifi_off_rounded);

  const LobbyPlayerStatus(this.label, this.color, this.icon);

  final String label;
  final Color color;
  final IconData icon;
}

class _PlayersSection extends StatelessWidget {
  const _PlayersSection({required this.controller, required this.room, required this.game});

  final MultiplayerController controller;
  final RoomInfo room;
  final LobbyGameInfo game;

  LobbyPlayerStatus _statusOf(PlayerRole role) {
    final c = controller;
    if (room.playerWithRole(role) == null) return LobbyPlayerStatus.waiting;
    final isMe = c.myRole == role;
    if (isMe) {
      if (c.reconnectFailed) return LobbyPlayerStatus.offline;
      if (c.isReconnecting) return LobbyPlayerStatus.reconnecting;
    } else if ((c.presence?.isReconnecting(role) ?? false) || c.peerConnectionLoss?.role == role) {
      return LobbyPlayerStatus.reconnecting;
    }
    if (game.isReady(role)) return LobbyPlayerStatus.ready;
    if (isMe && c.controlReady == false) return LobbyPlayerStatus.calibration;
    return LobbyPlayerStatus.online;
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final role = controller.myRole;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(child: Semantics(header: true, child: Text('Oyuncular', style: text.headlineSmall))),
            Text(
              '${room.playerCount}/2',
              key: const Key('mp-player-count'),
              style: text.titleMedium?.copyWith(color: DengeColors.textSecondary),
            ),
          ],
        ),
        if (role != null) ...[
          const SizedBox(height: DengeSpacing.xxs),
          Text(
            'Sen ${role.wire} oyuncususun: ${role == PlayerRole.x ? 'topu sağa-sola' : 'topu yukarı-aşağı'} yönetirsin.',
            key: const Key('mp-my-role'),
            style: text.bodyMedium?.copyWith(color: roleColor(role), fontWeight: FontWeight.w600),
          ),
        ],
        const SizedBox(height: DengeSpacing.sm),
        for (final r in PlayerRole.values) ...[
          _PlayerCard(
            role: r,
            player: room.playerWithRole(r),
            isMe: role == r,
            status: _statusOf(r),
          ),
          if (r == PlayerRole.x) const SizedBox(height: DengeSpacing.xs),
        ],
      ],
    );
  }
}

class _PlayerCard extends StatelessWidget {
  const _PlayerCard({
    required this.role,
    required this.player,
    required this.isMe,
    required this.status,
  });

  final PlayerRole role;
  final RoomPlayer? player;
  final bool isMe;
  final LobbyPlayerStatus status;

  String? get _detail => switch (status) {
        LobbyPlayerStatus.waiting => 'Oyuncu henüz katılmadı.',
        LobbyPlayerStatus.online => isMe ? 'Kalibre ettin; "Hazırım"a dokun.' : 'Henüz hazır değil.',
        LobbyPlayerStatus.calibration => 'Aşağıdan telefonunu kalibre et.',
        LobbyPlayerStatus.ready => null,
        LobbyPlayerStatus.reconnecting => 'Bağlantının geri gelmesi bekleniyor.',
        LobbyPlayerStatus.offline => 'Sunucuya yeniden bağlanılamadı.',
      };

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final color = roleColor(role);
    final present = player != null;
    final tag = role.wire.toLowerCase();
    final detail = _detail;
    return MergeSemantics(
      child: Container(
        key: Key('mp-player-$tag'),
        padding: const EdgeInsets.all(DengeSpacing.sm + 2),
        decoration: BoxDecoration(
          color: Color.alphaBlend(color.withValues(alpha: present ? 0.08 : 0.03), DengeColors.surface),
          borderRadius: BorderRadius.circular(DengeRadii.lg),
          border: Border.all(
            color: color.withValues(alpha: isMe ? 0.9 : (present ? 0.4 : 0.2)),
            width: isMe ? 2 : 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: present ? color : Colors.transparent,
                border: Border.all(color: color.withValues(alpha: present ? 1 : 0.5), width: 2),
              ),
              child: Text(
                role.wire,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  color: present ? DengeColors.onAccent : color.withValues(alpha: 0.7),
                ),
              ),
            ),
            const SizedBox(width: DengeSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: DengeSpacing.xs,
                    runSpacing: DengeSpacing.xxs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${role.wire} oyuncusu', style: text.titleMedium?.copyWith(color: color)),
                      if (isMe) DengeTag('Sen', key: Key('mp-tag-me-$tag'), color: color),
                      if (player?.isHost ?? false) DengeTag('Ev sahibi', key: Key('mp-tag-host-$tag')),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(_axisText(role), style: text.bodySmall),
                  const SizedBox(height: DengeSpacing.xs),
                  DengeStatusLabel(
                    label: status.label,
                    color: status.color,
                    icon: status.icon,
                    busy: status == LobbyPlayerStatus.reconnecting,
                    textKey: Key('mp-status-$tag'),
                  ),
                  if (detail != null) ...[
                    const SizedBox(height: 2),
                    Text(detail, style: text.bodySmall),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Bölüm seçimi
// ---------------------------------------------------------------------------

class _LevelSection extends StatelessWidget {
  const _LevelSection({required this.controller, required this.room});

  final MultiplayerController controller;
  final RoomInfo room;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final text = Theme.of(context).textTheme;
    final selected = c.levelById(room.levelId);
    final levels = c.levels;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text('Bölüm', style: text.headlineSmall)),
        const SizedBox(height: DengeSpacing.xxs),
        Text(
          c.isHost ? 'Bölümü sen seçersin; ikiniz aynı labirenti oynarsınız.' : 'Bölümü ev sahibi seçer.',
          key: c.isHost ? const Key('mp-level-host-hint') : const Key('mp-level-guest-hint'),
          style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary),
        ),
        const SizedBox(height: DengeSpacing.xxs),
        Text(
          selected == null
              ? 'Seçilen bölüm: ${room.levelId}'
              : 'Seçilen bölüm: ${selected.name} · ${selected.difficulty.label}',
          key: const Key('mp-level-name'),
          style: text.bodySmall,
        ),
        const SizedBox(height: DengeSpacing.sm),
        if (levels.isEmpty)
          Text('Bölüm listesi alınıyor…', style: text.bodyMedium)
        else
          for (var i = 0; i < levels.length; i++) ...[
            if (i > 0) const SizedBox(height: DengeSpacing.xs),
            _LevelOption(
              key: Key(c.isHost ? 'mp-level-option-${levels[i].id}' : 'mp-level-view-${levels[i].id}'),
              number: i + 1,
              level: levels[i],
              selected: levels[i].id == room.levelId,
              onTap: c.isHost && c.canSelectLevel ? () => c.selectLevel(levels[i].id) : null,
            ),
          ],
      ],
    );
  }
}

class _LevelOption extends StatelessWidget {
  const _LevelOption({
    super.key,
    required this.number,
    required this.level,
    required this.selected,
    required this.onTap,
  });

  final int number;
  final LevelSummary level;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: DengeCard(
        onTap: onTap,
        padding: const EdgeInsets.all(DengeSpacing.sm + 2),
        color: selected ? Color.alphaBlend(DengeColors.goal.withValues(alpha: 0.08), DengeColors.surface) : DengeColors.surface,
        borderColor: selected ? DengeColors.goal : DengeColors.outlineSoft,
        borderWidth: selected ? 2 : 1,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? DengeColors.goal : DengeColors.surfaceHigh,
              ),
              child: Text(
                '$number',
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  color: selected ? DengeColors.onAccent : DengeColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: DengeSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(level.name, style: text.titleMedium),
                  const SizedBox(height: DengeSpacing.xxs),
                  _DifficultyMeter(difficulty: level.difficulty),
                  if (selected && level.description.isNotEmpty) ...[
                    const SizedBox(height: DengeSpacing.xs),
                    Text(level.description, style: text.bodySmall),
                  ],
                ],
              ),
            ),
            if (selected) ...[
              const SizedBox(width: DengeSpacing.xs),
              const Icon(Icons.check_circle_rounded, color: DengeColors.goal),
            ],
          ],
        ),
      ),
    );
  }
}

/// Zorluk: dolu nokta sayısı (1–3) ve metin.
class _DifficultyMeter extends StatelessWidget {
  const _DifficultyMeter({required this.difficulty});

  final LevelDifficulty difficulty;

  @override
  Widget build(BuildContext context) {
    final filled = LevelDifficulty.values.indexOf(difficulty) + 1;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 3; i++) ...[
          if (i > 0) const SizedBox(width: 3),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < filled ? DengeColors.textPrimary : Colors.transparent,
              border: Border.all(color: i < filled ? DengeColors.textPrimary : DengeColors.outline),
            ),
          ),
        ],
        const SizedBox(width: DengeSpacing.xs),
        Flexible(
          child: Text(
            'Zorluk: ${difficulty.label}',
            style: Theme.of(context).textTheme.labelLarge?.copyWith(color: DengeColors.textSecondary),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Kalibrasyon
// ---------------------------------------------------------------------------

// Kalibrasyon durum metinleri: calibration_status.dart (oyun ekranıyla ortak).

class _CalibrationCard extends StatelessWidget {
  const _CalibrationCard({required this.controller, required this.bridge});

  final MultiplayerController controller;
  final MultiplayerSensorBridge bridge;

  @override
  Widget build(BuildContext context) {
    final role = controller.myRole;
    final text = Theme.of(context).textTheme;
    return ValueListenableBuilder<SensorControlView>(
      valueListenable: bridge.view,
      builder: (context, view, _) {
        final state = calibrationStateOf(view);
        final calibrating = view.calibrationStatus == TiltCalibrationStatus.calibrating;
        final ok = view.readyForPlay;
        final canCalibrate = view.listening && !calibrating;
        return DengeCard(
          key: const Key('mp-calibration-card'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(header: true, child: Text('Kalibrasyon', style: text.headlineSmall)),
              const SizedBox(height: DengeSpacing.xs),
              DengeStatusLabel(
                label: state.text,
                color: state.color,
                icon: state.icon,
                busy: state.busy,
                textKey: const Key('mp-calibration-status'),
              ),
              if (!ok) ...[
                const SizedBox(height: DengeSpacing.sm),
                const _Step(number: 1, text: 'Telefonu masaya düz koy ya da yatay ve sabit tut.'),
                const _Step(number: 2, text: '"Kalibre Et"e dokun ve telefonu 1 saniye kıpırdatma.'),
                _Step(
                  number: 3,
                  text: role == PlayerRole.y
                      ? 'Telefonu öne-arkaya eğ: aşağıdaki çubuk hareket etmeli.'
                      : 'Telefonu sağa-sola eğ: aşağıdaki çubuk hareket etmeli.',
                ),
              ],
              if (role != null) ...[
                const SizedBox(height: DengeSpacing.sm),
                _TiltMeter(role: role, view: view),
              ],
              const SizedBox(height: DengeSpacing.sm),
              if (view.isCalibrated)
                OutlinedButton.icon(
                  key: const Key('mp-calibrate-button'),
                  onPressed: canCalibrate ? bridge.calibrate : null,
                  icon: const Icon(Icons.my_location_rounded),
                  label: const Text('Yeniden Kalibre Et'),
                )
              else
                FilledButton.icon(
                  key: const Key('mp-calibrate-button'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  onPressed: canCalibrate ? bridge.calibrate : null,
                  icon: calibrating
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.5, color: DengeColors.onAccent),
                        )
                      : const Icon(Icons.my_location_rounded),
                  label: const Text('Kalibre Et'),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.text});

  final int number;
  final String text;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(color: DengeColors.textSecondary);
    return Padding(
      padding: const EdgeInsets.only(bottom: DengeSpacing.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 22, child: Text('$number.', style: style?.copyWith(fontWeight: FontWeight.w800))),
          Expanded(child: Text(text, style: style)),
        ],
      ),
    );
  }
}

/// Kendi ekseninin eğimi (rol renginde, −1…+1).
class _TiltMeter extends StatelessWidget {
  const _TiltMeter({required this.role, required this.view});

  final PlayerRole role;
  final SensorControlView view;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final color = roleColor(role);
    final value = axisValueForRole(view.control, role);
    final fraction = (value ?? 0.0).clamp(-1.0, 1.0);
    final direction = role == PlayerRole.x ? 'sağa +' : 'aşağı +';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Eğimin (${role.wire}, $direction): ${value == null ? '—' : value.toStringAsFixed(2)}',
          key: const Key('mp-lobby-tilt'),
          style: text.labelLarge?.copyWith(color: color),
        ),
        const SizedBox(height: DengeSpacing.xxs + 2),
        SizedBox(
          height: 10,
          child: LayoutBuilder(
            builder: (context, c) {
              final half = c.maxWidth / 2;
              final w = half * fraction.abs();
              return Stack(
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: DengeColors.surfaceHighest,
                        borderRadius: BorderRadius.circular(DengeRadii.pill),
                      ),
                    ),
                  ),
                  if (value != null)
                    Positioned(
                      left: fraction >= 0 ? half : half - w,
                      width: w,
                      top: 0,
                      bottom: 0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(DengeRadii.pill)),
                      ),
                    ),
                  Positioned(
                    left: half - 1,
                    width: 2,
                    top: 0,
                    bottom: 0,
                    child: const ColoredBox(color: DengeColors.textMuted),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Eylemler
// ---------------------------------------------------------------------------

class _LobbyActions extends StatelessWidget {
  const _LobbyActions({required this.controller, required this.room, required this.game});

  final MultiplayerController controller;
  final RoomInfo room;
  final LobbyGameInfo game;

  String? _hint() {
    final c = controller;
    if (!c.isConnected && c.hasSession) return 'Bağlantı yeniden kurulana kadar oyun başlatılamaz.';
    if (!c.myReady && c.controlReady == false) return 'Hazır olmak için önce telefonunu kalibre et.';
    if (!c.isHost) {
      return c.myReady ? 'Ev sahibinin oyunu başlatması bekleniyor.' : 'Hazır olunca oyunu ev sahibi başlatır.';
    }
    if (c.phase != GamePhase.lobby) return 'Tur sürüyor veya bitti.';
    if (room.status != RoomStatus.full) return 'İkinci oyuncu bekleniyor.';
    if (c.isPeerOffline) return 'Diğer oyuncunun bağlantısı kopuk; dönmesi bekleniyor.';
    if (!game.readyX || !game.readyY) return 'İki oyuncu da hazır olmalı.';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final text = Theme.of(context).textTheme;
    final hint = _hint();
    final readyBusy = c.isBusy(MultiplayerAction.setReady);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!c.myReady)
          DengePrimaryButton(
            buttonKey: const Key('mp-ready-button'),
            label: 'Hazırım',
            icon: Icons.check_rounded,
            busy: readyBusy,
            onPressed: c.canToggleReady ? c.toggleReady : null,
          )
        else
          OutlinedButton.icon(
            key: const Key('mp-ready-button'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: c.canToggleReady ? c.toggleReady : null,
            icon: readyBusy
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.close_rounded),
            label: const Text('Hazır Değilim'),
          ),
        if (c.isHost) ...[
          const SizedBox(height: DengeSpacing.sm),
          DengePrimaryButton(
            buttonKey: const Key('mp-start-button'),
            label: 'Oyunu Başlat',
            icon: Icons.play_arrow_rounded,
            busy: c.isBusy(MultiplayerAction.startGame),
            onPressed: c.canStart ? c.startGame : null,
          ),
        ],
        if (hint != null) ...[
          const SizedBox(height: DengeSpacing.xs),
          Text(
            hint,
            key: const Key('mp-start-hint'),
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary),
          ),
        ],
      ],
    );
  }
}
