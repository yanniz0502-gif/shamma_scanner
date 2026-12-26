// v6.9.59 — Service de thème COCKPIT : 5 palettes prédéfinies, persistance
// SharedPreferences, ValueNotifier pour rafraîchissement en direct.
//
// Chaque palette fournit 4 couleurs de rôle :
//  - result  : vert de résultats (hits, actifs, HTTP 2xx)
//  - info    : cyan d'infos neutres (CPM, latence, progression)
//  - warn    : amber de highlights (vitesse, ETA, warning)
//  - bad     : rouge d'erreurs (fails, bannis, HTTP 5xx)
//
// Les constantes de fond (kBg, kBgInner, kMuted) restent fixes :
// elles donnent la cohérence visuelle, les palettes ne changent que
// les couleurs sémantiques.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ThemePalette {
  final String id;
  final String name;
  final Color result;
  final Color info;
  final Color warn;
  final Color bad;
  const ThemePalette({
    required this.id,
    required this.name,
    required this.result,
    required this.info,
    required this.warn,
    required this.bad,
  });
}

class AppTheme {
  static const _prefKey = 'shamma_theme_palette_id';

  // Les 5 palettes disponibles
  static const palettes = <ThemePalette>[
    ThemePalette(
      id: 'cyan',
      name: 'Cockpit Cyan',
      result: Color(0xFF7DFFB2),
      info: Color(0xFF00E5FF),
      warn: Color(0xFFFFB86B),
      bad: Color(0xFFFF5F5F),
    ),
    ThemePalette(
      id: 'violet',
      name: 'Cockpit Violet',
      result: Color(0xFFB4FF9F),
      info: Color(0xFFA78BFA),
      warn: Color(0xFFF472B6),
      bad: Color(0xFFFF4D6D),
    ),
    ThemePalette(
      id: 'amber',
      name: 'Cockpit Amber',
      result: Color(0xFFD4FF4A),
      info: Color(0xFFFFB020),
      warn: Color(0xFFFF6B35),
      bad: Color(0xFFE91E63),
    ),
    ThemePalette(
      id: 'minimal',
      name: 'Cockpit Minimal',
      result: Color(0xFFFFFFFF),
      info: Color(0xFF4DD0E1),
      warn: Color(0xFFB0BEC5),
      bad: Color(0xFFEF5350),
    ),
    ThemePalette(
      id: 'military',
      name: 'Cockpit Militaire',
      result: Color(0xFF9CCC65),
      info: Color(0xFFFFC107),
      warn: Color(0xFFFF8A65),
      bad: Color(0xFFD32F2F),
    ),
  ];

  /// Palette active (ValueNotifier pour que les écrans se rafraîchissent).
  static final ValueNotifier<ThemePalette> current =
      ValueNotifier<ThemePalette>(palettes.first);

  /// Charge la palette depuis SharedPreferences (appeler au démarrage).
  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final id = p.getString(_prefKey);
      if (id != null) {
        final found = palettes.firstWhere(
          (p) => p.id == id,
          orElse: () => palettes.first,
        );
        current.value = found;
      }
    } catch (_) {
      // Ignore : on garde la palette par défaut
    }
  }

  /// Sélectionne une palette et persiste le choix.
  static Future<void> setPalette(ThemePalette palette) async {
    current.value = palette;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_prefKey, palette.id);
    } catch (_) {}
  }

  // Raccourcis pour éviter d'écrire AppTheme.current.value.result partout
  static Color get result => current.value.result;
  static Color get info => current.value.info;
  static Color get warn => current.value.warn;
  static Color get bad => current.value.bad;
}
