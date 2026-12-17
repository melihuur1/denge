import 'package:material_ui/material_ui.dart';

import '../design/denge_components.dart';
import '../design/denge_theme.dart';
import '../multiplayer/multiplayer_controller.dart';
import '../network/denge_connection.dart';
import '../network/protocol.dart';
import '../network/server_endpoint.dart';
import 'room_code_input.dart';

/// Bağlantı ekranı (Aşama 4.1; Aşama 8.5'te sadeleştirildi).
///
/// - Ekran açılınca sunucuya kendiliğinden bağlanılır (release derlemede canlı
///   sunucu); kullanıcı adres girmez, "Bağlan"a basmaz. Kullanıcı yalnızca oda
///   kurar ya da oda koduyla katılır.
/// - Bağlantı durumu üstte kısa bir kartta; hata olursa nedeni (internet yok,
///   sunucuya ulaşılamıyor, güvenli bağlantı kurulamadı…) ve "Tekrar Dene".
/// - Sunucu adresi yalnızca geliştirici derlemelerinde, ikincil "Sunucu
///   ayarları" bölümündedir (canlı sunucu / emülatörde yerel sunucu / elle adres).
/// - Oda işlemleri yalnızca bağlantı hazırken (welcome alındıktan sonra) etkindir.
class MultiplayerConnectScreen extends StatefulWidget {
  const MultiplayerConnectScreen({super.key, required this.controller});

  final MultiplayerController controller;

  @override
  State<MultiplayerConnectScreen> createState() => _MultiplayerConnectScreenState();
}

class _MultiplayerConnectScreenState extends State<MultiplayerConnectScreen> {
  late final TextEditingController _address = TextEditingController(text: widget.controller.address);
  final TextEditingController _code = TextEditingController();

  bool _serverOpen = false;
  String? _addressError;

  /// Son bağlanma denemesi bir hatadan sonra mı başlatıldı ("yeniden deneniyor").
  bool _retrying = false;

  MultiplayerController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _address.addListener(_onAddressChanged);
    _code.addListener(_onCodeChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoConnect());
  }

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  void _onAddressChanged() {
    setState(() => _addressError = null);
  }

  void _onCodeChanged() => setState(() {});

  /// Ekran açılışında bir kez: bağlı değilsek ve kullanıcıya gösterilen bir
  /// bildirim yoksa (ör. "yeniden bağlanmadan vazgeçildi") bağlan.
  void _autoConnect() {
    if (!mounted || !_c.autoConnect) return;
    if (_c.connectionStatus != DengeConnectionStatus.disconnected || !_c.canConnect) return;
    if (_c.notice != null) return;
    _connect();
  }

  void _connect() {
    FocusScope.of(context).unfocus();
    final retry = _c.connectionStatus == DengeConnectionStatus.error;
    // Release derlemede adres alanı yoktur: kontrolcünün (canlı) adresi kullanılır.
    final error = _c.connect(_c.allowsCustomAddress ? _address.text : null);
    setState(() {
      _addressError = error;
      _retrying = error == null && retry;
      if (error != null && _c.allowsCustomAddress) _serverOpen = true;
    });
  }

  /// Geliştirici ayarları: alandaki adrese geçer (bağlıysa önce bağlantıyı kapatır).
  void _applyAddress() {
    final parsed = parseServerAddress(_address.text, allowInsecure: _c.allowsInsecureAddress);
    if (!parsed.isValid) {
      setState(() => _addressError = parsed.error);
      return;
    }
    if (!_c.canConnect) _c.disconnect();
    _connect();
  }

  void _pickAddress(String address) {
    _address.text = address;
    _applyAddress();
  }

  @override
  Widget build(BuildContext context) {
    final status = _c.connectionStatus;
    if (status != DengeConnectionStatus.connecting) _retrying = false;
    final notice = _c.notice;
    final error = _c.error;
    final narrow = MediaQuery.sizeOf(context).width < 360;
    final side = narrow ? DengeSpacing.md : DengeSpacing.lg - 4;
    final codeComplete = normalizeRoomCode(_code.text) != null;

    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(side, DengeSpacing.xs, side, DengeSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (notice != null) ...[
            DengeNotice(
              key: const Key('mp-notice'),
              tone: _toneOf(_c.noticeKind),
              message: notice,
              onDismiss: _c.dismissNotice,
            ),
            const SizedBox(height: DengeSpacing.sm),
          ],
          _ConnectionCard(controller: _c, retrying: _retrying, onConnect: _connect),
          const SizedBox(height: DengeSpacing.md),
          _CreateRoomCard(controller: _c),
          const SizedBox(height: DengeSpacing.sm),
          _JoinRoomCard(
            controller: _c,
            code: _code,
            codeComplete: codeComplete,
            onJoin: _join,
          ),
          if (error != null && error != _addressError) ...[
            const SizedBox(height: DengeSpacing.sm),
            DengeNotice(key: const Key('mp-error'), tone: DengeNoticeTone.error, message: error),
          ],
          if (_c.isUncertain) ...[
            const SizedBox(height: DengeSpacing.sm),
            OutlinedButton.icon(
              key: const Key('mp-refresh-button'),
              onPressed: _c.refreshConnection,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Bağlantıyı Yenile'),
            ),
          ],
          if (_c.allowsCustomAddress) ...[
            const SizedBox(height: DengeSpacing.lg),
            _ServerSettings(
              controller: _c,
              address: _address,
              addressError: _addressError,
              open: _serverOpen,
              onToggle: () => setState(() => _serverOpen = !_serverOpen),
              onApply: _applyAddress,
              onPick: _pickAddress,
            ),
          ],
        ],
      ),
    );
  }

  void _join() {
    FocusScope.of(context).unfocus();
    _c.joinRoom(_code.text);
  }
}

DengeNoticeTone _toneOf(NoticeKind kind) => switch (kind) {
      NoticeKind.success => DengeNoticeTone.success,
      NoticeKind.info => DengeNoticeTone.info,
      NoticeKind.warning => DengeNoticeTone.warning,
    };

/// Bağlantı durumu; yalnızca bağlı değilken veya hatada tek bir eylem.
class _ConnectionCard extends StatelessWidget {
  const _ConnectionCard({
    required this.controller,
    required this.retrying,
    required this.onConnect,
  });

  final MultiplayerController controller;
  final bool retrying;
  final VoidCallback onConnect;

  /// Geliştirici derlemesinde, canlı olmayan bir adreste ek ipucu.
  String? _developerHint(MultiplayerController c) {
    if (!c.allowsCustomAddress || c.usesProductionServer) return null;
    return switch (c.connectionFailureKind) {
      ConnectionFailureKind.unreachable || ConnectionFailureKind.timeout || ConnectionFailureKind.closed =>
        'Sunucu adresini kontrol et; yerel sunucu için telefon ve bilgisayar aynı ağda olmalı.',
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final text = Theme.of(context).textTheme;
    final status = c.connectionStatus;
    final failure = c.connectionError;

    final (String label, Color color, IconData icon) = switch (status) {
      DengeConnectionStatus.disconnected => ('Bağlı değil', DengeColors.textSecondary, Icons.cloud_off_rounded),
      DengeConnectionStatus.connecting =>
        (retrying ? 'Yeniden deneniyor…' : 'Bağlanıyor…', DengeColors.warning, Icons.sync_rounded),
      DengeConnectionStatus.connected => ('Bağlı', DengeColors.goal, Icons.cloud_done_rounded),
      DengeConnectionStatus.error => ('Bağlantı hatası', DengeColors.danger, Icons.error_outline_rounded),
    };

    final Widget detail;
    switch (status) {
      case DengeConnectionStatus.disconnected:
        detail = Text(
          'Oda kurmak veya bir odaya katılmak için sunucuya bağlan.',
          style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary),
        );
      case DengeConnectionStatus.connecting:
        detail = Text(
          c.allowsCustomAddress ? c.address : 'Oyun sunucusuna bağlanılıyor; birkaç saniye sürebilir.',
          key: const Key('mp-connecting-detail'),
          style: text.bodySmall,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        );
      case DengeConnectionStatus.connected:
        detail = Text(
          c.levels.isEmpty ? 'Sunucu hazır · bölümler alınıyor…' : 'Sunucu hazır · ${c.levels.length} bölüm',
          key: const Key('mp-level-count'),
          style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary),
        );
      case DengeConnectionStatus.error:
        final hint = _developerHint(c);
        detail = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (failure != null)
              Text(failure, key: const Key('mp-connection-error'), style: text.bodyMedium),
            if (hint != null) ...[
              const SizedBox(height: DengeSpacing.xxs),
              Text(hint, key: const Key('mp-connection-hint'), style: text.bodySmall),
            ],
          ],
        );
    }

    final Widget? action = switch (status) {
      DengeConnectionStatus.disconnected => FilledButton.icon(
          key: const Key('mp-connect-button'),
          onPressed: onConnect,
          icon: const Icon(Icons.link_rounded),
          label: const Text('Bağlan'),
        ),
      DengeConnectionStatus.error => FilledButton.icon(
          key: const Key('mp-connect-button'),
          onPressed: onConnect,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Tekrar Dene'),
        ),
      DengeConnectionStatus.connecting => OutlinedButton.icon(
          key: const Key('mp-disconnect-button'),
          onPressed: c.disconnect,
          icon: const Icon(Icons.close_rounded),
          label: const Text('Vazgeç'),
        ),
      DengeConnectionStatus.connected => null,
    };

    return DengeCard(
      key: const Key('mp-connection-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DengeOverline('SUNUCU BAĞLANTISI'),
          const SizedBox(height: DengeSpacing.xs),
          DengeStatusLabel(
            label: label,
            color: color,
            icon: icon,
            busy: status == DengeConnectionStatus.connecting,
            textKey: const Key('mp-connection-status'),
            style: text.titleMedium,
          ),
          const SizedBox(height: DengeSpacing.xxs),
          detail,
          if (action != null) ...[
            const SizedBox(height: DengeSpacing.sm),
            action,
          ],
        ],
      ),
    );
  }
}

class _CreateRoomCard extends StatelessWidget {
  const _CreateRoomCard({required this.controller});

  final MultiplayerController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final text = Theme.of(context).textTheme;
    return DengeCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Yeni oda kur', style: text.titleLarge),
          const SizedBox(height: DengeSpacing.xxs),
          Text(
            'Ev sahibi X oyuncusu olur. Oda kodunu arkadaşınla paylaş.',
            style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary),
          ),
          const SizedBox(height: DengeSpacing.sm),
          DengePrimaryButton(
            buttonKey: const Key('mp-create-button'),
            compact: true,
            label: c.isBusy(MultiplayerAction.createRoom) ? 'Oda kuruluyor…' : 'Oda Oluştur',
            icon: Icons.add_rounded,
            busy: c.isBusy(MultiplayerAction.createRoom),
            onPressed: c.canCreateOrJoin ? () => c.createRoom() : null,
          ),
        ],
      ),
    );
  }
}

class _JoinRoomCard extends StatelessWidget {
  const _JoinRoomCard({
    required this.controller,
    required this.code,
    required this.codeComplete,
    required this.onJoin,
  });

  final MultiplayerController controller;
  final TextEditingController code;
  final bool codeComplete;
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final text = Theme.of(context).textTheme;
    final busy = c.isBusy(MultiplayerAction.joinRoom);
    return DengeCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Koduyla katıl', style: text.titleLarge),
          const SizedBox(height: DengeSpacing.xxs),
          Text(
            'Arkadaşının paylaştığı 6 karakterlik oda kodunu gir. Katılan Y oyuncusu olur.',
            style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary),
          ),
          const SizedBox(height: DengeSpacing.sm),
          RoomCodeInput(
            fieldKey: const Key('mp-code-field'),
            controller: code,
            enabled: c.isConnected,
            onSubmitted: (_) {
              if (c.canCreateOrJoin && codeComplete) onJoin();
            },
          ),
          const SizedBox(height: DengeSpacing.xxs),
          Text(
            '${code.text.length}/$kRoomCodeLength · harf ve rakam',
            key: const Key('mp-code-counter'),
            style: text.bodySmall,
          ),
          const SizedBox(height: DengeSpacing.sm),
          FilledButton.icon(
            key: const Key('mp-join-button'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(56),
              backgroundColor: DengeColors.surfaceHighest,
              foregroundColor: DengeColors.textPrimary,
              textStyle: text.titleMedium?.copyWith(fontWeight: FontWeight.w900, letterSpacing: 0.6),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(DengeRadii.lg)),
            ),
            onPressed: c.canCreateOrJoin && codeComplete ? onJoin : null,
            icon: busy
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.5, color: DengeColors.textPrimary),
                  )
                : const Icon(Icons.login_rounded),
            label: Text(busy ? 'Katılınıyor…' : 'Odaya Katıl'),
          ),
          if (!c.isConnected) ...[
            const SizedBox(height: DengeSpacing.xs),
            Text(
              c.connectionStatus == DengeConnectionStatus.connecting
                  ? 'Sunucuya bağlanılınca oda işlemleri açılır.'
                  : 'Oda işlemleri için sunucu bağlantısı gerekli.',
              key: const Key('mp-room-hint'),
              style: text.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

/// Yalnızca geliştirici derlemelerinde: sunucu adresi, kaynağı ve hızlı seçim.
class _ServerSettings extends StatelessWidget {
  const _ServerSettings({
    required this.controller,
    required this.address,
    required this.addressError,
    required this.open,
    required this.onToggle,
    required this.onApply,
    required this.onPick,
  });

  final MultiplayerController controller;
  final TextEditingController address;
  final String? addressError;
  final bool open;
  final VoidCallback onToggle;
  final VoidCallback onApply;
  final void Function(String address) onPick;

  /// Alandaki adresin kaynağı; kullanıcı değiştirdiyse `null`.
  ServerAddressSource? _source() {
    final current = address.text.trim();
    final book = controller.addressBook;
    if (book != null && current == book.initial.address) return book.initial.source;
    if (current == kProductionServerAddress) return ServerAddressSource.production;
    return null;
  }

  String _sourceText(ServerAddressSource? source) => switch (source) {
        ServerAddressSource.remembered => 'Bu oturumda en son bu adrese bağlanıldı.',
        ServerAddressSource.configured => 'Uygulamanın yapılandırılmış sunucu adresi.',
        ServerAddressSource.emulator =>
          'Android emülatörü adresi: bilgisayardaki yerel sunucuya bağlanır. Fiziksel telefonda çalışmaz.',
        ServerAddressSource.production => 'Canlı Denge sunucusu (wss://, TLS sertifikası doğrulanır).',
        null => 'Yerel sunucu için ws://<bilgisayar-IP>:<port>/ws gir. '
            'Telefon ile bilgisayar aynı Wi‑Fi ağında olmalı.',
      };

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final text = Theme.of(context).textTheme;
    final current = address.text.trim();
    final source = _source();
    final playerId = c.playerId;
    final book = c.addressBook;
    // Odadayken sunucu değiştirilemez; bağlanırken değiştirmek denemeyi iptal edip yenisini başlatır.
    final editable = !c.hasSession;
    return DengeCard(
      key: const Key('mp-server-settings'),
      color: DengeColors.surfaceLow,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: InkWell(
              key: const Key('mp-server-toggle'),
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.md, vertical: DengeSpacing.sm),
                child: Row(
                  children: [
                    const Icon(Icons.dns_rounded, color: DengeColors.textSecondary),
                    const SizedBox(width: DengeSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Sunucu ayarları', style: text.titleSmall),
                          const SizedBox(height: 2),
                          Text(
                            current.isEmpty ? 'Adres girilmedi' : current,
                            key: const Key('mp-server-summary'),
                            style: text.bodySmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            'Yalnızca geliştirici derlemesinde',
                            style: text.labelSmall?.copyWith(color: DengeColors.textMuted),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      color: DengeColors.textMuted,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(DengeSpacing.md, 0, DengeSpacing.md, DengeSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: DengeSpacing.xs,
                    runSpacing: DengeSpacing.xs,
                    children: [
                      ActionChip(
                        key: const Key('mp-server-production'),
                        avatar: const Icon(Icons.public_rounded, size: 18),
                        label: const Text('Canlı sunucu'),
                        onPressed: editable ? () => onPick(kProductionServerAddress) : null,
                      ),
                      if (book != null && book.deviceKind.isEmulator)
                        ActionChip(
                          key: const Key('mp-server-local'),
                          avatar: const Icon(Icons.computer_rounded, size: 18),
                          label: const Text('Bu bilgisayar'),
                          onPressed: editable ? () => onPick(kEmulatorServerAddress) : null,
                        ),
                    ],
                  ),
                  const SizedBox(height: DengeSpacing.sm),
                  TextField(
                    key: const Key('mp-address-field'),
                    controller: address,
                    enabled: editable,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'Sunucu adresi',
                      hintText: 'ws://192.168.1.20:8080/ws',
                      errorText: addressError,
                      errorMaxLines: 3,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => onApply(),
                  ),
                  const SizedBox(height: DengeSpacing.xs),
                  Text(_sourceText(source), key: const Key('mp-address-help'), style: text.bodySmall),
                  if (book != null && book.configuredAddressInvalid) ...[
                    const SizedBox(height: DengeSpacing.xxs),
                    Text(
                      'Derleme yapılandırmasındaki sunucu adresi geçersiz olduğu için kullanılmadı.',
                      style: text.bodySmall?.copyWith(color: DengeColors.warning),
                    ),
                  ],
                  const SizedBox(height: DengeSpacing.xs),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton.icon(
                      key: const Key('mp-server-apply'),
                      onPressed: editable ? onApply : null,
                      icon: const Icon(Icons.swap_horiz_rounded),
                      label: const Text('Bu adrese bağlan'),
                    ),
                  ),
                  if (playerId != null) ...[
                    const SizedBox(height: DengeSpacing.xs),
                    Text(
                      'Oyuncu kimliği (sunucu): ${_shortId(playerId)}',
                      key: const Key('mp-player-id'),
                      style: text.bodySmall?.copyWith(color: DengeColors.textMuted),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

String _shortId(String id) => id.length <= 8 ? id : '${id.substring(0, 8)}…';
