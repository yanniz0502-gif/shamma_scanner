// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import '../widgets/cockpit_header.dart';
import '../services/scanner_service.dart';
import '../services/proxy_manager.dart';
import '../services/proxy_scraper.dart';
import '../services/proxy_checker.dart';
import '../services/server_info_service.dart';
import '../services/debug_logger.dart';
import '../services/translations.dart';
import '../data/known_servers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Precheck : test rapide d'un portail IPTV avant un gros scan.
/// Génère N MACs d'un préfix donné (séquentielles ou aléatoires), les teste
/// en parallèle sur threads, relance N passes, affiche une console live.
/// But : valider que le serveur répond et que l'IP n'est pas bannie,
/// trouver 1 hit vite-fait, estimer le taux avant un scan massif.
class PrecheckScreen extends StatefulWidget {
  final String? initialUrl;
  final String language;
  const PrecheckScreen({super.key, this.initialUrl, required this.language});

  @override
  State<PrecheckScreen> createState() => _PrecheckScreenState();
}

class _PrecheckScreenState extends State<PrecheckScreen> {
  String t(String k) => Translations.t(widget.language, k);

  final _urlCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
  final _startHexCtrl = TextEditingController(text: '000000');
  final _macCountCtrl = TextEditingController(text: '20');

  String _prefix = '00:1A:79';
  String _mode = 'seq';
  int _timeout = 5;
  int _threads = 10;
  int _retries = 2;
  int _passes = 1;

  // ── Modes Precheck (à la OvAin) ──────────────────────────────────────────
  // Pure  : minimaliste, 1 seul UA MAG254 — discret, pas de burst
  // iPlay : simule un client iPlay/iSTB, 3 UAs en rotation
  // Ippon : agressif, 6 UAs MAG en rotation — pour forcer les portails restrictifs
  String _precheckMode = 'Pure';
  int _uaRotationIdx = 0;
  static const Map<String, List<String>> _modeUas = {
    'Pure':  ['MAG254'],
    'iPlay': ['MAG254', 'MAG322', 'Tizen5'],
    'Ippon': ['MAG200', 'MAG250', 'MAG254', 'MAG270', 'MAG322', 'Tizen5'],
  };

  // Burst de bans consécutifs → stop auto + alerte "IP bannie, rotation nécessaire"
  int _consecBans = 0;
  static const int _banBurstStopThreshold = 10;

  // Serveur sélectionné pour chaque famille (rotation à chaque reclic du mode)
  final Map<String, int> _modeServerIdx = {'Pure': 0, 'iPlay': 0, 'Ippon': 0};
  // Mapping bouton → nom exact de la famille dans kKnownServers
  static const Map<String, String> _modeToFamily = {
    'Pure':  'Pure',
    'iPlay': 'Iplay',
    'Ippon': 'Ippon',
  };

  // Rotation proxy : si activée, chaque MAC passe par un proxy du ProxyManager
  // partagé (chargé ailleurs via l'écran Proxy). Un BAN sur un proxy => reportFailure
  // (il est automatiquement mis en quarantaine), un HIT => reportSuccess.
  bool _useProxyRotation = false;

  // Test MAJ+MIN : certains portails (Masterlocal, Portal MAC…) n'acceptent le
  // MAC que dans un casing précis. Activé → chaque MAC est testée 2x (MAJ puis min).
  bool _testBothCasings = false;

  // Debug verbeux : log les 50 premières requêtes HTTP du scan (URL, headers,
  // réponse) dans un fichier pour inspecter handshake/token/cookies/réponse brute.
  bool _debugVerbose = false;

  bool _running = false;
  int _tested = 0;
  int _hits = 0;
  int _bans = 0;
  int _total = 0;
  int _currentPass = 0;
  DateTime? _startAt;

  final List<_LogEntry> _logs = [];
  final ScrollController _scroll = ScrollController();
  final ScannerService _scanner = ScannerService();
  final List<Map<String, dynamic>> _foundHits = [];

  static const List<String> _prefixes = [
    '00:1A:79', '00:1E:B8', '00:2A:79', '00:1C:19',
    '00:1B:79', '00:1D:17', '00:1F:17', '00:50:B6',
    'D4:CF:F9', '10:27:BE', '55:93:EA',
  ];

  static const String _kBearerPrefKey = 'precheck_pure_bearer';

  @override
  void initState() {
    super.initState();
    if (widget.initialUrl != null && widget.initialUrl!.isNotEmpty) {
      _urlCtrl.text = widget.initialUrl!;
    }
    _loadSavedBearer();
    // Sauvegarde à chaque modification du bearer pour ne pas avoir à le
    // retaper entre deux lancements. Utile seulement en mode Pure.
    _tokenCtrl.addListener(_saveBearer);
  }

  Future<void> _loadSavedBearer() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_kBearerPrefKey) ?? '';
      if (saved.isNotEmpty && _tokenCtrl.text.isEmpty) {
        setState(() => _tokenCtrl.text = saved);
      }
    } catch (_) {}
  }

  Future<void> _saveBearer() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kBearerPrefKey, _tokenCtrl.text.trim());
    } catch (_) {}
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _tokenCtrl.removeListener(_saveBearer);
    _tokenCtrl.dispose();
    _startHexCtrl.dispose();
    _macCountCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _log(String msg, {Color? color}) {
    setState(() {
      _logs.add(_LogEntry(DateTime.now(), msg, color));
      // Buffer plus large car maintenant on log aussi les INVALID (1 ligne/MAC)
      if (_logs.length > 2000) _logs.removeAt(0);
    });
    // Scroll instantané (jumpTo au lieu d'animateTo) : plus lisible quand le
    // flux de logs est rapide — évite le "retard" de l'animation et le
    // jerk visuel style OvAin.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  List<String> _buildMacList(int count) {
    final macs = <String>[];
    final startHex = _startHexCtrl.text.trim().padRight(6, '0').substring(0, 6);
    final start = int.tryParse(startHex, radix: 16) ?? 0;
    if (_mode == 'seq') {
      for (int i = 0; i < count; i++) {
        final n = (start + i) & 0xFFFFFF;
        final hex = n.toRadixString(16).toUpperCase().padLeft(6, '0');
        macs.add('$_prefix:${hex.substring(0,2)}:${hex.substring(2,4)}:${hex.substring(4,6)}');
      }
    } else {
      final rnd = Random();
      for (int i = 0; i < count; i++) {
        final n = rnd.nextInt(0xFFFFFF);
        final hex = n.toRadixString(16).toUpperCase().padLeft(6, '0');
        macs.add('$_prefix:${hex.substring(0,2)}:${hex.substring(2,4)}:${hex.substring(4,6)}');
      }
    }
    // Si l'utilisateur veut tester MAJ + min (ex. Masterlocal), on double la
    // liste en intercalant : MAC_MAJ, mac_min, MAC_MAJ, mac_min… de sorte que
    // chaque MAC est testée immédiatement dans les deux casings.
    if (_testBothCasings) {
      final doubled = <String>[];
      for (final m in macs) {
        doubled.add(m);               // MAJ
        doubled.add(m.toLowerCase()); // min
      }
      return doubled;
    }
    return macs;
  }

  Future<void> _start() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('pc_url_required')),
        backgroundColor: Colors.redAccent,
      ));
      return;
    }
    final count = int.tryParse(_macCountCtrl.text.trim()) ?? 20;
    if (count <= 0 || count > 2000) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('pc_mac_count_range')),
        backgroundColor: Colors.redAccent,
      ));
      return;
    }

    setState(() {
      _running = true;
      _tested = 0; _hits = 0; _bans = 0; _consecBans = 0;
      _total = count * _passes;
      _startAt = DateTime.now();
      _foundHits.clear();
      _logs.clear();
      _uaRotationIdx = 0;
    });

    _log('=== ${_precheckMode.toUpperCase()} START === $count MACs × $_passes passes | $_threads threads | UAs: ${(_modeUas[_precheckMode] ?? const []).join(", ")}',
        color: Colors.cyanAccent);
    _log('Portail: $url | Préfix: $_prefix | Mode: ${_mode == 'seq' ? 'séquentiel' : 'aléatoire'}',
        color: Colors.white54);

    // Debug verbeux : démarre la session de log fichier (50 reqs max)
    if (_debugVerbose) {
      final path = await DebugLogger.start(portal: url, mode: 'precheck-${_precheckMode.toLowerCase()}');
      if (path != null) {
        _log('🐛 Debug ON — log écrit dans $path (50 premières req)', color: Colors.amberAccent);
      } else {
        _log('⚠ Debug : impossible d\'ouvrir le fichier log', color: Colors.orangeAccent);
      }
    }

    // Warning spécifique au mode Pure : avertir si le token est absent/présent
    if (_precheckMode == 'Pure') {
      final tok = _tokenCtrl.text.trim();
      if (tok.isEmpty) {
        _log('⚠ Mode Pure sans Bearer Token — fallback MAG classique. Colle le token pour un vrai scan Pure.',
            color: Colors.orangeAccent);
      } else {
        _log('🔑 Pure engine actif — Bearer: ${tok.length > 12 ? "${tok.substring(0, 8)}...${tok.substring(tok.length - 4)}" : tok}',
            color: Colors.amberAccent);
      }
    } else if (_tokenCtrl.text.trim().isNotEmpty) {
      _log('ℹ Token saisi mais ignoré (${_precheckMode} n\'utilise pas de Bearer)',
          color: Colors.white38);
    }

    // ── B) Ligne [INFO] portail/serveur ────────────────────────────────────
    // Lancée en parallèle (ne bloque pas le scan si l'analyse est lente).
    // Si le serveur est honeypot ou WAF, on log aussi un warning utile.
    _log('🔍 Analyse du portail en arrière-plan…', color: Colors.white38);
    unawaited(() async {
      try {
        final info = await ServerInfoService.analyze(url);
        final bits = <String>[];
        if (info.panelSoftware.isNotEmpty && info.panelSoftware != 'Unknown') {
          bits.add('🛡 ${info.panelSoftware}');
        }
        if (info.country.isNotEmpty) {
          final flag = _flagEmoji(info.countryCode);
          bits.add('$flag ${info.country}');
        }
        if (info.portalVersion.isNotEmpty) bits.add('v${info.portalVersion}');
        if (info.latencyMs > 0) bits.add('${info.latencyMs} ms');
        if (info.httpStatus > 0) bits.add('HTTP ${info.httpStatus}');
        if (info.detectedPortalPath.isNotEmpty) bits.add(info.detectedPortalPath);
        if (info.reachedViaProxy) bits.add('via proxy');
        if (bits.isNotEmpty) {
          _log('[INFO] ${bits.join(" · ")}', color: Colors.cyanAccent);
        }
        if (info.hasWaf) {
          _log('⚠ WAF détecté : ${info.wafType} — bans fréquents possibles',
              color: Colors.orangeAccent);
        }
        if (info.isHoneypot) {
          _log('⚠ HONEYPOT — ce portail renvoie des faux tokens pour tout MAC',
              color: Colors.redAccent);
        }
        if (info.isVpn || info.isHosting) {
          _log('ℹ Serveur hébergé en datacenter (${info.isp})',
              color: Colors.white38);
        }
      } catch (_) { /* silence : l'info est bonus, pas critique */ }
    }());

    for (int pass = 1; pass <= _passes && _running; pass++) {
      setState(() => _currentPass = pass);
      _log('[Pass $pass/$_passes] Génération de $count MACs', color: Colors.white54);
      final macs = _buildMacList(count);

      // Semaphore maison via queue
      final queue = List<String>.from(macs);
      final futures = <Future>[];
      for (int tid = 0; tid < _threads; tid++) {
        futures.add(_worker(url, queue));
      }
      await Future.wait(futures);
      if (!_running) break;
    }

    if (_running) {
      final dur = DateTime.now().difference(_startAt!);
      _log('=== FIN === Tested=$_tested Hits=$_hits Bans=$_bans | '
           'Durée: ${dur.inSeconds}s',
           color: _hits > 0 ? Colors.greenAccent : Colors.white70);
    } else {
      _log('=== STOPPÉ === Tested=$_tested Hits=$_hits', color: Colors.orange);
    }
    // Ferme la session debug si active
    if (_debugVerbose) {
      final path = await DebugLogger.stop();
      if (path != null) {
        _log('🐛 Debug sauvé dans $path', color: Colors.amberAccent);
      }
    }
    setState(() => _running = false);
  }

  Future<void> _worker(String url, List<String> queue) async {
    final uas = _modeUas[_precheckMode] ?? const ['MAG254'];
    final isPure = _precheckMode == 'Pure';
    final bearer = _tokenCtrl.text.trim();
    while (_running && queue.isNotEmpty) {
      final mac = queue.removeAt(0);
      final ua = uas[(_uaRotationIdx++) % uas.length];

      // Récupère un proxy depuis le pool partagé si l'utilisateur l'a activé
      // (et qu'il y en a). getProxy() tourne automatiquement et saute les
      // quarantaine/blacklist.
      Map<String, String>? proxy;
      String proxyLabel = '';
      if (_useProxyRotation) {
        proxy = ProxyManager.shared?.getProxy();
        if (proxy != null) proxyLabel = ' via ${proxy['http'] ?? ''}';
      }

      try {
        // Mode Pure OvAin-style : appel direct account_info + Bearer, pas de
        // handshake, pas de get_profile. Fallback au mode MAG classique si
        // le bearer est vide (l'utilisateur sera averti au démarrage).
        final Future<Map<String, dynamic>> future = (isPure && bearer.isNotEmpty)
            ? _scanner.pureCheckAccount(url, mac, bearer, proxy: proxy, timeoutSec: _timeout + 2)
            : _scanner.checkAccount(url, mac, 'mag', proxy,
                portalEndpoint: null, forcedUaName: ua);
        final res = await future
            .timeout(Duration(seconds: _timeout + 2), onTimeout: () =>
              {'valid': false, 'responseCode': 'T/O', 'reason': 'timeout'});

        setState(() => _tested++);

        if (res['valid'] == true) {
          setState(() { _hits++; _consecBans = 0; });
          _foundHits.add(res);
          if (proxy != null) ProxyManager.shared?.reportSuccess(proxy['http'] ?? '');
          // ── A) Ligne HIT enrichie : panel · country · counts · max_conn · plan
          final exp       = res['exp']?.toString() ?? '?';
          final live      = res['live_total']?.toString() ?? res['live']?.toString() ?? '0';
          final vod       = res['vod_total']?.toString() ?? '0';
          final series    = res['series_total']?.toString() ?? '0';
          final user      = res['user']?.toString() ?? '';
          final panel     = res['panel_name']?.toString() ?? '';
          final country   = res['country']?.toString() ?? '';
          final maxConn   = res['max_conn']?.toString() ?? '';
          final actConn   = res['active_conn']?.toString() ?? '';
          final planName  = res['plan_name']?.toString() ?? '';
          final isTrial   = res['is_trial']?.toString() ?? '';

          final parts = <String>['exp=$exp'];
          if (live != '0' || vod != '0' || series != '0') {
            parts.add('L$live/V$vod/S$series');
          }
          if (maxConn.isNotEmpty) {
            parts.add(actConn.isNotEmpty ? 'conn=$actConn/$maxConn' : 'max=$maxConn');
          }
          if (planName.isNotEmpty) parts.add(planName);
          if (isTrial == 'true' || isTrial == '1') parts.add('TRIAL');
          if (user.isNotEmpty) parts.add('user=$user');

          final tag = <String>[];
          if (panel.isNotEmpty) tag.add(panel);
          if (country.isNotEmpty) tag.add(country);
          final tagStr = tag.isNotEmpty ? ' {${tag.join(" · ")}}' : '';

          _log('[HIT] $mac [$ua]$proxyLabel$tagStr | ${parts.join(" · ")}',
              color: Colors.greenAccent);
        } else {
          final code = (res['responseCode'] ?? '').toString();
          if (code.startsWith('BAN') || code == 'WAF' || code.startsWith('403')) {
            setState(() { _bans++; _consecBans++; });
            // Sur rotation proxy, un BAN = ce proxy brûlé, pas notre IP → report
            // le proxy en erreur (quarantaine) et NE PAS compter dans _consecBans
            // puisqu'on va automatiquement en prendre un autre au prochain tour.
            if (proxy != null) {
              ProxyManager.shared?.reportFailure(proxy['http'] ?? '');
              setState(() => _consecBans = 0);
              _log('[BAN-PROXY] $mac [$ua]$proxyLabel ($code) — proxy en quarantaine, rotation', color: Colors.orange);
            } else {
              _log('[BAN] $mac [$ua] ($code)', color: Colors.orange);
              if (_consecBans >= _banBurstStopThreshold && _running) {
                _log('⚠ $_precheckMode : BAN IP $code — IP probablement bannie. Scan en pause — change de connexion (4G/VPN/proxy) ou active la rotation proxy, puis relance.',
                    color: Colors.redAccent);
                _stop();
              }
            }
          } else {
            _consecBans = 0;
            if (code.startsWith('FAKE')) {
              _log('[FAKE] $mac [$ua]$proxyLabel ($code)', color: Colors.yellow);
            } else if (code == 'T/O') {
              // Timeout : visible mais discret
              _log('[T/O ] $mac [$ua]$proxyLabel', color: Colors.white38);
            } else {
              // Tous les autres = INVALID/empty/no_token/…  → affichés en gris
              // comme OvAin, pour voir que le scan avance en live.
              final reason = (res['reason'] ?? code).toString();
              final short = reason.length > 30 ? reason.substring(0, 30) : reason;
              _log('[INVALID] $mac [$ua]$proxyLabel  $short', color: Colors.white54);
            }
          }
        }
      } catch (e) {
        _log('[ERR] $mac [$ua]$proxyLabel $e', color: Colors.redAccent);
      }
    }
  }

  /// Convertit "FR" → 🇫🇷, "PT" → 🇵🇹, etc. Retourne '' si code vide/invalide.
  String _flagEmoji(String code) {
    final c = code.trim().toUpperCase();
    if (c.length != 2) return '';
    const base = 0x1F1E6; // 'A' regional indicator
    try {
      final a = c.codeUnitAt(0) - 0x41 + base;
      final b = c.codeUnitAt(1) - 0x41 + base;
      return String.fromCharCode(a) + String.fromCharCode(b);
    } catch (_) { return ''; }
  }

  void _applyPrecheckMode(String mode) {
    setState(() {
      _precheckMode = mode;
      switch (mode) {
        case 'Pure':  _threads = 10; _timeout = 8; _retries = 2; break;
        case 'iPlay': _threads = 15; _timeout = 8; _retries = 2; break;
        case 'Ippon': _threads = 20; _timeout = 8; _retries = 3; break;
      }
      // Pré-remplit l'URL Portail avec un serveur de la famille (rotation à chaque reclic).
      final family = _modeToFamily[mode];
      if (family != null) {
        try {
          final server = kKnownServers.firstWhere(
              (s) => s.name.toLowerCase() == family.toLowerCase());
          if (server.urls.isNotEmpty) {
            final idx = (_modeServerIdx[mode] ?? 0) % server.urls.length;
            _urlCtrl.text = server.urls[idx];
            _modeServerIdx[mode] = idx + 1;
          }
        } catch (_) {
          // famille absente de kKnownServers — pas grave, URL inchangée
        }
      }
    });
  }

  Widget _modeButton(String mode, IconData icon, Color color) {
    final active = _precheckMode == mode;
    final uas = _modeUas[mode] ?? const <String>[];
    // Compte le nombre de serveurs dans la famille correspondante
    final family = _modeToFamily[mode];
    int serverCount = 0;
    if (family != null) {
      try {
        serverCount = kKnownServers
            .firstWhere((s) => s.name.toLowerCase() == family.toLowerCase())
            .urls.length;
      } catch (_) {}
    }
    return Expanded(
      child: Material(
        color: active ? color.withValues(alpha: 0.22) : const Color(0xFF14182A),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _running ? null : () => _applyPrecheckMode(mode),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: active ? color : Colors.white12,
                width: active ? 1.4 : 0.8,
              ),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 14, color: active ? color : Colors.white54),
                const SizedBox(width: 6),
                Text(mode,
                    style: TextStyle(
                      color: active ? color : Colors.white70,
                      fontSize: 12,
                      fontWeight: active ? FontWeight.bold : FontWeight.normal,
                    )),
              ]),
              const SizedBox(height: 3),
              Text(uas.join(' · '),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? color.withValues(alpha: 0.85) : Colors.white38,
                    fontSize: 9,
                    height: 1.1,
                  )),
              if (serverCount > 0) ...[
                const SizedBox(height: 2),
                Text('🔄 $serverCount serveurs',
                    style: TextStyle(
                      color: active ? color.withValues(alpha: 0.75) : Colors.white30,
                      fontSize: 9,
                    )),
              ],
            ]),
          ),
        ),
      ),
    );
  }

  // ── Dialogue rapide : scrape + check + charge dans ProxyManager.shared ─────
  Future<void> _openQuickProxyLoader() async {
    final pasteCtrl = TextEditingController();
    bool working = false;
    int progress = 0;
    int total = 0;
    int active = 0;
    String statusMsg = '';
    ProxyChecker? runningChecker;
    // Pré-check contre le portail cible : jette les proxies déjà bannis sur
    // CE portail avant de les mettre dans le pool (gros gain sur WAF).
    bool checkAgainstTarget = _urlCtrl.text.trim().isNotEmpty;

    // Protocoles cochés (HTTP par défaut — moins de bruit que tout cocher).
    // Multi-sélection possible : HTTP + SOCKS4 + SOCKS5.
    final Set<String> selectedProtos = {'http'};
    // Pays filtrés (vide = monde entier). Permet de ne récupérer que les
    // proxies FR/BE/CH… au lieu de tirer 58 000 adresses au hasard.
    final Set<String> selectedCountries = {}..addAll(ProxyScraper.selectedCountries);
    // Limite utilisateur (0 = tout). Contrôle la quantité finale téléchargée
    // avant le check — comme OvAin, pour cibler précisément 1000/2000/5000.
    final limitCtrl = TextEditingController(text: '2000');

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0D0D1E),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setM) {
        final pool = ProxyManager.shared;
        final have = pool?.proxyList.length ?? 0;
        final fastN = pool?.fastCount ?? 0;

        // Helper : check "vivant" classique ou check contre le portail cible
        Future<List<CheckedProxy>> runCheck(List<String> list) async {
          runningChecker = ProxyChecker();
          final target = _urlCtrl.text.trim();
          if (checkAgainstTarget && target.isNotEmpty) {
            return runningChecker!.checkAllAgainstTarget(
              list, target,
              concurrency: 40,
              onProgress: (d, t, a) => setM(() { progress = d; total = t; active = a; }),
            );
          }
          return runningChecker!.checkAll(
            list,
            concurrency: 80,
            onProgress: (d, t, a) => setM(() { progress = d; total = t; active = a; }),
          );
        }

        Future<void> downloadCheck() async {
          if (selectedProtos.isEmpty) {
            setM(() { statusMsg = 'Coche au moins un protocole (HTTP, SOCKS4, SOCKS5)'; });
            return;
          }
          setM(() { working = true; statusMsg = 'Scraping sources…'; progress = 0; total = 0; });
          try {
            // Applique le filtre pays côté ProxyScraper (statique partagée)
            ProxyScraper.selectedCountries = selectedCountries.toList();
            final maxN = int.tryParse(limitCtrl.text.trim()) ?? 0;
            final list = await ProxyScraper.scrapeByTypes(selectedProtos.toList(), maxProxies: maxN);
            if (list.isEmpty) {
              setM(() { working = false; statusMsg = t('pc_no_proxy_found'); });
              return;
            }
            final suffix = checkAgainstTarget ? ' (contre le portail)' : '';
            setM(() { statusMsg = 'Check de ${list.length} proxies$suffix…'; total = list.length; });
            final checked = await runCheck(list);
            final pm = ProxyManager.shared ?? ProxyManager();
            pm.loadChecked(checked, totalChecked: list.length);
            ProxyManager.shared = pm;
            setM(() {
              working = false;
              statusMsg = '✅ ${checked.length} proxies vivants sur ${list.length}';
            });
          } catch (e) {
            setM(() { working = false; statusMsg = '${t('error_prefix')}$e'; });
          }
        }

        Future<void> loadFromPaste() async {
          final lines = pasteCtrl.text
              .split('\n')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList();
          if (lines.isEmpty) return;
          final suffix = checkAgainstTarget ? ' (contre le portail)' : '';
          setM(() { working = true; statusMsg = 'Check de ${lines.length} proxies$suffix…'; total = lines.length; });
          try {
            final checked = await runCheck(lines);
            final pm = ProxyManager.shared ?? ProxyManager();
            pm.loadChecked(checked, totalChecked: lines.length);
            ProxyManager.shared = pm;
            setM(() {
              working = false;
              statusMsg = '✅ ${checked.length} vivants sur ${lines.length}';
            });
          } catch (e) {
            setM(() { working = false; statusMsg = '${t('error_prefix')}$e'; });
          }
        }

        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.cloud_download, color: Colors.cyanAccent, size: 18),
                const SizedBox(width: 8),
                Text(t('pc_load_proxy_pool'),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.close, color: Colors.white54, size: 18),
                  onPressed: working ? null : () => Navigator.pop(ctx),
                ),
              ]),
              const SizedBox(height: 4),
              Text(t('pc_pool_current').replaceAll('%1\$s', '$have').replaceAll('%2\$s', '$fastN'),
                  style: const TextStyle(color: Colors.white54, fontSize: 11)),
              const SizedBox(height: 10),

              // ── Toggle pre-check contre le portail cible ──────────────────
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF14182A),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: checkAgainstTarget ? Colors.amberAccent : Colors.white12,
                    width: checkAgainstTarget ? 1.2 : 0.6,
                  ),
                ),
                child: Row(children: [
                  Icon(Icons.gps_fixed,
                      size: 15, color: checkAgainstTarget ? Colors.amberAccent : Colors.white54),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(t('pc_precheck_target'),
                        style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  ),
                  Switch(
                    value: checkAgainstTarget,
                    activeColor: Colors.amberAccent,
                    onChanged: (working || _urlCtrl.text.trim().isEmpty)
                        ? null
                        : (v) => setM(() => checkAgainstTarget = v),
                  ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 8, top: 2, bottom: 10),
                child: Text(
                  _urlCtrl.text.trim().isEmpty
                    ? 'Renseigne d\'abord l\'URL portail pour activer'
                    : (checkAgainstTarget
                        ? 'Garde seulement les proxies qui passent ${_urlCtrl.text.trim()} (lent mais pool final très pur)'
                        : 'Check uniquement "vivant" (rapide, mais certains proxies seront WAF-banned au scan)'),
                  style: const TextStyle(color: Colors.white38, fontSize: 10),
                ),
              ),

              // ── Sélecteurs Protocoles & Pays ──────────────────────────────
              Text(t('pc_protocols'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 4, children: [
                for (final p in const ['http', 'socks4', 'socks5'])
                  FilterChip(
                    label: Text(p.toUpperCase(), style: const TextStyle(fontSize: 11)),
                    selected: selectedProtos.contains(p),
                    onSelected: working ? null : (v) => setM(() {
                      v ? selectedProtos.add(p) : selectedProtos.remove(p);
                    }),
                    selectedColor: Colors.cyanAccent.withValues(alpha: 0.3),
                    checkmarkColor: Colors.cyanAccent,
                    backgroundColor: const Color(0xFF14182A),
                    labelStyle: TextStyle(
                      color: selectedProtos.contains(p) ? Colors.cyanAccent : Colors.white70,
                    ),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                Text(t('pc_target_countries'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
                const Spacer(),
                Text(selectedCountries.isEmpty
                    ? 'Monde entier (${ProxyScraper.countryMeta.length - 1} pays)'
                    : '${selectedCountries.length} sélectionné(s)',
                    style: const TextStyle(color: Colors.white38, fontSize: 10)),
              ]),
              const SizedBox(height: 4),
              Container(
                constraints: const BoxConstraints(maxHeight: 110),
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: const Color(0xFF14182A),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white12),
                ),
                child: SingleChildScrollView(
                  child: Wrap(spacing: 4, runSpacing: 4, children: [
                    for (final entry in ProxyScraper.countryMeta.entries)
                      if (entry.key != 'ALL')
                        FilterChip(
                          label: Text('${entry.value[0]} ${entry.key}',
                              style: const TextStyle(fontSize: 10)),
                          tooltip: entry.value[1],
                          selected: selectedCountries.contains(entry.key),
                          onSelected: working ? null : (v) => setM(() {
                            v ? selectedCountries.add(entry.key) : selectedCountries.remove(entry.key);
                          }),
                          selectedColor: Colors.greenAccent.withValues(alpha: 0.3),
                          checkmarkColor: Colors.greenAccent,
                          backgroundColor: const Color(0xFF1F2340),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                  ]),
                ),
              ),
              if (selectedCountries.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: TextButton(
                    onPressed: working ? null : () => setM(() => selectedCountries.clear()),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero, minimumSize: const Size(0, 24),
                    ),
                    child: Text(t('pc_reset_world'),
                        style: const TextStyle(color: Colors.white54, fontSize: 10)),
                  ),
                ),
              const SizedBox(height: 10),
              // ── Limite de quantité (0 = illimité) ─────────────────────────
              Row(children: [
                const Icon(Icons.filter_list, size: 14, color: Colors.white54),
                const SizedBox(width: 6),
                Text(t('dl_limit'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
                const Spacer(),
                SizedBox(
                  width: 110,
                  child: TextField(
                    controller: limitCtrl,
                    enabled: !working,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 12, color: Colors.white, fontFamily: 'monospace'),
                    decoration: const InputDecoration(
                      hintText: '2000',
                      hintStyle: TextStyle(color: Colors.white30, fontSize: 11),
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      border: OutlineInputBorder(),
                      suffixText: 'max',
                      suffixStyle: TextStyle(color: Colors.white38, fontSize: 10),
                    ),
                  ),
                ),
              ]),
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 6),
                child: Wrap(spacing: 6, children: [
                  for (final n in const [500, 1000, 2000, 5000, 10000, 0])
                    ActionChip(
                      label: Text(n == 0 ? '∞' : '$n',
                          style: const TextStyle(fontSize: 10, color: Colors.cyanAccent)),
                      onPressed: working ? null : () => setM(() => limitCtrl.text = '$n'),
                      backgroundColor: const Color(0xFF14182A),
                      side: const BorderSide(color: Colors.white12),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                ]),
              ),

              // Télécharger auto
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: working ? null : downloadCheck,
                  icon: const Icon(Icons.download, size: 16),
                  label: Text(t('pc_dl_check_auto')),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.cyan.shade700,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // Coller
              const Text('…ou coller ta liste (1 par ligne) :',
                  style: TextStyle(color: Colors.white54, fontSize: 11)),
              const SizedBox(height: 4),
              TextField(
                controller: pasteCtrl,
                enabled: !working,
                maxLines: 4,
                style: const TextStyle(fontSize: 11, fontFamily: 'monospace', color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'http://1.2.3.4:8080\nsocks5://5.6.7.8:1080',
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 10),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.05),
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: working ? null : loadFromPaste,
                  icon: const Icon(Icons.playlist_add_check, size: 16),
                  label: Text(t('pc_check_load')),
                ),
              ),

              if (working || statusMsg.isNotEmpty) ...[
                const SizedBox(height: 14),
                if (total > 0) LinearProgressIndicator(
                  value: total > 0 ? progress / total : null,
                  backgroundColor: Colors.white12,
                  color: Colors.cyanAccent,
                  minHeight: 4,
                ),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(child: Text(statusMsg,
                      style: TextStyle(color: working ? Colors.white70 : Colors.greenAccent, fontSize: 11))),
                  if (working && total > 0) Text('$progress/$total · $active actifs',
                      style: const TextStyle(color: Colors.cyanAccent, fontSize: 10)),
                ]),
                if (working) Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    TextButton(
                      onPressed: () {
                        runningChecker?.cancel();
                        setM(() { working = false; statusMsg = '⏹ Annulé'; });
                      },
                      child: Text(t('cancel')),
                    ),
                  ]),
                ),
              ],
              const SizedBox(height: 10),
            ]),
          ),
        );
      }),
    );
    // Rebuild le panneau pour actualiser le compteur « (N dispo) »
    if (mounted) setState(() {});
  }

  void _stop() {
    setState(() => _running = false);
    _log('⏹ Arrêt demandé…', color: Colors.orangeAccent);
  }

  void _pickKnownServer() {
    final searchCtrl = TextEditingController();
    List<KnownServer> filtered = List.from(kKnownServers);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0D0D1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setModal) {
        return SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.75,
          child: Column(children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Row(children: [
                const Icon(Icons.storage, color: Colors.cyanAccent, size: 16),
                const SizedBox(width: 8),
                Text(t('pc_known_servers_count').replaceAll('%n', '${kKnownServers.length}'),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
                const Spacer(),
                IconButton(icon: const Icon(Icons.close, color: Colors.white38, size: 18),
                    onPressed: () => Navigator.pop(ctx), padding: EdgeInsets.zero),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextField(
                controller: searchCtrl,
                autofocus: true,
                style: const TextStyle(fontSize: 13, color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'Rechercher…',
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
                  prefixIcon: const Icon(Icons.search, color: Colors.white38, size: 16),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.06),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onChanged: (q) => setModal(() {
                  final lq = q.toLowerCase();
                  filtered = kKnownServers.where((s) =>
                    s.name.toLowerCase().contains(lq) ||
                    s.urls.any((u) => u.toLowerCase().contains(lq))
                  ).toList();
                }),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                itemCount: filtered.length,
                itemBuilder: (_, i) {
                  final srv = filtered[i];
                  if (srv.urls.length == 1) {
                    return ListTile(
                      dense: true,
                      title: Text(srv.name, style: const TextStyle(color: Colors.white, fontSize: 13)),
                      subtitle: Text(srv.urls.first,
                          style: const TextStyle(color: Color(0xFF5BC4F5), fontSize: 10, fontFamily: 'monospace'),
                          overflow: TextOverflow.ellipsis),
                      trailing: const Icon(Icons.chevron_right, color: Colors.white38, size: 16),
                      onTap: () {
                        setState(() => _urlCtrl.text = srv.urls.first);
                        Navigator.pop(ctx);
                      },
                    );
                  }
                  return ExpansionTile(
                    dense: true,
                    tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                    title: Text(srv.name, style: const TextStyle(color: Colors.white, fontSize: 13)),
                    trailing: Text('${srv.urls.length} URLs',
                        style: const TextStyle(color: Colors.cyanAccent, fontSize: 11)),
                    iconColor: Colors.cyanAccent,
                    collapsedIconColor: Colors.white38,
                    children: srv.urls.map((url) => ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 32),
                      title: Text(url,
                          style: const TextStyle(color: Color(0xFF5BC4F5), fontSize: 11, fontFamily: 'monospace'),
                          overflow: TextOverflow.ellipsis),
                      onTap: () {
                        setState(() => _urlCtrl.text = url);
                        Navigator.pop(ctx);
                      },
                    )).toList(),
                  );
                },
              ),
            ),
          ]),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cpm = _startAt != null && _tested > 0
        ? (_tested * 60 / DateTime.now().difference(_startAt!).inSeconds.clamp(1, 999999)).round()
        : 0;
    final progress = _total > 0 ? _tested / _total : 0.0;

    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          const Icon(Icons.bolt, color: Colors.amberAccent, size: 18),
          const SizedBox(width: 6),
          Text(t('pc_quick')),
          const Spacer(),
          if (_running) const Padding(
            padding: EdgeInsets.only(right: 8),
            child: SizedBox(width: 14, height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.amberAccent)),
          ),
        ]),
        actions: [
          IconButton(
            icon: const Icon(Icons.cloud_download, color: Colors.cyanAccent, size: 20),
            tooltip: t('pc_load_proxy_pool'),
            onPressed: _running ? null : _openQuickProxyLoader,
          ),
        ],
      ),
      body: LayoutBuilder(builder: (ctx, c) {
        final wide = c.maxWidth > 700;
        final cfg = _buildConfigPanel();
        final console = _buildConsole(cpm, progress);
        return wide
          ? Row(children: [
              Expanded(flex: 3, child: cfg),
              const VerticalDivider(width: 1, color: Colors.white12),
              Expanded(flex: 4, child: console),
            ])
          : Column(children: [
              SizedBox(height: c.maxHeight * 0.55, child: cfg),
              const Divider(height: 1, color: Colors.white12),
              Expanded(child: console),
            ]);
      }),
    );
  }

  Widget _buildConfigPanel() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Header COCKPIT (v6.9.40)
        CockpitHeader(title: t('pc_quick'), accent: const Color(0xFF7DFFB2)),
        // ── Sélecteur de mode Pure / iPlay / Ippon ──────────────────────────
        Row(children: [
          _modeButton('Pure',  Icons.circle_outlined, Colors.blueAccent),
          const SizedBox(width: 6),
          _modeButton('iPlay', Icons.play_arrow,      Colors.cyanAccent),
          const SizedBox(width: 6),
          _modeButton('Ippon', Icons.sports_martial_arts, Colors.orangeAccent),
        ]),
        const SizedBox(height: 8),
        // ── Toggle rotation proxy ────────────────────────────────────────────
        Builder(builder: (_) {
          final pm = ProxyManager.shared;
          final poolSize = pm?.proxyList.length ?? 0;
          final poolEnabled = pm?.enabled == true && poolSize > 0;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF14182A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _useProxyRotation ? Colors.greenAccent : Colors.white12,
                width: _useProxyRotation ? 1.2 : 0.6,
              ),
            ),
            child: Row(children: [
              Icon(Icons.swap_horiz,
                  size: 16, color: _useProxyRotation ? Colors.greenAccent : Colors.white54),
              const SizedBox(width: 6),
              Text(t('pc_proxy_rotation'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
              const SizedBox(width: 6),
              Text(poolEnabled ? '($poolSize dispo)' : '(pool vide)',
                  style: TextStyle(
                      color: poolEnabled ? Colors.cyanAccent : Colors.orangeAccent,
                      fontSize: 10)),
              const Spacer(),
              // Raccourci « Charger » : ouvre le dialogue rapide sans quitter Precheck
              TextButton.icon(
                onPressed: _running ? null : _openQuickProxyLoader,
                icon: const Icon(Icons.cloud_download, size: 14),
                label: Text(poolEnabled ? 'Recharger' : 'Charger',
                    style: const TextStyle(fontSize: 11)),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.cyanAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 30),
                ),
              ),
              Switch(
                value: _useProxyRotation,
                activeColor: Colors.greenAccent,
                onChanged: (!_running && poolEnabled)
                    ? (v) => setState(() => _useProxyRotation = v)
                    : null,
              ),
            ]),
          );
        }),
        const SizedBox(height: 6),
        // ── Toggle MAJ+MIN ────────────────────────────────────────────────────
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xFF14182A),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _testBothCasings ? Colors.amberAccent : Colors.white12,
              width: _testBothCasings ? 1.2 : 0.6,
            ),
          ),
          child: Row(children: [
            Icon(Icons.text_fields,
                size: 16, color: _testBothCasings ? Colors.amberAccent : Colors.white54),
            const SizedBox(width: 6),
            Text(t('pc_test_update_min'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(width: 6),
            const Text('(Masterlocal, Portal MAC…)',
                style: TextStyle(color: Colors.white38, fontSize: 10)),
            const Spacer(),
            const Text('×2',
                style: TextStyle(color: Colors.amberAccent, fontSize: 10, fontWeight: FontWeight.bold)),
            Switch(
              value: _testBothCasings,
              activeColor: Colors.amberAccent,
              onChanged: _running ? null : (v) => setState(() => _testBothCasings = v),
            ),
          ]),
        ),
        const SizedBox(height: 6),
        // ── Toggle Debug verbeux ─────────────────────────────────────────────
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xFF14182A),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _debugVerbose ? Colors.purpleAccent : Colors.white12,
              width: _debugVerbose ? 1.2 : 0.6,
            ),
          ),
          child: Row(children: [
            Icon(Icons.bug_report,
                size: 16, color: _debugVerbose ? Colors.purpleAccent : Colors.white54),
            const SizedBox(width: 6),
            Text(t('pc_debug_verbose'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(width: 6),
            const Text('(log 50 req : headers, token, cookies, body)',
                style: TextStyle(color: Colors.white38, fontSize: 10)),
            const Spacer(),
            Switch(
              value: _debugVerbose,
              activeColor: Colors.purpleAccent,
              onChanged: _running ? null : (v) => setState(() => _debugVerbose = v),
            ),
          ]),
        ),
        const SizedBox(height: 10),
        Text(t('pc_portal_url'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
        const SizedBox(height: 4),
        TextField(
          controller: _urlCtrl,
          enabled: !_running,
          style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
          decoration: InputDecoration(
            hintText: 'http://portail.exemple.com',
            isDense: true,
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              icon: const Icon(Icons.storage_outlined, color: Colors.cyanAccent, size: 18),
              tooltip: '${t('src_known_servers')} (${kKnownServers.length})',
              onPressed: _running ? null : _pickKnownServer,
            ),
          ),
        ),
        const SizedBox(height: 10),
        // ── Champ Bearer Token — OBLIGATOIRE en mode Pure (OvAin-style) ────
        Builder(builder: (_) {
          final isPure = _precheckMode == 'Pure';
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.key, size: 13, color: isPure ? Colors.amberAccent : Colors.white54),
              const SizedBox(width: 4),
              Text(
                isPure ? 'Bearer Token (OBLIGATOIRE en mode Pure)' : 'Token / Bearer (ignoré hors Pure)',
                style: TextStyle(color: isPure ? Colors.amberAccent : Colors.white54, fontSize: 11),
              ),
            ]),
            const SizedBox(height: 4),
            TextField(
              controller: _tokenCtrl,
              enabled: !_running,
              style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
              decoration: InputDecoration(
                hintText: isPure
                    ? 'Colle le bearer token du reseller (ex. 6E43F3E5CC...)'
                    : 'iPlay et Ippon n\'utilisent pas de token',
                hintStyle: const TextStyle(color: Colors.white30, fontSize: 10),
                isDense: true,
                border: const OutlineInputBorder(),
                focusedBorder: isPure
                    ? const OutlineInputBorder(borderSide: BorderSide(color: Colors.amberAccent, width: 1.4))
                    : null,
              ),
            ),
          ]);
        }),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _numField('Timeout (s)', _timeout.toString(), (v) {
            final n = int.tryParse(v); if (n != null && n > 0) _timeout = n;
          })),
          const SizedBox(width: 8),
          Expanded(child: _numField('Threads', _threads.toString(), (v) {
            final n = int.tryParse(v); if (n != null && n > 0 && n <= 50) _threads = n;
          })),
          const SizedBox(width: 8),
          Expanded(child: _numField('Retries', _retries.toString(), (v) {
            final n = int.tryParse(v); if (n != null && n >= 0) _retries = n;
          })),
          const SizedBox(width: 8),
          Expanded(child: _numField('Passes', _passes.toString(), (v) {
            final n = int.tryParse(v); if (n != null && n > 0 && n <= 20) _passes = n;
          })),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('pc_prefix'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
            const SizedBox(height: 4),
            DropdownButtonFormField<String>(
              initialValue: _prefix,
              isDense: true,
              decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
              items: _prefixes.map((p) => DropdownMenuItem(value: p, child: Text(p, style: const TextStyle(fontSize: 11)))).toList(),
              onChanged: _running ? null : (v) => setState(() => _prefix = v ?? _prefix),
            ),
          ])),
          const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('pc_mode'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
            const SizedBox(height: 4),
            DropdownButtonFormField<String>(
              initialValue: _mode,
              isDense: true,
              decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
              items: [
                DropdownMenuItem(value: 'seq', child: Text(t('pc_sequential'), style: const TextStyle(fontSize: 11))),
                DropdownMenuItem(value: 'rnd', child: Text(t('pc_random'), style: const TextStyle(fontSize: 11))),
              ],
              onChanged: _running ? null : (v) => setState(() => _mode = v ?? _mode),
            ),
          ])),
          const SizedBox(width: 8),
          Expanded(child: _numField('MACs/pass', _macCountCtrl.text, (v) {
            _macCountCtrl.text = v;
          })),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('pc_hex_start'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
            const SizedBox(height: 4),
            TextField(
              controller: _startHexCtrl,
              enabled: !_running && _mode == 'seq',
              style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
              decoration: const InputDecoration(
                hintText: '000000',
                isDense: true, border: OutlineInputBorder(),
              ),
            ),
          ])),
        ]),
        const SizedBox(height: 16),
        SizedBox(width: double.infinity, child: _running
          ? ElevatedButton.icon(
              onPressed: _stop,
              icon: const Icon(Icons.stop),
              label: Text(t('stop_btn')),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white, padding: const EdgeInsets.all(14)),
            )
          : ElevatedButton.icon(
              onPressed: _start,
              icon: const Icon(Icons.play_arrow),
              label: Text(t('start_btn')),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent, foregroundColor: Colors.white, padding: const EdgeInsets.all(14)),
            )),
      ]),
    );
  }

  Widget _numField(String label, String initial, void Function(String) onChanged) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11)),
      const SizedBox(height: 4),
      TextFormField(
        enabled: !_running,
        initialValue: initial,
        keyboardType: TextInputType.number,
        style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
        decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
        onChanged: onChanged,
      ),
    ]);
  }

  Widget _buildConsole(int cpm, double progress) {
    return Column(children: [
      // Stats bar
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        color: const Color(0xFF0A1520),
        child: Row(children: [
          _statChip('✓ Hits', _hits.toString(), Colors.greenAccent),
          const SizedBox(width: 8),
          _statChip('⚡ Test', _tested.toString(), Colors.cyanAccent),
          const SizedBox(width: 8),
          _statChip('CPM', cpm.toString(), Colors.purpleAccent),
          const SizedBox(width: 8),
          _statChip('Bans', _bans.toString(), Colors.orange),
          const Spacer(),
          if (_running) Text(t('pc_pass').replaceAll('%1\$s', '$_currentPass').replaceAll('%2\$s', '$_passes'),
              style: const TextStyle(color: Colors.white54, fontSize: 11)),
          const SizedBox(width: 8),
          Text('$_tested/$_total',
              style: const TextStyle(color: Colors.white54, fontSize: 11, fontFamily: 'monospace')),
        ]),
      ),
      LinearProgressIndicator(value: progress, minHeight: 2, backgroundColor: Colors.transparent, color: Colors.cyan),
      // Console
      Expanded(child: Container(
        color: Colors.black,
        padding: const EdgeInsets.all(8),
        child: ListView.builder(
          controller: _scroll,
          itemCount: _logs.length,
          itemBuilder: (_, i) {
            final e = _logs[i];
            final hh = e.time.hour.toString().padLeft(2, '0');
            final mm = e.time.minute.toString().padLeft(2, '0');
            final ss = e.time.second.toString().padLeft(2, '0');
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Text('[$hh:$mm:$ss] ${e.msg}',
                  style: TextStyle(color: e.color ?? Colors.white70, fontSize: 10, fontFamily: 'monospace')),
            );
          },
        ),
      )),
      // Footer : copier les hits
      if (_foundHits.isNotEmpty) Container(
        padding: const EdgeInsets.all(6),
        color: const Color(0xFF0A1520),
        child: Text('${_foundHits.length} hit(s) trouvé(s) — voir Dashboard pour exporter',
            style: const TextStyle(color: Colors.greenAccent, fontSize: 10)),
      ),
    ]);
  }

  Widget _statChip(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text('$label ', style: TextStyle(color: color.withValues(alpha: 0.7), fontSize: 10)),
        Text(value, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold)),
      ]),
    );
  }
}

class _LogEntry {
  final DateTime time;
  final String msg;
  final Color? color;
  _LogEntry(this.time, this.msg, this.color);
}
