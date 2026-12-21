import 'dart:math';

class MacGenerator {
  // Marques MAG prédéfinies (3 octets = OUI)
  static const List<String> prefixes = [
    '00:1A:79:', '78:A3:52:', '10:27:BE:', '6C:0D:C4:', 'A0:BB:3E:',
    'D0:9F:D9:', '04:D6:AA:', '11:33:01:', '00:1C:19:', '1A:00:6A:',
    '1A:00:FB:', '00:A1:79:', '00:1B:79:', '00:2A:79:'
  ];

  /// Valide un préfixe MAC saisi manuellement.
  /// Accepte 1–5 octets hex séparés par ':' (ex: "00:1A:79:A1").
  /// Retourne le préfixe normalisé avec ':' final, ou null si invalide.
  static String? normalizePrefix(String input) {
    final clean = input.trim().toUpperCase().replaceAll('-', ':');
    final parts = clean.split(':').where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty || parts.length > 5) return null;
    for (final p in parts) {
      if (p.length > 2 || int.tryParse(p, radix: 16) == null) return null;
      if (p.isEmpty) return null;
    }
    final normalized = parts.map((p) => p.padLeft(2, '0')).join(':');
    return '$normalized:';
  }

  /// Génère [count] adresses MAC en complétant [prefix] jusqu'à 6 octets.
  /// [prefix] doit se terminer par ':' et contenir 1–5 octets.
  static List<String> generate(String prefix, int count, {bool sequential = false}) {
    final macs = <String>[];
    final random = Random();

    // Nombre d'octets déjà fixés dans le préfixe
    final cleanPrefix = prefix.endsWith(':') ? prefix : '$prefix:';
    final fixedParts = cleanPrefix.split(':').where((s) => s.isNotEmpty).toList();
    final remaining = (6 - fixedParts.length).clamp(1, 6);

    for (int i = 0; i < count; i++) {
      final parts = <String>[];
      for (int j = 0; j < remaining; j++) {
        final int b;
        if (sequential) {
          final shift = (remaining - 1 - j) * 8;
          b = (i >> shift) & 0xFF;
        } else {
          b = random.nextInt(256);
        }
        parts.add(b.toRadixString(16).padLeft(2, '0').toUpperCase());
      }
      macs.add('$cleanPrefix${parts.join(':')}');
    }
    return macs;
  }

  /// Prévisualise à quoi ressemblera un MAC généré (pour l'UI).
  static String preview(String prefix) {
    final clean = prefix.endsWith(':') ? prefix : '$prefix:';
    final fixed = clean.split(':').where((s) => s.isNotEmpty).length;
    final wildcards = List.generate(6 - fixed, (_) => 'XX').join(':');
    return '$clean$wildcards';
  }
}