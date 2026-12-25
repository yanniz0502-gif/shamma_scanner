import 'dart:convert';
import 'dart:math';
import 'package:shared_preferences/shared_preferences.dart';
import 'proxy_checker.dart';

class ProxyManager {
  /// Référence partagée vers le ProxyManager actif de l'app.
  /// Rempli par le ProxyScreen après loadFromLines/loadChecked ;
  /// réutilisé par ServerInfoService pour relancer l'analyse via proxy
  /// quand la sonde directe échoue (serveur filtrant les IP).
  static ProxyManager? shared;

  final List<String> _proxies = [];
  final Map<String, int> _latencies = {};
  final Set<String> _blacklist = {};
  final Map<String, int> _failCounts = {};
  final Map<String, int> _consecutiveFails = {};
  final Map<String, int> _rateLimitCounts = {};  // 429/503 répétés par proxy
  final Map<String, int> _successCounts = {};  // score de succès par proxy
  final Map<String, DateTime> _cooldowns = {};
  // Dernier usage de chaque proxy — permet un rate-limit "preventif" (mini-cooldown)
  // pour ne pas spammer le même proxy et déclencher une détection anti-bot côté portail.
  final Map<String, DateTime> _lastUseAt = {};
  int _index = 0;
  int _used = 0;
  int _deadCount = 0;  // proxies morts lors de la vérification
  bool enabled = false;
  // Mini-cooldown entre 2 usages du même proxy (ms). 1500 ms = un proxy ne peut
  // être réutilisé que toutes les 1.5 sec, ce qui lisse la charge et évite les
  // bursts de 10 req/sec sur le même proxy qui font flamber les 429/WAF.
  int minReuseIntervalMs = 1500;

  // ── Persistance des scores entre sessions ────────────────────────────────
  // On garde en mémoire durable (SharedPreferences) le score succès/échec par
  // proxy : au lancement suivant, les proxys qui ont rendu des 200/HIT repartent
  // en tête de rotation au lieu d'être réappris de zéro. On NE persiste PAS la
  // blacklist (un proxy temporairement mauvais mérite une 2e chance chaque
  // session ; il se re-blacklistera vite s'il est vraiment mort).
  static const String _scoresPrefsKey = 'shamma_proxy_scores_v1';
  int _opsSincePersist = 0;          // compteur pour l'auto-sauvegarde débouncée
  static const int _persistEveryOps = 40;

  // Quarantaine exponentielle (façon Red_Bleu) : 20s→40s→80s→…→300s max
  static const int _maxFails = 8;           // blacklist permanente après 8 échecs cumulatifs
  static const int _maxConsecFails = 3;     // blacklist rapide après 3 échecs consécutifs
  static const int _quarantineBaseSec = 20; // base exponentielle échec réseau
  static const int _ratelimitBaseSec = 30;  // base exponentielle rate-limit

  /// Vide le pool (v6.9.30) — utilisé par le reset rapide depuis le menu.
  void clear() => loadFromLines(const []);

  void loadFromLines(List<String> lines) {
    _proxies.clear();
    _latencies.clear();
    _blacklist.clear();
    _failCounts.clear();
    _consecutiveFails.clear();
    _rateLimitCounts.clear();
    _successCounts.clear();
    _cooldowns.clear();
    _index = 0;
    _used = 0;
    for (var line in lines) {
      final clean = line.trim();
      if (clean.isNotEmpty && !clean.startsWith('#')) {
        _proxies.add(clean);
      }
    }
    enabled = _proxies.isNotEmpty;
    if (enabled) ProxyManager.shared = this;
    loadScores(); // restaure les scores mémorisés (unawaited)
  }

  /// Charge les proxies vérifiés, triés par latence croissante (plus rapide = premier utilisé).
  /// [totalChecked] = nombre total testés (actifs + morts) pour calculer deadCount.
  void loadChecked(List<CheckedProxy> checked, {int? totalChecked}) {
    _proxies.clear();
    _latencies.clear();
    _blacklist.clear();
    _failCounts.clear();
    _consecutiveFails.clear();
    _rateLimitCounts.clear();
    _successCounts.clear();
    _index = 0;
    _used = 0;
    final sorted = List<CheckedProxy>.from(checked)
      ..sort((a, b) => a.latency.compareTo(b.latency));
    _cooldowns.clear();
    for (final c in sorted) {
      _proxies.add(c.proxy);
      _latencies[c.proxy] = c.latency;
    }
    _deadCount = (totalChecked ?? 0) - sorted.length;
    if (_deadCount < 0) _deadCount = 0;
    enabled = _proxies.isNotEmpty;
    if (enabled) ProxyManager.shared = this;
    loadScores(); // restaure les scores mémorisés (unawaited)
  }

  /// Retourne le prochain proxy actif (hors blacklist, cooldown, et mini-cooldown).
  /// Préférence : proxies avec le meilleur score de succès.
  /// Le mini-cooldown (minReuseIntervalMs) évite de spammer le même proxy.
  Map<String, String>? getProxy() {
    if (!enabled || _proxies.isEmpty) return null;
    final now = DateTime.now();
    final minGap = Duration(milliseconds: minReuseIntervalMs);
    var active = _proxies.where((p) {
      if (_blacklist.contains(p)) return false;
      if (_cooldowns[p] != null && now.isBefore(_cooldowns[p]!)) return false;
      // Mini-cooldown preventif : évite d'enchaîner 2 requêtes trop rapprochées
      // sur le même proxy (anti-bot des portails détecte ça comme burst).
      final last = _lastUseAt[p];
      if (last != null && now.difference(last) < minGap) return false;
      return true;
    }).toList();
    // Si tout le monde est en mini-cooldown, on relâche la contrainte (évite freeze)
    if (active.isEmpty) {
      active = _proxies.where((p) =>
        !_blacklist.contains(p) &&
        (_cooldowns[p] == null || now.isAfter(_cooldowns[p]!))
      ).toList();
      if (active.isEmpty) return null;
    }
    // Tri par score (succès - échecs) décroissant pour favoriser les bons proxies
    active.sort((a, b) {
      final sa = (_successCounts[a] ?? 0) - (_failCounts[a] ?? 0);
      final sb = (_successCounts[b] ?? 0) - (_failCounts[b] ?? 0);
      return sb.compareTo(sa);
    });
    // Top 25% en rotation rapide, reste en round-robin
    final topN = (active.length * 0.25).ceil().clamp(1, active.length);
    final top = active.take(topN).toList();
    final p = top[_index % top.length];
    _index++;
    _used++;
    _lastUseAt[p] = now;
    return {'http': p, 'https': p};
  }

  /// Signale un succès : incrémente le score, réinitialise les échecs consécutifs.
  /// [weight] pondère le bonus : un vrai handshake 200 (proxy productif) mérite
  /// plus qu'un simple "a répondu" (404/challenge). Le tri de getProxy() fait
  /// alors remonter en priorité les proxys qui rendent des 200.
  void reportSuccess(String proxy, {int weight = 1}) {
    if (proxy.isEmpty) return;
    _consecutiveFails[proxy] = 0;
    _rateLimitCounts[proxy] = 0; // le proxy répond à nouveau → reset rate-limit
    _successCounts[proxy] = (_successCounts[proxy] ?? 0) + (weight < 1 ? 1 : weight);
    _maybePersist();
  }

  /// Signale un échec réseau : quarantaine exponentielle 20→40→80→…→300 s.
  /// Blacklist définitive après [_maxFails] cumulatifs OU [_maxConsecFails] consécutifs.
  void reportFailure(String proxy) {
    if (proxy.isEmpty || !_proxies.contains(proxy)) return;
    final fails = (_failCounts[proxy] ?? 0) + 1;
    final consec = (_consecutiveFails[proxy] ?? 0) + 1;
    _failCounts[proxy] = fails;
    _consecutiveFails[proxy] = consec;
    if (fails >= _maxFails || consec >= _maxConsecFails) {
      _blacklist.add(proxy);
    } else {
      final exp = fails.clamp(1, 14);
      final delaySec = min(_quarantineBaseSec * (1 << (exp - 1)), 300);
      _cooldowns[proxy] = DateTime.now().add(Duration(seconds: delaySec));
    }
    _maybePersist();
  }

  /// Mise en cooldown exponentielle après un 429 / 503 (rate-limit serveur).
  /// Le cooldown ESCALADE à chaque rate-limit répété (30→60→120→…→300 s) via
  /// un compteur dédié, et le proxy est blacklisté après 6 rate-limits —
  /// avant, l'exposant lisait _failCounts jamais incrémenté ici, donc tout
  /// restait bloqué à 30 s sans jamais retirer un proxy perpétuellement limité.
  void reportRateLimit(String proxy) {
    if (proxy.isEmpty) return;
    final rl = (_rateLimitCounts[proxy] ?? 0) + 1;
    _rateLimitCounts[proxy] = rl;
    if (rl >= 6) { _blacklist.add(proxy); return; }
    final exp = (rl - 1).clamp(0, 13);
    final delaySec = min(_ratelimitBaseSec * (1 << exp), 300);
    _cooldowns[proxy] = DateTime.now().add(Duration(seconds: delaySec));
  }

  /// Signale un proxy qui a produit une fausse réponse (debug dump PHP,
  /// reverse-proxy mal configuré, body trompeur). Blacklist immédiate car ces
  /// proxies pollue les résultats et font croire à des faux positifs.
  /// Observé : 3.21.247.154 (AWS) renvoyait print_r($_SERVER) sur /c/portal.php.
  void reportFakeResponse(String proxy) {
    if (proxy.isEmpty || !_proxies.contains(proxy)) return;
    // 1 seule fausse réponse suffit — c'est un comportement systématique, pas
    // ponctuel : le proxy sera toujours faux et contaminera les futurs scans.
    _blacklist.add(proxy);
    _consecutiveFails[proxy] = _maxConsecFails;
    _failCounts[proxy] = _maxFails;
    _maybePersist();
  }

  /// Recharge les scores sauvegardés pour les proxys présents dans le pool
  /// courant. Applique une décroissance (÷2) pour que les sessions récentes
  /// pèsent plus qu'un vieux score et éviter qu'un proxy domine éternellement.
  /// Fire-and-forget : appelé après le chargement des proxys (tri à l'usage).
  Future<void> loadScores() async {
    if (_proxies.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_scoresPrefsKey);
      if (raw == null) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final inPool = _proxies.toSet();
      decoded.forEach((proxy, v) {
        if (!inPool.contains(proxy)) return;
        if (v is List && v.length >= 2) {
          final s = (v[0] as num?)?.toInt() ?? 0;
          final f = (v[1] as num?)?.toInt() ?? 0;
          if (s > 0) _successCounts[proxy] = (_successCounts[proxy] ?? 0) + (s ~/ 2);
          if (f > 0) _failCounts[proxy] = (_failCounts[proxy] ?? 0) + (f ~/ 2);
        }
      });
    } catch (_) {}
  }

  /// Sauvegarde les scores succès/échec des proxys ayant un score non nul.
  /// Borné aux 1000 proxys au plus fort |score| pour garder le prefs léger.
  Future<void> saveScores() async {
    try {
      final entries = <MapEntry<String, List<int>>>[];
      for (final p in _proxies) {
        final s = _successCounts[p] ?? 0;
        final f = _failCounts[p] ?? 0;
        if (s != 0 || f != 0) entries.add(MapEntry(p, [s, f]));
      }
      entries.sort((a, b) =>
          (b.value[0] - b.value[1]).abs().compareTo((a.value[0] - a.value[1]).abs()));
      final capped = entries.take(1000);
      final map = {for (final e in capped) e.key: e.value};
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_scoresPrefsKey, jsonEncode(map));
    } catch (_) {}
  }

  /// Auto-sauvegarde débouncée : appelée à chaque report, écrit réellement tous
  /// les [_persistEveryOps] signaux (unawaited, non bloquant pour le scan).
  void _maybePersist() {
    if (++_opsSincePersist >= _persistEveryOps) {
      _opsSincePersist = 0;
      saveScores();
    }
  }

  int? latencyOf(String proxy) => _latencies[proxy];

  /// Supprime les proxies dont la latence dépasse [maxMs].
  /// Les proxies sans latence mesurée sont conservés.
  int keepFastOnly(int maxMs) {
    final before = _proxies.length;
    _proxies.removeWhere((p) {
      final lat = _latencies[p];
      return lat != null && lat > maxMs;
    });
    _latencies.removeWhere((p, lat) => lat > maxMs);
    _blacklist.removeWhere((p) => !_proxies.contains(p));
    _failCounts.removeWhere((p, _) => !_proxies.contains(p));
    _consecutiveFails.removeWhere((p, _) => !_proxies.contains(p));
    _rateLimitCounts.removeWhere((p, _) => !_proxies.contains(p));
    _successCounts.removeWhere((p, _) => !_proxies.contains(p));
    _cooldowns.removeWhere((p, _) => !_proxies.contains(p));
    _index = 0;
    enabled = _proxies.isNotEmpty;
    return before - _proxies.length;
  }

  /// Nombre de proxies vérifiés par tier de vitesse.
  int get fastCount  => _latencies.values.where((l) => l < 500).length;
  int get mediumCount => _latencies.values.where((l) => l >= 500 && l < 1500).length;
  int get slowCount  => _latencies.values.where((l) => l >= 1500).length;

  int get total => _proxies.length;
  int get usedCount => _used;
  int get verifiedCount => _latencies.length;
  int get unverifiedCount => _proxies.where((p) => !_latencies.containsKey(p)).length;
  int get blacklistedCount => _blacklist.length;
  int get deadCount => _deadCount;
  int get cooledDownCount {
    final now = DateTime.now();
    return _cooldowns.values.where((d) => now.isBefore(d)).length;
  }
  int get activeCount {
    final now = DateTime.now();
    return _proxies.where((p) =>
      !_blacklist.contains(p) &&
      (_cooldowns[p] == null || now.isAfter(_cooldowns[p]!))
    ).length;
  }
  String? get lastUsed => (_used > 0 && _proxies.isNotEmpty)
      ? _proxies[(_index - 1) % _proxies.length]
      : null;
  List<String> get proxyList => List.unmodifiable(_proxies);

  /// Fusionne de nouveaux proxies sans écraser les proxies existants ni leurs scores.
  /// Retourne le nombre réellement ajoutés.
  int mergeFromLines(List<String> newLines) {
    final existing = _proxies.toSet();
    int added = 0;
    for (var line in newLines) {
      final clean = line.trim();
      if (clean.isNotEmpty && !clean.startsWith('#') && !existing.contains(clean)) {
        _proxies.add(clean);
        added++;
      }
    }
    if (added > 0) {
      enabled = _proxies.isNotEmpty;
      loadScores(); // restaure les scores des proxys fusionnés (unawaited)
    }
    return added;
  }
}
