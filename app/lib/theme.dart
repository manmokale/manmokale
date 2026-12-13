import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

/// One place for the app's look: warm rose -> violet, soft glass surfaces.
class AppColors {
  static const rose = Color(0xFFFF5F8F);
  static const coral = Color(0xFFFF8A65);
  static const violet = Color(0xFF7C4DFF);
  static const indigo = Color(0xFF3D2C8D);
  static const night = Color(0xFF140F2D);
  static const ink = Color(0xFF1E1A33);
  static const muted = Color(0xFF6E6889);
  static const mint = Color(0xFF2EE6A8);

  static const brand = LinearGradient(
    colors: [rose, violet],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
  static const warm = LinearGradient(colors: [coral, rose]);
  static const nightSky = LinearGradient(
    colors: [Color(0xFF2A1B5E), night, Color(0xFF0B0820)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  /// A stable pair of colors per person, so each peer gets their own avatar.
  static List<Color> forName(String name) {
    const palettes = [
      [Color(0xFFFF5F8F), Color(0xFFFFB86B)],
      [Color(0xFF7C4DFF), Color(0xFF40C4FF)],
      [Color(0xFF00BFA5), Color(0xFF64DD17)],
      [Color(0xFFFF6E40), Color(0xFFFF4081)],
      [Color(0xFF536DFE), Color(0xFFE040FB)],
    ];
    final h = name.codeUnits.fold<int>(0, (a, b) => a + b);
    return palettes[h % palettes.length];
  }
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.rose,
    primary: AppColors.rose,
    secondary: AppColors.violet,
    surface: const Color(0xFFFFFBFE),
  );
  final text = GoogleFonts.poppinsTextTheme().apply(
    bodyColor: AppColors.ink,
    displayColor: AppColors.ink,
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(18));
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    textTheme: text,
    scaffoldBackgroundColor: const Color(0xFFFFF7FA),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.85),
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: AppColors.violet.withValues(alpha: 0.12)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: AppColors.rose, width: 1.6),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: StadiumBorder(
        side: BorderSide(color: AppColors.violet.withValues(alpha: 0.15)),
      ),
      backgroundColor: Colors.white,
      selectedColor: AppColors.rose.withValues(alpha: 0.14),
      checkmarkColor: AppColors.rose,
      // Poppins is tall: tighten line height so labels aren't clipped inside the chip.
      labelStyle: text.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
        height: 1.2,
      ),
      labelPadding: const EdgeInsets.symmetric(horizontal: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    ),
    cardTheme: CardThemeData(elevation: 0, shape: shape, color: Colors.white),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: AppColors.ink,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    // On desktop, popups stay phone-sized instead of stretching wide.
    dialogTheme: const DialogThemeData(
      constraints: BoxConstraints(minWidth: 280, maxWidth: 420),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      constraints: BoxConstraints(maxWidth: 520),
      showDragHandle: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.violet,
        textStyle: text.labelLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        shape: shape,
        side: BorderSide(color: AppColors.violet.withValues(alpha: 0.25)),
        textStyle: text.labelLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
    ),
  );
}
