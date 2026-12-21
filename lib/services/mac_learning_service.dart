// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Apprentissage des préfixes MAC qui donnent des hits sur chaque serveur.
///
/// Un serveur Stalker est provisionné par lots : un distributeur commande
/// 100 ou 1000 STB d'un coup chez Infomir avec des MAC contigus
/// (ex: 00:1A:79:BD:00:00 → 00:1A:79:BD:FF:FF).
/// Quand on trouve un hit, les MAC voisins ont une bien meilleure chance
/// d'en être aussi.
///
/// Ce service mémorise les préfixes 3 octets (/24) et 4 octets (/16) qui
/// ont donné au moins 1 hit, pour les prioriser au prochain scan du même serveur.
class MacLearningService {
  static const _storageKey = 'mac_learning_v1';
  static const _ttl = Duration(days: 90);

  // Cache mémoire : serveur → {prefix3: count, prefix4: count}
  static final Map<String, _ServerLearning> _cache = {};
  static bool _loaded = false;

  static Future<void> _loadIfNeeded() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey) ?? '{}';
      final map = jsonDecode(raw) as Map<String, dynamic>;
      for (final e in map.entries) {
        _cache[e.key] = _ServerLearning.fromJson(e.value as Map<String, dynamic>);
      }
    } catch (e) {
      print('[MAC-LEARN] load error: $e');
    }
    _loaded = true;
  }

  static Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final map = <String, dynamic>{};
      final cutoff = DateTime.now().subtract(_ttl).millisecondsSinceEpoch;
      for (final e in _cache.entries) {
        if (e.value.lastSeenMs < cutoff) continue;
        map[e.key] = e.value.toJson();
      }
      await prefs.setString(_storageKey, jsonEncode(map));
    } catch (e) {
      print('[MAC-LEARN] save error: $e');
    }
  }

  /// Enregistre un hit : mémorise les préfixes du MAC pour ce serveur.
  /// Appelé par le scanner à chaque hit MAG.
  static Future<void> recordHit(String server, String mac) async {
    await _loadIfNeeded();
    final portal = _normalizePortal(server);
    final macN = _normMac(mac);
    if (macN == null) return;

    final prefix3 = macN.substring(0, 8);   // XX:XX:XX
    final prefix4 = macN.substring(0, 11);  // XX:XX:XX:XX

    final learn = _cache.putIfAbsent(portal, () => _ServerLearning());
    learn.prefix3[prefix3] = (learn.prefix3[prefix3] ?? 0) + 1;
    learn.prefix4[prefix4] = (learn.prefix4[prefix4] ?? 0) + 1;
    learn.totalHits++;
    learn.lastSeenMs = DateTime.now().millisecondsSinceEpoch;
    await _save();
    print('[MAC-LEARN] Hit mémorisé : $prefix4 sur $portal (total ${learn.totalHits})');
  }

  /// Retourne les préfixes prioritaires pour un serveur, triés par score.
  /// [maxPrefixes] : nombre max de préfixes à retourner.
  static Future<List<MacPrefix>> getPriorityPrefixes(String server, {int maxPrefixes = 10}) async {
    await _loadIfNeeded();
    final portal = _normalizePortal(server);
    final learn = _cache[portal];
    if (learn == null || learn.totalHits == 0) return [];

    // Prendre les préfixes /16 (4 octets) en premier (plus précis), puis /24 (3 octets)
    final out = <MacPrefix>[];
    final sorted4 = learn.prefix4.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    for (final e in sorted4.take(maxPrefixes)) {
      out.add(MacPrefix(e.key, e.value, prefixLen: 4));
    }
    if (out.length < maxPrefixes) {
      final sorted3 = learn.prefix3.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      for (final e in sorted3) {
        if (out.any((p) => e.key.startsWith(p.prefix.substring(0, 8)))) continue;
        out.add(MacPrefix(e.key, e.value, prefixLen: 3));
        if (out.length >= maxPrefixes) break;
      }
    }
    return out;
  }

  /// Priorise une liste de combos (serveur MAC) en remontant ceux dont le
  /// préfixe MAC matche un préfixe appris pour ce serveur.
  /// Les combos avec préfixe connu sortent EN TÊTE de la liste résultat.
  static Future<List<String>> prioritizeCombos(List<String> combos) async {
    await _loadIfNeeded();
    if (_cache.isEmpty) return combos;

    final boosted = <String>[];
    final normal = <String>[];

    for (final combo in combos) {
      final parts = combo.split(' ');
      if (parts.length < 2) { normal.add(combo); continue; }
      final server = _normalizePortal(parts[0]);
      final mac = _normMac(parts[1]);
      final learn = _cache[server];
      if (learn == null || mac == null) { normal.add(combo); continue; }

      final p4 = mac.substring(0, 11);
      final p3 = mac.substring(0, 8);
      if (learn.prefix4.containsKey(p4) || learn.prefix3.containsKey(p3)) {
        boosted.add(combo);
      } else {
        normal.add(combo);
      }
    }
    if (boosted.isNotEmpty) {
      print('[MAC-LEARN] ${boosted.length} combos remontés en tête (préfixes connus)');
    }
    return [...boosted, ...normal];
  }

  /// Génère N MACs voisins basés sur les préfixes appris pour un serveur.
  /// Pour chaque préfixe /16 appris, génère des MAC en incrémentant les
  /// 2 derniers octets. Priorité absolue au prochain scan.
  static Future<List<String>> generateNeighborMacs(String server, {int perPrefix = 50}) async {
    await _loadIfNeeded();
    final portal = _normalizePortal(server);
    final learn = _cache[portal];
    if (learn == null) return [];

    final out = <String>[];
    final seen = <String>{};
    final sorted4 = learn.prefix4.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    for (final e in sorted4.take(5)) {  // top 5 préfixes /16
      final p = e.key;  // "AA:BB:CC:DD"
      // Génération : 256*256 possibilités, on prend un échantillon pseudo-aléatoire couvrant
      // l'octet 5 et 6. perPrefix=50 = 50 MACs par préfixe.
      for (int i = 0; i < perPrefix; i++) {
        final o5 = (i * 5) & 0xFF;
        final o6 = (i * 13) & 0xFF;
        final mac = '$p:${o5.toRadixString(16).padLeft(2, '0').toUpperCase()}'
                    ':${o6.toRadixString(16).padLeft(2, '0').toUpperCase()}';
        if (seen.add(mac)) out.add(mac);
      }
    }
    return out;
  }

  /// Nombre de serveurs sur lesquels on a appris quelque chose.
  static Future<int> learnedServerCount() async {
    await _loadIfNeeded();
    return _cache.length;
  }

  /// Nombre total de hits mémorisés.
  static Future<int> totalHits() async {
    await _loadIfNeeded();
    return _cache.values.fold<int>(0, (a, s) => a + s.totalHits);
  }

  static Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    _cache.clear();
    _loaded = false;
  }

  // ── Interne ──────────────────────────────────────────────────────────────

  static String _normalizePortal(String url) {
    try {
      final u = Uri.parse(url.startsWith('http') ? url : 'http://$url');
      final port = u.hasPort ? ':${u.port}' : '';
      return '${u.scheme}://${u.host}$port';
    } catch (_) {
      return url;
    }
  }

  static String? _normMac(String mac) {
    final s = mac.toUpperCase().replaceAll('-', ':').trim();
    if (!RegExp(r'^[0-9A-F]{2}(:[0-9A-F]{2}){5}$').hasMatch(s)) return null;
    return s;
  }
}

class _ServerLearning {
  final Map<String, int> prefix3 = {};
  final Map<String, int> prefix4 = {};
  int totalHits = 0;
  int lastSeenMs = DateTime.now().millisecondsSinceEpoch;

  _ServerLearning();

  factory _ServerLearning.fromJson(Map<String, dynamic> j) {
    final s = _ServerLearning();
    final p3 = j['p3'] as Map<String, dynamic>? ?? {};
    final p4 = j['p4'] as Map<String, dynamic>? ?? {};
    s.prefix3.addAll(p3.map((k, v) => MapEntry(k, v as int)));
    s.prefix4.addAll(p4.map((k, v) => MapEntry(k, v as int)));
    s.totalHits = j['total'] as int? ?? 0;
    s.lastSeenMs = j['ts'] as int? ?? DateTime.now().millisecondsSinceEpoch;
    return s;
  }

  Map<String, dynamic> toJson() => {
    'p3': prefix3,
    'p4': prefix4,
    'total': totalHits,
    'ts': lastSeenMs,
  };
}

class MacPrefix {
  final String prefix;
  final int hitCount;
  final int prefixLen;  // 3 = /24, 4 = /16
  MacPrefix(this.prefix, this.hitCount, {required this.prefixLen});
}
