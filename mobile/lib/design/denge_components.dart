// DENGE ortak bileşenleri (Aşama 4.0): kart, ana eylem butonu ve bölüm
// başlıkları. Renk/aralık/tipografi yalnızca denge_theme.dart
// belirteçlerinden gelir.

import 'package:material_ui/material_ui.dart';

import 'denge_theme.dart';

/// Koyu yüzeyli, ince kenarlı kart. [onTap] verilirse dokunulabilir olur ve
/// erişilebilirlik ağacında buton olarak duyurulur.
class DengeCard extends StatelessWidget {
  const DengeCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(DengeSpacing.md),
    this.color = DengeColors.surface,
    this.borderColor = DengeColors.outlineSoft,
    this.borderWidth = 1,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final Color color;
  final Color borderColor;

  /// Seçili/vurgulu kartlarda kalın kenar (ör. 2).
  final double borderWidth;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(DengeRadii.lg),
      side: BorderSide(color: borderColor, width: borderWidth),
    );
    final content = Padding(padding: padding, child: child);
    return Material(
      color: color,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? content
          : Semantics(
              button: true,
              child: InkWell(onTap: onTap, customBorder: shape, child: content),
            ),
    );
  }
}

/// Ekranın ana eylemi (ör. "Oyna"): tam genişlik, en az 64 dp yükseklik,
/// büyük etiket. Büyütülmüş metinde yükseklik içeriğe göre artar.
class DengePrimaryButton extends StatelessWidget {
  const DengePrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.buttonKey,
    this.busy = false,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  /// İçteki [FilledButton]'ın anahtarı (testler düğmenin etkinliğini okur).
  final Key? buttonKey;

  /// Simge yerine dönen gösterge (bekleyen istek).
  final bool busy;

  /// Ekran içi ikincil bölümler için daha alçak (56 dp) ve küçük etiketli.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final style = FilledButton.styleFrom(
      minimumSize: Size.fromHeight(compact ? 56 : 64),
      padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.lg, vertical: DengeSpacing.sm),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(DengeRadii.lg)),
      textStyle: (compact ? text.titleMedium : text.titleLarge)
          ?.copyWith(fontWeight: FontWeight.w900, letterSpacing: compact ? 0.6 : 1.2),
    );
    final labelText = Text(label, textAlign: TextAlign.center);
    final iconSize = compact ? 24.0 : 30.0;
    final Widget? leading = busy
        ? SizedBox.square(
            dimension: iconSize - 6,
            child: const CircularProgressIndicator(strokeWidth: 2.5, color: DengeColors.onAccent),
          )
        : icon == null
            ? null
            : Icon(icon, size: iconSize);
    return leading == null
        ? FilledButton(key: buttonKey, style: style, onPressed: onPressed, child: labelText)
        : FilledButton.icon(
            key: buttonKey,
            style: style,
            onPressed: onPressed,
            icon: leading,
            label: labelText,
          );
  }
}

/// Bölüm başlığı: büyük başlık ve isteğe bağlı açıklama satırı.
class DengeSectionHeader extends StatelessWidget {
  const DengeSectionHeader({super.key, required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(title, style: text.headlineSmall)),
        if (subtitle != null) ...[
          const SizedBox(height: DengeSpacing.xxs),
          Text(subtitle!, style: text.bodyMedium?.copyWith(color: DengeColors.textSecondary)),
        ],
      ],
    );
  }
}

/// Küçük, aralıklı bölüm etiketi (ikincil alanlar için). Metin kaynağında
/// büyük harfle yazılmalıdır: Dart'ın toUpperCase'i Türkçe "i"yi "I" yapar.
class DengeOverline extends StatelessWidget {
  const DengeOverline(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(color: DengeColors.textMuted),
      ),
    );
  }
}

/// Bildirim türleri (Aşama 4.1).
enum DengeNoticeTone {
  error(DengeColors.danger, Icons.error_outline_rounded),
  warning(DengeColors.warning, Icons.warning_amber_rounded),
  success(DengeColors.goal, Icons.check_circle_outline_rounded),
  info(DengeColors.textSecondary, Icons.info_outline_rounded);

  const DengeNoticeTone(this.color, this.icon);

  final Color color;
  final IconData icon;
}

/// Satır içi bildirim: tür rengi ve simgesi, metin ve isteğe bağlı kapatma.
/// Tür yalnızca renkle değil simgeyle de ayırt edilir.
class DengeNotice extends StatelessWidget {
  const DengeNotice({
    super.key,
    required this.tone,
    required this.message,
    this.title,
    this.onDismiss,
    this.action,
  });

  final DengeNoticeTone tone;
  final String message;
  final String? title;
  final VoidCallback? onDismiss;

  /// Bildirimin altında gösterilen eylem (ör. "Tekrar Dene").
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final color = tone.color;
    return Container(
      padding: EdgeInsets.fromLTRB(
        DengeSpacing.sm,
        DengeSpacing.sm,
        onDismiss == null ? DengeSpacing.sm : DengeSpacing.xxs,
        DengeSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: 0.10), DengeColors.surface),
        borderRadius: BorderRadius.circular(DengeRadii.md),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            // Başlıksız bildirimde simge, metin ve kapatma düğmesi ortalanır
            // (tek satırda düğme yüksekliği alta boşluk bırakmasın).
            crossAxisAlignment: title == null ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: title == null ? 0 : 1),
                child: Icon(tone.icon, color: color, size: 22),
              ),
              const SizedBox(width: DengeSpacing.xs + 2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (title != null) ...[
                      Text(title!, style: text.titleSmall?.copyWith(color: color)),
                      const SizedBox(height: 2),
                    ],
                    Text(message, style: text.bodyMedium),
                  ],
                ),
              ),
              if (onDismiss != null)
                IconButton(
                  tooltip: 'Kapat',
                  onPressed: onDismiss,
                  color: DengeColors.textSecondary,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
            ],
          ),
          if (action != null) ...[
            const SizedBox(height: DengeSpacing.xs),
            Align(alignment: AlignmentDirectional.centerEnd, child: action),
          ],
        ],
      ),
    );
  }
}

/// Durum etiketi: simge (veya dönen gösterge) + renkli metin. Durumlar renge
/// ek olarak metin ve simgeyle de ayırt edilir.
class DengeStatusLabel extends StatelessWidget {
  const DengeStatusLabel({
    super.key,
    required this.label,
    required this.color,
    required this.icon,
    this.busy = false,
    this.textKey,
    this.style,
    this.maxLines,
    this.scaleDown = false,
    this.semanticsLabel,
  });

  final String label;
  final Color color;
  final IconData icon;

  /// Simge yerine dönen gösterge (ör. bağlanıyor).
  final bool busy;

  /// Metin parçacığının anahtarı (testler metni okur).
  final Key? textKey;
  final TextStyle? style;

  /// Verilirse metin bu kadar satırda üç noktayla kısalır (kompakt göstergeler).
  /// [scaleDown] ile birlikte kullanılmaz.
  final int? maxLines;

  /// true ise metin hiç kısaltılmaz: tek satırdır ve sığmazsa etiket simgesiyle
  /// birlikte bütünüyle küçültülür (Aşama 4.4: "Yeniden bağlanılı…" kırpılması).
  final bool scaleDown;

  /// Ekran okuyucu için görünen metinden farklı, daha açıklayıcı ad (etiketin
  /// tamamı tek öğe olarak bu adla okunur).
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final base = style ?? Theme.of(context).textTheme.titleSmall;
    final text = Text(
      label,
      key: textKey,
      maxLines: scaleDown ? 1 : maxLines,
      softWrap: !scaleDown,
      overflow: scaleDown || maxLines == null ? null : TextOverflow.ellipsis,
      style: base?.copyWith(color: color),
    );
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (busy)
          SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2.2, color: color),
          )
        else
          Icon(icon, color: color, size: 18),
        const SizedBox(width: DengeSpacing.xs - 2),
        if (scaleDown) text else Flexible(child: text),
      ],
    );
    final Widget fitted =
        scaleDown ? FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerEnd, child: row) : row;
    final spoken = semanticsLabel;
    // Etiket (simge + metin) ekran okuyucuda tek öğe olarak, açıklayıcı adıyla okunur.
    return spoken == null ? fitted : Semantics(label: spoken, excludeSemantics: true, child: fitted);
  }
}

/// Küçük etiket (ör. "Sen", "Ev sahibi").
class DengeTag extends StatelessWidget {
  const DengeTag(this.text, {super.key, this.color = DengeColors.textSecondary});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: DengeSpacing.xs, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(DengeRadii.pill),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color, letterSpacing: 0.4),
      ),
    );
  }
}
