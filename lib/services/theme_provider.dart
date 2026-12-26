import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ShammaThemeDef {
  final String name;
  final String emoji;
  final Brightness brightness;
  final Color scaffold;
  final Color surface;
  final Color card;
  final Color border;
  final Color primary;
  final Color onSurface;
  final Color onSurfaceVariant;

  // v6.9.60 — Couleurs sémantiques du dashboard COCKPIT.
  // result = résultats (hits, actifs, HTTP 2xx) ; info = infos neutres
  // (CPM, latence, progression) ; warn = highlights (vitesse, ETA) ;
  // bad = erreurs (fails, bannis, HTTP 5xx). Valeurs par défaut = palette
  // Cockpit Cyan, les thèmes qui le souhaitent les redéfinissent.
  final Color cockResult;
  final Color cockInfo;
  final Color cockWarn;
  final Color cockBad;

  const ShammaThemeDef({
    required this.name,
    required this.emoji,
    required this.brightness,
    required this.scaffold,
    required this.surface,
    required this.card,
    required this.border,
    required this.primary,
    required this.onSurface,
    required this.onSurfaceVariant,
    this.cockResult = const Color(0xFF7DFFB2),
    this.cockInfo = const Color(0xFF00E5FF),
    this.cockWarn = const Color(0xFFFFB86B),
    this.cockBad = const Color(0xFFFF5F5F),
  });

  Color get seed => primary;
}

class ThemeProvider extends ChangeNotifier {
  static final ThemeProvider instance = ThemeProvider._();
  ThemeProvider._();

  static const _kThemeId   = 'shamma_theme_id';
  static const _kFontScale = 'shamma_font_scale';

  int    _themeId   = 0;
  double _fontScale = 1.0;

  int    get themeId   => _themeId;
  double get fontScale => _fontScale;

  // ── Palettes ───────────────────────────────────────────────────────────────
  static const List<ShammaThemeDef> themes = [
    ShammaThemeDef(
      name: 'Sombre',    emoji: '🌑', brightness: Brightness.dark,
      scaffold: Color(0xFF0F0F0F), surface: Color(0xFF0a0a1a),
      card:     Color(0xFF0e0e22), border:   Color(0xFF1e1e38),
      primary: Color(0xFF00E5FF),
      onSurface: Colors.white, onSurfaceVariant: Color(0xB3FFFFFF),
    ),
    ShammaThemeDef(
      name: 'OLED Noir', emoji: '⬛', brightness: Brightness.dark,
      scaffold: Color(0xFF000000), surface: Color(0xFF080808),
      card:     Color(0xFF0d0d0d), border:   Color(0xFF1a1a1a),
      primary: Color(0xFF00E5FF),
      onSurface: Colors.white, onSurfaceVariant: Color(0xB3FFFFFF),
    ),
    ShammaThemeDef(
      name: 'Clair',     emoji: '☀', brightness: Brightness.light,
      scaffold: Color(0xFFF5F5F5), surface: Color(0xFFFFFFFF),
      card:     Color(0xFFE8E8F0), border:   Color(0xFFCCCCDD),
      primary: Color(0xFF0066CC),
      onSurface: Color(0xFF1a1a1a), onSurfaceVariant: Color(0xFF555566),
      // Couleurs plus saturées pour rester lisibles sur fond COCKPIT sombre
      cockResult: Color(0xFF00B860), cockInfo: Color(0xFF0066CC),
      cockWarn: Color(0xFFE08600), cockBad: Color(0xFFD32F2F),
    ),
    ShammaThemeDef(
      name: 'Océan',     emoji: '🌊', brightness: Brightness.dark,
      scaffold: Color(0xFF0A1628), surface: Color(0xFF0F1F3D),
      card:     Color(0xFF0d1b35), border:   Color(0xFF1a3050),
      primary: Color(0xFF38BDF8),
      onSurface: Colors.white, onSurfaceVariant: Color(0xB3FFFFFF),
      cockResult: Color(0xFF34D399), cockInfo: Color(0xFF38BDF8),
      cockWarn: Color(0xFF7DD3FC), cockBad: Color(0xFFFB7185),
    ),
    ShammaThemeDef(
      name: 'Violet',    emoji: '🟣', brightness: Brightness.dark,
      scaffold: Color(0xFF130D1F), surface: Color(0xFF1E1535),
      card:     Color(0xFF1a1230), border:   Color(0xFF2d1f50),
      primary: Color(0xFFA78BFA),
      onSurface: Colors.white, onSurfaceVariant: Color(0xB3FFFFFF),
      cockResult: Color(0xFFB4FF9F), cockInfo: Color(0xFFA78BFA),
      cockWarn: Color(0xFFF472B6), cockBad: Color(0xFFFF4D6D),
    ),
    ShammaThemeDef(
      name: 'Matrix',    emoji: '🟢', brightness: Brightness.dark,
      scaffold: Color(0xFF041A04), surface: Color(0xFF071F07),
      card:     Color(0xFF0a1f0a), border:   Color(0xFF1a3a1a),
      primary: Color(0xFF4ADE80),
      onSurface: Colors.white, onSurfaceVariant: Color(0xB3FFFFFF),
      cockResult: Color(0xFF4ADE80), cockInfo: Color(0xFF86EFAC),
      cockWarn: Color(0xFFBEF264), cockBad: Color(0xFFF87171),
    ),
    ShammaThemeDef(
      name: 'Rouge feu', emoji: '🔴', brightness: Brightness.dark,
      scaffold: Color(0xFF1A0505), surface: Color(0xFF251010),
      card:     Color(0xFF1f0d0d), border:   Color(0xFF3a1a1a),
      primary: Color(0xFFF87171),
      onSurface: Colors.white, onSurfaceVariant: Color(0xB3FFFFFF),
      cockResult: Color(0xFFFFB86B), cockInfo: Color(0xFFFCA5A5),
      cockWarn: Color(0xFFFF8A65), cockBad: Color(0xFFEF4444),
    ),
    // Drapeau portugais : vert hampe (#006600) + rouge flottant (#D52B1E) + or (#FFCC00)
    ShammaThemeDef(
      name: 'Portugal',  emoji: '🇵🇹', brightness: Brightness.dark,
      scaffold: Color(0xFF041A08), surface: Color(0xFF0A2211),
      card:     Color(0xFF0E2914), border:   Color(0xFF1A4020),
      primary: Color(0xFFD52B1E),
      onSurface: Colors.white, onSurfaceVariant: Color(0xB3FFFFFF),
      // vert hampe / or drapeau / rouge flottant
      cockResult: Color(0xFF2ECC71), cockInfo: Color(0xFFFFCC00),
      cockWarn: Color(0xFFFF9F1C), cockBad: Color(0xFFD52B1E),
    ),
    ShammaThemeDef(
      name: 'Portugal or', emoji: '🥇', brightness: Brightness.dark,
      scaffold: Color(0xFF0A1F0A), surface: Color(0xFF102810),
      card:     Color(0xFF123012), border:   Color(0xFF225022),
      primary: Color(0xFFFFCC00),
      onSurface: Colors.white, onSurfaceVariant: Color(0xB3FFFFFF),
      cockResult: Color(0xFFD4FF4A), cockInfo: Color(0xFFFFCC00),
      cockWarn: Color(0xFFFF9F1C), cockBad: Color(0xFFE63946),
    ),
  ];

  // ── Tailles de police ──────────────────────────────────────────────────────
  static const List<double> fontScales      = [0.85, 1.0, 1.15, 1.30];
  static const List<String> fontScaleLabels = ['Petit', 'Normal', 'Grand', 'Très grand'];

  int get fontScaleIndex {
    for (int i = 0; i < fontScales.length; i++) {
      if ((_fontScale - fontScales[i]).abs() < 0.05) return i;
    }
    return 1;
  }

  ShammaThemeDef get current => themes[_themeId];

  // ── ThemeData courant ──────────────────────────────────────────────────────
  ThemeData get themeData {
    final d = current;
    final cs = ColorScheme.fromSeed(
      seedColor: d.primary,
      brightness: d.brightness,
    ).copyWith(
      primary:          d.primary,
      surface:          d.surface,
      surfaceContainer: d.card,
      outline:          d.border,
      outlineVariant:   d.border,
      onSurface:        d.onSurface,
      onSurfaceVariant: d.onSurfaceVariant,
      onPrimary: d.brightness == Brightness.dark ? Colors.black : Colors.white,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: cs,
      scaffoldBackgroundColor: d.scaffold,
      appBarTheme: AppBarTheme(
        backgroundColor: d.surface,
        foregroundColor: d.onSurface,
        elevation: 0,
      ),
      cardColor:    d.card,
      dividerColor: d.border,
    );
  }

  // ── Persistance ────────────────────────────────────────────────────────────
  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _themeId   = p.getInt(_kThemeId)      ?? 0;
    _fontScale = p.getDouble(_kFontScale) ?? 1.0;
    notifyListeners();
  }

  Future<void> setTheme(int id) async {
    if (id < 0 || id >= themes.length) return;
    _themeId = id;
    final p = await SharedPreferences.getInstance();
    await p.setInt(_kThemeId, id);
    notifyListeners();
  }

  Future<void> setFontScaleIndex(int idx) async {
    if (idx < 0 || idx >= fontScales.length) return;
    _fontScale = fontScales[idx];
    final p = await SharedPreferences.getInstance();
    await p.setDouble(_kFontScale, _fontScale);
    notifyListeners();
  }
}
