import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'server_type_screen.dart';
import 'urlscan_screen.dart';
import 'server_test_screen.dart';
import 'proxy_screen.dart';
import 'monkey_host_screen.dart';
import '../widgets/info_row.dart';
import '../services/translations.dart';
import '../services/server_info_service.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/scanner_service.dart';
import '../services/network_status_service.dart';
import 'settings_screen.dart';
import '../data/known_servers.dart';

// ── Modèle favori ─────────────────────────────────────────────────────────────
class FavoriteServer {
  final String id;
  String name;
  String url;
  String type; // 'stalker' | 'xtream' | 'auto'
  bool hasVpn;
  bool hasProxy;
  bool has4g5g;
  String countryCode; // 'FR', 'DE', etc.
  DateTime? lastTestAt;
  bool? lastTestOk;    // null = jamais testé

  FavoriteServer({
    required this.id,
    required this.name,
    required this.url,
    this.type = 'auto',
    this.hasVpn = false,
    this.hasProxy = false,
    this.has4g5g = false,
    this.countryCode = '',
    this.lastTestAt,
    this.lastTestOk,
  });

  Map<String, dynamic> toJson() => {
    'id': id, 'name': name, 'url': url, 'type': type,
    'hasVpn': hasVpn, 'hasProxy': hasProxy, 'has4g5g': has4g5g,
    'countryCode': countryCode,
    'lastTestAt': lastTestAt?.toIso8601String(),
    'lastTestOk': lastTestOk,
  };

  factory FavoriteServer.fromJson(Map<String, dynamic> j) => FavoriteServer(
    id: j['id']?.toString() ?? DateTime.now().millisecondsSinceEpoch.toString(),
    name: j['name']?.toString() ?? '',
    url: j['url']?.toString() ?? '',
    type: j['type']?.toString() ?? 'auto',
    hasVpn: j['hasVpn'] == true,
    hasProxy: j['hasProxy'] == true,
    has4g5g: j['has4g5g'] == true,
    countryCode: j['countryCode']?.toString() ?? '',
    lastTestAt: j['lastTestAt'] != null ? DateTime.tryParse(j['lastTestAt'].toString()) : null,
    lastTestOk: j['lastTestOk'] as bool?,
  );
}

class SourceScreen extends StatefulWidget {
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;

  /// Type de serveur pré-sélectionné quand on arrive ici depuis une tuile
  /// orientée du menu d'accueil : « Scanner MAC » → 'stalker', « Scan
  /// login:pass » → 'xtream' (v6.9.23 — supprime le doublon où les deux
  /// tuiles menaient exactement au même écran).
  final String? initialType;

  const SourceScreen({
    super.key,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    this.initialType,
  });

  @override
  State<SourceScreen> createState() => _SourceScreenState();
}

class _SourceScreenState extends State<SourceScreen> with SingleTickerProviderStateMixin {
  String t(String key) => Translations.t(widget.language, key);

  late final AnimationController _radarAnim = AnimationController(
    vsync: this, duration: const Duration(seconds: 4),
  )..repeat();

  final _serverCtrl = TextEditingController();
  final _nameCtrl   = TextEditingController(text: 'Papy Gogo');
  final _userCtrl   = TextEditingController();
  final _passCtrl   = TextEditingController();
  final _serverFocus = FocusNode();
  final _nameFocus   = FocusNode();
  final _userFocus   = FocusNode();
  final _passFocus   = FocusNode();

  bool _passObscure = true;
  bool _isAnalyzing = false;
  int _analysisGeneration = 0; // incrémenté pour annuler l'analyse en cours
  ServerInfo? _serverInfo;

  // ── Proxy d'analyse ────────────────────────────────────────
  // 'direct' | 'pool' | 'custom'
  String _analysisProxyMode = 'direct';
  String _analysisCustomProxy = '';
  final _scanner = ScannerService();

  // ── Favoris ───────────────────────────────────────────────
  List<FavoriteServer> _favorites = [];
  bool _favExpanded = true;

  // ── Badge VPN / réseau sur l'AppBar ──────────────────────
  NetworkStatus? _netStatus;
  Timer? _netStatusTimer;

  @override
  void initState() {
    super.initState();
    _loadFavorites();
    _applyPersistedSettings();
    _refreshNetStatus();
    _netStatusTimer = Timer.periodic(const Duration(minutes: 2), (_) => _refreshNetStatus());
  }

  Future<void> _refreshNetStatus() async {
    final s = await NetworkStatusService.fetch();
    if (!mounted || s == null) return;
    setState(() => _netStatus = s);
  }

  /// Badge compact VPN/PROXY/HOSTING/DIRECT avec drapeau. Au tap, ouvre un
  /// dialog avec les détails (IP, ISP, pays, ville, ASN) + bouton refresh.
  Widget _buildNetBadge(NetworkStatus s) {
    final (Color color, IconData icon, String label) = s.isVpn
        ? (Colors.cyanAccent, Icons.vpn_lock, 'VPN')
        : s.isProxy
            ? (Colors.orangeAccent, Icons.swap_horiz, 'PROXY')
            : s.isHosting
                ? (Colors.amberAccent, Icons.cloud, 'HOSTING')
                : (Colors.white54, Icons.public, 'DIRECT');
    return InkWell(
      onTap: () => _showNetDialog(s),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.15),
          border: Border.all(color: color.withValues(alpha: 0.6), width: 0.8),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(s.flag, style: const TextStyle(fontSize: 13)),
          const SizedBox(width: 5),
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Text(label,
              style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.4)),
        ]),
      ),
    );
  }

  void _showNetDialog(NetworkStatus s) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF14182A),
        title: Row(children: [
          Text(s.flag, style: const TextStyle(fontSize: 22)),
          const SizedBox(width: 8),
          Expanded(child: Text('${s.country} · ${s.countryCode}',
              style: const TextStyle(color: Colors.white, fontSize: 16))),
        ]),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          _detailRow('IP publique', s.ip, Colors.cyanAccent),
          _detailRow('Ville', s.city, Colors.white70),
          _detailRow('ISP', s.isp, Colors.white),
          _detailRow('ASN', s.asn, Colors.white54),
          const SizedBox(height: 8),
          Row(children: [
            _flagChip(s.isVpn, 'VPN', Colors.cyanAccent, Icons.vpn_lock),
            const SizedBox(width: 6),
            _flagChip(s.isProxy, 'PROXY', Colors.orangeAccent, Icons.swap_horiz),
            const SizedBox(width: 6),
            _flagChip(s.isHosting, 'HOSTING', Colors.amberAccent, Icons.cloud),
          ]),
          const SizedBox(height: 8),
          Text(
            s.isVpn
                ? '🔒 VPN détecté — bon pour contourner les blocages géo, mais\ncertains portails IPTV rejettent les IPs VPN connues.'
                : s.isHosting
                    ? '☁ IP de datacenter — très probablement bloquée par les portails\nprotégés par Cloudflare / anti-bot.'
                    : s.isProxy
                        ? '🔄 Proxy détecté par ip-api — comportement variable selon le portail.'
                        : '🌐 Connexion directe résidentielle — meilleure chance de passer\nles portails. Pas besoin de VPN pour cette IP.',
            style: const TextStyle(color: Colors.white70, fontSize: 11, height: 1.4),
          ),
        ]),
        actions: [
          TextButton.icon(
            onPressed: () async {
              Navigator.pop(ctx);
              NetworkStatusService.clearCache();
              setState(() => _netStatus = null);
              await _refreshNetStatus();
            },
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('Rafraîchir'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value, Color color) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(children: [
      SizedBox(width: 90, child: Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11))),
      Expanded(child: Text(value.isEmpty ? '—' : value,
          style: TextStyle(color: color, fontSize: 12, fontFamily: 'monospace'))),
    ]),
  );

  Widget _flagChip(bool active, String label, Color color, IconData icon) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: active ? color.withValues(alpha: 0.2) : Colors.white10,
      border: Border.all(color: active ? color : Colors.white24, width: 0.8),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 10, color: active ? color : Colors.white38),
      const SizedBox(width: 3),
      Text(label, style: TextStyle(color: active ? color : Colors.white38, fontSize: 9, fontWeight: FontWeight.bold)),
    ]),
  );

  Future<void> _applyPersistedSettings() async {
    final s = await ShammaSettings.load();
    if (!mounted) return;
    final savedName = s[ShammaSettings.kName] as String;
    if (savedName.isNotEmpty) {
      setState(() => _nameCtrl.text = savedName);
    }
    ShammaSettings.apply(s);
    final sp = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _analysisProxyMode = sp.getString('analysis_proxy_mode') ?? 'direct';
      _analysisCustomProxy = sp.getString('analysis_proxy_custom') ?? '';
    });
  }

  Future<void> _saveAnalysisProxyChoice() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString('analysis_proxy_mode', _analysisProxyMode);
    await sp.setString('analysis_proxy_custom', _analysisCustomProxy);
  }

  Widget _buildAnalysisProxyChip() {
    final (IconData icon, Color color, String label) = switch (_analysisProxyMode) {
      'pool'   => (Icons.swap_horiz, Colors.lightBlueAccent, 'Pool'),
      'custom' => (Icons.vpn_lock, Colors.amberAccent,
                    _analysisCustomProxy.isEmpty ? 'Custom (vide)' : _analysisCustomProxy),
      _        => (Icons.bolt, Colors.greenAccent, 'Direct'),
    };
    final poolSize = ProxyManager.shared?.enabled == true
        ? ' • ${ProxyManager.shared!.total}'
        : '';
    return InkWell(
      onTap: _showAnalysisProxyPicker,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(children: [
          Icon(icon, color: color, size: 16),
          const SizedBox(width: 8),
          Text('Analyse : ',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12)),
          Flexible(
            child: Text(
              '$label${_analysisProxyMode == 'pool' ? poolSize : ''}',
              style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const Spacer(),
          Icon(Icons.edit, color: Colors.white.withValues(alpha: 0.4), size: 14),
        ]),
      ),
    );
  }

  void _showAnalysisProxyPicker() {
    final customCtrl = TextEditingController(text: _analysisCustomProxy);
    String mode = _analysisProxyMode;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D0D1E),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          final poolReady = ProxyManager.shared?.enabled == true;
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                const Icon(Icons.swap_horiz, color: Colors.lightBlueAccent, size: 18),
                const SizedBox(width: 8),
                const Text('Proxy pour l\'analyse',
                    style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold)),
                const Spacer(),
                IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close, color: Colors.white54)),
              ]),
              const SizedBox(height: 4),
              Text('Sélection active pour chaque "Analyser"',
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 12)),
              const SizedBox(height: 14),
              RadioListTile<String>(
                value: 'direct',
                groupValue: mode,
                onChanged: (v) => setModal(() => mode = v!),
                dense: true,
                title: const Text('Direct (sans proxy)', style: TextStyle(color: Colors.white, fontSize: 14)),
                subtitle: Text('Plus rapide. Échoue si le serveur bannit ton IP.',
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 11)),
                activeColor: Colors.greenAccent,
              ),
              RadioListTile<String>(
                value: 'pool',
                groupValue: mode,
                onChanged: poolReady ? (v) => setModal(() => mode = v!) : null,
                dense: true,
                title: Row(children: [
                  const Text('Pool de proxies', style: TextStyle(color: Colors.white, fontSize: 14)),
                  const SizedBox(width: 6),
                  if (poolReady)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(color: Colors.lightBlue.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(4)),
                      child: Text('${ProxyManager.shared!.total} actifs',
                          style: const TextStyle(color: Colors.lightBlueAccent, fontSize: 10)),
                    ),
                ]),
                subtitle: Text(
                  poolReady
                      ? 'Prend un proxy au hasard dans la file active.'
                      : 'Aucun proxy chargé — utilise le bouton ci-dessous pour en récupérer.',
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 11),
                ),
                activeColor: Colors.lightBlueAccent,
              ),
              // v6.9.32 — Raccourci direct vers Gestion proxys quand le pool
              // est vide. Référencer un « onglet Proxies » inexistant perdait
              // l'utilisateur : ce bouton l'y emmène et refresh au retour.
              if (!poolReady) Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.dns, size: 16, color: Colors.lightBlueAccent),
                    label: const Text('Ouvrir Gestion proxys',
                        style: TextStyle(color: Colors.lightBlueAccent)),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Colors.lightBlueAccent),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    onPressed: () async {
                      Navigator.pop(ctx);
                      await Navigator.push(context, MaterialPageRoute(builder: (_) =>
                        ProxyScreen(
                          server: '', serverType: 'mag', combos: const [],
                          language: widget.language, aiManager: widget.aiManager,
                          telegram: widget.telegram, proxyManager: widget.proxyManager,
                          scannerName: 'Shamma', standalone: true,
                        ),
                      ));
                      if (mounted) _showAnalysisProxyPicker();
                    },
                  ),
                ),
              ),
              RadioListTile<String>(
                value: 'custom',
                groupValue: mode,
                onChanged: (v) => setModal(() => mode = v!),
                dense: true,
                title: const Text('Proxy personnalisé', style: TextStyle(color: Colors.white, fontSize: 14)),
                subtitle: Text('Formats : host:port, host:port:user:pass, user:pass@host:port',
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 11)),
                activeColor: Colors.amberAccent,
              ),
              if (mode == 'custom') ...[
                const SizedBox(height: 4),
                TextField(
                  controller: customCtrl,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: '1.2.3.4:8080 ou user:pass@1.2.3.4:8080',
                    hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.3), fontSize: 12),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.05),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () {
                    setState(() {
                      _analysisProxyMode = mode;
                      _analysisCustomProxy = customCtrl.text.trim();
                    });
                    _saveAnalysisProxyChoice();
                    Navigator.pop(ctx);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  child: const Text('Appliquer', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
            ]),
          );
        },
      ),
    );
  }

  /// Retourne le proxy à utiliser pour l'analyse (null = direct).
  /// 'pool' prend un proxy du ProxyManager, 'custom' = saisi par l'utilisateur.
  String? _resolveAnalysisProxy() {
    if (_analysisProxyMode == 'direct') return null;
    if (_analysisProxyMode == 'custom') {
      final c = _analysisCustomProxy.trim();
      return c.isEmpty ? null : c;
    }
    // pool
    final pool = ProxyManager.shared;
    if (pool == null || !pool.enabled) return null;
    final m = pool.getProxy();
    return m?['http'];
  }

  void _showKnownServers() {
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
                Icon(Icons.storage, color: Theme.of(context).colorScheme.primary, size: 16),
                const SizedBox(width: 8),
                Text('${t('src_known_servers')} (${kKnownServers.length})',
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
                  hintText: t('src_search_hint'),
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
                  prefixIcon: const Icon(Icons.search, color: Colors.white38, size: 16),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.06),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onChanged: (q) => setModal(() {
                  filtered = kKnownServers
                      .where((s) => s.name.toLowerCase().contains(q.toLowerCase()))
                      .toList();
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
                      trailing: Text('${srv.urls.length} URL',
                          style: const TextStyle(color: Colors.white38, fontSize: 11)),
                      onTap: () {
                        setState(() => _serverCtrl.text = srv.urls.first);
                        Navigator.pop(ctx);
                        _analyzeServer();
                      },
                    );
                  }
                  return ExpansionTile(
                    dense: true,
                    tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                    title: Text(srv.name, style: const TextStyle(color: Colors.white, fontSize: 13)),
                    trailing: Text('${srv.urls.length} URLs',
                        style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 11)),
                    iconColor: Theme.of(context).colorScheme.primary,
                    collapsedIconColor: Colors.white38,
                    children: srv.urls.map((url) => ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 32),
                      title: Text(url,
                          style: const TextStyle(color: Color(0xFF5BC4F5), fontSize: 11, fontFamily: 'monospace'),
                          overflow: TextOverflow.ellipsis),
                      onTap: () {
                        setState(() => _serverCtrl.text = url);
                        Navigator.pop(ctx);
                        _analyzeServer();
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
  void dispose() {
    _netStatusTimer?.cancel();
    _radarAnim.dispose();
    _serverCtrl.dispose();
    _nameCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _serverFocus.dispose();
    _nameFocus.dispose();
    _userFocus.dispose();
    _passFocus.dispose();
    super.dispose();
  }

  // ── Favoris : persistance ──────────────────────────────────
  static const _kFavKey = 'shamma_favorites_v2';

  Future<void> _loadFavorites() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kFavKey);
      if (raw != null) {
        final list = (jsonDecode(raw) as List)
            .map((e) => FavoriteServer.fromJson(e as Map<String, dynamic>))
            .toList();
        if (mounted) setState(() => _favorites = list);
      }
    } catch (_) {}
  }

  Future<void> _saveFavorites() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kFavKey, jsonEncode(_favorites.map((f) => f.toJson()).toList()));
    } catch (_) {}
  }

  Future<void> _exportFavorites() async {
    try {
      final json = const JsonEncoder.withIndent('  ')
          .convert(_favorites.map((f) => f.toJson()).toList());
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/shamma_favoris.json');
      await file.writeAsString(json);
      await Share.shareXFiles([XFile(file.path)],
          subject: 'Shamma Scanner — Favoris');
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${t('src_export_failed')} $e')));
    }
  }

  Future<void> _importFavorites() async {
    final res = await FilePicker.platform.pickFiles(
        type: FileType.custom, allowedExtensions: ['json']);
    if (res == null || res.files.single.path == null) return;
    try {
      final content = await File(res.files.single.path!).readAsString();
      final list = (jsonDecode(content) as List)
          .map((e) => FavoriteServer.fromJson(e as Map<String, dynamic>))
          .toList();
      setState(() {
        // Merge : ajouter seulement les nouveaux (pas de doublon URL)
        final existing = _favorites.map((f) => f.url).toSet();
        _favorites.insertAll(0, list.where((f) => !existing.contains(f.url)));
      });
      await _saveFavorites();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(backgroundColor: Colors.green[800],
            content: Text('✓ ${list.length} ${t('src_favorites_imported')}')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${t('src_import_failed')} $e')));
    }
  }

  Future<void> _batchTestFavorites() async {
    if (_favorites.isEmpty) return;
    final results = <String, bool>{};
    // Test en parallèle (max 3 simultanés)
    final semaphore = <Future>[];
    for (final fav in List<FavoriteServer>.from(_favorites)) {
      if (semaphore.length >= 3) {
        await Future.any(semaphore);
        semaphore.clear();
      }
      final f = ServerInfoService.analyze(fav.url).then((info) {
        results[fav.id] = info.httpStatus > 0 && info.httpStatus < 500;
      }).catchError((_) {
        results[fav.id] = false;
      });
      semaphore.add(f);
    }
    await Future.wait(semaphore);
    if (!mounted) return;
    setState(() {
      for (int i = 0; i < _favorites.length; i++) {
        final id = _favorites[i].id;
        if (results.containsKey(id)) {
          final f = _favorites[i];
          _favorites[i] = FavoriteServer(
            id: f.id, name: f.name, url: f.url, type: f.type,
            hasVpn: f.hasVpn, hasProxy: f.hasProxy, has4g5g: f.has4g5g,
            countryCode: f.countryCode,
            lastTestAt: DateTime.now(),
            lastTestOk: results[id],
          );
        }
      }
    });
    await _saveFavorites();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: Colors.green[800],
      content: Text('✓ ${_favorites.length} ${t('src_favorites_tested')}'),
      duration: const Duration(seconds: 2),
    ));
  }

  Future<void> _addFavoriteDialog([FavoriteServer? existing]) async {
    final url = existing?.url ?? _serverCtrl.text.trim();
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t('src_enter_server_first'))));
      return;
    }
    final nameCtrl = TextEditingController(
        text: existing?.name ?? Uri.tryParse(url)?.host ?? url);
    // v6.9.24 : quand on arrive via « Scanner MAC » ou « Scan login:pass »
    // du menu, pré-cocher le type correspondant pour que l'ajout tombe
    // automatiquement dans le bon bac de favoris.
    String type = existing?.type
        ?? (widget.initialType == 'stalker' ? 'stalker'
         : widget.initialType == 'xtream' ? 'xtream' : 'auto');
    String cc = existing?.countryCode ?? '';
    bool hasVpn = existing?.hasVpn ?? false;
    bool hasProxy = existing?.hasProxy ?? false;
    bool has4g5g = existing?.has4g5g ?? false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(existing == null ? t('src_add_fav') : t('src_edit_fav')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(labelText: t('src_lbl_name'), border: const OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              Text(url, style: const TextStyle(fontSize: 11, color: Colors.grey),
                  overflow: TextOverflow.ellipsis),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: type,
                decoration: InputDecoration(labelText: t('lbl_type'), border: const OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'auto',    child: Text('Auto')),
                  DropdownMenuItem(value: 'stalker', child: Text('STALKER / MAG')),
                  DropdownMenuItem(value: 'xtream',  child: Text('XTREAM')),
                ],
                onChanged: (v) => setS(() => type = v ?? 'auto'),
              ),
              const SizedBox(height: 10),
              TextField(
                decoration: InputDecoration(
                    labelText: t('src_lbl_country_code'), border: const OutlineInputBorder()),
                controller: TextEditingController(text: cc),
                onChanged: (v) => cc = v.trim().toUpperCase(),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                dense: true,
                title: const Text('VPN'),
                value: hasVpn,
                onChanged: (v) => setS(() => hasVpn = v ?? false),
              ),
              CheckboxListTile(
                dense: true,
                title: const Text('PROXY'),
                value: hasProxy,
                onChanged: (v) => setS(() => hasProxy = v ?? false),
              ),
              CheckboxListTile(
                dense: true,
                title: const Text('4G / 5G'),
                value: has4g5g,
                onChanged: (v) => setS(() => has4g5g = v ?? false),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('cancel'))),
            ElevatedButton(
              onPressed: () {
                final fav = FavoriteServer(
                  id: existing?.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
                  name: nameCtrl.text.trim().isEmpty ? (Uri.tryParse(url)?.host ?? url) : nameCtrl.text.trim(),
                  url: url,
                  type: type,
                  hasVpn: hasVpn,
                  hasProxy: hasProxy,
                  has4g5g: has4g5g,
                  countryCode: cc,
                );
                setState(() {
                  if (existing != null) {
                    final i = _favorites.indexWhere((f) => f.id == existing.id);
                    if (i >= 0) _favorites[i] = fav; else _favorites.insert(0, fav);
                  } else {
                    _favorites.removeWhere((f) => f.url == url);
                    _favorites.insert(0, fav);
                  }
                });
                _saveFavorites();
                Navigator.pop(ctx);
              },
              child: Text(t('save')),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
  }

  void _unfocus() => FocusScope.of(context).requestFocus(FocusNode());

  // ── Analyse serveur ───────────────────────────────────────────
  void _cancelAnalysis() {
    setState(() { _analysisGeneration++; _isAnalyzing = false; });
  }

  Future<void> _analyzeServer() async {
    final url = _serverCtrl.text.trim();
    if (url.isEmpty) return;
    _unfocus();
    ServerInfoService.invalidateCache(url); // toujours forcer un résultat frais
    final gen = ++_analysisGeneration;
    setState(() { _isAnalyzing = true; _serverInfo = null; });
    final forcedProxy = _resolveAnalysisProxy();
    try {
      // Timeout global 20 s : évite les serveurs qui bloquent indéfiniment
      final info = await ServerInfoService.analyze(url, forceProxy: forcedProxy)
          .timeout(const Duration(seconds: 20));
      if (!mounted || _analysisGeneration != gen) return;
      setState(() { _serverInfo = info; _isAnalyzing = false; });
      _autoFillFavoriteFromAnalysis(url, info);
      // Sauver le meilleur UA pour ce serveur → utilisé en priorité au scan
      if (info.uaCompatibility.isNotEmpty) {
        final greenEntry = info.uaCompatibility.entries.firstWhere(
          (e) => ScannerService.isScannableHttpCode(e.value),
          orElse: () => const MapEntry('', 0),
        );
        if (greenEntry.key.isNotEmpty) {
          // Clé = host + port non standard (identique à la lecture au handshake).
          final key = ScannerService.serverKey(url);
          if (key.isNotEmpty) ScannerService.saveBestUa(key, greenEntry.key);
        }
      }
    } catch (e) {
      if (mounted && _analysisGeneration == gen) {
        setState(() => _isAnalyzing = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Analyse échouée (${e.runtimeType}). Retente ou vérifie les proxies.'),
          backgroundColor: Colors.red.shade800,
          duration: const Duration(seconds: 4),
        ));
      }
    }
  }

  void _autoFillFavoriteFromAnalysis(String url, ServerInfo info) {
    final normUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    final idx = _favorites.indexWhere((f) =>
        f.url.trim().replaceAll(RegExp(r'/+$'), '') == normUrl);
    if (idx < 0) return;
    final fav = _favorites[idx];
    final newType = info.detectedType == 'mag' ? 'stalker'
        : info.detectedType == 'xtream' ? 'xtream' : fav.type;
    final newCc = info.countryCode != '?' && info.countryCode.isNotEmpty
        ? info.countryCode : fav.countryCode;
    if (newType != fav.type || newCc != fav.countryCode) {
      setState(() {
        _favorites[idx] = FavoriteServer(
          id: fav.id, name: fav.name, url: fav.url,
          type: newType, hasVpn: fav.hasVpn, hasProxy: fav.hasProxy,
          has4g5g: fav.has4g5g, countryCode: newCc,
          lastTestAt: fav.lastTestAt, lastTestOk: fav.lastTestOk,
        );
      });
      _saveFavorites();
    }
  }

  // ── Test rapide Xtream (server + user + pass) ─────────────────
  void _goDirectTest() {
    _unfocus();
    final server = _serverCtrl.text.trim();
    final user   = _userCtrl.text.trim();
    final pass   = _passCtrl.text.trim();
    if (server.isEmpty || user.isEmpty || pass.isEmpty) return;
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => ProxyScreen(
        server: server,
        serverType: 'xtream',
        combos: ['$user:$pass'],
        language: widget.language,
        aiManager: widget.aiManager,
        telegram: widget.telegram,
        proxyManager: widget.proxyManager,
        scannerName: _nameCtrl.text.trim(),
      ),
    ));
  }

  // ── Scan classique ────────────────────────────────────────────
  void _goToServerType(String url, {ServerInfo? info, String? forcedType}) async {
    _unfocus();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    // Si l'analyse a déjà validé le serveur (httpStatus > 0, éventuellement via proxy),
    // on saute le test TCP direct : il échouerait à tort sur les portails qui filtrent
    // les IP résidentielles et que seule l'analyse via proxy a su joindre.
    final siForCheck = info ?? _serverInfo;
    final analysisAlreadyReached = siForCheck != null && siForCheck.httpStatus > 0;
    final bool reachable;
    if (analysisAlreadyReached) {
      reachable = true;
    } else {
      final proxy = widget.proxyManager.getProxy();
      reachable = await _scanner.isServerReachable(url, proxy: proxy);
    }
    if (!mounted) return;
    Navigator.pop(context);

    // Utiliser l'analyse déjà faite (ou celle en cache) pour pré-sélectionner le type
    final si = info ?? _serverInfo;
    final String? preType = forcedType ?? si?.suggestedScanType;
    final String? prePortal = si?.detectedPortalPath.isNotEmpty == true
        ? si!.detectedPortalPath : null;

    // Meilleur UA : idéalement un 200/512/<400, sinon 401/403 (Stalker auth),
    // dans les deux cas on prend le plus rapide en latence.
    String? preUa;
    if (si != null && si.uaCompatibility.isNotEmpty) {
      // Candidats scannables (couvre déjà 200/301-308/401/403/404/512 — Stalker inclus)
      final candidates = si.uaCompatibility.entries
          .where((e) => ScannerService.isScannableHttpCode(e.value))
          .toList();
      if (candidates.isNotEmpty) {
        candidates.sort((a, b) {
          final la = si.uaLatencyMs[a.key] ?? 9999;
          final lb = si.uaLatencyMs[b.key] ?? 9999;
          return la.compareTo(lb);
        });
        preUa = candidates.first.key;
      }
    }

    void goToScan() {
      Navigator.push(context, MaterialPageRoute(
        builder: (_) => ServerTypeScreen(
          server: url,
          language: widget.language,
          aiManager: widget.aiManager,
          telegram: widget.telegram,
          proxyManager: widget.proxyManager,
          scannerName: _nameCtrl.text.trim(),
          initialType: preType,
          initialPortalEndpoint: prePortal,
          initialUaName: preUa,
        ),
      ));
    }

    if (reachable) {
      goToScan();
    } else {
      showDialog(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: Text(t('src_server_unreachable_title')),
          content: const Text(
            'Le test n\'a pas pu joindre le serveur directement.\n'
            'Cela arrive souvent avec les portails qui n\'acceptent que le proxy.\n\n'
            'Tu peux quand même lancer le scan.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogCtx), child: Text(t('cancel'))),
            TextButton(
              onPressed: () { Navigator.pop(dialogCtx); goToScan(); },
              child: Text(t('src_continue_anyway')),
            ),
          ],
        ),
      );
    }
  }

  // ── Preflight analyse + lancement depuis la liste URLScan ────────
  /// Ouvre Panelhost (MonkeyHostScreen) sur l'URL courante — même chemin que
  /// la tuile Panelhost du menu d'accueil. Au retour « Lancer scan », on
  /// enchaîne sur ServerTypeScreen avec l'URL et le type pré-remplis.
  void _launchPanelhost() {
    final url = _serverCtrl.text.trim();
    if (url.isEmpty) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => MonkeyHostScreen(
      serverUrl: url, language: widget.language,
      onUseScan: (u, type) {
        final preType = (type == 'auto' || type.isEmpty) ? null : type;
        Navigator.push(context, MaterialPageRoute(builder: (_) => ServerTypeScreen(
          server: u, language: widget.language,
          aiManager: widget.aiManager, telegram: widget.telegram,
          proxyManager: widget.proxyManager,
          scannerName: 'Panelhost',
          initialType: preType,
        )));
      },
    )));
  }

  Future<void> _analyzeAndGoScan(String url, {String? forcedType}) async {
    _unfocus();
    // Si le type est forcé (depuis MonkeyHost), aller directement sans analyse
    if (forcedType != null) {
      _goToServerType(url, info: _serverInfo, forcedType: forcedType);
      return;
    }
    ServerInfoService.invalidateCache(url); // forcer résultat frais (GET UA test)
    ServerInfo? info;
    bool loading = true;

    void goScan(BuildContext sheetCtx) {
      Navigator.pop(sheetCtx);
      _goToServerType(url, info: info);
    }

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          if (loading && info == null) {
            ServerInfoService.analyze(url).then((result) {
              if (ctx.mounted) setModal(() { info = result; loading = false; });
            }).catchError((_) {
              if (ctx.mounted) setModal(() => loading = false);
            });
          }

          return SafeArea(
            child: Padding(
              padding: MediaQuery.of(ctx).viewInsets.add(const EdgeInsets.all(16)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 36, height: 4,
                  decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                const SizedBox(height: 10),
                Row(children: [
                  const Icon(Icons.analytics_outlined, color: Colors.tealAccent, size: 15),
                  const SizedBox(width: 8),
                  Expanded(child: Text(url,
                    style: const TextStyle(color: Colors.tealAccent, fontWeight: FontWeight.bold, fontSize: 11, fontFamily: 'monospace'),
                    overflow: TextOverflow.ellipsis)),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(t('close'), style: const TextStyle(color: Colors.white38, fontSize: 11)),
                  ),
                ]),
                const SizedBox(height: 10),

                if (loading)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const CircularProgressIndicator(color: Colors.tealAccent, strokeWidth: 2),
                      const SizedBox(height: 10),
                      Text(t('us_analyzing'), style: const TextStyle(color: Colors.white54, fontSize: 12)),
                    ]),
                  )
                else if (info != null)
                  _buildServerInfoPanel(info!)
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(t('us_error_analyzing'), style: const TextStyle(color: Colors.orangeAccent)),
                  ),

                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.search, size: 16),
                    label: Text(t('launch_scan'), style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.8)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      foregroundColor: Colors.black87,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: loading ? null : () => goScan(ctx),
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  // ── UI helpers ───────────────────────────────────────────────

  Widget _toolCard({
    required Color accentColor,
    required IconData icon,
    required Color iconBg,
    required String title,
    required String subtitle,
    required String badge,
    required Color badgeColor,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF0d1a2a),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.06), width: 1),
        ),
        child: Row(children: [
          // Barre accent gauche
          Container(
            width: 4, height: 70,
            decoration: BoxDecoration(
              color: accentColor,
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(12)),
            ),
          ),
          const SizedBox(width: 14),
          // Icône
          Container(
            width: 42, height: 42,
            decoration: BoxDecoration(color: iconBg, borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: accentColor, size: 22),
          ),
          const SizedBox(width: 14),
          // Textes
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold,
                    fontSize: 13, letterSpacing: 0.8, fontFamily: 'monospace')),
              const SizedBox(height: 3),
              Text(subtitle,
                style: const TextStyle(color: Colors.white38, fontSize: 11)),
            ]),
          ),
          // Badge action
          Container(
            margin: const EdgeInsets.only(right: 14),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: badgeColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: badgeColor.withValues(alpha: 0.4), width: 0.8),
            ),
            child: Text(badge,
              style: TextStyle(color: badgeColor, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
          ),
        ]),
      ),
    );
  }

  // ── UI ────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final serverFilled = _serverCtrl.text.trim().isNotEmpty;

    return GestureDetector(
      onTap: _unfocus,
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        appBar: AppBar(
          title: Text(t('server_source')),
          actions: [
            if (_netStatus != null) Padding(
              padding: const EdgeInsets.only(right: 4),
              child: _buildNetBadge(_netStatus!),
            ),
            // Precheck / MAC Generator / Panel Probe retirés : accessibles depuis
            // le menu d'accueil (tuiles « Precheck rapide », « Générateur MAC »,
            // « Panelhost ») — on ne les duplique plus dans l'AppBar (v6.9.11).
            IconButton(
              icon: const Icon(Icons.settings_outlined),
              tooltip: 'Paramètres',
              onPressed: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => SettingsScreen(language: widget.language),
              )).then((_) {
                SharedPreferences.getInstance().then((p) {
                  final saved = p.getString(ShammaSettings.kName) ?? '';
                  if (saved.isNotEmpty && mounted) {
                    setState(() => _nameCtrl.text = saved);
                  }
                });
              }),
            ),
          ],
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.only(
                left: ((MediaQuery.sizeOf(context).width - 720) / 2)
                    .clamp(16.0, double.infinity),
                right: ((MediaQuery.sizeOf(context).width - 720) / 2)
                    .clamp(16.0, double.infinity),
                top: 16,
                bottom: 80.0,
              ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Hero header — style COCKPIT PRL (v6.9.38) ─────────────────
                // Bandeau plat cyan→ambre fin, monogramme PRL doré, titre
                // mono-space « /// SOURCE DU SERVEUR », chip « prêt » vert à
                // droite. Signature cohérente avec le menu principal.
                Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0A0F1E),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFF00E5FF).withValues(alpha: 0.35), width: 1),
                  ),
                  child: Row(children: [
                    // Monogramme PRL doré (signature)
                    Container(
                      width: 32, height: 32,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(7),
                        color: const Color(0xFFCD7F32),
                      ),
                      alignment: Alignment.center,
                      child: const Text('PRL',
                          style: TextStyle(color: Color(0xFF0A0F1E),
                              fontFamily: 'monospace', fontWeight: FontWeight.bold,
                              fontSize: 11, letterSpacing: 0.5)),
                    ),
                    const SizedBox(width: 10),
                    // Titre mono-space cockpit
                    Expanded(
                      child: Text('/// SOURCE DU SERVEUR',
                          style: const TextStyle(color: Color(0xFF00E5FF),
                              fontFamily: 'monospace', fontWeight: FontWeight.w600,
                              fontSize: 13, letterSpacing: 1.5),
                          overflow: TextOverflow.ellipsis, maxLines: 1),
                    ),
                    // Chip état « prêt »
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFF7DFFB2).withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: const Color(0xFF7DFFB2).withValues(alpha: 0.4), width: 0.8),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Container(width: 5, height: 5,
                          decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFF7DFFB2))),
                        const SizedBox(width: 4),
                        Text(t('src_active'),
                            style: const TextStyle(color: Color(0xFF7DFFB2),
                                fontFamily: 'monospace', fontSize: 9,
                                fontWeight: FontWeight.bold, letterSpacing: 0.8)),
                      ]),
                    ),
                  ]),
                ),

                // ── Outils exclusifs ──────────────────────────────────────────
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(t('src_exclusive_tools'), style: const TextStyle(color: Colors.white30, fontSize: 10, letterSpacing: 1.5, fontWeight: FontWeight.bold)),
                ),

                _toolCard(
                  accentColor: const Color(0xFF00d4ff),
                  icon: Icons.network_check_rounded,
                  iconBg: const Color(0xFF003a4d),
                  title: 'PROBE // SERVER',
                  subtitle: 'Test de connectivité · UA · Latence',
                  badge: 'TESTER',
                  badgeColor: const Color(0xFF00d4ff),
                  onTap: () {
                    _unfocus();
                    Navigator.push(context, MaterialPageRoute(
                      builder: (_) => ServerTestScreen(language: widget.language),
                    ));
                  },
                ),
                const SizedBox(height: 8),
                _toolCard(
                  accentColor: Theme.of(context).colorScheme.primary,
                  icon: Icons.radar,
                  iconBg: const Color(0xFF003a3a),
                  title: 'URL // SCAN',
                  subtitle: 'Recherche IPTV automatique · MAG/Xtream',
                  badge: 'RADAR',
                  badgeColor: Theme.of(context).colorScheme.primary,
                  onTap: () {
                    _unfocus();
                    Navigator.push(context, MaterialPageRoute(
                      builder: (_) => UrlScanScreen(
                        language: widget.language,
                        aiManager: widget.aiManager,
                        telegram: widget.telegram,
                        proxyManager: widget.proxyManager,
                      ),
                    ));
                  },
                ),
                // URL // CHECKER, MULTI // SCAN et EXTRACTEUR // HITS retirés :
                // accessibles depuis le menu d'accueil (tuiles « Valider les
                // URL », « Multi-serveurs », « Extracteur ») — on ne les
                // duplique plus ici (v6.9.11).

                const Divider(height: 32),

                // ── Favoris ───────────────────────────────────
                _buildFavoritesSection(t),

                const Divider(height: 32),

                // ── Section 1 : Saisie manuelle ───────────────
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(t('manual_entry'),
                      style: const TextStyle(color: Colors.white30, fontSize: 10, letterSpacing: 1.5, fontWeight: FontWeight.bold)),
                ),

                // ── Carte TARGET // SERVER — style COCKPIT (v6.9.38) ──────────
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF00E5FF).withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: const Color(0xFF00E5FF).withValues(alpha: 0.35),
                        width: 1.5),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    // Header carte
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.04),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
                        border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.05))),
                      ),
                      child: Row(children: [
                        Container(
                          width: 32, height: 32,
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.dns_rounded, color: Theme.of(context).colorScheme.primary, size: 17),
                        ),
                        const SizedBox(width: 10),
                        const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('/// URL DU PORTAIL',
                              style: TextStyle(color: Color(0xFF00E5FF), fontWeight: FontWeight.w600,
                                  fontSize: 12, letterSpacing: 1.2, fontFamily: 'monospace')),
                          SizedBox(height: 1),
                          Text('URL · Identifiants · Scan direct',
                              style: TextStyle(color: Colors.white30, fontSize: 10)),
                        ]),
                      ]),
                    ),
                    // Corps
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        // URL
                        TextField(
                          controller: _serverCtrl,
                          focusNode: _serverFocus,
                          onChanged: (_) => setState(() { _serverInfo = null; }),
                          style: const TextStyle(fontSize: 13, fontFamily: 'monospace'),
                          decoration: InputDecoration(
                            labelText: t('enter_server'),
                            labelStyle: const TextStyle(fontSize: 12, color: Colors.white38),
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.04),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: Theme.of(context).colorScheme.primary, width: 1.2),
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            suffixIcon: IconButton(
                              icon: Icon(Icons.storage_outlined, color: Theme.of(context).colorScheme.primary, size: 18),
                              tooltip: t('src_known_servers'),
                              onPressed: _showKnownServers,
                            ),
                          ),
                          onSubmitted: (_) {
                            if (_serverCtrl.text.trim().isNotEmpty) _analyzeServer();
                          },
                        ),
                        const SizedBox(height: 10),

                        // Nom du scanner
                        TextField(
                          controller: _nameCtrl,
                          focusNode: _nameFocus,
                          style: const TextStyle(fontSize: 13),
                          decoration: InputDecoration(
                            labelText: t('src_scanner_name'),
                            labelStyle: const TextStyle(fontSize: 12, color: Colors.white38),
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.04),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: Theme.of(context).colorScheme.primary, width: 1.5),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: Theme.of(context).colorScheme.primary, width: 1.8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          ),
                          onSubmitted: (_) => _unfocus(),
                        ),
                        const SizedBox(height: 10),

                        // User + pass
                        Row(children: [
                          Expanded(
                            child: TextField(
                              controller: _userCtrl,
                              focusNode: _userFocus,
                              onChanged: (_) => setState(() {}),
                              style: const TextStyle(fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'Username',
                                labelStyle: const TextStyle(fontSize: 12, color: Colors.white38),
                                prefixIcon: const Icon(Icons.person_outline, size: 17, color: Colors.white38),
                                filled: true,
                                fillColor: Colors.white.withValues(alpha: 0.04),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: Theme.of(context).colorScheme.primary, width: 1.2),
                                ),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _passCtrl,
                              focusNode: _passFocus,
                              obscureText: _passObscure,
                              onChanged: (_) => setState(() {}),
                              style: const TextStyle(fontSize: 13),
                              decoration: InputDecoration(
                                labelText: 'Password',
                                labelStyle: const TextStyle(fontSize: 12, color: Colors.white38),
                                prefixIcon: const Icon(Icons.lock_outline, size: 17, color: Colors.white38),
                                filled: true,
                                fillColor: Colors.white.withValues(alpha: 0.04),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: Theme.of(context).colorScheme.primary, width: 1.2),
                                ),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                                suffixIcon: IconButton(
                                  icon: Icon(_passObscure ? Icons.visibility_off : Icons.visibility,
                                      size: 17, color: Colors.white38),
                                  onPressed: () => setState(() => _passObscure = !_passObscure),
                                ),
                              ),
                            ),
                          ),
                        ]),
                        const SizedBox(height: 12),

                        // Chip de choix du proxy pour l'analyse
                        _buildAnalysisProxyChip(),
                        const SizedBox(height: 8),

                        // Boutons Analyser / Panelhost / Valider (v6.9.33)
                        // L'icône Panelhost 🌐 entre Analyser et Valider lance
                        // le flow MonkeyHostScreen sur l'URL courante — même
                        // chemin que la tuile « Panelhost » du menu d'accueil,
                        // sans avoir à ressortir et retaper l'URL.
                        Row(children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _isAnalyzing
                                  ? _cancelAnalysis
                                  : (serverFilled ? _analyzeServer : null),
                              icon: _isAnalyzing
                                  ? const Icon(Icons.close, size: 17, color: Colors.orangeAccent)
                                  : const Icon(Icons.search, size: 17),
                              label: Row(mainAxisSize: MainAxisSize.min, children: [
                                if (_isAnalyzing) ...[
                                  const SizedBox(width: 10, height: 10,
                                      child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.orangeAccent)),
                                  const SizedBox(width: 6),
                                  Text(t('cancel').toUpperCase(),
                                      style: const TextStyle(fontSize: 11, color: Colors.orangeAccent,
                                          fontWeight: FontWeight.w700, letterSpacing: 1)),
                                ] else
                                  Text(t('analyze').toUpperCase(),
                                      style: const TextStyle(fontSize: 11,
                                          fontWeight: FontWeight.w700, letterSpacing: 1)),
                              ]),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _isAnalyzing ? Colors.orangeAccent : Theme.of(context).colorScheme.primary,
                                side: BorderSide(color: _isAnalyzing
                                    ? Colors.orangeAccent.withValues(alpha: 0.6)
                                    : Theme.of(context).colorScheme.primary.withValues(alpha: serverFilled ? 0.5 : 0.2)),
                                backgroundColor: _isAnalyzing
                                    ? Colors.orange.withValues(alpha: 0.06)
                                    : Theme.of(context).colorScheme.primary.withValues(alpha: serverFilled ? 0.07 : 0.0),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          // Icône Panelhost — bascule l'URL vers MonkeyHost
                          Tooltip(
                            message: 'Panelhost (MonkeyHost) sur cette URL',
                            child: OutlinedButton(
                              onPressed: serverFilled ? _launchPanelhost : null,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFFFFB86B),
                                side: BorderSide(color: const Color(0xFFFFB86B)
                                    .withValues(alpha: serverFilled ? 0.5 : 0.2)),
                                backgroundColor: const Color(0xFFFFB86B)
                                    .withValues(alpha: serverFilled ? 0.07 : 0.0),
                                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              child: const Icon(Icons.travel_explore, size: 19),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: serverFilled ? () => _analyzeAndGoScan(
                                _serverCtrl.text.trim(),
                                forcedType: widget.initialType,
                              ) : null,
                              icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                              label: Text(t('validate').toUpperCase(),
                                  style: const TextStyle(fontSize: 11,
                                      fontWeight: FontWeight.w700, letterSpacing: 1)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white70,
                                side: BorderSide(color: Colors.white.withValues(alpha: serverFilled ? 0.25 : 0.1)),
                                backgroundColor: Colors.white.withValues(alpha: serverFilled ? 0.06 : 0.0),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ]),

                        // Test Xtream direct
                        if (serverFilled &&
                            _userCtrl.text.trim().isNotEmpty &&
                            _passCtrl.text.trim().isNotEmpty) ...[
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _goDirectTest,
                            icon: const Icon(Icons.flash_on, size: 17),
                            label: Text(t('src_test_direct_xtream'), style: const TextStyle(fontSize: 13)),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.orangeAccent,
                              side: BorderSide(color: Colors.orangeAccent.withValues(alpha: 0.5)),
                              backgroundColor: Colors.orangeAccent.withValues(alpha: 0.07),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ],

                        // Panneau d'info serveur
                        if (_serverInfo != null) ...[
                          const SizedBox(height: 14),
                          _buildServerInfoPanel(_serverInfo!),
                        ],
                      ]),
                    ),
                  ]),
                ),

              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Section Favoris ───────────────────────────────────────────

  /// Favoris visibles selon la tuile d'entrée : « Scanner MAC » ne voit que
  /// les favoris MAG (stalker + auto), « Scan login:pass » ne voit que les
  /// favoris Xtream (xtream + auto). Sans initialType, tout est montré.
  /// Les actions (export, import, test-all) continuent d'agir sur la liste
  /// complète pour ne rien perdre côté stockage (v6.9.24).
  List<FavoriteServer> get _visibleFavorites {
    final t = widget.initialType;
    if (t == 'stalker') {
      return _favorites.where((f) => f.type == 'stalker' || f.type == 'auto').toList();
    }
    if (t == 'xtream') {
      return _favorites.where((f) => f.type == 'xtream' || f.type == 'auto').toList();
    }
    return _favorites;
  }

  Widget _buildFavoritesSection(String Function(String) t) {
    final visible = _visibleFavorites;
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0D1A26),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // En-tête cliquable
        InkWell(
          onTap: () => setState(() => _favExpanded = !_favExpanded),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              const Icon(Icons.star, color: Colors.amber, size: 16),
              const SizedBox(width: 6),
              Text('${t('src_favorites')} (${visible.length})',
                  style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 13)),
              const Spacer(),
              // Export
              IconButton(
                tooltip: t('src_export_json'),
                icon: const Icon(Icons.upload_outlined, size: 18, color: Colors.white54),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: _favorites.isEmpty ? null : _exportFavorites,
              ),
              // Import
              IconButton(
                tooltip: t('src_import_json'),
                icon: const Icon(Icons.download_outlined, size: 18, color: Colors.white54),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: _importFavorites,
              ),
              // Tester tous
              IconButton(
                tooltip: t('src_test_all_favs'),
                icon: Icon(Icons.science_outlined, size: 18, color: Theme.of(context).colorScheme.primary),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: _favorites.isEmpty ? null : _batchTestFavorites,
              ),
              // Ajouter
              GestureDetector(
                onTap: () => _addFavoriteDialog(),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.15),
                    border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.add, size: 14, color: Colors.amber),
                    const SizedBox(width: 3),
                    Text(t('add'), style: const TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.bold)),
                  ]),
                ),
              ),
              const SizedBox(width: 6),
              Icon(_favExpanded ? Icons.expand_less : Icons.expand_more,
                  color: Colors.white38, size: 18),
            ]),
          ),
        ),
        // Corps expansible
        if (_favExpanded) ...[
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Text(t('src_no_favorites'),
                  style: const TextStyle(color: Colors.white38, fontSize: 12)),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: visible.length,
              separatorBuilder: (_, __) => const Divider(height: 1, color: Colors.white10),
              itemBuilder: (_, i) => _buildFavCard(visible[i]),
            ),
        ],
      ]),
    );
  }

  Widget _buildFavCard(FavoriteServer fav) {
    final typeColor = fav.type == 'stalker'
        ? Colors.green[700]!
        : fav.type == 'xtream'
            ? Colors.purple[700]!
            : Colors.blueGrey[700]!;
    final typeLabel = fav.type == 'stalker' ? 'STALKER' : fav.type == 'xtream' ? 'XTREAM' : 'AUTO';
    final flag = ServerInfoService.flagEmoji(fav.countryCode);

    Widget badge(String label, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      margin: const EdgeInsets.only(right: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        border: Border.all(color: color.withValues(alpha: 0.5), width: 0.6),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(label, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.bold)),
    );

    return InkWell(
      onTap: () {
        setState(() => _serverCtrl.text = fav.url);
        _analyzeServer();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: [
          // Pastille de santé PRL (v6.9.25) : vert = dernier test OK,
          // rouge = dernier test échoué, gris = jamais testé. D'un coup
          // d'œil on sait quels favoris sont encore vivants sans retester.
          Container(
            width: 10, height: 10,
            margin: const EdgeInsets.only(right: 10),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fav.lastTestOk == true ? const Color(0xFF7DFFB2)
                   : fav.lastTestOk == false ? const Color(0xFFFF6B6B)
                   : Colors.white24,
              boxShadow: fav.lastTestOk == true ? [const BoxShadow(
                color: Color(0xFF7DFFB2), blurRadius: 6, spreadRadius: -1)] : null,
            ),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(fav.name,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
                  overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              Wrap(spacing: 0, runSpacing: 3, children: [
                badge(typeLabel, typeColor),
                if (fav.hasVpn)   badge('VPN', Theme.of(context).colorScheme.primary),
                if (fav.hasProxy) badge('PROXY', Colors.orange),
                if (fav.has4g5g)  badge('4G/5G', Colors.pinkAccent),
                if (fav.countryCode.isNotEmpty)
                  badge('$flag ${fav.countryCode}', Colors.white54),
                if (fav.lastTestAt != null) (() {
                  final ok = fav.lastTestOk == true;
                  final diff = DateTime.now().difference(fav.lastTestAt!);
                  final when = diff.inMinutes < 60
                      ? '${diff.inMinutes}min'
                      : diff.inHours < 24
                          ? '${diff.inHours}h'
                          : '${diff.inDays}j';
                  return badge(ok ? '✓ $when' : '✗ $when', ok ? Colors.greenAccent : Colors.redAccent);
                })(),
              ]),
            ]),
          ),
          // Edit
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 16, color: Colors.white38),
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            onPressed: () => _addFavoriteDialog(fav),
          ),
          // Delete
          IconButton(
            icon: const Icon(Icons.close, size: 16, color: Colors.redAccent),
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            onPressed: () {
              setState(() => _favorites.removeWhere((f) => f.id == fav.id));
              _saveFavorites();
            },
          ),
        ]),
      ),
    );
  }

  // ── Panneau d'info serveur ─────────────────────────────────────

  Widget _buildServerInfoPanel(ServerInfo info) {
    final flag = ServerInfoService.flagEmoji(info.countryCode);

    // Badge type portail : panel > protocole > code HTTP > inconnu
    final String typeLabel;
    final Color typeColor;
    if (info.panelSoftware.isNotEmpty) {
      typeLabel = info.panelSoftware.toUpperCase();
      typeColor = Colors.teal[700]!;
    } else if (info.detectedType == 'xtream') {
      typeLabel = 'XTREAM';
      typeColor = Colors.deepPurple;
    } else if (info.detectedType == 'mag') {
      typeLabel = 'MAG/STALKER';
      typeColor = Colors.blue;
    } else if (info.httpStatus > 0) {
      typeLabel = 'HTTP ${info.httpStatus}';
      typeColor = info.httpStatus < 400 ? Colors.orange[800]! : Colors.grey[700]!;
    } else {
      typeLabel = 'INCONNU';
      typeColor = Colors.grey[700]!;
    }

    // Badge ACTIF / INACTIF
    final isActive = (info.httpStatus > 0 && info.httpStatus < 600)
        || info.openPorts.isNotEmpty;
    final activeColor = isActive ? Colors.greenAccent : Colors.redAccent;
    final activeLabel = isActive ? '● ACTIF' : '○ INACTIF';

    // Couleur latence
    final latColor = info.latencyMs < 0
        ? Colors.grey
        : info.latencyMs < 300
            ? Colors.greenAccent
            : info.latencyMs < 800
                ? Colors.orangeAccent
                : Colors.redAccent;

    // Couleur code HTTP (règle unifiée — cf. ScannerService.colorBucketForHttpCode)
    final httpColor = switch (ScannerService.colorBucketForHttpCode(info.httpStatus)) {
      'ok'        => Colors.greenAccent,
      'transient' => Colors.orangeAccent,
      'error'     => Colors.redAccent,
      _           => Colors.grey,
    };

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0D1A2A),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.teal.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── En-tête ──────────────────────────────────────────
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.teal.withValues(alpha: 0.15),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(11)),
            ),
            child: Row(children: [
              const Icon(Icons.radar, color: Colors.tealAccent, size: 18),
              const SizedBox(width: 8),
              Text(t('server_analysis'),
                  style: const TextStyle(color: Colors.tealAccent, fontWeight: FontWeight.bold, fontSize: 13)),
              const Spacer(),
              // Badge ACTIF / INACTIF
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: activeColor.withValues(alpha: 0.15),
                  border: Border.all(color: activeColor.withValues(alpha: 0.6)),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(activeLabel,
                    style: TextStyle(color: activeColor, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(width: 6),
              // Badge type portail
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: typeColor, borderRadius: BorderRadius.circular(4)),
                child: Text(typeLabel,
                    style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
            ]),
          ),

          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                // Réseau
                _infoRow(Icons.router, 'IP', info.ip, Theme.of(context).colorScheme.primary),
                _infoRow(Icons.speed, t('info_latency'),
                    info.latencyMs >= 0 ? '${info.latencyMs} ms' : 'N/A', latColor),
                _infoRow(Icons.dns, t('info_http_server'), info.serverSoftware, Colors.white70),
                if (info.httpStatus > 0)
                  _infoRow(Icons.http, t('info_http_code'),
                      '${info.httpStatus}${info.reachedViaProxy ? "  ·  VIA PROXY" : ""}',
                      info.reachedViaProxy ? Colors.purpleAccent : httpColor),
                if (info.openPorts.isNotEmpty)
                  _infoRow(Icons.settings_ethernet, t('info_open_ports'),
                      info.openPorts.join('  •  '), Colors.greenAccent),

                const Divider(height: 20, color: Colors.white12),

                // Géo
                _infoRow(Icons.flag, t('info_country'),
                    '$flag  ${info.country} (${info.countryCode})', Colors.white),
                _infoRow(Icons.location_city, t('info_city'),
                    '${info.city}, ${info.region}', Colors.white70),
                _infoRow(Icons.business, t('info_isp'), info.isp, Colors.white60),
                if (info.org != info.isp && info.org != '?')
                  _infoRow(Icons.corporate_fare, t('info_org'), info.org, Colors.white54),
                _infoRow(Icons.access_time, t('info_timezone'), info.timezone, Colors.white54),

                // Xtream details
                if (info.detectedType == 'xtream') ...[
                  const Divider(height: 20, color: Colors.white12),
                  if (info.activeCons != null || info.maxCons != null)
                    _infoRow(Icons.people, t('info_active_conn'),
                        '${info.activeCons ?? '?'} / ${info.maxCons ?? '?'}',
                        (info.activeCons ?? 0) > 0 ? Colors.orangeAccent : Colors.greenAccent),
                  if (info.xtreamTime != null)
                    _infoRow(Icons.watch_later_outlined, t('info_server_time'),
                        info.xtreamTime!, Colors.white60),
                  if (info.xtreamTimezone != null)
                    _infoRow(Icons.public, t('info_xtream_tz'),
                        info.xtreamTimezone!, Colors.white54),
                ],

                // MAG/Stalker details
                if (info.detectedType == 'mag') ...[
                  const Divider(height: 20, color: Colors.white12),
                  if (info.detectedPortalPath.isNotEmpty)
                    _infoRow(Icons.link, t('info_portal_detected'),
                        info.detectedPortalPath, Theme.of(context).colorScheme.primary),
                  if (info.portalVersion.isNotEmpty)
                    _infoRow(Icons.info_outline, t('info_portal_version'),
                        info.portalVersion, Colors.white60),
                ],

                // ── Matrice UA MAG ──────────────────────────────
                if (info.uaCompatibility.isNotEmpty) ...[
                  const Divider(height: 20, color: Colors.white12),
                  Row(children: [
                    Icon(Icons.devices, size: 13, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 6),
                    Text(t('ua_compat_title'),
                        style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 11)),
                  ]),
                  const SizedBox(height: 8),
                  if (info.portalVersion.isNotEmpty && info.detectedType != 'mag')
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text('${t('src_portal_version_lbl')} ${info.portalVersion}',
                          style: const TextStyle(fontSize: 11, color: Colors.white54)),
                    ),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: info.uaCompatibility.entries.map((e) {
                        final ok = ScannerService.isScannableHttpCode(e.value);
                        final color = ok ? Colors.greenAccent : (e.value == 0 ? Colors.grey : Colors.redAccent);
                        final latMs = info.uaLatencyMs[e.key] ?? -1;
                        final latLabel = latMs >= 0 ? ' · ${latMs}ms' : '';
                        return Container(
                          margin: const EdgeInsets.only(right: 6, bottom: 4),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.10),
                            border: Border.all(color: color.withValues(alpha: 0.5), width: 0.7),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(e.key,
                                style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold)),
                            const SizedBox(width: 5),
                            Text(e.value == 0 ? '—' : '${e.value}',
                                style: TextStyle(color: color, fontSize: 10)),
                            if (latLabel.isNotEmpty)
                              Text(latLabel,
                                  style: TextStyle(color: color.withValues(alpha: 0.6), fontSize: 9)),
                          ]),
                        );
                      }).toList(),
                    ),
                  ),
                ],

                // ── URLScan.io UAs observés ──────────────────────────────
                if (info.urlscanUas.isNotEmpty) ...[
                  const Divider(height: 20, color: Colors.white12),
                  Row(children: [
                    const Icon(Icons.radar, size: 13, color: Colors.blueAccent),
                    const SizedBox(width: 6),
                    Text(t('src_urlscan_uas'),
                        style: const TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold, fontSize: 11)),
                  ]),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: info.urlscanUas.entries.map((e) {
                        final ok = ScannerService.isScannableHttpCode(e.value);
                        final color = ok ? Colors.greenAccent : (e.value == 0 ? Colors.grey : Colors.redAccent);
                        return Container(
                          margin: const EdgeInsets.only(right: 6, bottom: 4),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.12),
                            border: Border.all(color: color.withValues(alpha: 0.5), width: 0.7),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(e.key,
                                style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.bold)),
                            const SizedBox(height: 2),
                            Text(e.value == 0 ? '—' : '${e.value}',
                                style: TextStyle(color: color.withValues(alpha: 0.8), fontSize: 9)),
                          ]),
                        );
                      }).toList(),
                    ),
                  ),
                ],

                // ── Analyse avancée v6.6.95+ : honeypot / WAF / reco scan ───────
                if (info.isHoneypot || info.hasWaf || info.scanTips.isNotEmpty) ...[
                  const Divider(height: 20, color: Colors.white12),
                  Row(children: [
                    Icon(info.isHoneypot ? Icons.warning_amber_rounded : Icons.auto_awesome,
                         size: 14, color: info.isHoneypot ? Colors.redAccent : Colors.amberAccent),
                    const SizedBox(width: 6),
                    Text(info.isHoneypot ? 'PIÈGE DÉTECTÉ (HONEYPOT)' : 'ANALYSE AVANCÉE & RECOMMANDATIONS',
                         style: TextStyle(
                           color: info.isHoneypot ? Colors.redAccent : Colors.amberAccent,
                           fontWeight: FontWeight.bold, fontSize: 11)),
                  ]),
                  const SizedBox(height: 8),
                  if (info.isHoneypot) Container(
                    padding: const EdgeInsets.all(8),
                    margin: const EdgeInsets.only(bottom: 6),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: Colors.redAccent.withValues(alpha: 0.5)),
                    ),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Portail piège détecté : renvoie un faux token pour tout MAC.',
                           style: TextStyle(color: Colors.redAccent, fontSize: 11, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text('Token : ${info.honeypotToken.length > 42 ? info.honeypotToken.substring(0,42)+"…" : info.honeypotToken}',
                           style: const TextStyle(color: Colors.redAccent, fontSize: 10, fontFamily: 'monospace')),
                    ]),
                  ),
                  if (info.hasWaf)
                    _infoRow(Icons.shield, 'WAF / Protection', info.wafType, Colors.orangeAccent),
                  if (info.contentEndpoint.isNotEmpty)
                    _infoRow(Icons.folder_open, 'Endpoint contenu',
                        Uri.parse(info.contentEndpoint).path, Colors.cyanAccent),
                  if (info.liveChannelsSample > 0)
                    _infoRow(Icons.live_tv, 'Chaînes LIVE détectées',
                        '${info.liveChannelsSample}', Colors.greenAccent),
                  if (!info.isHoneypot) ...[
                    _infoRow(Icons.hub, 'Threads recommandés',
                        '${info.recommendedThreads}', Colors.cyanAccent),
                    if (info.recommendedUa.isNotEmpty)
                      _infoRow(Icons.devices_other, 'UA recommandé',
                          info.recommendedUa, Colors.greenAccent),
                    _infoRow(Icons.vpn_lock,
                        info.recommendedUseProxy ? 'Proxy OBLIGATOIRE' : 'Proxy optionnel',
                        info.recommendedUseProxy ? 'OUI' : 'Non',
                        info.recommendedUseProxy ? Colors.orangeAccent : Colors.white54),
                  ],
                  if (info.scanTips.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    for (final tip in info.scanTips)
                      Padding(
                        padding: const EdgeInsets.only(top: 3, left: 4),
                        child: Text(tip,
                            style: const TextStyle(color: Colors.white70, fontSize: 11)),
                      ),
                  ],
                ],

                // Bouton scanner ce serveur
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () => _goToServerType(_serverCtrl.text.trim(), info: info),
                    icon: Icon(info.isHoneypot ? Icons.warning : Icons.play_arrow, size: 18),
                    label: Text(info.isHoneypot ? 'Scanner quand même (déconseillé)' : t('src_scan_server')),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: info.isHoneypot ? Colors.red[900] : Colors.teal[700],
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value, Color valueColor) =>
      infoRow(icon, label, value, valueColor, labelWidth: 110, fontSize: 12, verticalPadding: 4);
}
