import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'server_type_screen.dart';
import 'server_test_screen.dart';
import 'url_checker_screen.dart';
import 'proxy_screen.dart';
import 'urlscan_screen.dart';
import 'multi_scan_setup_screen.dart';
import '../widgets/info_row.dart';
import '../services/translations.dart';
import '../services/server_info_service.dart';
import '../services/urlscan_service.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/scanner_service.dart';
import 'settings_screen.dart';
import 'mac_generator_screen.dart';
import 'monkey_host_screen.dart';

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

  const SourceScreen({
    super.key,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
  });

  @override
  State<SourceScreen> createState() => _SourceScreenState();
}

class _SourceScreenState extends State<SourceScreen> with SingleTickerProviderStateMixin {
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
  List<UrlScanResult> _foundUrls = [];
  bool _isLoading = false;
  bool _isAnalyzing = false;
  int _analysisGeneration = 0; // incrémenté pour annuler l'analyse en cours
  ServerInfo? _serverInfo;
  final _scanner = ScannerService();

  // ── Favoris ───────────────────────────────────────────────
  List<FavoriteServer> _favorites = [];
  bool _favExpanded = true;

  @override
  void initState() {
    super.initState();
    _loadFavorites();
    _applyPersistedSettings();
  }

  Future<void> _applyPersistedSettings() async {
    final s = await ShammaSettings.load();
    if (!mounted) return;
    final savedName = s[ShammaSettings.kName] as String;
    if (savedName.isNotEmpty) {
      setState(() => _nameCtrl.text = savedName);
    }
    ShammaSettings.apply(s);
  }

  @override
  void dispose() {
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
        SnackBar(content: Text('Export échoué : $e')));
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
            content: Text('✓ ${list.length} favoris importés')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Import échoué : $e')));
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
        semaphore.removeWhere((f) => f is Future);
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
      content: Text('✓ ${_favorites.length} favoris testés'),
      duration: const Duration(seconds: 2),
    ));
  }

  Future<void> _addFavoriteDialog([FavoriteServer? existing]) async {
    final url = existing?.url ?? _serverCtrl.text.trim();
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Entrez d\'abord un URL de serveur.')));
      return;
    }
    final nameCtrl = TextEditingController(
        text: existing?.name ?? Uri.tryParse(url)?.host ?? url);
    String type = existing?.type ?? 'auto';
    String cc = existing?.countryCode ?? '';
    bool hasVpn = existing?.hasVpn ?? false;
    bool hasProxy = existing?.hasProxy ?? false;
    bool has4g5g = existing?.has4g5g ?? false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(existing == null ? '⭐ Ajouter un favori' : '✏️ Modifier le favori'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Nom', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              Text(url, style: const TextStyle(fontSize: 11, color: Colors.grey),
                  overflow: TextOverflow.ellipsis),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: type,
                decoration: const InputDecoration(labelText: 'Type', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'auto',    child: Text('Auto')),
                  DropdownMenuItem(value: 'stalker', child: Text('STALKER / MAG')),
                  DropdownMenuItem(value: 'xtream',  child: Text('XTREAM')),
                ],
                onChanged: (v) => setS(() => type = v ?? 'auto'),
              ),
              const SizedBox(height: 10),
              TextField(
                decoration: const InputDecoration(
                    labelText: 'Code pays (ex: FR)', border: OutlineInputBorder()),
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
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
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
              child: const Text('Sauvegarder'),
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
    try {
      // Timeout global 20 s : évite les serveurs qui bloquent indéfiniment
      final info = await ServerInfoService.analyze(url)
          .timeout(const Duration(seconds: 20));
      if (!mounted || _analysisGeneration != gen) return;
      setState(() { _serverInfo = info; _isAnalyzing = false; });
      _autoFillFavoriteFromAnalysis(url, info);
      // Sauver le meilleur UA pour ce serveur → utilisé en priorité au scan
      if (info.uaCompatibility.isNotEmpty) {
        var greenEntry = info.uaCompatibility.entries.firstWhere(
          (e) => e.value == 200 || e.value == 512 || (e.value > 0 && e.value < 400),
          orElse: () => const MapEntry('', 0),
        );
        // Fallback : 401/403 = serveur répond (Stalker requiert auth)
        if (greenEntry.key.isEmpty) {
          greenEntry = info.uaCompatibility.entries.firstWhere(
            (e) => e.value == 401 || e.value == 403,
            orElse: () => const MapEntry('', 0),
          );
        }
        if (greenEntry.key.isNotEmpty) {
          final host = Uri.tryParse(url.startsWith('http') ? url : 'http://$url')?.host ?? '';
          if (host.isNotEmpty) ScannerService.saveBestUa(host, greenEntry.key);
        }
      }
    } catch (_) {
      if (mounted && _analysisGeneration == gen) setState(() => _isAnalyzing = false);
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
    final proxy = widget.proxyManager.getProxy();
    final reachable = await _scanner.isServerReachable(url, proxy: proxy);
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
      // Candidats préférés : réponse positive
      var candidates = si.uaCompatibility.entries
          .where((e) => e.value == 200 || e.value == 512 || (e.value > 0 && e.value < 400))
          .toList();
      // Fallback : serveur répond mais requiert auth (401/403) — normal sur Stalker
      if (candidates.isEmpty) {
        candidates = si.uaCompatibility.entries
            .where((e) => e.value == 401 || e.value == 403)
            .toList();
      }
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
          title: const Text('Serveur injoignable en direct'),
          content: const Text(
            'Le test n\'a pas pu joindre le serveur directement.\n'
            'Cela arrive souvent avec les portails qui n\'acceptent que le proxy.\n\n'
            'Tu peux quand même lancer le scan.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogCtx), child: const Text('Annuler')),
            TextButton(
              onPressed: () { Navigator.pop(dialogCtx); goToScan(); },
              child: const Text('Continuer quand même'),
            ),
          ],
        ),
      );
    }
  }

  // ── Preflight analyse + lancement depuis la liste URLScan ────────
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
                    child: const Text('Fermer', style: TextStyle(color: Colors.white38, fontSize: 11)),
                  ),
                ]),
                const SizedBox(height: 10),

                if (loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      CircularProgressIndicator(color: Colors.tealAccent, strokeWidth: 2),
                      SizedBox(height: 10),
                      Text('Analyse en cours...', style: TextStyle(color: Colors.white54, fontSize: 12)),
                    ]),
                  )
                else if (info != null)
                  _buildServerInfoPanel(info!)
                else
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Impossible d\'analyser le serveur.', style: TextStyle(color: Colors.orangeAccent)),
                  ),

                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.search, size: 16),
                    label: const Text('LANCER LE SCAN', style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.8)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.cyanAccent,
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

  Future<void> _fetchUrlscan() async {
    _unfocus();
    setState(() { _isLoading = true; _foundUrls = []; });
    final results = await UrlScanService.fetchAll();
    if (!mounted) return;
    setState(() { _foundUrls = results; _isLoading = false; });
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
    String t(String key) => Translations.t(widget.language, key);
    final serverFilled = _serverCtrl.text.trim().isNotEmpty;

    return GestureDetector(
      onTap: _unfocus,
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        appBar: AppBar(
          title: Text(t('server_source')),
          actions: [
            IconButton(
              icon: const Icon(Icons.memory, color: Colors.amberAccent),
              tooltip: 'MAC Generator',
              onPressed: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => const MacGeneratorScreen(),
              )),
            ),
            IconButton(
              icon: const Icon(Icons.radar, color: Colors.cyanAccent),
              tooltip: 'Panel Probe',
              onPressed: () {
                final url = _serverCtrl.text.trim();
                if (url.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Entre d\'abord une URL serveur'),
                    duration: Duration(seconds: 2),
                  ));
                  return;
                }
                Navigator.push(context, MaterialPageRoute(
                  builder: (_) => MonkeyHostScreen(
                    serverUrl: url,
                    language: widget.language,
                    onUseScan: (serverUrl, type) {
                      // Remplir l'URL et naviguer vers le type de scan
                      setState(() => _serverCtrl.text = serverUrl);
                      _analyzeAndGoScan(serverUrl, forcedType: type);
                    },
                  ),
                ));
              },
            ),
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
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Hero header ───────────────────────────────────────────────
                Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF0a1628), Color(0xFF0d2040)],
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.18), width: 1),
                  ),
                  child: Row(children: [
                    Container(
                      width: 40, height: 40,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: const LinearGradient(
                          colors: [Color(0xFF00d4ff), Color(0xFF7B2FBE)],
                        ),
                      ),
                      child: RotationTransition(
                        turns: _radarAnim,
                        child: const Icon(Icons.radar, color: Colors.white, size: 22),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        RichText(text: const TextSpan(
                          style: TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.bold, fontSize: 15, letterSpacing: 1),
                          children: [
                            TextSpan(text: 'SHAMMA', style: TextStyle(color: Color(0xFF00d4ff))),
                            TextSpan(text: '//', style: TextStyle(color: Colors.white38)),
                            TextSpan(text: 'SCANNER', style: TextStyle(color: Colors.white)),
                          ],
                        )),
                        const SizedBox(height: 2),
                        const Text('MAG · Xtream · M3U · Multi-Scan',
                            style: TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 0.5)),
                      ]),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.greenAccent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.5), width: 0.8),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Container(width: 6, height: 6,
                          decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.greenAccent)),
                        const SizedBox(width: 5),
                        const Text('ACTIF', style: TextStyle(color: Colors.greenAccent, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                      ]),
                    ),
                  ]),
                ),

                // ── Outils exclusifs ──────────────────────────────────────────
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text('OUTILS EXCLUSIFS', style: TextStyle(color: Colors.white30, fontSize: 10, letterSpacing: 1.5, fontWeight: FontWeight.bold)),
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
                  accentColor: Colors.cyanAccent,
                  icon: Icons.radar,
                  iconBg: const Color(0xFF003a3a),
                  title: 'URL // SCAN',
                  subtitle: 'Recherche IPTV automatique · MAG/Xtream',
                  badge: 'RADAR',
                  badgeColor: Colors.cyanAccent,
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
                const SizedBox(height: 8),
                _toolCard(
                  accentColor: Colors.tealAccent,
                  icon: Icons.link_rounded,
                  iconBg: const Color(0xFF00302a),
                  title: 'URL // CHECKER',
                  subtitle: 'Analyse portail · Détection type · M3U',
                  badge: 'ANALYSE',
                  badgeColor: Colors.tealAccent,
                  onTap: () {
                    _unfocus();
                    Navigator.push(context, MaterialPageRoute(
                      builder: (_) => UrlCheckerScreen(
                        language: widget.language,
                        aiManager: widget.aiManager,
                        telegram: widget.telegram,
                        proxyManager: widget.proxyManager,
                      ),
                    ));
                  },
                ),
                const SizedBox(height: 8),
                _toolCard(
                  accentColor: const Color(0xFF7B2FBE),
                  icon: Icons.blur_on,
                  iconBg: const Color(0xFF1e0a3a),
                  title: 'MULTI // SCAN',
                  subtitle: 'N serveurs simultanés · Parallèle · Brute',
                  badge: 'SCAN',
                  badgeColor: const Color(0xFF9B5FDE),
                  onTap: () {
                    _unfocus();
                    Navigator.push(context, MaterialPageRoute(
                      builder: (_) => MultiScanSetupScreen(
                        language: widget.language,
                        aiManager: widget.aiManager,
                        telegram: widget.telegram,
                        proxyManager: widget.proxyManager,
                        scannerName: _nameCtrl.text.trim().isNotEmpty ? _nameCtrl.text.trim() : 'Multi-Scan',
                      ),
                    ));
                  },
                ),

                const Divider(height: 32),

                // ── Favoris ───────────────────────────────────
                _buildFavoritesSection(t),

                const Divider(height: 32),

                // ── Section 1 : Saisie manuelle ───────────────
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text('SAISIE MANUELLE',
                      style: TextStyle(color: Colors.white30, fontSize: 10, letterSpacing: 1.5, fontWeight: FontWeight.bold)),
                ),

                // ── Carte TARGET // SERVER ─────────────────────
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF0d1a2a),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    // Header carte
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: Colors.cyanAccent.withValues(alpha: 0.04),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
                        border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.05))),
                      ),
                      child: Row(children: [
                        Container(
                          width: 32, height: 32,
                          decoration: BoxDecoration(
                            color: Colors.cyanAccent.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.dns_rounded, color: Colors.cyanAccent, size: 17),
                        ),
                        const SizedBox(width: 10),
                        const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('TARGET // SERVER',
                              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold,
                                  fontSize: 12, letterSpacing: 0.5, fontFamily: 'monospace')),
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
                              borderSide: const BorderSide(color: Colors.cyanAccent, width: 1.2),
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
                            labelText: 'Nom du Scanner',
                            labelStyle: const TextStyle(fontSize: 12, color: Colors.white38),
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.04),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(color: Colors.cyanAccent, width: 1.5),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(color: Colors.cyanAccent, width: 1.8),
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
                                  borderSide: const BorderSide(color: Colors.cyanAccent, width: 1.2),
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
                                  borderSide: const BorderSide(color: Colors.cyanAccent, width: 1.2),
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

                        // Boutons Analyser / Valider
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
                                  const Text('Annuler', style: TextStyle(fontSize: 13, color: Colors.orangeAccent)),
                                ] else
                                  const Text('Analyser', style: TextStyle(fontSize: 13)),
                              ]),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _isAnalyzing ? Colors.orangeAccent : Colors.cyanAccent,
                                side: BorderSide(color: _isAnalyzing
                                    ? Colors.orangeAccent.withValues(alpha: 0.6)
                                    : Colors.cyanAccent.withValues(alpha: serverFilled ? 0.5 : 0.2)),
                                backgroundColor: _isAnalyzing
                                    ? Colors.orange.withValues(alpha: 0.06)
                                    : Colors.cyanAccent.withValues(alpha: serverFilled ? 0.07 : 0.0),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: serverFilled ? () => _analyzeAndGoScan(_serverCtrl.text.trim()) : null,
                              icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                              label: Text(t('validate'), style: const TextStyle(fontSize: 13)),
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
                            label: const Text('Tester directement (Xtream)', style: TextStyle(fontSize: 13)),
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

                const SizedBox(height: 20),

                // ── Section 2 : urlscan.io ────────────────────
                Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [const Color(0xFF0d1a2a), const Color(0xFF0a1535)],
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.25)),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    // Header
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: Colors.blueAccent.withValues(alpha: 0.05),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
                        border: Border(bottom: BorderSide(color: Colors.blueAccent.withValues(alpha: 0.1))),
                      ),
                      child: Row(children: [
                        Container(
                          width: 32, height: 32,
                          decoration: BoxDecoration(
                            color: Colors.blueAccent.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.travel_explore, color: Colors.blueAccent, size: 17),
                        ),
                        const SizedBox(width: 10),
                        const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('URLSCAN // IO',
                              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold,
                                  fontSize: 12, letterSpacing: 0.5, fontFamily: 'monospace')),
                          SizedBox(height: 1),
                          Text('Recherche automatique · Stalker / MAG / Xtream',
                              style: TextStyle(color: Colors.white30, fontSize: 10)),
                        ]),
                      ]),
                    ),
                    // Corps
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        ElevatedButton.icon(
                          onPressed: _isLoading ? null : _fetchUrlscan,
                          icon: _isLoading
                              ? const SizedBox(width: 17, height: 17,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.radar, size: 19),
                          label: Text(
                            _isLoading ? 'Recherche en cours...' : 'Lancer la recherche urlscan.io',
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF1565c0),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            side: BorderSide(color: Colors.blueAccent.withValues(alpha: 0.4)),
                          ),
                        ),
                        if (!_isLoading && _foundUrls.isEmpty)
                          const Padding(
                            padding: EdgeInsets.only(top: 10),
                            child: Text('Appuyez pour rechercher des portails IPTV.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.white24, fontSize: 10)),
                          ),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(height: 12),

                if (_foundUrls.isNotEmpty) ...[
                  // ── Bandeau résultat ──────────────────────────────────────
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.green.withValues(alpha: 0.1),
                      border: Border.all(color: Colors.green.withValues(alpha: 0.4)),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(children: [
                      const Icon(Icons.check_circle_outline, color: Colors.green, size: 16),
                      const SizedBox(width: 8),
                      Text(
                        '${_foundUrls.length} portails  •  '
                        '${_foundUrls.where((r) => r.hasSlashC).length} /c/  •  '
                        '${_foundUrls.where((r) => r.status == "200").length} OK',
                        style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 8),
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _foundUrls.length,
                    itemBuilder: (context, index) => _buildUrlCard(_foundUrls[index]),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Section Favoris ───────────────────────────────────────────

  Widget _buildFavoritesSection(String Function(String) t) {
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
              Text('FAVORIS (${_favorites.length})',
                  style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 13)),
              const Spacer(),
              // Export
              IconButton(
                tooltip: 'Exporter (JSON)',
                icon: const Icon(Icons.upload_outlined, size: 18, color: Colors.white54),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: _favorites.isEmpty ? null : _exportFavorites,
              ),
              // Import
              IconButton(
                tooltip: 'Importer (JSON)',
                icon: const Icon(Icons.download_outlined, size: 18, color: Colors.white54),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: _importFavorites,
              ),
              // Tester tous
              IconButton(
                tooltip: 'Tester tous les favoris',
                icon: const Icon(Icons.science_outlined, size: 18, color: Colors.cyanAccent),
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
                  child: const Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.add, size: 14, color: Colors.amber),
                    SizedBox(width: 3),
                    Text('Ajouter', style: TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.bold)),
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
          if (_favorites.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Text('Aucun favori. Entrez un serveur et appuyez sur + Ajouter.',
                  style: TextStyle(color: Colors.white38, fontSize: 12)),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _favorites.length,
              separatorBuilder: (_, __) => const Divider(height: 1, color: Colors.white10),
              itemBuilder: (_, i) => _buildFavCard(_favorites[i]),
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
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(fav.name,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
                  overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              Wrap(spacing: 0, runSpacing: 3, children: [
                badge(typeLabel, typeColor),
                if (fav.hasVpn)   badge('VPN', Colors.cyanAccent),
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

  // ── Carte URLScan enrichie ─────────────────────────────────────

  Widget _buildUrlCard(UrlScanResult r) {
    final statusColor = () {
      final c = int.tryParse(r.status) ?? 0;
      if (c == 200) return Colors.greenAccent;
      if (c >= 400 && c < 500) return Colors.orange;
      if (c >= 500) return Colors.redAccent;
      if (c > 200 && c < 400) return Colors.cyanAccent;
      return Colors.grey;
    }();
    final dateStr = r.scannedAt != null ? () {
      final diff = DateTime.now().difference(r.scannedAt!).inDays;
      if (diff == 0) return 'aujourd\'hui';
      if (diff == 1) return 'hier';
      return 'il y a $diff j';
    }() : '';

    return GestureDetector(
      onTap: () => _analyzeAndGoScan(r.baseServer),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF0D1A26),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: r.hasSlashC ? Colors.greenAccent.withValues(alpha: 0.35) : Colors.white12,
            width: r.hasSlashC ? 0.8 : 0.5,
          ),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Ligne 1 : domaine + badges
          Row(children: [
            Expanded(child: Text(
              r.domain,
              style: TextStyle(
                color: r.hasSlashC ? Colors.greenAccent : Colors.white,
                fontWeight: FontWeight.bold, fontSize: 13, fontFamily: 'monospace',
              ),
              overflow: TextOverflow.ellipsis,
            )),
            // Status badge
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.15),
                border: Border.all(color: statusColor.withValues(alpha: 0.5), width: 0.6),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(r.status, style: TextStyle(color: statusColor, fontSize: 9, fontWeight: FontWeight.bold)),
            ),
            if (r.hasSlashC) ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.greenAccent.withValues(alpha: 0.1),
                  border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.4), width: 0.6),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text('/c/', style: TextStyle(color: Colors.greenAccent, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
            ],
            if (r.url.startsWith('https')) ...[
              const SizedBox(width: 4),
              const Icon(Icons.lock_outline, size: 11, color: Colors.tealAccent),
            ],
            const SizedBox(width: 6),
            const Icon(Icons.arrow_forward_ios, size: 11, color: Colors.blueAccent),
          ]),
          const SizedBox(height: 3),
          // Ligne 2 : URL base
          Text(r.baseServer,
              style: const TextStyle(color: Color(0xFF607080), fontSize: 10, fontFamily: 'monospace'),
              overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          // Ligne 3 : infos compactes
          Wrap(spacing: 10, runSpacing: 3, children: [
            if (r.ip != null)
              _miniInfo(Icons.router, r.ip!, const Color(0xFF4488AA)),
            if (r.country != null)
              _miniInfo(Icons.flag_outlined, r.country!, const Color(0xFF8899AA)),
            if (r.asnName != null && r.asnName!.isNotEmpty)
              _miniInfo(Icons.cloud_outlined,
                r.asnName!.length > 20 ? '${r.asnName!.substring(0, 20)}…' : r.asnName!,
                Colors.blueAccent),
            if (r.serverSoftware != null && r.serverSoftware!.isNotEmpty)
              _miniInfo(Icons.dns_outlined, r.serverSoftware!, Colors.amberAccent),
            if (r.port != null && r.port != 80 && r.port != 443)
              _miniInfo(Icons.settings_ethernet, ':${r.port}', Colors.purpleAccent),
            if (dateStr.isNotEmpty)
              _miniInfo(Icons.schedule, dateStr, const Color(0xFF556677)),
          ]),
        ]),
      ),
    );
  }

  Widget _miniInfo(IconData icon, String label, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 10, color: color),
      const SizedBox(width: 3),
      Text(label, style: TextStyle(color: color, fontSize: 9, fontFamily: 'monospace')),
    ],
  );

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

    // Couleur code HTTP
    final httpColor = info.httpStatus == 200 || info.httpStatus == 404 || info.httpStatus == 512
        ? Colors.greenAccent
        : info.httpStatus >= 400
            ? Colors.redAccent
            : info.httpStatus > 0
                ? Colors.orangeAccent
                : Colors.grey;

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
              const Text('ANALYSE DU SERVEUR',
                  style: TextStyle(color: Colors.tealAccent, fontWeight: FontWeight.bold, fontSize: 13)),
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
                _infoRow(Icons.router, 'IP', info.ip, Colors.cyanAccent),
                _infoRow(Icons.speed, 'Latence',
                    info.latencyMs >= 0 ? '${info.latencyMs} ms' : 'N/A', latColor),
                _infoRow(Icons.dns, 'Serveur HTTP', info.serverSoftware, Colors.white70),
                if (info.httpStatus > 0)
                  _infoRow(Icons.http, 'Code HTTP', '${info.httpStatus}', httpColor),
                if (info.openPorts.isNotEmpty)
                  _infoRow(Icons.settings_ethernet, 'Ports ouverts',
                      info.openPorts.join('  •  '), Colors.greenAccent),

                const Divider(height: 20, color: Colors.white12),

                // Géo
                _infoRow(Icons.flag, 'Pays',
                    '$flag  ${info.country} (${info.countryCode})', Colors.white),
                _infoRow(Icons.location_city, 'Ville',
                    '${info.city}, ${info.region}', Colors.white70),
                _infoRow(Icons.business, 'FAI', info.isp, Colors.white60),
                if (info.org != info.isp && info.org != '?')
                  _infoRow(Icons.corporate_fare, 'Organisation', info.org, Colors.white54),
                _infoRow(Icons.access_time, 'Fuseau', info.timezone, Colors.white54),

                // Xtream details
                if (info.detectedType == 'xtream') ...[
                  const Divider(height: 20, color: Colors.white12),
                  if (info.activeCons != null || info.maxCons != null)
                    _infoRow(Icons.people, 'Connexions actives',
                        '${info.activeCons ?? '?'} / ${info.maxCons ?? '?'}',
                        (info.activeCons ?? 0) > 0 ? Colors.orangeAccent : Colors.greenAccent),
                  if (info.xtreamTime != null)
                    _infoRow(Icons.watch_later_outlined, 'Heure serveur',
                        info.xtreamTime!, Colors.white60),
                  if (info.xtreamTimezone != null)
                    _infoRow(Icons.public, 'TZ Xtream',
                        info.xtreamTimezone!, Colors.white54),
                ],

                // MAG/Stalker details
                if (info.detectedType == 'mag') ...[
                  const Divider(height: 20, color: Colors.white12),
                  if (info.detectedPortalPath.isNotEmpty)
                    _infoRow(Icons.link, 'Portail détecté',
                        info.detectedPortalPath, Colors.cyanAccent),
                  if (info.portalVersion.isNotEmpty)
                    _infoRow(Icons.info_outline, 'Version portail',
                        info.portalVersion, Colors.white60),
                ],

                // ── Matrice UA MAG ──────────────────────────────
                if (info.uaCompatibility.isNotEmpty) ...[
                  const Divider(height: 20, color: Colors.white12),
                  Row(children: [
                    const Icon(Icons.devices, size: 13, color: Colors.cyanAccent),
                    const SizedBox(width: 6),
                    const Text('COMPATIBILITÉ USER-AGENT',
                        style: TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold, fontSize: 11)),
                  ]),
                  const SizedBox(height: 8),
                  if (info.portalVersion.isNotEmpty && info.detectedType != 'mag')
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text('Version portail : ${info.portalVersion}',
                          style: const TextStyle(fontSize: 11, color: Colors.white54)),
                    ),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: info.uaCompatibility.entries.map((e) {
                        final ok = e.value == 200 || e.value == 512 || (e.value > 0 && e.value < 400);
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
                    const Text('URLSCAN.IO — UAs OBSERVÉS',
                        style: TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold, fontSize: 11)),
                  ]),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: info.urlscanUas.entries.map((e) {
                        final ok = e.value == 200 || e.value == 512 || (e.value > 0 && e.value < 400);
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

                // Bouton scanner ce serveur
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () => _goToServerType(_serverCtrl.text.trim(), info: info),
                    icon: const Icon(Icons.play_arrow, size: 18),
                    label: const Text('Scanner ce serveur'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.teal[700],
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
