import 'package:flutter/material.dart';

import 'models/models.dart';

// Statusfärger valda för att synas i direkt solljus. Status visas alltid även
// som text eller symbol, så att färgen aldrig är enda informationen.
const kOk = Color(0xFF1B7F3B);
const kSoon = Color(0xFFF2B600);
const kFull = Color(0xFFC62828);
const kDone = Color(0xFF6B6B6B);
const kBrand = Color(0xFF003D7A);
const kMyPosition = Color(0xFF1565C0);

// Ytuppgifter. Typen visas också med symbol, text och (på kartan) streckmönster.
const kTaskPick = Color(0xFF00695C);
const kTaskBlow = Color(0xFF6A1B9A);

Color taskColor(TaskKind k) => k == TaskKind.blasa ? kTaskBlow : kTaskPick;

// Ärenden: nivån visas alltid också med text (HÖG/MEDEL/LÅG) och symbol.
const kSevHigh = Color(0xFFC62828);
const kSevMedium = Color(0xFFF2B600);
const kSevLow = Color(0xFF455A64);

Color severityColor(Severity s) => switch (s) {
      Severity.hog => kSevHigh,
      Severity.medel => kSevMedium,
      Severity.lag => kSevLow,
    };

Color onSeverityColor(Severity s) => s == Severity.medel ? Colors.black : Colors.white;

IconData severityIcon(Severity s) => switch (s) {
      Severity.hog => Icons.priority_high,
      Severity.medel => Icons.report_outlined,
      Severity.lag => Icons.low_priority,
    };

/// Symbolen för ett ärende.
const IconData kIssueIcon = Icons.report;

/// Symbolen för en papperskorg. Används överallt där en korg visas.
const IconData kBinIcon = Icons.delete;

/// Plocka skräp har en kvast, så att ytan inte förväxlas med en papperskorg.
IconData taskIcon(TaskKind k) => k == TaskKind.blasa ? Icons.air : Icons.cleaning_services;

Color statusColor(BinStatus s) => switch (s) {
      BinStatus.ok => kOk,
      BinStatus.snartFull => kSoon,
      BinStatus.full => kFull,
    };

Color onStatusColor(BinStatus s) => s == BinStatus.snartFull ? Colors.black : Colors.white;

IconData statusIcon(BinStatus s) => switch (s) {
      BinStatus.ok => Icons.check_circle_outline,
      BinStatus.snartFull => Icons.hourglass_bottom,
      BinStatus.full => Icons.priority_high,
    };

/// Hörnradie för kort, knappar och rutor. Samma överallt så att appen ser ut som en helhet.
const double kRadius = 14;

/// Grönt som syns både mot vit och svart bakgrund (bockar och text, inte knappytor).
Color okOn(Brightness b) => b == Brightness.dark ? const Color(0xFF5FD68A) : kOk;

/// Hög kontrast, stora tryckytor (minst 64 dp) för handskar och utomhusbruk.
/// Ytorna är rent vita, grå eller svarta: ingen färgton som bleknar i solljus.
/// Kräver Flutter 3.44 eller senare (AppBarThemeData/InputDecorationThemeData och flutter_local_notifications).
ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final fg = dark ? Colors.white : Colors.black;
  final bg = dark ? Colors.black : Colors.white;
  final primary = dark ? const Color(0xFF9CC8FF) : kBrand;
  final onPrimary = dark ? Colors.black : Colors.white;
  final scheme = ColorScheme.fromSeed(seedColor: kBrand, brightness: brightness).copyWith(
    primary: primary,
    onPrimary: onPrimary,
    surface: bg,
    onSurface: fg,
    onSurfaceVariant: dark ? const Color(0xFFD6D6D6) : const Color(0xFF2B2B2B),
    outline: fg,
    outlineVariant: dark ? const Color(0xFF5A5A5A) : const Color(0xFF9AA3AD),
    surfaceTint: Colors.transparent,
    surfaceContainerLowest: bg,
    surfaceContainerLow: dark ? const Color(0xFF141414) : const Color(0xFFF3F5F7),
    surfaceContainer: dark ? const Color(0xFF1A1A1A) : const Color(0xFFECEFF2),
    surfaceContainerHigh: dark ? const Color(0xFF222222) : const Color(0xFFE4E8EC),
    surfaceContainerHighest: dark ? const Color(0xFF2A2A2A) : const Color(0xFFDADFE5),
    secondaryContainer: primary,
    onSecondaryContainer: onPrimary,
  );
  const big = Size(64, 64);
  const label = TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 0.3);
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius));
  final framed = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(kRadius + 4),
    side: BorderSide(color: fg, width: 2),
  );
  const pad = EdgeInsets.symmetric(horizontal: 20, vertical: 12);

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: bg,
    textTheme: Typography.englishLike2021.apply(fontSizeFactor: 1.15, bodyColor: fg, displayColor: fg),
    materialTapTargetSize: MaterialTapTargetSize.padded,
    appBarTheme: AppBarThemeData(
      backgroundColor: dark ? const Color(0xFF111111) : kBrand,
      foregroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      toolbarHeight: 76,
      iconTheme: const IconThemeData(color: Colors.white, size: 30),
      actionsIconTheme: const IconThemeData(color: Colors.white, size: 32),
      titleTextStyle: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Colors.white),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: big, textStyle: label, shape: shape, padding: pad),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: big,
        textStyle: label,
        shape: shape,
        padding: pad,
        foregroundColor: fg,
        side: BorderSide(color: fg, width: 2),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(minimumSize: big, textStyle: label, padding: pad),
    ),
    iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(minimumSize: big)),
    inputDecorationTheme: InputDecorationThemeData(
      border:
          OutlineInputBorder(borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide(color: fg, width: 2)),
      enabledBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide(color: fg, width: 2)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(kRadius), borderSide: BorderSide(color: primary, width: 4)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      labelStyle: TextStyle(fontSize: 20, color: fg),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 84,
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      // Vald flik: fylld bricka i appens färg, så att valet syns även i solljus.
      indicatorColor: primary,
      indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kRadius)),
      labelTextStyle: WidgetStateProperty.resolveWith((st) => TextStyle(
            fontSize: 18,
            fontWeight: st.contains(WidgetState.selected) ? FontWeight.w900 : FontWeight.w700,
            color: fg,
          )),
      iconTheme: WidgetStateProperty.resolveWith(
          (st) => IconThemeData(size: 32, color: st.contains(WidgetState.selected) ? onPrimary : fg)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: fg,
      dragHandleSize: const Size(56, 6),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      shape: framed,
      titleTextStyle: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: fg),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    popupMenuTheme: PopupMenuThemeData(color: bg, surfaceTintColor: Colors.transparent, shape: framed),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      linearTrackColor: dark ? const Color(0xFF3A3A3A) : const Color(0xFFD3D9DF),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      contentTextStyle: const TextStyle(fontSize: 18, color: Colors.white),
      backgroundColor: const Color(0xFF1E1E1E),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius),
        side: BorderSide(color: dark ? Colors.white : Colors.transparent, width: 2),
      ),
    ),
    dividerTheme: DividerThemeData(color: fg.withAlpha(70), thickness: 1),
  );
}
