import 'dart:convert';
import 'package:http/http.dart' as http;

class ProxyScraper {
  // ── HTTP / HTTPS ──────────────────────────────────────────────────────────
  static const List<_Src> _httpSources = [
    _Src('https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/http.txt'),
    _Src('https://raw.githubusercontent.com/clarketm/proxy-list/master/proxy-list-raw.txt'),
    _Src('https://raw.githubusercontent.com/monosans/proxy-list/main/proxies/http.txt'),
    _Src('https://raw.githubusercontent.com/roosterkid/openproxylist/main/HTTPS_RAW.txt'),
    _Src('https://raw.githubusercontent.com/ShiftyTR/Proxy-List/master/http.txt'),
    _Src('https://raw.githubusercontent.com/mmpx12/proxy-list/master/http.txt'),
    _Src('https://raw.githubusercontent.com/ErcinDedeoglu/proxies/main/proxies/http.txt'),
    _Src('https://raw.githubusercontent.com/rdavydov/proxy-list/main/proxies/http.txt'),
    _Src('https://raw.githubusercontent.com/BlackSnowDot/proxylist/main/http.txt'),
    _Src('https://raw.githubusercontent.com/Jh123x/free-proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/saschazesiger/Free-Proxies/master/proxies/http.txt'),
    _Src('https://raw.githubusercontent.com/prxchk/proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/MuRongPIG/Proxy-Master/main/http.txt'),
    _Src('https://raw.githubusercontent.com/B4RC0DE-TM/proxy-list/main/HTTP.txt'),
    _Src('https://raw.githubusercontent.com/caliphdev/Proxy-List/master/http.txt'),
    _Src('https://raw.githubusercontent.com/Anonym0usWork1221/Free-Proxies/main/proxy_files/http_proxies.txt'),
    _Src('https://raw.githubusercontent.com/Thordata/awesome-proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/proxy4parsing/proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/Dinoosauro/proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/zevtyardt/proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/roma8ok/free-proxy/master/http.txt'),
    _Src('https://raw.githubusercontent.com/hanwayTech/free-proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/ALIILAPRO/Proxy/main/http.txt'),
    _Src('https://raw.githubusercontent.com/Zaeem20/FREE_PROXIES_LIST/master/http.txt'),
    _Src('https://raw.githubusercontent.com/mertguvencli/http-proxy-list/main/proxy-list/data.txt'),
    _Src('https://raw.githubusercontent.com/Volt-auth/proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/sunny9577/proxy-scraper/master/proxies.txt'),
    _Src('https://raw.githubusercontent.com/komutan234/Proxy-List-Free/main/proxies.txt'),
    _Src('https://raw.githubusercontent.com/zloi-user/hideip.me/main/http.txt'),
    _Src('https://raw.githubusercontent.com/databay-labs/free-proxy-list/master/http.txt'),
    _Src('https://api.proxyscrape.com/v2/?request=getproxies&protocol=http&timeout=5000&country=all&ssl=all&anonymity=all'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=http&timeout=10000&country=all'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=http&timeout=10000&country=fr'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=all&timeout=10000&country=all&ssl=all&anonymity=all'),
    _Src('https://www.proxyscan.io/download?type=http'),
    _Src('https://openproxy.space/list/http'),
    _Src('https://raw.githubusercontent.com/sunny9581/proxy-list/master/proxy-list-raw.txt'),
    _Src('https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=http&proxy_format=ipport&format=text'),
    _Src('https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=http&proxy_format=ipport&format=text&country=fr'),
    _Src('https://api.openproxylist.xyz/http.txt'),
    _Src('https://raw.githubusercontent.com/VPSLabCloud/VPSLab-Free-Proxy-List/main/http_all.txt'),
    _Src('https://raw.githubusercontent.com/proxmint/free-proxy-list/main/proxies/http.txt'),
    _Src('https://raw.githubusercontent.com/r00tee/Proxy-List/main/Https.txt'),
    _Src('https://raw.githubusercontent.com/fyvri/fresh-proxy-list/archive/storage/classic/http.txt'),
    _Src('https://raw.githubusercontent.com/stormsia/proxy-list/main/http.txt'),
    _Src('https://www.proxy-list.download/api/v1/get?type=http'),
    _Src('https://proxylist.geonode.com/api/proxy-list?limit=500&page=1&sort_by=lastChecked&sort_type=desc&protocols=http', isJson: true),
    // ── Sources additionnelles importées d'OvAin (v6.7.58) ────────────────
    _Src('https://spys.me/proxy.txt'),
    _Src('https://raw.githubusercontent.com/zloi-user/hideip.me/main/http.txt'),
    _Src('https://raw.githubusercontent.com/VPSLabCloud/VPSLab-Free-Proxy-List/main/http_elite.txt'),
    // Geonode filtré FR (plus souvent résidentiel que la liste mondiale)
    _Src('https://proxylist.geonode.com/api/proxy-list?limit=500&page=1&protocols=http&country=FR', isJson: true),
    _Src('https://proxylist.geonode.com/api/proxy-list?limit=500&page=1&protocols=http&country=BE', isJson: true),
    // ProxyScrape v2 country=fr
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=http&timeout=10000&country=fr'),
  ];

  // ── ELITE (anonymat renforcé) ─────────────────────────────────────────────
  static const List<_Src> _eliteSources = [
    _Src('https://www.proxy-list.download/api/v1/get?type=http&anon=elite'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=http&timeout=10000&country=all&ssl=all&anonymity=elite'),
    _Src('https://raw.githubusercontent.com/VPSLabCloud/VPSLab-Free-Proxy-List/main/http_elite.txt'),
    _Src('https://raw.githubusercontent.com/monosans/proxy-list/main/proxies_anonymous/http.txt'),
  ];

  // ── RÉSIDENTIEL ───────────────────────────────────────────────────────────
  static const List<_Src> _residentialSources = [
    _Src('https://raw.githubusercontent.com/monosans/proxy-list/main/proxies_geolocation/http.txt'),
    _Src('https://raw.githubusercontent.com/monosans/proxy-list/main/proxies_geolocation/socks5.txt'),
    _Src('https://raw.githubusercontent.com/proxydb/proxy-list/main/proxy-list.txt'),
    _Src('https://raw.githubusercontent.com/OpenProxySpace/SOCKS-Proxy-List/main/http.txt'),
    _Src('https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/all/data.txt'),
    _Src('https://raw.githubusercontent.com/jetkai/proxy-list/main/online-proxies/txt/proxies-http.txt'),
    _Src('https://raw.githubusercontent.com/jetkai/proxy-list/main/online-proxies/txt/proxies-https.txt'),
    _Src('https://proxylist.geonode.com/api/proxy-list?limit=500&page=1&sort_by=lastChecked&sort_type=desc', isJson: true),
    _Src('https://proxylist.geonode.com/api/proxy-list?limit=500&page=2&sort_by=lastChecked&sort_type=desc', isJson: true),
  ];

  // ── MOBILE / CELLULAIRE ───────────────────────────────────────────────────
  static const List<_Src> _mobileSources = [
    _Src('https://raw.githubusercontent.com/monosans/proxy-list/main/proxies/http.txt'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=http&timeout=10000&country=all&ssl=all&anonymity=all'),
    _Src('https://proxylist.geonode.com/api/proxy-list?limit=500&page=1&sort_by=lastChecked&sort_type=desc&filter_upTimeMin=80', isJson: true),
  ];

  // ── FORGE (multi-source brute) ────────────────────────────────────────────
  static const List<_Src> _forgeSources = [
    _Src('https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/http.txt'),
    _Src('https://raw.githubusercontent.com/monosans/proxy-list/main/proxies/http.txt'),
    _Src('https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/protocols/http/data.txt'),
    _Src('https://raw.githubusercontent.com/clarketm/proxy-list/master/proxy-list-raw.txt'),
    _Src('https://raw.githubusercontent.com/sidneydobber/Proxy-List/main/http.txt'),
  ];

  // ── SOCKS4 ────────────────────────────────────────────────────────────────
  static const List<_Src> _socks4Sources = [
    _Src('https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/socks4.txt'),
    _Src('https://raw.githubusercontent.com/monosans/proxy-list/main/proxies/socks4.txt'),
    _Src('https://raw.githubusercontent.com/roosterkid/openproxylist/main/SOCKS4_RAW.txt'),
    _Src('https://raw.githubusercontent.com/ErcinDedeoglu/proxies/main/proxies/socks4.txt'),
    _Src('https://raw.githubusercontent.com/ALIILAPRO/Proxy/main/socks4.txt'),
    _Src('https://raw.githubusercontent.com/Zaeem20/FREE_PROXIES_LIST/master/socks4.txt'),
    _Src('https://raw.githubusercontent.com/mmpx12/proxy-list/master/socks4.txt'),
    _Src('https://raw.githubusercontent.com/Dinoosauro/proxy-list/main/socks4.txt'),
    _Src('https://raw.githubusercontent.com/roma8ok/free-proxy/master/socks4.txt'),
    _Src('https://raw.githubusercontent.com/zloi-user/hideip.me/main/socks4.txt'),
    _Src('https://raw.githubusercontent.com/proxy4parsing/proxy-list/main/socks4.txt'),
    _Src('https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/protocols/socks4/data.txt'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=socks4&timeout=10000&country=all'),
    _Src('https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=socks4&proxy_format=ipport&format=text'),
    _Src('https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=socks4&proxy_format=ipport&format=text&country=fr'),
    _Src('https://www.proxyscan.io/download?type=socks4'),
    _Src('https://openproxy.space/list/socks4'),
    _Src('https://api.openproxylist.xyz/socks4.txt'),
    _Src('https://raw.githubusercontent.com/MuRongPIG/Proxy-Master/main/socks4.txt'),
    _Src('https://raw.githubusercontent.com/jetkai/proxy-list/main/online-proxies/txt/proxies-socks4.txt'),
    _Src('https://raw.githubusercontent.com/ShiftyTR/Proxy-List/master/socks4.txt'),
    _Src('https://raw.githubusercontent.com/VPSLabCloud/VPSLab-Free-Proxy-List/main/socks4_all.txt'),
    _Src('https://raw.githubusercontent.com/proxmint/free-proxy-list/main/proxies/socks4.txt'),
    _Src('https://raw.githubusercontent.com/r00tee/Proxy-List/main/Socks4.txt'),
    _Src('https://raw.githubusercontent.com/fyvri/fresh-proxy-list/archive/storage/classic/socks4.txt'),
    _Src('https://www.proxy-list.download/api/v1/get?type=socks4'),
  ];

  // ── SOCKS5 ────────────────────────────────────────────────────────────────
  static const List<_Src> _socks5Sources = [
    _Src('https://raw.githubusercontent.com/VPSLabCloud/VPSLab-Free-Proxy-List/main/socks5_elite.txt'),
    _Src('https://raw.githubusercontent.com/VPSLabCloud/VPSLab-Free-Proxy-List/main/socks5_all.txt'),
    _Src('https://raw.githubusercontent.com/monosans/proxy-list/main/proxies/socks5.txt'),
    _Src('https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/socks5.txt'),
    _Src('https://raw.githubusercontent.com/ShiftyTR/Proxy-List/master/socks5.txt'),
    _Src('https://raw.githubusercontent.com/officialputuid/KangProxy/KangProxy/socks5/socks5.txt'),
    _Src('https://raw.githubusercontent.com/hookzof/socks5_list/master/proxy.txt'),
    _Src('https://raw.githubusercontent.com/roosterkid/openproxylist/main/SOCKS5_RAW.txt'),
    _Src('https://raw.githubusercontent.com/ALIILAPRO/Proxy/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/Zaeem20/FREE_PROXIES_LIST/master/socks5.txt'),
    _Src('https://raw.githubusercontent.com/ErcinDedeoglu/proxies/main/proxies/socks5.txt'),
    _Src('https://raw.githubusercontent.com/mmpx12/proxy-list/master/socks5.txt'),
    _Src('https://raw.githubusercontent.com/rdavydov/proxy-list/main/proxies/socks5.txt'),
    _Src('https://raw.githubusercontent.com/BlackSnowDot/proxylist/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/Jh123x/free-proxy-list/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/saschazesiger/Free-Proxies/master/proxies/socks5.txt'),
    _Src('https://raw.githubusercontent.com/prxchk/proxy-list/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/MuRongPIG/Proxy-Master/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/B4RC0DE-TM/proxy-list/main/SOCKS5.txt'),
    _Src('https://raw.githubusercontent.com/elliottophellia/yakumo/master/results/socks5/global/socks5_checked.txt'),
    _Src('https://raw.githubusercontent.com/caliphdev/Proxy-List/master/socks5.txt'),
    _Src('https://raw.githubusercontent.com/Anonym0usWork1221/Free-Proxies/main/proxy_files/socks5_proxies.txt'),
    _Src('https://raw.githubusercontent.com/yemixzy/proxy-list/main/proxies/socks5.txt'),
    _Src('https://raw.githubusercontent.com/Thordata/awesome-proxy-list/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/proxy4parsing/proxy-list/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/Dinoosauro/proxy-list/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/zevtyardt/proxy-list/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/roma8ok/free-proxy/master/socks5.txt'),
    _Src('https://raw.githubusercontent.com/hanwayTech/free-proxy-list/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/Volt-auth/proxy-list/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/zloi-user/hideip.me/main/socks5.txt'),
    _Src('https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/protocols/socks5/data.txt'),
    _Src('https://api.proxyscrape.com/v2/?request=getproxies&protocol=socks5&timeout=5000&country=all'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=socks5&timeout=10000&country=all'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=socks5&timeout=10000&country=fr'),
    _Src('https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=socks5&proxy_format=ipport&format=text'),
    _Src('https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=socks5&proxy_format=ipport&format=text&country=fr'),
    _Src('https://www.proxyscan.io/download?type=socks5'),
    _Src('https://openproxy.space/list/socks5'),
    _Src('https://api.openproxylist.xyz/socks5.txt'),
    _Src('https://raw.githubusercontent.com/jetkai/proxy-list/main/online-proxies/txt/proxies-socks5.txt'),
    _Src('https://raw.githubusercontent.com/proxmint/free-proxy-list/main/proxies/socks5.txt'),
    _Src('https://raw.githubusercontent.com/r00tee/Proxy-List/main/Socks5.txt'),
    _Src('https://raw.githubusercontent.com/fyvri/fresh-proxy-list/archive/storage/classic/socks5.txt'),
    _Src('https://raw.githubusercontent.com/stormsia/proxy-list/main/socks5.txt'),
    _Src('https://www.proxy-list.download/api/v1/get?type=socks5'),
  ];

  // ── Sources rapides EvolutionProxy (fetch ciblé) ─────────────────────────
  static const List<_Src> _evolutionSources = [
    _Src('https://raw.githubusercontent.com/zloi-user/hideip.me/main/socks5.txt'),
    _Src('https://raw.githubusercontent.com/Anonym0usWork1221/Free-Proxies/main/proxy_files/socks5_proxies.txt'),
    _Src('https://raw.githubusercontent.com/VPSLabCloud/VPSLab-Free-Proxy-List/main/http_all.txt'),
    _Src('https://raw.githubusercontent.com/proxy4parsing/proxy-list/main/http.txt'),
    _Src('https://raw.githubusercontent.com/hendrikbgr/Free-Proxy-Repo/master/proxy_list.txt'),
    _Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=socks5&timeout=10000&country=all'),
    _Src('https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/http.txt'),
    _Src('https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/socks5.txt'),
  ];

  /// Fetch rapide depuis les meilleures sources publiques connues (~8 sources).
  static Future<List<String>> fetchFreeQuick() async {
    final results = await Future.wait(_evolutionSources.map(_fetchSource));
    final regex = RegExp(r'^\d{1,3}(\.\d{1,3}){3}:\d{2,5}$');
    final Set<String> all = {};
    for (final list in results) {
      for (final line in list) {
        final clean = line.trim();
        if (regex.hasMatch(clean)) all.add(clean);
      }
    }
    return all.toList();
  }

  // ── Auto-refresh pendant le scan ─────────────────────────────────────────
  static bool autoRefreshEnabled = true;
  static List<String> autoRefreshTypes = ['http', 'https', 'elite', 'socks5'];

  // ── Filtre pays (vide = tous les pays) ───────────────────────────────────
  /// Codes ISO 2 lettres sélectionnés (ex: ['FR','DE','NL']). Vide = global.
  static List<String> selectedCountries = [];

  /// Pays disponibles : code ISO → emoji + nom
  static const Map<String, List<String>> countryMeta = {
    'ALL': ['🌍', 'Tous'],
    'FR':  ['🇫🇷', 'France'],
    'DE':  ['🇩🇪', 'Allemagne'],
    'GB':  ['🇬🇧', 'Royaume-Uni'],
    'NL':  ['🇳🇱', 'Pays-Bas'],
    'BE':  ['🇧🇪', 'Belgique'],
    'CH':  ['🇨🇭', 'Suisse'],
    'IT':  ['🇮🇹', 'Italie'],
    'ES':  ['🇪🇸', 'Espagne'],
    'PT':  ['🇵🇹', 'Portugal'],
    'PL':  ['🇵🇱', 'Pologne'],
    'RU':  ['🇷🇺', 'Russie'],
    'TR':  ['🇹🇷', 'Turquie'],
    'SE':  ['🇸🇪', 'Suède'],
    'NO':  ['🇳🇴', 'Norvège'],
    'DK':  ['🇩🇰', 'Danemark'],
    'AT':  ['🇦🇹', 'Autriche'],
    'US':  ['🇺🇸', 'États-Unis'],
    'CA':  ['🇨🇦', 'Canada'],
    'BR':  ['🇧🇷', 'Brésil'],
    'MX':  ['🇲🇽', 'Mexique'],
    'AR':  ['🇦🇷', 'Argentine'],
    'HK':  ['🇭🇰', 'Hong Kong'],
    'JP':  ['🇯🇵', 'Japon'],
    'KR':  ['🇰🇷', 'Corée du Sud'],
    'CN':  ['🇨🇳', 'Chine'],
    'SG':  ['🇸🇬', 'Singapour'],
    'IN':  ['🇮🇳', 'Inde'],
    'ID':  ['🇮🇩', 'Indonésie'],
    'TH':  ['🇹🇭', 'Thaïlande'],
    'VN':  ['🇻🇳', 'Vietnam'],
    'AU':  ['🇦🇺', 'Australie'],
    'ZA':  ['🇿🇦', 'Afrique du Sud'],
    'NG':  ['🇳🇬', 'Nigeria'],
    'MA':  ['🇲🇦', 'Maroc'],
    'DZ':  ['🇩🇿', 'Algérie'],
    'TN':  ['🇹🇳', 'Tunisie'],
    'EG':  ['🇪🇬', 'Égypte'],
    'SA':  ['🇸🇦', 'Arabie Saoudite'],
    'AE':  ['🇦🇪', 'Émirats Arabes Unis'],
    'UA':  ['🇺🇦', 'Ukraine'],
    'RO':  ['🇷🇴', 'Roumanie'],
    'CZ':  ['🇨🇿', 'Tchéquie'],
    'HU':  ['🇭🇺', 'Hongrie'],
    'SK':  ['🇸🇰', 'Slovaquie'],
    'BG':  ['🇧🇬', 'Bulgarie'],
    'GR':  ['🇬🇷', 'Grèce'],
  };

  /// Toutes les catégories disponibles (clé → label d'affichage)
  static const Map<String, String> typeLabels = {
    'http':        'HTTP',
    'https':       'HTTPS',
    'elite':       'Élite',
    'residential': 'Résidentiel',
    'mobile':      'Mobile',
    'forge':       'Forge',
    'socks4':      'SOCKS4',
    'socks5':      'SOCKS5',
  };

  static const List<String> types = [
    'http', 'https', 'elite', 'residential', 'mobile', 'forge', 'socks4', 'socks5',
  ];

  // ── Cache 30 minutes (évite de re-scraper à chaque scan) ────────────────
  static List<String>? _cachedProxies;
  static String? _cachedKey;
  static DateTime? _cacheExpiry;

  static void invalidateCache() {
    _cachedProxies = null;
    _cacheExpiry = null;
  }

  /// Scrape les types demandés (en parallèle), retourne une liste dédupliquée ip:port.
  /// Si [selectedCountries] est non-vide, ajoute des sources filtrées par pays.
  /// [maxProxies] : si > 0, limite le pool final (après dedup) à ce nombre.
  /// Utile pour cibler un volume précis (500 / 1000 / 5000…) au lieu de
  /// tout télécharger — gain énorme sur le temps de check côté client.
  static Future<List<String>> scrapeByTypes(List<String> selectedTypes, {int maxProxies = 0}) async {
    final countries = List<String>.from(selectedCountries);
    final cacheKey = [...selectedTypes.toSet().toList()..sort(), ...countries..sort(), 'max=$maxProxies'];
    final keyStr = cacheKey.join(',');
    if (_cachedProxies != null &&
        _cachedKey == keyStr &&
        _cacheExpiry != null &&
        DateTime.now().isBefore(_cacheExpiry!)) {
      return List<String>.from(_cachedProxies!);
    }

    // Sources taguées par protocole pour préfixer socks4:// / socks5:// après fetch
    final Map<_Src, String> taggedSources = {};

    if (countries.isEmpty) {
      for (final t in selectedTypes) {
        switch (t) {
          case 'http':
          case 'https':
            for (final s in _httpSources) taggedSources[s] = 'http';
          case 'elite':
            for (final s in _eliteSources) taggedSources[s] = 'http';
          case 'residential':
            for (final s in _residentialSources) taggedSources[s] = 'http';
          case 'mobile':
            for (final s in _mobileSources) taggedSources[s] = 'http';
          case 'forge':
            for (final s in _forgeSources) taggedSources[s] = 'http';
          case 'socks4':
            for (final s in _socks4Sources) taggedSources[s] = 'socks4';
          case 'socks5':
            for (final s in _socks5Sources) taggedSources[s] = 'socks5';
        }
      }
    } else {
      // 1) Sources country-aware (prioritaires, proxies filtrés par pays)
      for (final cc in countries) {
        final c = cc.toLowerCase();
        for (final t in selectedTypes) {
          final proto = (t == 'https' || t == 'elite') ? 'http' : (t == 'forge' || t == 'residential' || t == 'mobile') ? 'http' : t;
          final tag = (t == 'socks4') ? 'socks4' : (t == 'socks5') ? 'socks5' : 'http';
          taggedSources[_Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=$proto&timeout=5000&country=$c')] = tag;
          taggedSources[_Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=$proto&timeout=10000&country=$c')] = tag;
          taggedSources[_Src('https://api.proxyscrape.com/v2/?request=displayproxies&protocol=$proto&timeout=15000&country=$c&anonymity=all&ssl=all')] = tag;
          taggedSources[_Src('https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=$proto&proxy_format=ipport&format=text&country=$c')] = tag;
          for (final page in [1, 2, 3, 4, 5]) {
            taggedSources[_Src(
              'https://proxylist.geonode.com/api/proxy-list?limit=500&page=$page&sort_by=lastChecked&sort_type=desc&country=${cc.toUpperCase()}&protocols=$proto',
              isJson: true,
            )] = tag;
          }
          taggedSources[_Src('https://www.proxy-list.download/api/v1/get?type=$proto&country=${cc.toUpperCase()}')] = tag;
          taggedSources[_Src('https://api.openproxy.space/list/$proto?country=${cc.toUpperCase()}')] = tag;
        }
      }
      // 2) Sources mondiales en COMPLÉMENT : les API country-aware publiques
      // plafonnent vite (geonode FR ≈ 30-50 proxies, ProxyScrape FR idem).
      // On ajoute les sources mondiales pour fournir le pool, le check en
      // aval filtrera les morts et le scan utilisera les plus rapides d'abord
      // (qui sont souvent les géo-proches par latence).
      for (final t in selectedTypes) {
        switch (t) {
          case 'http':
          case 'https':
            for (final s in _httpSources) taggedSources[s] = 'http';
          case 'elite':
            for (final s in _eliteSources) taggedSources[s] = 'http';
          case 'residential':
            for (final s in _residentialSources) taggedSources[s] = 'http';
          case 'mobile':
            for (final s in _mobileSources) taggedSources[s] = 'http';
          case 'forge':
            for (final s in _forgeSources) taggedSources[s] = 'http';
          case 'socks4':
            for (final s in _socks4Sources) taggedSources[s] = 'socks4';
          case 'socks5':
            for (final s in _socks5Sources) taggedSources[s] = 'socks5';
        }
      }
    }

    final entries = taggedSources.entries.toList();
    final results = await Future.wait(entries.map((e) => _fetchSource(e.key)));
    final ipPortRegex = RegExp(r'^\d{1,3}(\.\d{1,3}){3}:\d{2,5}$');
    final Set<String> all = {};
    for (int i = 0; i < results.length; i++) {
      final tag = entries[i].value;
      for (final line in results[i]) {
        final clean = line.trim();
        if (ipPortRegex.hasMatch(clean)) {
          // Préfixer socks4/5 pour que ProxyChecker les vérifie avec le bon protocole
          if (tag == 'socks5') {
            all.add('socks5://$clean');
          } else if (tag == 'socks4') {
            all.add('socks4://$clean');
          } else {
            all.add(clean);
          }
        }
      }
    }
    final result = all.toList();
    // Applique la limite utilisateur (slice sur les N premiers après dedup).
    // L'ordre dépend du Set qui préserve l'ordre d'insertion → les premiers
    // sont les proxies des 1ères sources répondues (souvent les plus rapides).
    final limited = (maxProxies > 0 && result.length > maxProxies)
        ? result.sublist(0, maxProxies)
        : result;
    _cachedProxies = limited;
    _cachedKey = keyStr;
    _cacheExpiry = DateTime.now().add(const Duration(minutes: 30));
    return limited;
  }

  static Future<List<String>> _fetchSource(_Src src) async {
    try {
      final response = await http
          .get(Uri.parse(src.url))
          .timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) return [];

      if (src.isJson) {
        // Format geonode : {"data": [{"ip": "...", "port": "..."}]}
        final decoded = jsonDecode(response.body);
        final data = decoded is Map ? decoded['data'] : null;
        if (data is List) {
          return data
              .whereType<Map>()
              .map((e) => '${e['ip']}:${e['port']}')
              .where((s) => s.contains(':'))
              .toList();
        }
        return [];
      }

      return response.body.split(RegExp(r'[\r\n]+'));
    } catch (_) {
      return [];
    }
  }
}

class _Src {
  final String url;
  final bool isJson;
  const _Src(this.url, {this.isJson = false});

  @override
  bool operator ==(Object other) => other is _Src && other.url == url;

  @override
  int get hashCode => url.hashCode;
}
