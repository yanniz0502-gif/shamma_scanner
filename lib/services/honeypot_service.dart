// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:shared_preferences/shared_preferences.dart';

/// Détection honeypots et serveurs piégés, avec base persistante.
///
/// Un honeypot Stalker c'est un serveur qui :
///  - Accepte TOUS les MACs au handshake (token valide)
///  - Renvoie status=1 OU champs identité vides pour les comptes
///  - Donne 0 chaînes / 0 VOD / 0 série
///
/// Ce service teste 3-5 MACs bidons AVANT de lancer un gros scan.
/// Si 100% passent → honeypot déclaré → scan refusé.
class HoneypotService {
  static const _storageKey = 'known_honeypots_v2';
  static const _rejectionTtl = Duration(days: 7);
  static final _rnd = Random();

  // Cache mémoire du dernier check pour éviter de retester le même serveur
  static final Map<String, _HoneypotVerdict> _memoryCache = {};

  /// Vérifie si un serveur est connu comme honeypot (depuis le disque).
  /// Retourne null si inconnu, un timestamp sinon.
  static Future<DateTime?> isKnownHoneypot(String portalBase) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey) ?? '{}';
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final ts = map[portalBase] as int?;
      if (ts == null) return null;
      final dt = DateTime.fromMillisecondsSinceEpoch(ts);
      if (DateTime.now().difference(dt) > _rejectionTtl) {
        return null;
      }
      return dt;
    } catch (_) {
      return null;
    }
  }

  /// Marque un serveur comme honeypot (persistant).
  static Future<void> markAsHoneypot(String portalBase, {String? reason}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey) ?? '{}';
      final map = jsonDecode(raw) as Map<String, dynamic>;
      map[portalBase] = DateTime.now().millisecondsSinceEpoch;
      await prefs.setString(_storageKey, jsonEncode(map));
      print('[HONEYPOT] $portalBase marqué (${reason ?? "pre-flight"})');
    } catch (e) {
      print('[HONEYPOT] Erreur marquage : $e');
    }
  }

  /// Vide la base honeypots (depuis UI).
  static Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    _memoryCache.clear();
  }

  /// Liste des honeypots connus pour affichage.
  static Future<Map<String, DateTime>> listKnown() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey) ?? '{}';
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return map.map((k, v) =>
        MapEntry(k, DateTime.fromMillisecondsSinceEpoch(v as int)));
  }

  /// PRE-FLIGHT CHECK : teste 3 MACs bidons aléatoires.
  /// Si TOUS renvoient un compte "valide" mais avec status=1 ou champs vides
  /// → honeypot déclaré.
  /// Retourne un verdict avec détails pour affichage.
  static Future<HoneypotVerdict> preflightCheck(
    String server, {
    Map<String, String>? proxy,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final portal = _normalizePortal(server);
    final cacheKey = '$portal|${proxy?['url'] ?? "noproxy"}';

    // Check cache mémoire (10 min)
    final cached = _memoryCache[cacheKey];
    if (cached != null &&
        DateTime.now().difference(cached.timestamp) < const Duration(minutes: 10)) {
      return cached.verdict;
    }

    // Check disque
    final knownDate = await isKnownHoneypot(portal);
    if (knownDate != null) {
      final v = HoneypotVerdict(
        isHoneypot: true,
        confidence: 1.0,
        reason: 'Déjà démasqué le ${_fmtDate(knownDate)}',
        testedMacs: 0,
        fakePasses: 0,
        tokensMatched: false,
        sampleTokens: [],
      );
      _memoryCache[cacheKey] = _HoneypotVerdict(v, DateTime.now());
      return v;
    }

    // 3 MACs complètement bidons avec vendors random
    final vendors = ['00:00:00', '12:34:56', 'FE:ED:FA'];
    final macs = List.generate(3, (i) {
      final v = vendors[i];
      final tail = List.generate(3, (_) =>
          _rnd.nextInt(256).toRadixString(16).padLeft(2, '0').toUpperCase()).join(':');
      return '$v:$tail';
    });

    print('[HONEYPOT] Pre-flight check sur $portal avec MACs $macs');

    int passed = 0;
    final tokens = <String>[];
    final verdicts = <String, String>{};

    for (final mac in macs) {
      try {
        final r = await _testMacBidon(portal, mac, proxy, timeout);
        verdicts[mac] = r.summary;
        if (r.passedAsHit) passed++;
        if (r.token != null) tokens.add(r.token!);
      } catch (e) {
        verdicts[mac] = 'ERR $e';
      }
    }

    // Tokens tous identiques = soft honeypot classique
    final tokensMatched = tokens.length >= 2 &&
        tokens.toSet().length == 1;

    // Seuil durci : seulement 3/3 OU tokens identiques pour déclencher
    // (avant 2/3 était trop agressif → faux positifs sur serveurs légitimes)
    final isHoneypot = passed >= 3 || tokensMatched;
    final confidence = passed / 3.0;

    String reason;
    if (tokensMatched) {
      reason = 'Même token retourné pour MACs différents';
    } else if (passed == 3) {
      reason = 'Les 3 MACs bidons sont acceptés (100% honeypot)';
    } else if (passed == 2) {
      reason = '2/3 MACs bidons acceptés (suspect, scan autorisé)';
    } else if (passed == 1) {
      reason = '1/3 MAC bidon accepté (scan autorisé)';
    } else {
      reason = 'Aucun MAC bidon accepté — serveur sain';
    }

    final v = HoneypotVerdict(
      isHoneypot: isHoneypot,
      confidence: confidence,
      reason: reason,
      testedMacs: 3,
      fakePasses: passed,
      tokensMatched: tokensMatched,
      sampleTokens: tokens.take(2).toList(),
      details: verdicts,
    );

    if (isHoneypot) {
      await markAsHoneypot(portal, reason: reason);
    }

    _memoryCache[cacheKey] = _HoneypotVerdict(v, DateTime.now());
    return v;
  }

  /// Détecte si une réponse HTTP est une page de challenge WAF (Cloudflare,
  /// Imperva, Sucuri). Ces pages renvoient 200 OK mais nous bloquent.
  static bool isWafChallenge(String body, Map<String, String>? headers) {
    if (body.isEmpty) return false;
    final b = body.toLowerCase();
    // Cloudflare
    if (b.contains('just a moment') ||
        b.contains('checking your browser') ||
        b.contains('cf-browser-verification') ||
        b.contains('cf-chl-bypass') ||
        b.contains('cf-im-under-attack')) return true;
    // Imperva / Incapsula
    if (b.contains('_incapsula_resource') ||
        b.contains('incident id') && b.contains('imperva')) return true;
    // Sucuri
    if (b.contains('sucuri website firewall') ||
        b.contains('access denied - sucuri')) return true;
    // DDoS-Guard
    if (b.contains('ddos-guard')) return true;
    // Akamai
    if (b.contains('access denied') && b.contains('reference #')) return true;
    return false;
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

  static String _fmtDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  static Future<_MacTestResult> _testMacBidon(
    String portal,
    String mac,
    Map<String, String>? proxy,
    Duration timeout,
  ) async {
    final ua = 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 '
        '(KHTML, like Gecko) MAG254 stbapp ver: 2 rev: 250 Safari/533.3';

    // Essayer /portal.php puis /server/load.php
    for (final path in ['/portal.php', '/server/load.php']) {
      try {
        final hsUrl = '$portal$path?type=stb&action=handshake&token=&prehash=0&JsHttpRequest=1-xml';
        final hsBody = await _curlGet(hsUrl, {
          'User-Agent': ua,
          'X-User-Agent': 'Model: MAG254; Link: WiFi',
          'Cookie': 'mac=$mac; stb_lang=en; timezone=Europe/Paris',
          'Accept': '*/*',
        }, proxy, timeout);
        if (hsBody == null) continue;

        // Check WAF challenge
        if (isWafChallenge(hsBody, null)) {
          return _MacTestResult(false, null, 'WAF-CHALLENGE');
        }

        final hsJson = jsonDecode(hsBody);
        final hsJs = hsJson is Map ? (hsJson['js'] ?? hsJson) : null;
        if (hsJs is! Map) continue;
        final token = hsJs['token']?.toString();
        if (token == null || token.isEmpty) continue;

        // account_info
        final acUrl = '$portal$path?type=account_info&action=get_main_info&JsHttpRequest=1-xml';
        final acBody = await _curlGet(acUrl, {
          'User-Agent': ua,
          'X-User-Agent': 'Model: MAG254; Link: WiFi',
          'Cookie': 'mac=$mac; stb_lang=en; timezone=Europe/Paris; token=$token',
          'Authorization': 'Bearer $token',
          'Accept': '*/*',
        }, proxy, timeout);

        // On ne compte comme "faux hit honeypot" QUE si account_info renvoie un
        // vrai JSON avec status=1 ET tous les champs identité vides.
        // Un serveur légitime renvoie account_info vide/erreur pour MAC inconnu.
        if (acBody != null && acBody.length > 10) {
          try {
            final ac = jsonDecode(acBody);
            final acJs = ac is Map ? (ac['js'] ?? ac) : null;
            if (acJs is Map && acJs.isNotEmpty) {
              final rawSt = acJs['status']?.toString() ?? '';
              final stN = int.tryParse(rawSt);
              final hasId = (acJs['name'] ?? acJs['login'] ?? acJs['password'] ??
                             acJs['play_token'] ?? '').toString().trim().isNotEmpty;
              // Faux hit AVÉRÉ : status=1 explicite ET aucun champ identité
              if (stN == 1 && !hasId) {
                return _MacTestResult(true, token, 'FAKE status=1 vide');
              }
            }
          } catch (_) {}
        }
        // Tout le reste (token OK mais pas d'info claire de faux hit) = pas un signal honeypot
        return _MacTestResult(false, token, 'token-ok-ambigu');
      } catch (_) {}
    }
    return _MacTestResult(false, null, 'no-token');
  }

  /// GET via curl.exe (supporte SOCKS5 et timeouts précis).
  static Future<String?> _curlGet(
    String url,
    Map<String, String> headers,
    Map<String, String>? proxy,
    Duration timeout,
  ) async {
    final args = <String>['-s', '-k', '--max-time', '${timeout.inSeconds}'];
    for (final e in headers.entries) {
      args.add('-H');
      args.add('${e.key}: ${e.value}');
    }
    if (proxy != null) {
      final purl = proxy['url'];
      if (purl != null && purl.isNotEmpty) {
        if (purl.startsWith('socks5://') || purl.startsWith('socks5h://')) {
          args.add('--socks5-hostname');
          args.add(purl.replaceFirst(RegExp(r'^socks5h?://'), ''));
        } else if (purl.startsWith('socks4://')) {
          args.add('--socks4');
          args.add(purl.replaceFirst(RegExp(r'^socks4://'), ''));
        } else {
          args.add('-x');
          args.add(purl);
        }
      }
    }
    args.add(url);
    try {
      final r = await Process.run('curl', args).timeout(timeout + const Duration(seconds: 2));
      if (r.exitCode == 0) return r.stdout.toString();
    } catch (_) {}
    return null;
  }
}

class HoneypotVerdict {
  final bool isHoneypot;
  final double confidence;      // 0.0 - 1.0
  final String reason;
  final int testedMacs;
  final int fakePasses;
  final bool tokensMatched;
  final List<String> sampleTokens;
  final Map<String, String>? details;

  HoneypotVerdict({
    required this.isHoneypot,
    required this.confidence,
    required this.reason,
    required this.testedMacs,
    required this.fakePasses,
    required this.tokensMatched,
    required this.sampleTokens,
    this.details,
  });
}

class _HoneypotVerdict {
  final HoneypotVerdict verdict;
  final DateTime timestamp;
  _HoneypotVerdict(this.verdict, this.timestamp);
}

class _MacTestResult {
  final bool passedAsHit;
  final String? token;
  final String summary;
  _MacTestResult(this.passedAsHit, this.token, this.summary);
}
