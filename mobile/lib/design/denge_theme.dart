// DENGE ortak tasarım sistemi (Aşama 4.0): renk, aralık, köşe ve tipografi
// belirteçleri ile uygulama teması. Harici font veya görsel varlık
// kullanılmaz; yazı tipi platformun varsayılanıdır (Android'de Roboto).

import 'package:material_ui/material_ui.dart';

/// Renk belirteçleri. Anlamlar sabittir: camgöbeği yalnızca X oyuncusu,
/// turuncu yalnızca Y oyuncusu, yeşil başarı/hedef ve ana eylem içindir.
abstract final class DengeColors {
  /// Uygulama zemini (koyu lacivert).
  static const Color background = Color(0xFF0B1224);

  /// Yüzey basamakları (zeminden yukarı doğru açılır).
  static const Color surfaceLowest = Color(0xFF080D1B);
  static const Color surfaceLow = Color(0xFF0F182E);
  static const Color surface = Color(0xFF131D36);
  static const Color surfaceHigh = Color(0xFF1A2644);
  static const Color surfaceHighest = Color(0xFF223052);

  /// Kenarlar: kart kenarı ve belirgin kenar.
  static const Color outlineSoft = Color(0xFF223052);
  static const Color outline = Color(0xFF34446B);

  /// Metin: birincil, ikincil ve soluk (tümü zemin ve kart üzerinde ≥ 4,5:1).
  static const Color textPrimary = Color(0xFFEEF2FC);
  static const Color textSecondary = Color(0xFFA9B4D0);
  static const Color textMuted = Color(0xFF8590AE);

  /// X oyuncusu (yatay eksen): camgöbeği.
  static const Color playerX = Color(0xFF36D9F5);

  /// Y oyuncusu (dikey eksen): turuncu.
  static const Color playerY = Color(0xFFFFB85C);

  /// Başarı ve hedef: yeşil (ana eylem butonu da bu rengi kullanır).
  static const Color goal = Color(0xFF43D9A0);

  /// Hata ve tehlike.
  static const Color danger = Color(0xFFFF6B7D);

  /// Dikkat (ör. yeniden bağlanıyor, kalibrasyon gerekli). Y oyuncusunun
  /// turuncusundan ayrışan sarı; durumlar her zaman metin ve simgeyle de
  /// ayırt edilir (yalnızca renge dayanılmaz).
  static const Color warning = Color(0xFFFFE066);

  /// Parlak vurgu renklerinin (X, Y, hedef, hata) üzerindeki metin.
  static const Color onAccent = background;
}

/// Aralık ölçeği (dp). Bileşenler arası boşluklar yalnızca bu değerlerden
/// seçilir.
abstract final class DengeSpacing {
  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 24;
  static const double xl = 32;
  static const double xxl = 48;
}

/// Köşe yarıçapları (dp).
abstract final class DengeRadii {
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 20;
  static const double pill = 999;
}

abstract final class DengeTheme {
  static const ColorScheme colorScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: DengeColors.goal,
    onPrimary: DengeColors.onAccent,
    primaryContainer: Color(0xFF123A36),
    onPrimaryContainer: DengeColors.goal,
    secondary: DengeColors.playerX,
    onSecondary: DengeColors.onAccent,
    secondaryContainer: Color(0xFF10324A),
    onSecondaryContainer: DengeColors.playerX,
    tertiary: DengeColors.playerY,
    onTertiary: DengeColors.onAccent,
    tertiaryContainer: Color(0xFF3A2C22),
    onTertiaryContainer: DengeColors.playerY,
    error: DengeColors.danger,
    onError: DengeColors.onAccent,
    errorContainer: Color(0xFF3B1A2A),
    onErrorContainer: DengeColors.danger,
    surface: DengeColors.background,
    onSurface: DengeColors.textPrimary,
    onSurfaceVariant: DengeColors.textSecondary,
    surfaceContainerLowest: DengeColors.surfaceLowest,
    surfaceContainerLow: DengeColors.surfaceLow,
    surfaceContainer: DengeColors.surface,
    surfaceContainerHigh: DengeColors.surfaceHigh,
    surfaceContainerHighest: DengeColors.surfaceHighest,
    outline: DengeColors.outline,
    outlineVariant: DengeColors.outlineSoft,
    inverseSurface: DengeColors.textPrimary,
    onInverseSurface: DengeColors.background,
    inversePrimary: Color(0xFF0E7A57),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
    surfaceTint: Color(0x00000000),
  );

  /// Tipografik hiyerarşi: başlıklar ağır (w800/w700), gövde normal ağırlık
  /// ve rahat satır aralığıyla; etiketler aralıklı.
  static TextTheme _textTheme(TextTheme raw) {
    // Önce metin renkleri uygulanır; slot ayarları (ör. bodySmall'un ikincil
    // rengi) sonra yapılır, aksi halde apply onları ezer.
    final base = raw.apply(bodyColor: DengeColors.textPrimary, displayColor: DengeColors.textPrimary);
    return base.copyWith(
        displaySmall: base.displaySmall?.copyWith(
          fontSize: 36, fontWeight: FontWeight.w900, height: 1.1, letterSpacing: 0,
        ),
        headlineSmall: base.headlineSmall?.copyWith(
          fontSize: 24, fontWeight: FontWeight.w800, height: 1.2, letterSpacing: -0.2,
        ),
        titleLarge: base.titleLarge?.copyWith(
          fontSize: 20, fontWeight: FontWeight.w700, height: 1.25, letterSpacing: 0,
        ),
        titleMedium: base.titleMedium?.copyWith(
          fontSize: 16, fontWeight: FontWeight.w700, height: 1.3, letterSpacing: 0.1,
        ),
        titleSmall: base.titleSmall?.copyWith(
          fontSize: 14, fontWeight: FontWeight.w700, height: 1.3, letterSpacing: 0.1,
        ),
        bodyLarge: base.bodyLarge?.copyWith(
          fontSize: 16, fontWeight: FontWeight.w400, height: 1.45, letterSpacing: 0.1,
        ),
        bodyMedium: base.bodyMedium?.copyWith(
          fontSize: 14, fontWeight: FontWeight.w400, height: 1.45, letterSpacing: 0.1,
        ),
        bodySmall: base.bodySmall?.copyWith(
          fontSize: 12.5, fontWeight: FontWeight.w400, height: 1.4, letterSpacing: 0.2,
          color: DengeColors.textSecondary,
        ),
        labelLarge: base.labelLarge?.copyWith(
          fontSize: 15, fontWeight: FontWeight.w800, height: 1.2, letterSpacing: 0.4,
        ),
        labelMedium: base.labelMedium?.copyWith(
          fontSize: 12, fontWeight: FontWeight.w800, height: 1.2, letterSpacing: 1.6,
        ),
        labelSmall: base.labelSmall?.copyWith(
          fontSize: 11, fontWeight: FontWeight.w700, height: 1.2, letterSpacing: 1.2,
        ),
      );
  }

  static ThemeData dark() {
    final base = ThemeData(brightness: Brightness.dark, colorScheme: colorScheme);
    final text = _textTheme(base.textTheme);
    final buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(DengeRadii.md));
    const buttonPadding = EdgeInsets.symmetric(horizontal: DengeSpacing.lg - 4, vertical: DengeSpacing.sm);
    return base.copyWith(
      scaffoldBackgroundColor: DengeColors.background,
      canvasColor: DengeColors.background,
      textTheme: text,
      appBarTheme: AppBarTheme(
        backgroundColor: DengeColors.background,
        foregroundColor: DengeColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: text.titleLarge,
      ),
      cardTheme: CardThemeData(
        color: DengeColors.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DengeRadii.lg),
          side: const BorderSide(color: DengeColors.outlineSoft),
        ),
      ),
      dividerTheme: const DividerThemeData(color: DengeColors.outlineSoft, thickness: 1, space: 1),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: DengeColors.goal,
          foregroundColor: DengeColors.onAccent,
          disabledBackgroundColor: DengeColors.surfaceHighest,
          disabledForegroundColor: DengeColors.textMuted,
          minimumSize: const Size(64, 48),
          padding: buttonPadding,
          shape: buttonShape,
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: DengeColors.textPrimary,
          disabledForegroundColor: DengeColors.textMuted,
          minimumSize: const Size(64, 48),
          padding: buttonPadding,
          shape: buttonShape,
          side: const BorderSide(color: DengeColors.outline),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: DengeColors.textPrimary,
          minimumSize: const Size(48, 48),
          shape: buttonShape,
          textStyle: text.labelLarge,
        ),
      ),
    );
  }
}
