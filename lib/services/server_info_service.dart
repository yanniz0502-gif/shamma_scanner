// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' as io_client;
import 'proxy_manager.dart';

class ServerInfo {
  // Réseau
  final String ip;
  final int latencyMs;
  final String serverSoftware;   // nginx, apache, ...
  final int httpStatus;

  // Géo
  final String country;
  final String countryCode;
  final String region;
  final String city;
  final String isp;
  final String org;
  final String timezone;
  final double lat;
  final double lon;

  // Xtream (optionnel)
  final int? activeCons;
  final int? maxCons;
  final String? xtreamVersion;
  final String? xtreamTimezone;
  final String? xtreamTime;

  // Type détecté
  final String detectedType;   // xtream | mag | unknown
  final List<String> openPorts;
  final String panelSoftware;  // XUI, PPH, EVO, Stalker, FalconX, ...

  // Compatibilité MAG UA : nom modèle → code HTTP (0 = pas de réponse)
  final Map<String, int> uaCompatibility;
  // Temps de réponse UA en ms : nom modèle → ms (-1 = erreur)
  final Map<String, int> uaLatencyMs;
  // Version portail Stalker (si détectée)
  final String portalVersion;
  // Chemin portail actif détecté (ex: '/portal.php', '/c/portal.php')
  final String detectedPortalPath;
  // UAs observés par URLScan.io pour ce domaine (nom court → meilleur code HTTP)
  final Map<String, int> urlscanUas;
  // VPN / datacenter détecté (ip-api.com proxy+hosting)
  final bool isVpn;
  final bool isHosting;
  // Chaîne de redirections HTTP suivies (CDN layer)
  final List<String> redirectChain;

  // ── Nouvelles détections (v6.6.95) ──────────────────────────────────────
  // Honeypot : portail qui renvoie un faux token pour tout MAC
  final bool isHoneypot;
  final String honeypotToken;
  // WAF / protection (Cloudflare, Sucuri, Imperva, etc.)
  final bool hasWaf;
  final String wafType;
  // Endpoint qui sert vraiment le contenu (peut différer du portail de handshake)
  final String contentEndpoint;
  // Nombre total de chaînes LIVE détectées (via get_all_channels sans MAC)
  final int liveChannelsSample;
  // Recommandations de scan calculées depuis les sondes
  final int recommendedThreads;
  final String recommendedUa;
  final bool recommendedUseProxy;
  final List<String> scanTips;

  // Serveur injoignable en direct, décroché via un proxy du pool
  final bool reachedViaProxy;
  final String? proxyUsed;

  /// Type à pré-sélectionner dans ServerTypeScreen.
  /// Combine detectedType ET panelSoftware pour les cas où les probes
  /// ont échoué mais la page d'accueil a révélé le panel (PPH, XUI, etc.).
  /// Priorité MAG si un portail Stalker a été trouvé (detectedPortalPath rempli).
  String? get suggestedScanType {
    // Un chemin portail détecté = serveur Stalker → MAG en priorité
    if (detectedPortalPath.isNotEmpty) return 'mag';
    if (detectedType == 'mag') return 'mag';
    if (detectedType == 'xtream') return 'xtream';
    final ps = panelSoftware.toLowerCase();
    if (ps.contains('stalker') || ps.contains('ministra') || ps.contains('infinity')) return 'mag';
    if (ps.isNotEmpty) return 'xtream'; // XUI, PPH, EVO, FalconX → Xtream
    return null;
  }

  const ServerInfo({
    required this.ip,
    required this.latencyMs,
    required this.serverSoftware,
    required this.httpStatus,
    required this.country,
    required this.countryCode,
    required this.region,
    required this.city,
    required this.isp,
    required this.org,
    required this.timezone,
    required this.lat,
    required this.lon,
    this.activeCons,
    this.maxCons,
    this.xtreamVersion,
    this.xtreamTimezone,
    this.xtreamTime,
    required this.detectedType,
    required this.openPorts,
    this.panelSoftware = '',
    this.uaCompatibility = const {},
    this.uaLatencyMs = const {},
    this.portalVersion = '',
    this.detectedPortalPath = '',
    this.urlscanUas = const {},
    this.isVpn = false,
    this.isHosting = false,
    this.redirectChain = const [],
    this.isHoneypot = false,
    this.honeypotToken = '',
    this.hasWaf = false,
    this.wafType = '',
    this.contentEndpoint = '',
    this.liveChannelsSample = 0,
    this.recommendedThreads = 50,
    this.recommendedUa = '',
    this.recommendedUseProxy = false,
    this.scanTips = const [],
    this.reachedViaProxy = false,
    this.proxyUsed,
  });
}

class ServerInfoService {
  static const _timeout       = Duration(seconds: 6);  // réduit de 15 → 6
  static const _timeoutFast   = Duration(seconds: 4);  // réduit de 8 → 4

  static const _kBrowserUa = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  static const _kBrowserHeaders = {'User-Agent': _kBrowserUa};

  // ── Cache 1 heure ─────────────────────────────────────────────────────────
  static final Map<String, ServerInfo> _cache = {};
  static final Map<String, DateTime> _cacheExpiry = {};

  static void invalidateCache([String? url]) {
    if (url != null) {
      _cache.remove(_normalize(url));
      _cacheExpiry.remove(_normalize(url));
    } else {
      _cache.clear();
      _cacheExpiry.clear();
    }
  }

  // Tous les modèles MAG à tester (nom court → User-Agent)
  static const Map<String, String> magUas = {
    'MAG200':    'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 191 Safari/533.3',
    'MAG250':    'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 2 rev: 190 Safari/533.3',
    'MAG254':    'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254 stbapp ver: 2 rev: 190 Safari/533.3',
    'MAG256':    'Mozilla/5.0 (Linux; Android 7.0; MAG256 Build/NRD90M) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/59.0.3071.125 Safari/537.36',
    'MAG270':    'Mozilla/5.0 (Linux; Android 7.0; MAG270 Build/NRD90M) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/59.0.3071.125 Safari/537.36',
    'MAG322':    'Mozilla/5.0 (Linux; Android 7.1.2; MAG322 Build/N2G48H) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/59.0.3071.125 Safari/537.36',
    'MAG324':    'Mozilla/5.0 (Linux; Android 7.1.2; MAG324 Build/N2G48H) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/59.0.3071.125 Safari/537.36',
    'MAG349':    'Mozilla/5.0 (Linux; Android 11; MAG349 Build/RKQ1) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.212 Safari/537.36',
    'MAG351':    'Mozilla/5.0 (Linux; Android 11; MAG351 Build/RKQ1) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.212 Safari/537.36',
    'MAG250r200':'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250r200 stbapp ver: 2 rev: 250 Safari/533.3',
    'MAG254r200':'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254r200 stbapp ver: 2 rev: 250 Safari/533.3',
    'Tizen4':    'Mozilla/5.0 (SMART-TV; Linux; Tizen 4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/4.0 TV Safari/538.1',
    'Tizen5':    'Mozilla/5.0 (SMART-TV; Linux; Tizen 5.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/5.0 TV Safari/538.1',
    'MAG250s':   'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250s stbapp ver: 2 rev: 250 Safari/533.3',
    'MAG254s':   'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254s stbapp ver: 2 rev: 250 Safari/533.3',
    'MAG322s':   'Mozilla/5.0 (Linux; Android 7.1.2; MAG322s Build/N2G48H) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/59.0.3071.125 Safari/537.36',
    // Smart TV (non-MAG)
    'WebOS4':    'Mozilla/5.0 (Web0S; Linux) AppleWebKit/537.36 (KHTML, like Gecko) QtWebEngine/5.6.3 Chrome/56.0.2924.0 Safari/537.36 WebAppManager',
    'WebOS5':    'Mozilla/5.0 (Web0S; Linux) AppleWebKit/537.36 (KHTML, like Gecko) QtWebEngine/5.9.1 Chrome/61.0.3163.100 Safari/537.36 WebAppManager',
    'Tizen6':    'Mozilla/5.0 (SMART-TV; Linux; Tizen 6.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/6.0 TV Safari/538.1',
    'AndroidTV': 'Mozilla/5.0 (Linux; Android 9; SHIELD Android TV Build/PPR1.180610.011) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.106 Mobile Safari/537.36',
    // Navigateurs classiques (passent souvent Cloudflare / WAF)
    'CF/Safari': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.1 Safari/605.1.15',
    'Chr.120':   'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    'VLC':       'VLC/3.0.21 LibVLC/3.0.21',
    'Formuler':  'Mozilla/5.0 (Linux; Android 9; Formuler Z10 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/83.0.4103.106 Mobile Safari/537.36',
  };

  /// Construit un http.Client qui route toutes les requêtes à travers
  /// [proxy] (HTTP/HTTPS). Supporte les formats host:port, host:port:user:pass,
  /// user:pass@host:port, http://... Retourne null pour proxy vide/SOCKS.
  static http.Client? _buildProxyClient(String? proxy) {
    if (proxy == null || proxy.trim().isEmpty) return null;
    final p = proxy.trim();
    // SOCKS non supporté par HttpClient.findProxy — ignore proprement
    if (p.startsWith('socks4://') || p.startsWith('socks5://') ||
        p.startsWith('socks5h://')) {
      return null;
    }
    // Enlever le scheme si présent
    final raw = p.replaceFirst(RegExp(r'^https?://'), '');
    // Parse user:pass@host:port ou host:port:user:pass
    String hostPort;
    String? user, pass;
    if (raw.contains('@')) {
      final parts = raw.split('@');
      final cred = parts[0].split(':');
      if (cred.length == 2) { user = cred[0]; pass = cred[1]; }
      hostPort = parts[1];
    } else {
      final parts = raw.split(':');
      if (parts.length == 4) {
        hostPort = '${parts[0]}:${parts[1]}';
        user = parts[2];
        pass = parts[3];
      } else if (parts.length == 2) {
        hostPort = raw;
      } else {
        return null;
      }
    }
    final hp = hostPort.split(':');
    if (hp.length != 2) return null;
    final host = hp[0];
    final port = int.tryParse(hp[1]) ?? 0;
    if (port <= 0) return null;
    final hc = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 10)
      ..badCertificateCallback = (_, __, ___) => true;
    hc.findProxy = (_) => 'PROXY $hostPort';
    if (user != null && pass != null) {
      hc.addProxyCredentials(host, port, '',
          HttpClientBasicCredentials(user, pass));
    }
    return io_client.IOClient(hc);
  }

  static Future<ServerInfo> analyze(String rawServer, {String? forceProxy}) async {
    final portalHint = _detectPortalFromPath(rawServer);
    final serverUrl = _normalize(rawServer);

    // ── Cache 1 heure (contourné quand un proxy est forcé) ───────────────
    if (forceProxy == null || forceProxy.isEmpty) {
      final cached = _cache[serverUrl];
      final expiry = _cacheExpiry[serverUrl];
      if (cached != null && expiry != null && DateTime.now().isBefore(expiry)) {
        return cached;
      }
    }

    // Client HTTP : via proxy si forcé, sinon client par défaut
    final proxyClient = _buildProxyClient(forceProxy);
    final http.Client client = proxyClient ?? http.Client();

    try {
      final uri = Uri.parse(serverUrl);
      final host = uri.host;

      // URLScan.io + redirects lancés en parallèle dès le départ
      final urlscanFuture = _fetchUrlScanUas(host);
      final redirectFuture = followRedirects(serverUrl);

    // ── 1. Résolution IP ─────────────────────────────────────
    String ip = host;
    try {
      final addrs = await InternetAddress.lookup(host)
          .timeout(const Duration(seconds: 5));
      if (addrs.isNotEmpty) ip = addrs.first.address;
    } catch (_) {}

    // ── 2. Géolocalisation (ip-api.com, sans clé) ─────────────
    // La géoloc interroge ip-api.com sur l'IP du SERVEUR — toujours en direct,
    // pas via le proxy (sinon on géoloc le proxy lui-même).
    String country = '?', countryCode = '?', region = '?', city = '?';
    String isp = '?', org = '?', timezone = '?';
    double lat = 0, lon = 0;
    bool isVpn = false, isHosting = false;
    try {
      final geoRes = await http
          .get(Uri.parse(
              'http://ip-api.com/json/$ip?fields=status,country,countryCode,regionName,city,isp,org,timezone,lat,lon,proxy,hosting'))
          .timeout(_timeoutFast);
      if (geoRes.statusCode == 200) {
        final j = jsonDecode(geoRes.body) as Map<String, dynamic>;
        if (j['status'] == 'success') {
          country     = j['country']    ?? '?';
          countryCode = j['countryCode'] ?? '?';
          region      = j['regionName'] ?? '?';
          city        = j['city']       ?? '?';
          isp         = j['isp']        ?? '?';
          org         = j['org']        ?? '?';
          timezone    = j['timezone']   ?? '?';
          lat         = (j['lat'] as num?)?.toDouble() ?? 0;
          lon         = (j['lon'] as num?)?.toDouble() ?? 0;
          isVpn       = j['proxy'] == true;
          isHosting   = j['hosting'] == true;
        }
      }
    } catch (_) {}

    // ── 3. Ping / headers du portail ──────────────────────────
    int latencyMs = -1;
    String serverSoftware = '?';
    int httpStatus = 0;
    bool reachedViaProxy = false;
    String? proxyUsed;
    final sw = Stopwatch()..start();
    try {
      final headRes = await client
          .head(Uri.parse(serverUrl), headers: _kBrowserHeaders)
          .timeout(_timeout);
      sw.stop();
      latencyMs      = sw.elapsedMilliseconds;
      httpStatus     = headRes.statusCode;
      serverSoftware = headRes.headers['server'] ?? '?';
      if (proxyClient != null) { reachedViaProxy = true; proxyUsed = forceProxy; }
      // Certains fronts CDN/reverse-proxy (ex. "CDN PROXY SERVICE") rejettent
      // la méthode HEAD avec 502/503/504/405/501 alors que GET fonctionne
      // parfaitement. On retente en GET pour obtenir le vrai code racine.
      if (httpStatus == 405 || httpStatus == 501 ||
          httpStatus == 502 || httpStatus == 503 || httpStatus == 504) {
        try {
          final getRes = await client
              .get(Uri.parse(serverUrl), headers: _kBrowserHeaders)
              .timeout(_timeout);
          httpStatus     = getRes.statusCode;
          serverSoftware = getRes.headers['server'] ?? serverSoftware;
        } catch (_) {}
      }
    } catch (_) {
      // HEAD échoue → GET sur la racine
      try {
        final getRes = await client
            .get(Uri.parse(serverUrl), headers: _kBrowserHeaders)
            .timeout(_timeout);
        sw.stop();
        latencyMs      = sw.elapsedMilliseconds;
        httpStatus     = getRes.statusCode;
        serverSoftware = getRes.headers['server'] ?? '?';
        if (proxyClient != null) { reachedViaProxy = true; proxyUsed = forceProxy; }
      } catch (_) {
        sw.stop();
        latencyMs = sw.elapsedMilliseconds;
      }
    }

    // Fallback via proxy : serveur injoignable en direct (code 0),
    // on retente via le pool partagé si l'utilisateur a chargé ses proxies.
    // Cas typique : serveur filtrant les IP résidentielles (Foxx, Infinity, etc.).
    if (httpStatus == 0) {
      final pool = ProxyManager.shared;
      if (pool != null && pool.enabled) {
        for (int attempt = 0; attempt < 5; attempt++) {
          final map = pool.getProxy();
          final p = map?['http'];
          if (p == null || p.isEmpty) break;
          final code = await _probeViaCurlProxy(serverUrl, p);
          if (code > 0) {
            httpStatus = code;
            reachedViaProxy = true;
            proxyUsed = p;
            pool.reportSuccess(p);
            print('[SERVER-INFO] reached $host via proxy $p → HTTP $code');
            break;
          } else {
            pool.reportFailure(p);
          }
        }
      }
    }

    // ── 4. Détection type + info Xtream ───────────────────────
    String detectedType = 'unknown';
    String panelSoftware = '';
    int? activeCons, maxCons;
    String? xtreamVersion, xtreamTimezone, xtreamTime;

    // Récupère la page d'accueil pour détecter les signatures panel
    String homepageBody = '';
    Map<String, String> homepageHeaders = {};
    try {
      final homeRes = await client.get(Uri.parse(serverUrl), headers: _kBrowserHeaders).timeout(_timeout);
      homepageBody = homeRes.body.toLowerCase();
      homepageHeaders = homeRes.headers;
    } catch (_) {}

    // Xtream + Stalker détectés en parallèle
    bool isXtreamCompat = false;
    bool isStalkerCompat = false;
    String _stalkerFoundPath = '';
    String _stalkerFoundVersion = '';

    await Future.wait([
      // Xtream : player_api.php retourne server_info ou user_info
      () async {
        bool found = false;
        // Sonde 1 : player_api.php (Xtream standard)
        try {
          final xtUrl = '$serverUrl/player_api.php?username=&password=';
          final xtRes = await client.get(Uri.parse(xtUrl), headers: _kBrowserHeaders).timeout(_timeout);
          // Toute réponse JSON Map venant de player_api.php = Xtream.
          // Les serveurs légitimes n'exposent JAMAIS ce chemin sans être Xtream.
          if (xtRes.statusCode == 200 || xtRes.statusCode == 401 ||
              xtRes.statusCode == 403 || xtRes.statusCode == 404 ||
              xtRes.statusCode == 512) {
            try {
              final j = jsonDecode(xtRes.body);
              if (j is Map && j.isNotEmpty) {
                isXtreamCompat = true;
                found = true;
                final si = (j['server_info'] as Map<String, dynamic>?) ?? {};
                activeCons     = _parseInt(si['active_cons']);
                maxCons        = _parseInt(si['max_connections']);
                xtreamVersion  = si['server_protocol']?.toString() ?? si['version']?.toString();
                xtreamTimezone = si['timezone']?.toString();
                xtreamTime     = si['time_now']?.toString();
              }
            } catch (_) {}
          }
        } catch (_) {}
        // Sonde 2 : /get.php (certains serveurs Xtream ne répondent qu'à ça)
        if (!found) {
          try {
            final getUrl = '$serverUrl/get.php?username=&password=&type=m3u';
            final getRes = await client.get(Uri.parse(getUrl), headers: _kBrowserHeaders).timeout(_timeout);
            if (getRes.statusCode == 200) {
              final body = getRes.body;
              if (body.startsWith('#EXTM3U') || body.startsWith('#extm3u')
                  || body.contains('tvg-id') || body.contains('group-title')) {
                isXtreamCompat = true;
                found = true;
              }
            }
          } catch (_) {}
        }
        // Sonde 3 : /api/index.php (XUI.One)
        if (!found) {
          try {
            final apiUrl = '$serverUrl/api/index.php?username=&password=&action=get_vod_info';
            final apiRes = await client.get(Uri.parse(apiUrl), headers: _kBrowserHeaders).timeout(const Duration(seconds: 4));
            if (apiRes.statusCode == 200) {
              try {
                final j = jsonDecode(apiRes.body);
                if (j is Map && j.isNotEmpty) {
                  isXtreamCompat = true;
                }
              } catch (_) {}
            }
          } catch (_) {}
        }
      }(),
      // Stalker : approche PROTO — version.js sur toutes les bases de portail connues
      () async {
        final result = await _detectStalkerPortal(serverUrl, portalHint, client);
        if (result.path.isNotEmpty) {
          isStalkerCompat = true;
          _stalkerFoundPath = result.path;
          _stalkerFoundVersion = result.version;
        }
      }(),
    ]);

    // Résoudre le type détecté selon les deux sondes
    if (isXtreamCompat && isStalkerCompat) {
      detectedType = 'xtream'; // Xtream est le protocole principal de scan
    } else if (isXtreamCompat) {
      detectedType = 'xtream';
    } else if (isStalkerCompat) {
      detectedType = 'mag';
    }

    // ── 4b-bis : ports alternatifs si rien détecté sur port principal ──────
    final curPort = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    final altPorts = [8000, 8080, 25461].where((p) => p != curPort).toList();
    if (!isStalkerCompat && altPorts.isNotEmpty) {
      final altResults = await Future.wait<({String path, String version})?>(
        altPorts.map((p) async {
          final altBase = '${uri.scheme}://$host:$p';
          final r = await _detectStalkerPortal(altBase, '', client);
          return r.path.isNotEmpty ? (path: r.path, version: r.version) : null;
        }).toList(),
      );
      for (final r in altResults) {
        if (r != null) {
          isStalkerCompat = true;
          _stalkerFoundPath = r.path;
          _stalkerFoundVersion = r.version;
          break;
        }
      }
    }
    if (!isXtreamCompat && altPorts.isNotEmpty) {
      await Future.any([
        Future.wait(altPorts.map((p) async {
          try {
            final altBase = '${uri.scheme}://$host:$p';
            final xr = await client.get(Uri.parse('$altBase/player_api.php?username=&password='), headers: _kBrowserHeaders)
                .timeout(const Duration(seconds: 4));
            if (xr.statusCode == 200) {
              final j = jsonDecode(xr.body);
              if (j is Map && (j.containsKey('server_info') || j.containsKey('user_info'))) {
                isXtreamCompat = true;
              }
            }
          } catch (_) {}
        }).toList()),
        Future.delayed(const Duration(seconds: 5)),
      ]);
    }

    // ── 4b. Détection du logiciel de panel ──────────────────────
    final hp = homepageBody;
    final xpBy = (homepageHeaders['x-powered-by'] ?? '').toLowerCase();
    final xpPanel = (homepageHeaders['x-panel'] ?? '').toLowerCase();
    // Header x-powered-by peut trahir un Stalker même sur un port Xtream
    final hasStalkerHeader = xpBy.contains('stalker') || xpBy.contains('ministra')
        || xpPanel.contains('stalker') || xpPanel.contains('ministra');

    // Heuristique domaine : certains noms de domaine révèlent le type de panel
    final domainLower = uri.host.toLowerCase();
    if (panelSoftware.isEmpty) {
      // XUI / XUI.One
      if (hp.contains('xui.one') || hp.contains('xuione') || hp.contains('xui panel')
          || xpBy.contains('xui') || xpPanel.contains('xui')
          || domainLower.contains('xui')) {
        panelSoftware = 'XUI.One';
      }
      // PPH — Perfect Panel Host
      else if (hp.contains('perfect panel') || hp.contains('perfectpanel')
          || hp.contains('pph panel') || hp.contains('p-p-h')
          || domainLower.contains('perfectpanel')) {
        panelSoftware = 'PPH (Perfect Panel)';
      }
      // Panel Infinity
      else if (hp.contains('panel infinity') || hp.contains('panel-infinity')
          || hp.contains('panelinfinity')
          || domainLower.contains('panel-infinity') || domainLower.contains('panelinfinity')) {
        panelSoftware = 'Panel Infinity';
      }
      // EVO Codes
      else if (hp.contains('evo codes') || hp.contains('evocodes')
          || hp.contains('evo panel') || xpBy.contains('evo')
          || domainLower.contains('evocodes') || domainLower.contains('evo-codes')) {
        panelSoftware = 'EVO Codes';
      }
      // FalconX
      else if (hp.contains('falconx') || hp.contains('falcon codes')
          || hp.contains('falconxtream') || xpBy.contains('falcon')
          || domainLower.contains('falconx')) {
        panelSoftware = 'FalconX';
      }
      // MiniStra / Stalker Middleware (page ou header)
      else if (hp.contains('ministra') || hp.contains('stalker middleware')
          || hp.contains('infomir') || hasStalkerHeader) {
        panelSoftware = 'MiniStra (Stalker)';
      }
      // Ninja Panel
      else if (hp.contains('ninja panel') || hp.contains('ninjapanel')
          || xpBy.contains('ninja') || domainLower.contains('ninja')) {
        panelSoftware = 'NinjaPanel';
      }
      // IPTVPRO / IPTVCPro
      else if (hp.contains('iptvpro') || hp.contains('iptvcp') || hp.contains('iptvcpro')) {
        panelSoftware = 'IPTVCPro';
      }
      // AHD Codes
      else if (hp.contains('ahd codes') || hp.contains('ahdcodes')
          || xpBy.contains('ahd')) {
        panelSoftware = 'AHD Codes';
      }
      // Giga Panel / GigaStream
      else if (hp.contains('giga panel') || hp.contains('gigapanel')
          || hp.contains('gigastream') || domainLower.contains('gigapanel')) {
        panelSoftware = 'GigaPanel';
      }
      // Liveproxy / LiveXtream
      else if (hp.contains('liveproxy') || hp.contains('live-proxy')
          || hp.contains('livextream') || domainLower.contains('liveproxy')) {
        panelSoftware = 'LiveProxy';
      }
      // Xtream Codes classic (reconnu via API mais pas de panel identifié)
      else if (isXtreamCompat) {
        // Vérifier XUI via /api/
        try {
          final apiRes = await client.get(Uri.parse('$serverUrl/api/'), headers: _kBrowserHeaders).timeout(const Duration(seconds: 4));
          if (apiRes.statusCode != 404 && apiRes.body.toLowerCase().contains('xui')) {
            panelSoftware = 'XUI.One';
          }
        } catch (_) {}
        if (panelSoftware.isEmpty) {
          // Dual Xtream + Stalker ?
          panelSoftware = isStalkerCompat ? 'Xtream + Stalker' : 'Xtream Codes';
        }
      }
      // Stalker pur (pas Xtream)
      else if (isStalkerCompat) {
        panelSoftware = hasStalkerHeader ? 'MiniStra (Stalker)' : 'Stalker Portal';
      }
    }

    // Si panel déjà identifié mais dual détecté, annoter
    if (isStalkerCompat && isXtreamCompat
        && panelSoftware.isNotEmpty
        && !panelSoftware.contains('Stalker')
        && !panelSoftware.contains('Xtream')) {
      panelSoftware = '$panelSoftware + Stalker';
    }

    // ── Heuristique de dernier recours ───────────────────────────────────────
    // Si rien n'a été détecté mais que le serveur répond HTTP 200 sur un port
    // typiquement IPTV (8000, 25461, 8080), il y a de fortes chances que ce
    // soit un panel Xtream non identifié par signature.
    if (panelSoftware.isEmpty && detectedType == 'unknown' && httpStatus == 200) {
      const iptv_ports = {8000, 25461, 8080, 2082};
      final serverPort = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
      if (iptv_ports.contains(serverPort)) {
        panelSoftware = 'Xtream (inconnu)';
        isXtreamCompat = true;
        detectedType = 'xtream';
      }
    }

    // ── 5. Scan des ports courants (TCP connect) ──────────────
    final ports = [80, 8080, 25461, 8000, 443, 2082];
    final openPorts = <String>[];
    await Future.wait(ports.map((port) async {
      try {
        final sock = await Socket.connect(ip, port,
            timeout: const Duration(seconds: 3));
        sock.destroy();
        openPorts.add('$port');
      } catch (_) {}
    }));
    openPorts.sort((a, b) => int.parse(a).compareTo(int.parse(b)));

    // ── 6. Matrice compatibilité UA MAG (Stalker ET Xtream) ──
    final uaCompat = <String, int>{};
    final uaLatency = <String, int>{};
    String portalVersion = '';
    String activePortalPath = '';

    // URL cible pour le test UA : portail Stalker si détecté, sinon player_api Xtream, sinon racine
    if (isStalkerCompat) {
      activePortalPath = _stalkerFoundPath.isNotEmpty ? _stalkerFoundPath : '/portal.php';
      portalVersion = _stalkerFoundVersion;

      // Si version non trouvée via version.js, essayer le handshake
      if (portalVersion.isEmpty) {
        try {
          final vUrl = '$serverUrl$activePortalPath?action=handshake&type=stb&token=&JsHttpRequest=1-xml';
          final vRes = await client.get(Uri.parse(vUrl),
              headers: {'User-Agent': magUas['MAG254']!})
              .timeout(const Duration(seconds: 3));
          if (vRes.statusCode == 200) {
            final j = jsonDecode(vRes.body) as Map<String, dynamic>? ?? {};
            final js = j['js'] as Map<String, dynamic>? ?? {};
            portalVersion = js['version']?.toString() ?? '';
          }
        } catch (_) {}
      }
    } else if (isXtreamCompat) {
      activePortalPath = '/player_api.php';
    } else {
      activePortalPath = '/';
    }

    // Test UA en parallèle pour tout type de serveur détecté
    // Skip si le serveur n'a jamais répondu (httpStatus == 0 ET latencyMs hors norme)
    // → évite 24 × 5s sur des serveurs muets
    final serverUnreachable = httpStatus == 0 && latencyMs > 11000;
    if (!serverUnreachable && (isStalkerCompat || isXtreamCompat)) {
      await Future.wait(magUas.entries.map((entry) async {
        final sw2 = Stopwatch()..start();
        try {
          final r = await client.get(
            Uri.parse('$serverUrl$activePortalPath'),
            headers: {'User-Agent': entry.value},
          ).timeout(const Duration(seconds: 5));
          sw2.stop();
          uaCompat[entry.key] = r.statusCode;
          uaLatency[entry.key] = sw2.elapsedMilliseconds;
        } catch (_) {
          sw2.stop();
          uaCompat[entry.key] = 0;
          uaLatency[entry.key] = -1;
        }
      }));
    }

    final urlscanUas = await urlscanFuture;
    final redirectChain = await redirectFuture;

    // ── 7. WAF detection (Cloudflare, Sucuri, Imperva, Incapsula) ────────────
    bool hasWaf = false;
    String wafType = '';
    for (final h in [serverSoftware.toLowerCase(), (homepageHeaders['server'] ?? '').toLowerCase(), (homepageHeaders['cf-ray'] ?? '').isNotEmpty ? 'cloudflare' : '', (homepageHeaders['x-sucuri-id'] ?? '').isNotEmpty ? 'sucuri' : '', (homepageHeaders['x-cdn'] ?? '').toLowerCase(), (homepageHeaders['x-iinfo'] ?? '').isNotEmpty ? 'imperva' : '']) {
      if (h.contains('cloudflare')) { hasWaf = true; wafType = 'Cloudflare'; break; }
      if (h.contains('sucuri')) { hasWaf = true; wafType = 'Sucuri'; break; }
      if (h.contains('imperva') || h.contains('incapsula')) { hasWaf = true; wafType = 'Imperva/Incapsula'; break; }
      if (h.contains('akamai')) { hasWaf = true; wafType = 'Akamai'; break; }
      if (h.contains('fastly')) { hasWaf = true; wafType = 'Fastly'; break; }
    }

    // ── 8. Détection honeypot : handshake avec MAC bidon ─────────────────────
    // Un vrai portail refuse ou ne reconnaît pas un MAC invalide. Un honeypot
    // renvoie TOUJOURS un token (souvent le même, ou contenant des sentinelles).
    bool isHoneypot = false;
    String honeypotToken = '';
    String contentEndpoint = '';
    int liveChannelsSample = 0;
    if (isStalkerCompat && activePortalPath.isNotEmpty) {
      final portalBase = serverUrl;
      final fullEp = activePortalPath.startsWith('http') ? activePortalPath : '$portalBase$activePortalPath';
      // 2 MAC bidons différents pour comparer les tokens
      final fakeMacs = ['00:00:00:00:00:01', '00:00:00:00:00:02'];
      final tokens = <String>[];
      for (final fm in fakeMacs) {
        try {
          final r = await client.get(
            Uri.parse('$fullEp?type=stb&action=handshake&token=&prehash=0&JsHttpRequest=1-xml'),
            headers: {
              'User-Agent': magUas['MAG254']!,
              'Cookie': 'mac=$fm; stb_lang=en; timezone=Europe/Paris',
            },
          ).timeout(const Duration(seconds: 5));
          if (r.statusCode == 200) {
            try {
              final j = jsonDecode(r.body) as Map<String, dynamic>? ?? {};
              final js = j['js'] as Map<String, dynamic>? ?? {};
              final tok = js['token']?.toString() ?? '';
              if (tok.isNotEmpty) tokens.add(tok);
            } catch (_) {}
          }
        } catch (_) {}
      }
      // Honeypot si :
      // - les 2 MAC bidons retournent le MÊME token (probabilité ~0 sinon)
      // - OU le token contient un mot-clé sentinelle
      const sentinelKeywords = ['UDONTHAVEACCESS', 'NOACCESS', 'DENIED', 'FORBIDDEN', 'FAKE', 'NICETRY', 'GTFO'];
      if (tokens.length == 2 && tokens[0] == tokens[1]) {
        isHoneypot = true;
        honeypotToken = tokens[0];
      }
      for (final tok in tokens) {
        final up = tok.toUpperCase();
        for (final kw in sentinelKeywords) {
          if (up.contains(kw)) { isHoneypot = true; honeypotToken = tok; break; }
        }
      }

      // ── Détection endpoint contenu (portail vs server/load.php) ─────────────
      if (!isHoneypot && tokens.isNotEmpty) {
        try {
          final uri2 = Uri.parse(portalBase);
          final base = '${uri2.scheme}://${uri2.authority}';
          final epsToTest = [fullEp];
          if (activePortalPath.endsWith('/portal.php') || activePortalPath.endsWith('/c/portal.php')) {
            epsToTest.add('$base/server/load.php');
          } else if (activePortalPath.endsWith('/server/load.php')) {
            epsToTest.add('$base/portal.php');
          }
          for (final ep in epsToTest) {
            try {
              final r = await client.get(
                Uri.parse('$ep?type=itv&action=get_all_channels&JsHttpRequest=1-xml'),
                headers: {
                  'User-Agent': magUas['MAG254']!,
                  'Cookie': 'mac=00:00:00:00:00:01; stb_lang=en; timezone=Europe/Paris',
                },
              ).timeout(const Duration(seconds: 6));
              if (r.statusCode == 200) {
                try {
                  final j = jsonDecode(r.body) as Map<String, dynamic>? ?? {};
                  final js = j['js'] as Map<String, dynamic>? ?? {};
                  final total = int.tryParse(js['total_items']?.toString() ?? '0') ?? 0;
                  if (total > liveChannelsSample) {
                    liveChannelsSample = total;
                    contentEndpoint = ep;
                  }
                } catch (_) {}
              }
            } catch (_) {}
          }
        } catch (_) {}
      }
    }

    // ── 9. Recommandations de scan ───────────────────────────────────────────
    final scanTips = <String>[];
    int recommendedThreads = 50;
    String recommendedUa = '';
    bool recommendedUseProxy = false;

    // Choisir le meilleur UA (celui qui a répondu 200 avec la plus petite latence)
    if (uaCompat.isNotEmpty) {
      final ok = uaCompat.entries.where((e) => e.value == 200).toList();
      if (ok.isNotEmpty) {
        ok.sort((a, b) => (uaLatency[a.key] ?? 99999).compareTo(uaLatency[b.key] ?? 99999));
        recommendedUa = ok.first.key;
      }
    }

    // Calcul threads selon latence et saturation
    if (latencyMs > 0) {
      if (latencyMs < 100) {
        recommendedThreads = 100;
      } else if (latencyMs < 300) {
        recommendedThreads = 50;
      } else if (latencyMs < 800) {
        recommendedThreads = 25;
      } else {
        recommendedThreads = 10;
      }
    }

    // Saturation serveur (Xtream)
    if (activeCons != null && maxCons != null && maxCons! > 0) {
      final ratio = activeCons! / maxCons!;
      if (ratio > 0.8) {
        recommendedThreads = (recommendedThreads / 2).ceil();
        scanTips.add('⚠ Serveur saturé (${(ratio * 100).toStringAsFixed(0)}% conn.) — threads réduits');
      }
    }

    // WAF → forcément proxy
    if (hasWaf) {
      recommendedUseProxy = true;
      scanTips.add('🛡 $wafType détecté — proxy résidentiel OBLIGATOIRE pour éviter ban IP');
    }

    // Honeypot → warning rouge
    if (isHoneypot) {
      scanTips.add('🚨 HONEYPOT DÉTECTÉ — serveur piège, ne pas scanner');
      recommendedThreads = 0;
    }

    // Reverse-proxy mal configuré (ex: CodePush renvoyant "login again")
    // Observé sur 2.900900.me : 9 réponses 401 avec "code-push-standalone".
    // Signale à l'utilisateur que le serveur n'est probablement plus un portail
    // IPTV, ou qu'il est intercepté par un backend tiers qui pollue les scans.
    if (_isReverseProxyMisconfigured(homepageBody)) {
      scanTips.add('🔄 Reverse-proxy tiers détecté sur ce serveur — probablement recyclé, le scan sera très incertain');
    }

    // Serveur sur VPN/datacenter souvent plus agressif sur les bans
    if (isHosting) {
      scanTips.add('☁ Datacenter — ban IP rapide possible, proxys recommandés');
      recommendedUseProxy = true;
    }

    // Content endpoint différent du handshake endpoint
    if (contentEndpoint.isNotEmpty && contentEndpoint != (activePortalPath.startsWith('http') ? activePortalPath : '$serverUrl$activePortalPath')) {
      scanTips.add('ℹ Contenu servi sur ${Uri.parse(contentEndpoint).path} (différent du handshake)');
    }

    // Live sample
    if (liveChannelsSample > 0) {
      scanTips.add('📺 $liveChannelsSample chaînes LIVE détectées sur le portail');
    }

    // Portail Stalker pur
    if (isStalkerCompat && !isXtreamCompat) {
      scanTips.add('🔑 Stalker pur — scanner avec combos MAC');
      if (recommendedUa.isEmpty) recommendedUa = 'MAG254';
    } else if (isXtreamCompat && !isStalkerCompat) {
      scanTips.add('🔐 Xtream pur — scanner avec combos user:pass');
    } else if (isStalkerCompat && isXtreamCompat) {
      scanTips.add('🔀 Dual Xtream + Stalker — scanner les 2 types de combos');
    }

    final result = ServerInfo(
      ip: ip,
      latencyMs: latencyMs,
      serverSoftware: serverSoftware,
      httpStatus: httpStatus,
      country: country,
      countryCode: countryCode,
      region: region,
      city: city,
      isp: isp,
      org: org,
      timezone: timezone,
      lat: lat,
      lon: lon,
      activeCons: activeCons,
      maxCons: maxCons,
      xtreamVersion: xtreamVersion,
      xtreamTimezone: xtreamTimezone,
      xtreamTime: xtreamTime,
      detectedType: detectedType,
      openPorts: openPorts,
      panelSoftware: panelSoftware,
      uaCompatibility: uaCompat,
      uaLatencyMs: uaLatency,
      portalVersion: portalVersion,
      detectedPortalPath: activePortalPath,
      urlscanUas: urlscanUas,
      isVpn: isVpn,
      isHosting: isHosting,
      redirectChain: redirectChain,
      isHoneypot: isHoneypot,
      honeypotToken: honeypotToken,
      hasWaf: hasWaf,
      wafType: wafType,
      contentEndpoint: contentEndpoint,
      liveChannelsSample: liveChannelsSample,
      recommendedThreads: recommendedThreads,
      recommendedUa: recommendedUa,
      recommendedUseProxy: recommendedUseProxy,
      scanTips: scanTips,
      reachedViaProxy: reachedViaProxy,
      proxyUsed: proxyUsed,
    );
      // Stocker en cache 1 heure (sauf analyse via proxy forcé)
      if (forceProxy == null || forceProxy.isEmpty) {
        _cache[serverUrl] = result;
        _cacheExpiry[serverUrl] = DateTime.now().add(const Duration(hours: 1));
      }
      return result;
    } finally {
      if (proxyClient != null) proxyClient.close();
    }
  }

  /// Sonde HEAD via curl avec un proxy HTTP/SOCKS. Retourne le code HTTP
  /// (0 = pas de réponse, timeout, ou curl indispo).
  /// Utilisé en fallback quand la sonde directe échoue (serveur filtrant les IP).
  static Future<int> _probeViaCurlProxy(String url, String proxy) async {
    final args = <String>['-s', '-I', '-k', '-m', '8', '-o', '/dev/null',
                          '-w', '%{http_code}', '-H', 'User-Agent: $_kBrowserUa'];
    if (proxy.startsWith('socks5://') || proxy.startsWith('socks5h://')) {
      args..add('--socks5-hostname')
          ..add(proxy.replaceFirst(RegExp(r'^socks5h?://'), ''));
    } else if (proxy.startsWith('socks4://')) {
      args..add('--socks4')..add(proxy.replaceFirst('socks4://', ''));
    } else {
      args..add('-x')..add(proxy);
    }
    args.add(url);
    try {
      final r = await Process.run('curl', args)
          .timeout(const Duration(seconds: 10));
      final code = int.tryParse(r.stdout.toString().trim()) ?? 0;
      return code;
    } catch (_) {
      return 0;
    }
  }

  /// Approche PROTO/ScannerV5 : version.js + xpcom.common.js en parallèle sur
  /// toutes les bases connues. Retourne le chemin portail détecté et la version.
  static Future<({String path, String version})> _detectStalkerPortal(
      String origin, String portalHint, [http.Client? client]) async {
    final c = client ?? http.Client();
    const hdr = <String, String>{
      'User-Agent': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 2 rev: 250 Safari/533.3',
      'Accept': '*/*',
      'Connection': 'keep-alive',
    };

    // (baseSuffix, defaultPortalPath) — ordre = priorité
    final bases = <(String, String)>[
      // ── Bases PROTO.2026.py ───────────────────────────────────────────────
      ('', '/c/portal.php'),
      ('/stalker_portal', '/stalker_portal/server/load.php'),
      ('/magportal', '/magportal/portal.php'),
      ('/portalstb', '/portalstb/portal.php'),
      ('/maglove', '/maglove/portal.php'),
      ('/magaccess', '/magaccess/portal.php'),
      ('/client', '/client/portal.php'),
      ('/ministra', '/ministra/portal.php'),
      ('/portalmega', '/portalmega/portal.php'),
      ('/rmxportal', '/rmxportal/portal.php'),
      ('/cmdforex', '/cmdforex/portal.php'),
      ('/powerfull', '/powerfull/portal.php'),
      ('/blowportal', '/blowportal/portal.php'),
      ('/bStream', '/bStream/portal.php'),
      ('/delko', '/delko/portal.php'),
      ('/Link_OK', '/Link_OK/portal.php'),
      ('/magLoad', '/magLoad/portal.php'),
      ('/ghandi_portal', '/ghandi_portal/portal.php'),
      ('/extraportal', '/extraportal.php'),
      ('/k', '/k/portal.php'),
      ('/p', '/p/portal.php'),
      // ── Bases supplémentaires ScannerV5 ──────────────────────────────────
      ('/cp', '/cp/server/load.php'),
      ('/emu', '/emu/server/load.php'),
      ('/emu2', '/emu2/server/load.php'),
      ('/korisnici', '/korisnici/server/load.php'),
      ('/serveur', '/serveur/load.php'),
      ('/tek', '/tek/server/load.php'),
      ('/xyc', '/xyc/server/load.php'),
      ('/nettvmag', '/nettvmag/portal.php'),
      ('/BoSSxxxx', '/BoSSxxxx/portal.php'),
      ('/Link_Ok', '/Link_Ok/portal.php'),
    ];

    if (portalHint.isNotEmpty) {
      final cIdx = portalHint.indexOf('/c/');
      final hintBase = cIdx > 0 ? portalHint.substring(0, cIdx) : '';
      bases.removeWhere((b) => b.$1 == hintBase);
      bases.insert(0, (hintBase, portalHint));
    }

    final versionRx = RegExp(r'''(?:version|ver)["'\s:=]+([0-9]+\.[0-9]+(?:\.[0-9]+)?)''');

    // ── 1. Sondes version.js + xpcom.common.js en parallèle ───────────────
    // ScannerV5 "Step 0: Prefetch /c/ + /c/version.js + /c/xpcom.common.js"
    final probeResults = await Future.wait<({String path, String version})?>(
      bases.map((entry) async {
        final (baseSuffix, defaultPortalPath) = entry;
        try {
          final fetches = await Future.wait([
            c.get(Uri.parse('$origin$baseSuffix/c/version.js'), headers: hdr)
                .timeout(const Duration(seconds: 5)),
            c.get(Uri.parse('$origin$baseSuffix/c/xpcom.common.js'), headers: hdr)
                .timeout(const Duration(seconds: 5)),
          ]);
          final vjsOk = fetches[0].statusCode == 200;
          final xpcomOk = fetches[1].statusCode == 200;
          if (!vjsOk && !xpcomOk) return null;

          // Version extraite depuis version.js (regex + fallback split)
          String version = '';
          if (vjsOk) {
            final body = fetches[0].body;
            final m = versionRx.firstMatch(body);
            if (m != null) {
              version = m.group(1) ?? '';
            } else if (body.contains("ver='")) {
              version = body.split("ver='")[1].split("'")[0].trim();
            } else if (body.contains('ver="')) {
              version = body.split('ver="')[1].split('"')[0].trim();
            }
          }

          // Lire <title> de /c/ pour affiner portal.php vs server/load.php
          // 1 retry automatique si le premier GET time out — un flip-flop de
          // ce titre faisait basculer le path entre /c/portal.php et
          // /stalker_portal/server/load.php d'un run à l'autre.
          String portalPath = defaultPortalPath;
          http.Response? tr;
          for (int attempt = 0; attempt < 2; attempt++) {
            try {
              tr = await c.get(Uri.parse('$origin$baseSuffix/c/'), headers: hdr)
                  .timeout(const Duration(seconds: 5));
              if (tr.statusCode > 0) break;
            } catch (_) {
              tr = null;
            }
          }
          if (tr != null && tr.body.contains('<title>')) {
            final title = tr.body
                .split('<title>')[1]
                .split('</title>')[0]
                .toLowerCase();
            if (title.contains('stalker')) {
              portalPath = baseSuffix.isEmpty
                  ? '/server/load.php'
                  : '$baseSuffix/server/load.php';
            }
          }

          return (path: portalPath, version: version);
        } catch (_) {
          return null;
        }
      }).toList(),
    );

    for (final r in probeResults) {
      if (r != null) return r;
    }

    // ── 2. Repli : handshake MAG sur chemins communs (parallèle) ──────────
    // Priorité renforcée sur /c/portal.php : certains portails (Figaro, honeypots)
    // bloquent version.js/xpcom.common.js mais répondent au handshake stb.
    // Teste plusieurs UAs : MAG254 passe là où MAG250 est filtré.
    final fallbackPaths = <String>[
      if (portalHint.isNotEmpty) portalHint,
      // Ordre : server/load.php AVANT portal.php — un serveur qui répond aux
      // deux est presque toujours un vrai Stalker server-load ; /portal.php
      // à la racine n'est souvent qu'un alias/piège. Évite le flip-flop
      // sur serveurs type « 33 TV Dragon ».
      '/stalker_portal/server/load.php',
      '/stalker_portal/load.php',
      '/c/server/load.php',
      '/server/load.php',
      '/load.php',
      '/cp/server/load.php',
      '/emu/server/load.php',
      '/korisnici/server/load.php',
      '/c/portal.php',     // Portails Stalker classiques
      '/portal.php',       // Figaro et honeypots : /c/portal.php 404, /portal.php marche
      // v6.9.35 — paths ScannerV5 supplémentaires : variantes /server/load.php
      // des bases exotiques qui n'exposent pas /c/ (donc l'étape 1 version.js
      // ne les capte pas), + fichier /magLoad.php direct racine utilisé par
      // certains ports maison. Le cout reste raisonnable car les requêtes
      // sortent toutes en parallèle.
      '/magLoad.php',
      '/bStream/server/load.php',
      '/delko/server/load.php',
      '/ghandi_portal/server/load.php',
      '/tek/server/load.php',
      '/xyc/server/load.php',
      '/serveur/load.php',
      '/emu2/server/load.php',
    ];
    // UAs à tester dans le fallback (les plus discriminants d'abord)
    final fallbackUas = <Map<String, String>>[
      {'User-Agent': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254 stbapp ver: 4 rev: 1412 Mobile Safari/533.3', 'Accept': '*/*', 'Connection': 'keep-alive'},
      hdr, // MAG250
      {'User-Agent': 'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG322 stbapp ver: 4 rev: 1721 Mobile Safari/533.3', 'Accept': '*/*', 'Connection': 'keep-alive'},
    ];
    final ts = DateTime.now().millisecondsSinceEpoch;
    final fallbackResults = await Future.wait<String?>(
      fallbackPaths.map((path) async {
        for (final headers in fallbackUas) {
          try {
            final handshakes = await Future.wait([
              c.get(Uri.parse('$origin$path?action=handshake&type=stb&token=&JsHttpRequest=1-xml'),
                      headers: headers)
                  .timeout(const Duration(seconds: 3))
                  .catchError((_) => http.Response('', 0)),
              c.get(Uri.parse('$origin$path?action=handshake&JsHttpRequest=1-xml&prehash=262&token=&random=$ts'),
                      headers: headers)
                  .timeout(const Duration(seconds: 3))
                  .catchError((_) => http.Response('', 0)),
            ]);
            for (final r in handshakes) {
              // Preuve d'un vrai portail Stalker :
              // - 200 + token/js/random dans le body (cas standard JSON)
              // - 512 (erreur Stalker type "Connection failed") → portail vivant
              // Rejet des "debug dumps" (serveurs qui print_r($_SERVER) au lieu
              // de traiter le handshake) : observé sur 2.900900.me où plusieurs
              // chemins renvoient REMOTE_ADDR = ... au lieu du vrai JSON.
              if ((r.statusCode == 200 || r.statusCode == 512) &&
                  !_isDebugDumpBody(r.body) &&
                  (r.body.contains('"token"') || r.body.contains('"js"') ||
                   r.body.contains('"random"'))) {
                return path;
              }
            }
          } catch (_) {}
        }
        return null;
      }).toList(),
    );
    for (final found in fallbackResults) {
      if (found != null) return (path: found, version: '');
    }

    return (path: '', version: '');
  }

  /// Détecte un body "debug dump PHP" (print_r($_SERVER)) renvoyé par des
  /// serveurs en mode diagnostic / honeypots au lieu du vrai handshake Stalker.
  /// Observé sur 2.900900.me : certains chemins renvoient REMOTE_ADDR=... avec
  /// code 200, trompant la détection naïve. Ces bodies ne sont PAS du JSON.
  static bool _isDebugDumpBody(String body) {
    if (body.isEmpty) return false;
    final trimmed = body.trimLeft();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) return false;
    const markers = [
      'REMOTE_ADDR =',
      'REMOTE_PORT =',
      'REQUEST_METHOD =',
      'REQUEST_URI =',
      'HTTP_HOST =',
      'HTTP_USER-AGENT =',
    ];
    int hits = 0;
    for (final m in markers) {
      if (body.contains(m)) hits++;
      if (hits >= 2) return true;
    }
    return false;
  }

  /// Détecte un body qui trahit un reverse-proxy mal configuré devant le
  /// portail (ex: Microsoft CodePush renvoyant "code-push-standalone login
  /// again" au lieu de la réponse Stalker). C'est souvent le signe que le
  /// portail n'est plus en service ou que le serveur a été recyclé pour autre
  /// chose. Observé sur 2.900900.me qui retourne ce message sur 9 req/50.
  static bool _isReverseProxyMisconfigured(String body) {
    if (body.isEmpty) return false;
    const signatures = [
      'code-push-standalone',
      'Service Unavailable - Zero',
      'Microsoft Azure',
      'App Service - Welcome',
      'Default Backend - 404',
      'Welcome to nginx', // reverse proxy nginx par défaut
    ];
    for (final s in signatures) {
      if (body.contains(s)) return true;
    }
    return false;
  }

  static String _normalize(String raw) {
    var s = raw.trim();
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    // Garder SEULEMENT l'origine (scheme + host + port).
    // Les chemins comme /c/ ou /stalker_portal/ font partie du portail,
    // pas de la clé de cache — et les ajouter aux sondes les duplique.
    try {
      final uri = Uri.parse(s);
      final isDefault = (uri.scheme == 'http' && uri.port == 80) ||
                        (uri.scheme == 'https' && uri.port == 443);
      if (uri.hasPort && !isDefault) {
        return '${uri.scheme}://${uri.host}:${uri.port}';
      }
      return '${uri.scheme}://${uri.host}';
    } catch (_) {
      return s.replaceAll(RegExp(r'/+$'), '');
    }
  }

  /// Extrait un chemin de portail depuis l'URL saisie par l'utilisateur.
  /// Exemple : "http://server:port/c/" → "/c/portal.php"
  ///           "http://server:port/portal.php" → "/portal.php"
  ///           "http://server:port" → ""
  static String _detectPortalFromPath(String raw) {
    try {
      var s = raw.trim();
      if (!s.startsWith('http://') && !s.startsWith('https://')) {
        s = 'http://$s';
      }
      final path = Uri.parse(s).path.replaceAll(RegExp(r'/+$'), '');
      if (path.isEmpty) return '';
      if (path.endsWith('.php')) return path;
      return '$path/portal.php';
    } catch (_) {
      return '';
    }
  }

  static int? _parseInt(dynamic v) {
    if (v == null) return null;
    return int.tryParse(v.toString());
  }

  /// Suit les redirections HTTP manuellement (max 8 hops) — détecte les CDN.
  /// Retourne la chaîne ["301 ➜ http://cdn.com/...", "200 ✓ http://..."]
  static Future<List<String>> followRedirects(String startUrl) async {
    final chain = <String>[];
    var current = startUrl;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..idleTimeout = const Duration(seconds: 4);
    try {
      for (int i = 0; i < 8; i++) {
        try {
          final uri = Uri.parse(current);
          final req = await client.getUrl(uri).timeout(const Duration(seconds: 4));
          req.followRedirects = false;
          req.headers.set('User-Agent',
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36');
          final resp = await req.close().timeout(const Duration(seconds: 4));
          await resp.drain<void>();
          if (resp.isRedirect) {
            final loc = resp.headers.value(HttpHeaders.locationHeader);
            if (loc == null || loc.isEmpty) break;
            final next = loc.startsWith('http') ? loc
                : '${uri.scheme}://${uri.host}${loc.startsWith('/') ? '' : '/'}$loc';
            chain.add('${resp.statusCode} ➜ $next');
            current = next;
          } else {
            if (chain.isEmpty) chain.add('${resp.statusCode} ✓ $current');
            break;
          }
        } catch (_) { break; }
      }
    } finally {
      client.close();
    }
    return chain;
  }

  /// Interroge URLScan.io pour récupérer les UAs observés sur ce domaine.
  /// Retourne: nom court → meilleur code HTTP observé (200 prioritaire sur 5xx).
  static Future<Map<String, int>> _fetchUrlScanUas(String host) async {
    try {
      final resp = await http
          .get(
            Uri.parse('https://urlscan.io/api/v1/search/?q=domain:$host&size=50'),
            headers: {'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 7));
      if (resp.statusCode != 200) return {};
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final rawResults = data['results'];
      if (rawResults is! List) return {};

      final uaMap = <String, int>{};
      for (final item in rawResults) {
        final ua = item['task']?['useragent']?.toString() ?? '';
        if (ua.isEmpty) continue;
        final statusStr = item['page']?['status']?.toString() ?? '0';
        final status = int.tryParse(statusStr) ?? 0;
        final name = _uaShortName(ua);
        final existing = uaMap[name];
        // Garder le meilleur statut (succès > erreur)
        if (existing == null ||
            (status > 0 && status < 400 && !(existing > 0 && existing < 400))) {
          uaMap[name] = status;
        }
      }
      return uaMap;
    } catch (_) {
      return {};
    }
  }

  /// Nom court lisible à partir d'un User-Agent brut.
  static String _uaShortName(String ua) {
    // Correspondance exacte avec nos UA connus
    for (final e in magUas.entries) {
      if (e.value == ua) return e.key;
    }
    if (ua.startsWith('VLC/')) return 'VLC';
    final magM = RegExp(r'(MAG\d+[a-zA-Z]*)').firstMatch(ua);
    if (magM != null) return magM.group(1)!;
    if (ua.contains('Formuler')) return 'Formuler';
    if (ua.contains('FireTV') || ua.contains('AFTM') || ua.contains('Amazon')) return 'FireTV';
    if (ua.contains('Tizen')) {
      final tM = RegExp(r'Tizen (\d+)').firstMatch(ua);
      return 'Tizen${tM?.group(1) ?? ''}';
    }
    if (ua.contains('Web0S') || ua.contains('WebOS')) return 'WebOS';
    final chrM = RegExp(r'Chrome/(\d+)').firstMatch(ua);
    if (chrM != null && ua.contains('Mobile')) return 'Chr.m/${chrM.group(1)}';
    if (chrM != null) return 'Chr.${chrM.group(1)}';
    if (ua.contains('Firefox/')) {
      final ffM = RegExp(r'Firefox/(\d+)').firstMatch(ua);
      return 'FF.${ffM?.group(1) ?? '?'}';
    }
    if (ua.contains('Safari/') && ua.contains('Version/')) {
      final sfM = RegExp(r'Version/(\d+)').firstMatch(ua);
      return 'Safari${sfM?.group(1) ?? ''}';
    }
    if (ua.startsWith('python')) return 'python';
    if (ua.contains('bot') || ua.contains('Bot') || ua.contains('spider')) return 'Bot';
    if (ua.contains('curl')) return 'curl';
    final clean = ua.replaceAll(RegExp(r'[^a-zA-Z0-9./]'), '');
    return clean.length > 12 ? clean.substring(0, 12) : clean;
  }

  /// Drapeau emoji à partir du code pays ISO-2
  static String flagEmoji(String code) {
    if (code.length != 2) return '';
    final a = code.toUpperCase().codeUnitAt(0) - 0x41 + 0x1F1E6;
    final b = code.toUpperCase().codeUnitAt(1) - 0x41 + 0x1F1E6;
    return String.fromCharCode(a) + String.fromCharCode(b);
  }
}
