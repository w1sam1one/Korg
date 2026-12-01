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

/// Hög kontrast, stora tryckytor (minst 64 dp) för handskar och utomhusbruk.
/// Kräver Flutter 3.35 eller senare (AppBarThemeData/InputDecorationThemeData).
ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final fg = dark ? Colors.white : Colors.black;
  final bg = dark ? Colors.black : Colors.white;
  final primary = dark ? const Color(0xFF9CC8FF) : kBrand;
  final scheme = ColorScheme.fromSeed(seedColor: kBrand, brightness: brightness).copyWith(
    primary: primary,
    onPrimary: dark ? Colors.black : Colors.white,
    surface: bg,
    onSurface: fg,
    outline: fg,
  );
  const big = Size(64, 64);
  const label = TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 0.3);
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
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
      border: OutlineInputBorder(borderSide: BorderSide(color: fg, width: 2)),
      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: fg, width: 2)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      labelStyle: TextStyle(fontSize: 20, color: fg),
    ),
    navigationBarTheme: const NavigationBarThemeData(
      height: 84,
      labelTextStyle: WidgetStatePropertyAll(TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      iconTheme: WidgetStatePropertyAll(IconThemeData(size: 32)),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      contentTextStyle: TextStyle(fontSize: 18, color: Colors.white),
      backgroundColor: Color(0xFF1E1E1E),
    ),
    dividerTheme: DividerThemeData(color: fg.withAlpha(70), thickness: 1),
  );
}
