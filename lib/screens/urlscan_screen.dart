import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/translations.dart';
import '../services/urlscan_service.dart';
import '../services/server_info_service.dart';
import '../services/scanner_service.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import 'server_type_screen.dart';
import 'multi_scan_setup_screen.dart';

class UrlScanScreen extends StatefulWidget {
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;
  /// Mode « picker » : si fourni, le bouton SCANNER d'un résultat ne lance
  /// pas le flux ServerTypeScreen mais retourne l'URL sélectionnée à l'appelant
  /// (utilisé par le menu d'accueil pour choisir une URL à donner à Panelhost).
  final void Function(String url)? onPick;

  const UrlScanScreen({
    super.key,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    this.onPick,
  });

  @override
  State<UrlScanScreen> createState() => _UrlScanScreenState();
}

class _UrlScanScreenState extends State<UrlScanScreen> {
  String t(String key) => Translations.t(widget.language, key);

  List<UrlScanResult> _results = [];
  bool _loading = false;
  String _status = '';
  List<String> _errors = [];
  String _filter = 'all';
  String _search = '';
  String? _filterCountry;
  String? _filterPort;
  final _searchCtrl = TextEditingController();
  // Sources sélectionnées (vide = toutes = Multi-Panel)
  final Set<String> _selectedSources = {};

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true; _results = []; _errors = [];
      _status = 'Lancement des 7 recherches URLScan...';
      _filterCountry = null; _filterPort = null;
    });
    final results = await UrlScanService.fetchAll(
      selectedNames: _selectedSources.isEmpty ? null : _selectedSources.toList(),
      onSourceDone: (name, count) {
        if (mounted) setState(() => _status = '✓ $name — $count résultats');
      },
      onError: (err) {
        if (mounted) setState(() => _errors.add(err));
      },
    );
    if (mounted) {
      setState(() {
        _results = results;
        _loading = false;
        _status = '${results.length} serveurs trouvés — ${results.where((r) => r.hasSlashC).length} avec /c/';
      });
    }
  }

  List<UrlScanResult> get _filtered {
    var list = _results;
    if (_filter == 'slashc') list = list.where((r) => r.hasSlashC).toList();
    else if (_filter == '200') list = list.where((r) => r.status == '200').toList();
    else if (_filter == '512') list = list.where((r) => r.status == '512').toList();
    else if (_filter == '404') list = list.where((r) => r.status == '404').toList();
    else if (_filter == 'other') list = list.where((r) => !r.hasSlashC).toList();
    if (_filterCountry != null) list = list.where((r) => r.country == _filterCountry).toList();
    if (_filterPort != null) {
      final p = int.tryParse(_filterPort!);
      list = list.where((r) => r.port == p).toList();
    }
    if (_search.isNotEmpty) {
      final q = _search.toLowerCase();
      list = list.where((r) =>
        r.domain.toLowerCase().contains(q) ||
        r.url.toLowerCase().contains(q) ||
        (r.ip ?? '').contains(q) ||
        (r.asnName ?? '').toLowerCase().contains(q) ||
        (r.country ?? '').toLowerCase().contains(q)
      ).toList();
    }
    return list;
  }

  /// Pays disponibles dans les résultats courants
  List<String> get _availableCountries {
    final set = <String>{};
    for (final r in _results) { if (r.country != null) set.add(r.country!); }
    final list = set.toList()..sort();
    return list;
  }

  /// Ports disponibles dans les résultats courants
  List<int> get _availablePorts {
    final set = <int>{};
    for (final r in _results) { if (r.port != null) set.add(r.port!); }
    final list = set.toList()..sort();
    return list;
  }

  Color _statusColor(String s) {
    if (s == '512') return Theme.of(context).colorScheme.primary;   // Stalker portal confirmé
    if (s == '404') return Colors.orangeAccent; // Serveur vivant, mauvais chemin
    final code = int.tryParse(s) ?? 0;
    if (code == 200) return Colors.greenAccent;
    if (code >= 400 && code < 500) return Colors.orange;
    if (code >= 500) return Colors.redAccent;
    if (code > 200 && code < 400) return Theme.of(context).colorScheme.primary;
    return Colors.grey;
  }

  String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String _daysAgo(DateTime dt) {
    final diff = DateTime.now().difference(dt).inDays;
    if (diff == 0) return t('us_today');
    if (diff == 1) return t('us_yesterday');
    return t('us_days_ago').replaceAll('%n', '$diff');
  }

  void _copyUrl(String url) {
    Clipboard.setData(ClipboardData(text: url));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(t('us_url_copied')), duration: const Duration(seconds: 1)),
    );
  }

  void _useAsServer(UrlScanResult r) {
    // Mode picker : on retourne l'URL au lieu de lancer le preflight+scan.
    if (widget.onPick != null) {
      widget.onPick!(r.baseServer);
      Navigator.pop(context);
      return;
    }
    _preflightAndScan(r);
  }

  Future<void> _preflightAndScan(UrlScanResult r) async {
    ServerInfo? info;
    bool loading = true;

    void goScan(BuildContext sheetCtx) {
      Navigator.pop(sheetCtx);
      final String? preType = info?.suggestedScanType;
      final String? prePortal = info?.detectedPortalPath.isNotEmpty == true
          ? info!.detectedPortalPath : null;
      Navigator.push(context, MaterialPageRoute(
        builder: (_) => ServerTypeScreen(
          server: r.baseServer,
          language: widget.language,
          aiManager: widget.aiManager,
          telegram: widget.telegram,
          proxyManager: widget.proxyManager,
          scannerName: 'URLScan',
          initialType: preType,
          initialPortalEndpoint: prePortal,
        ),
      ));
    }

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          // Lance l'analyse au premier build
          if (loading && info == null) {
            ServerInfoService.analyze(r.baseServer).then((result) {
              if (ctx.mounted) setModal(() { info = result; loading = false; });
            }).catchError((_) {
              if (ctx.mounted) setModal(() => loading = false);
            });
          }

          return SafeArea(
            child: Padding(
              padding: MediaQuery.of(ctx).viewInsets.add(const EdgeInsets.all(16)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                // ── Poignée ───────────────────────────────────────────
                Container(width: 36, height: 4,
                  decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                const SizedBox(height: 12),
                // ── En-tête ──────────────────────────────────────────
                Row(children: [
                  const Icon(Icons.radar, color: Colors.tealAccent, size: 16),
                  const SizedBox(width: 8),
                  Expanded(child: Text(
                    r.domain,
                    style: const TextStyle(color: Colors.tealAccent, fontWeight: FontWeight.bold, fontSize: 13),
                    overflow: TextOverflow.ellipsis,
                  )),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(t('us_close'), style: const TextStyle(color: Colors.white38, fontSize: 12)),
                  ),
                ]),
                Text(r.baseServer,
                  style: const TextStyle(color: Colors.white38, fontSize: 10, fontFamily: 'monospace'),
                  overflow: TextOverflow.ellipsis),
                const SizedBox(height: 12),

                // ── Contenu analyse ──────────────────────────────────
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
                  _buildPreflightInfo(info!)
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(t('us_analyze_failed'), style: const TextStyle(color: Colors.orangeAccent, fontSize: 12)),
                  ),

                const SizedBox(height: 14),

                // ── Bouton scanner ───────────────────────────────────
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.search, size: 16),
                    label: Text(t('us_launch_scan'), style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.8)),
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

  Widget _buildPreflightInfo(ServerInfo info) {
    final flag = ServerInfoService.flagEmoji(info.countryCode);

    // Type portail
    final String typeLabel;
    final Color typeColor;
    if (info.panelSoftware.isNotEmpty) {
      typeLabel = info.panelSoftware.toUpperCase(); typeColor = Colors.teal;
    } else if (info.detectedType == 'xtream') {
      typeLabel = 'XTREAM'; typeColor = Colors.deepPurple;
    } else if (info.detectedType == 'mag') {
      typeLabel = 'MAG/STALKER'; typeColor = Colors.blue;
    } else {
      typeLabel = info.httpStatus > 0 ? 'HTTP ${info.httpStatus}' : 'INCONNU';
      typeColor = info.httpStatus > 0 && info.httpStatus < 400 ? Colors.orange : Colors.grey;
    }

    // Statut global plus précis : ACTIF seulement si un portail IPTV vivant
    // est détecté, BLOQUÉ si WAF, INACTIF si timeout.
    String statusLabel;
    Color statusColor;
    final code = info.httpStatus;
    final hasPortal = info.detectedType == 'mag' || info.detectedType == 'xtream' ||
                      info.detectedPortalPath.isNotEmpty || info.panelSoftware.isNotEmpty;
    // Portail détecté = vérité terrain : ACTIF même si la racine renvoie
    // 401/403/404/5xx (fréquent derrière un front CDN ou sur Ministra).
    if (hasPortal) {
      statusLabel = info.latencyMs > 3000 ? 'ACTIF (LENT)' : 'ACTIF';
      statusColor = info.latencyMs > 3000 ? Colors.yellowAccent : Colors.greenAccent;
    } else if (code == 0 || code == -1) {
      statusLabel = 'INACTIF'; statusColor = Colors.redAccent;
    } else if (code == 401 || code == 403 || code == 407) {
      statusLabel = 'BLOQUÉ'; statusColor = Colors.orange;
    } else if (code == 429 || code == 503) {
      statusLabel = 'RATE-LIMIT'; statusColor = Colors.amber;
    } else if (code >= 500) {
      statusLabel = 'ERREUR'; statusColor = Colors.redAccent;
    } else {
      statusLabel = 'INCERTAIN'; statusColor = Colors.white54;
    }
    final latColor = info.latencyMs < 0 ? Colors.grey
      : info.latencyMs < 300 ? Colors.greenAccent
      : info.latencyMs < 800 ? Colors.orangeAccent : Colors.redAccent;
    final httpColor = switch (ScannerService.colorBucketForHttpCode(info.httpStatus)) {
      'ok'        => Colors.greenAccent,
      'transient' => Colors.orangeAccent,
      'error'     => Colors.redAccent,
      _           => Colors.grey,
    };

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0A1520),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.teal.withValues(alpha: 0.4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // En-tête
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.teal.withValues(alpha: 0.12),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
          ),
          child: Row(children: [
            const Icon(Icons.analytics_outlined, color: Colors.tealAccent, size: 14),
            const SizedBox(width: 6),
            Text(t('us_server_analysis'),
              style: const TextStyle(color: Colors.tealAccent, fontWeight: FontWeight.bold, fontSize: 11, letterSpacing: 0.8)),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.15),
                border: Border.all(color: statusColor),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(statusLabel,
                style: TextStyle(color: statusColor, fontSize: 9, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: typeColor, borderRadius: BorderRadius.circular(3)),
              child: Text(typeLabel, style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold)),
            ),
          ]),
        ),
        // Corps
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            _infoRowPreflight(Icons.router, 'IP', info.ip, Theme.of(context).colorScheme.primary),
            _infoRowPreflight(Icons.speed, 'Latence', info.latencyMs >= 0 ? '${info.latencyMs} ms' : 'N/A', latColor),
            _infoRowPreflight(Icons.dns, 'Serveur', info.serverSoftware, Colors.white70),
            _infoRowPreflight(Icons.http, 'HTTP',
                '${info.httpStatus}${info.reachedViaProxy ? "  ·  VIA PROXY" : ""}',
                info.reachedViaProxy ? Colors.purpleAccent : httpColor),
            const Divider(height: 12, color: Colors.white10),
            _infoRowPreflight(Icons.flag, 'Pays', '$flag  ${info.country} (${info.countryCode})', Colors.white),
            _infoRowPreflight(Icons.location_city, 'Ville', '${info.city}, ${info.region}', Colors.white70),
            _infoRowPreflight(Icons.business, 'FAI', info.isp, Colors.white60),
            if (info.detectedType == 'xtream' && (info.activeCons != null || info.maxCons != null)) ...[
              const Divider(height: 12, color: Colors.white10),
              _infoRowPreflight(Icons.people, 'Connexions', '${info.activeCons ?? '?'} / ${info.maxCons ?? '?'}',
                (info.activeCons ?? 0) > 0 ? Colors.orangeAccent : Colors.greenAccent),
            ],
            if (info.detectedType == 'mag' && info.detectedPortalPath.isNotEmpty) ...[
              Divider(height: 12, color: Colors.white10),
              _infoRowPreflight(Icons.link, 'Portail', info.detectedPortalPath, Theme.of(context).colorScheme.primary),
              if (info.portalVersion.isNotEmpty)
                _infoRowPreflight(Icons.info_outline, 'Version', info.portalVersion, Colors.white60),
            ],
            if (info.openPorts.isNotEmpty)
              _infoRowPreflight(Icons.settings_ethernet, 'Ports', info.openPorts.join('  •  '), Colors.greenAccent),
          ]),
        ),
      ]),
    );
  }

  Widget _infoRowPreflight(IconData icon, String label, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Icon(icon, size: 12, color: color.withValues(alpha: 0.7)),
        const SizedBox(width: 6),
        SizedBox(width: 72, child: Text(label, style: const TextStyle(color: Colors.white38, fontSize: 10))),
        Expanded(child: Text(value,
          style: TextStyle(color: color, fontSize: 10, fontFamily: 'monospace', fontWeight: FontWeight.w600),
          overflow: TextOverflow.ellipsis)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    final slashCCount = _results.where((r) => r.hasSlashC).length;
    final okCount = _results.where((r) => r.status == '200').length;
    final stalkerCount = _results.where((r) => r.status == '512').length;
    final notFoundCount = _results.where((r) => r.status == '404').length;

    return Scaffold(      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        iconTheme: const IconThemeData(color: Colors.white70),
        title: Row(children: [
          Icon(Icons.radar, color: Theme.of(context).colorScheme.primary, size: 20),
          SizedBox(width: 8),
          Text(t('urlscan_title'), style: TextStyle(fontSize: 16, color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold)),
        ]),
        actions: [
          if (_results.isNotEmpty) ...[
            IconButton(
              icon: Stack(alignment: Alignment.topRight, children: [
                const Icon(Icons.tune, size: 20),
                if (_selectedSources.isNotEmpty)
                  Positioned(
                    top: 0, right: 0,
                    child: Container(
                      width: 7, height: 7,
                      decoration: BoxDecoration(color: Theme.of(context).colorScheme.primary, shape: BoxShape.circle),
                    ),
                  ),
              ]),
              onPressed: () => _showSourceSheet(),
              tooltip: 'Sources',
            ),
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: _loading ? null : _fetch,
              tooltip: 'Relancer',
            ),
          ],
        ],
      ),
      body: LayoutBuilder(builder: (ctx, c) {
        final inner = Column(children: [
        // ── Barre de statut ──────────────────────────────────────────────────
        Container(
          width: double.infinity,
          color: const Color(0xFF0A1520),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(children: [
            if (_loading)
              SizedBox(width: 12, height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.5, color: Theme.of(context).colorScheme.primary)),
            if (_loading) const SizedBox(width: 8),
            Expanded(
              child: Text(_status, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 11, fontFamily: 'monospace')),
            ),
          ]),
        ),

        // ── Bouton fetch (si rien chargé) ────────────────────────────────────
        if (_results.isEmpty && !_loading)
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.radar, size: 56, color: Colors.cyan),
                  const SizedBox(height: 14),
                  Text(t('us_search_hint'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70, fontSize: 14)),
                  const SizedBox(height: 20),
                  // ── Sélecteur de sources ─────────────────────────
                  _buildSourceSelector(),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _fetch,
                      icon: const Icon(Icons.search),
                      label: Text(_selectedSources.isEmpty
                          ? 'Lancer (${UrlScanService.searches.length} sources)'
                          : 'Lancer (${_selectedSources.length} source${_selectedSources.length > 1 ? "s" : ""})'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.cyan[800],
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

        // ── Spinner de chargement ────────────────────────────────────────────
        if (_loading && _results.isEmpty)
          Expanded(child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              CircularProgressIndicator(color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 16),
              Text(t('sf_channels_loading'), style: const TextStyle(color: Colors.white54)),
            ]),
          )),

        // ── Résultats ────────────────────────────────────────────────────────
        if (_results.isNotEmpty) ...[
          Container(
            color: const Color(0xFF0A1520),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // Stats rapides
              Row(children: [
                _statBadge('Total', _results.length, Theme.of(context).colorScheme.primary),
                const SizedBox(width: 6),
                _statBadge('/c/', slashCCount, Colors.greenAccent),
                const SizedBox(width: 6),
                _statBadge('200', okCount, Colors.green),
                if (stalkerCount > 0) ...[
                  SizedBox(width: 6),
                  _statBadge('512', stalkerCount, Theme.of(context).colorScheme.primary),
                ],
                if (notFoundCount > 0) ...[
                  const SizedBox(width: 6),
                  _statBadge('404', notFoundCount, Colors.orangeAccent),
                ],
                const Spacer(),
                if (_loading)
                  SizedBox(width: 12, height: 12,
                    child: CircularProgressIndicator(strokeWidth: 1.5, color: Theme.of(context).colorScheme.primary)),
                if (!_loading) ...[
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: () => Navigator.push(context, MaterialPageRoute(
                      builder: (_) => MultiScanSetupScreen(
                        language: widget.language,
                        aiManager: widget.aiManager,
                        telegram: widget.telegram,
                        proxyManager: widget.proxyManager,
                        scannerName: 'Multi-URLScan',
                        urlScanResults: _results,
                      ),
                    )),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(colors: [Color(0xFF004C8A), Color(0xFF0070D0)]),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.blur_on, color: Colors.white, size: 13),
                        const SizedBox(width: 4),
                        Text(t('urlscan_multiscan'), style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                      ]),
                    ),
                  ),
                ],
              ]),
              const SizedBox(height: 6),
              // Filtres principaux
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  _filterChip('all',    'Tous',    _results.length,              Theme.of(context).colorScheme.primary),
                  _filterChip('slashc', '/c/',     slashCCount,                  Colors.greenAccent),
                  _filterChip('200',    '200 OK',  okCount,                      Colors.green),
                  if (stalkerCount > 0)
                    _filterChip('512', 'Stalker 512', stalkerCount,              Theme.of(context).colorScheme.primary),
                  if (notFoundCount > 0)
                    _filterChip('404', '404 Actif',  notFoundCount,              Colors.orangeAccent),
                  _filterChip('other',  'Autres',  _results.length - slashCCount, Colors.orange),
                ]),
              ),
              const SizedBox(height: 6),
              // Filtres pays + port
              Row(children: [
                // Filtre pays
                Expanded(child: _buildDropdown(
                  icon: Icons.flag_outlined,
                  hint: 'Pays',
                  value: _filterCountry,
                  items: _availableCountries,
                  onChanged: (v) => setState(() => _filterCountry = v),
                )),
                const SizedBox(width: 6),
                // Filtre port
                Expanded(child: _buildDropdown(
                  icon: Icons.settings_ethernet,
                  hint: 'Port',
                  value: _filterPort,
                  items: _availablePorts.map((p) => p.toString()).toList(),
                  onChanged: (v) => setState(() => _filterPort = v),
                )),
                const SizedBox(width: 6),
                // Reset filtres
                if (_filterCountry != null || _filterPort != null)
                  GestureDetector(
                    onTap: () => setState(() { _filterCountry = null; _filterPort = null; }),
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.red.withValues(alpha: 0.4), width: 0.7),
                      ),
                      child: const Icon(Icons.close, size: 14, color: Colors.redAccent),
                    ),
                  ),
              ]),
              const SizedBox(height: 6),
              // Recherche
              TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _search = v),
                style: const TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'monospace'),
                decoration: InputDecoration(
                  hintText: 'Filtrer par domaine, IP, hébergeur, pays…',
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 11),
                  prefixIcon: const Icon(Icons.search, size: 16, color: Colors.white38),
                  suffixIcon: _search.isNotEmpty
                      ? IconButton(icon: const Icon(Icons.clear, size: 16), onPressed: () { _searchCtrl.clear(); setState(() => _search = ''); })
                      : null,
                  filled: true,
                  fillColor: const Color(0xFF111E2B),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide.none),
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  isDense: true,
                ),
              ),
              // Résumé filtre actif
              if (filtered.length != _results.length)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('${filtered.length} / ${_results.length}',
                      style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ),
            ]),
          ),
          // Liste
          Expanded(
            child: filtered.isEmpty
              ? Center(child: Text(t('us_no_results'), style: const TextStyle(color: Colors.white38)))
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
                  itemCount: filtered.length,
                  itemBuilder: (_, i) => _buildResultCard(filtered[i]),
                ),
          ),
          // Erreurs
          if (_errors.isNotEmpty)
            GestureDetector(
              onTap: () => showDialog(
                context: context,
                builder: (_) => AlertDialog(
                  backgroundColor: Colors.grey[900],
                  title: Text(t('us_source_errors_title'), style: const TextStyle(color: Colors.orange)),
                  content: SingleChildScrollView(child: Text(_errors.join('\n'), style: const TextStyle(color: Colors.white70, fontSize: 11))),
                  actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
                ),
              ),
              child: Container(
                color: Colors.orange.withValues(alpha: 0.1),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(children: [
                  const Icon(Icons.warning_amber, size: 14, color: Colors.orange),
                  const SizedBox(width: 6),
                  Text('${_errors.length} source(s) en erreur — appuyer pour voir',
                      style: const TextStyle(color: Colors.orange, fontSize: 11)),
                ]),
              ),
            ),
        ],
      ]);
      if (c.maxWidth < 600) return inner;
      return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 720, minHeight: c.maxHeight, maxHeight: c.maxHeight),
        child: inner));
      }),
    );
  }

  void _showSourceSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          final allNames = UrlScanService.searches.map((s) => s['name']!).toList();
          final allSelected = _selectedSources.isEmpty;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 36, height: 4,
                  decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                const SizedBox(height: 12),
                Row(children: [
                  Icon(Icons.tune, size: 14, color: Theme.of(context).colorScheme.primary),
                  SizedBox(width: 8),
                  Text(t('us_choose_sources'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 13)),
                  const Spacer(),
                  TextButton(
                    onPressed: () { setState(() => _selectedSources.clear()); setModal(() {}); },
                    child: Text(t('us_all'), style: TextStyle(color: allSelected ? Theme.of(context).colorScheme.primary : Colors.white38, fontSize: 11)),
                  ),
                ]),
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 6, children: allNames.map((name) {
                  final active = _selectedSources.contains(name);
                  return GestureDetector(
                    onTap: () {
                      setState(() {
                        if (active) _selectedSources.remove(name);
                        else _selectedSources.add(name);
                      });
                      setModal(() {});
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: active ? Colors.tealAccent.withValues(alpha: 0.15) : Colors.transparent,
                        border: Border.all(color: active ? Colors.tealAccent : Colors.white24, width: 0.7),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(name,
                        style: TextStyle(color: active ? Colors.tealAccent : Colors.white54,
                          fontSize: 11, fontWeight: active ? FontWeight.bold : FontWeight.normal)),
                    ),
                  );
                }).toList()),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.search, size: 15),
                    label: Text(_selectedSources.isEmpty
                        ? 'Relancer (${UrlScanService.searches.length} sources)'
                        : 'Relancer (${_selectedSources.length} source${_selectedSources.length > 1 ? "s" : ""})'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.cyan[800],
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    onPressed: () { Navigator.pop(ctx); _fetch(); },
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSourceSelector() {
    final allNames = UrlScanService.searches.map((s) => s['name']!).toList();
    final allSelected = _selectedSources.isEmpty;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF0A1520),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.tune, size: 13, color: Theme.of(context).colorScheme.primary),
          SizedBox(width: 6),
          Text('SOURCES', style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.8)),
          const Spacer(),
          GestureDetector(
            onTap: () => setState(() => _selectedSources.clear()),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: allSelected ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.15) : Colors.transparent,
                border: Border.all(color: allSelected ? Theme.of(context).colorScheme.primary : Colors.white24, width: 0.7),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('Multi-Panel (tout)',
                style: TextStyle(color: allSelected ? Theme.of(context).colorScheme.primary : Colors.white54,
                  fontSize: 10, fontWeight: allSelected ? FontWeight.bold : FontWeight.normal)),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: allNames.map((name) {
          final active = _selectedSources.contains(name);
          return GestureDetector(
            onTap: () => setState(() {
              if (active) _selectedSources.remove(name);
              else _selectedSources.add(name);
            }),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: active ? Colors.tealAccent.withValues(alpha: 0.15) : Colors.transparent,
                border: Border.all(color: active ? Colors.tealAccent : Colors.white24, width: 0.7),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(name,
                style: TextStyle(color: active ? Colors.tealAccent : Colors.white54,
                  fontSize: 10, fontWeight: active ? FontWeight.bold : FontWeight.normal)),
            ),
          );
        }).toList()),
      ]),
    );
  }

  Widget _buildDropdown({
    required IconData icon,
    required String hint,
    required String? value,
    required List<String> items,
    required void Function(String?) onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFF111E2B),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: value != null ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.5) : Colors.white12,
          width: 0.7,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          hint: Row(children: [
            Icon(icon, size: 12, color: Colors.white38),
            const SizedBox(width: 4),
            Text(hint, style: const TextStyle(color: Colors.white38, fontSize: 11)),
          ]),
          dropdownColor: const Color(0xFF111E2B),
          icon: const Icon(Icons.arrow_drop_down, size: 16, color: Colors.white38),
          isDense: true,
          isExpanded: true,
          style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 11, fontFamily: 'monospace'),
          items: [
            DropdownMenuItem<String>(value: null, child: Text('Tous ($hint)', style: const TextStyle(color: Colors.white54, fontSize: 11))),
            ...items.map((v) => DropdownMenuItem<String>(value: v, child: Text(v))),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _statBadge(String label, int count, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.1),
      border: Border.all(color: color.withValues(alpha: 0.4)),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text('$label : $count', style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold)),
  );

  Widget _filterChip(String key, String label, int count, Color color) {
    final active = _filter == key;
    return GestureDetector(
      onTap: () => setState(() => _filter = key),
      child: Container(
        margin: const EdgeInsets.only(right: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: active ? color.withValues(alpha: 0.2) : Colors.transparent,
          border: Border.all(color: active ? color : Colors.white24, width: 0.7),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text('$label ($count)', style: TextStyle(color: active ? color : Colors.white54, fontSize: 10, fontWeight: active ? FontWeight.bold : FontWeight.normal)),
      ),
    );
  }

  Widget _buildResultCard(UrlScanResult r) {
    final statusColor = _statusColor(r.status);
    final dateStr = r.scannedAt != null ? _daysAgo(r.scannedAt!) : '';

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1A26),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: r.hasSlashC ? Colors.greenAccent.withValues(alpha: 0.3) : Colors.white12,
          width: r.hasSlashC ? 0.8 : 0.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [

          // ── Ligne 1 : domaine + badges statut + /c/ ──────────────────────
          Row(children: [
            Expanded(
              child: Text(
                r.domain,
                style: TextStyle(
                  color: r.hasSlashC ? Colors.greenAccent : Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                  fontFamily: 'monospace',
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // Status
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.15),
                border: Border.all(color: statusColor.withValues(alpha: 0.6), width: 0.7),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(r.status, style: TextStyle(color: statusColor, fontSize: 10, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 5),
            // /c/ badge
            if (r.hasSlashC)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.greenAccent.withValues(alpha: 0.1),
                  border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.5), width: 0.6),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text('/c/', style: TextStyle(color: Colors.greenAccent, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
            // HTTPS badge
            if (r.url.startsWith('https')) ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.teal.withValues(alpha: 0.15),
                  border: Border.all(color: Colors.teal.withValues(alpha: 0.5), width: 0.6),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text('HTTPS', style: TextStyle(color: Colors.tealAccent, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
            ],
            // STALKER badge — portail MAG/Stalker confirmé (HTTP 512)
            if (r.status == '512') ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.15),
                  border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.7), width: 0.7),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text('STALKER', style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
            ],
            // ACTIF? badge — serveur vivant mais mauvais chemin (HTTP 404)
            if (r.status == '404') ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.orangeAccent.withValues(alpha: 0.12),
                  border: Border.all(color: Colors.orangeAccent.withValues(alpha: 0.6), width: 0.7),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text('ACTIF?', style: TextStyle(color: Colors.orangeAccent, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
            ],
          ]),
          const SizedBox(height: 4),

          // ── Ligne 2 : URL base + port ─────────────────────────────────────
          Row(children: [
            Expanded(child: Text(
              r.baseServer,
              style: const TextStyle(color: Color(0xFF7090B0), fontSize: 10, fontFamily: 'monospace'),
              overflow: TextOverflow.ellipsis,
            )),
            if (r.port != null && r.port != 80 && r.port != 443)
              Container(
                margin: const EdgeInsets.only(left: 6),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.purpleAccent.withValues(alpha: 0.1),
                  border: Border.all(color: Colors.purpleAccent.withValues(alpha: 0.4), width: 0.6),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(':${r.port}', style: const TextStyle(color: Colors.purpleAccent, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
          ]),
          const SizedBox(height: 5),

          // ── Ligne 3 : IP · pays · hébergeur · serveur web ─────────────────
          Wrap(spacing: 8, runSpacing: 4, children: [
            if (r.ip != null)
              _infoChip(Icons.router, r.ip!, const Color(0xFF4488AA)),
            if (r.country != null)
              _infoChip(Icons.flag_outlined, r.country!, const Color(0xFF8899AA)),
            if (r.asnName != null && r.asnName!.isNotEmpty)
              _infoChip(Icons.cloud_outlined, _truncate(r.asnName!, 22), Colors.blueAccent),
            if (r.serverSoftware != null && r.serverSoftware!.isNotEmpty)
              _infoChip(Icons.dns_outlined, _truncate(r.serverSoftware!, 16), Colors.amberAccent),
            if (r.dataLength != null && r.dataLength! > 0)
              _infoChip(Icons.data_usage, _fmtBytes(r.dataLength!), Colors.white38),
            if (dateStr.isNotEmpty)
              _infoChip(Icons.schedule, dateStr, const Color(0xFF556677)),
            if (r.tlsIssuer != null && r.tlsIssuer!.isNotEmpty)
              _infoChip(Icons.lock_outlined, _truncate(r.tlsIssuer!, 20), Colors.tealAccent),
          ]),
          const SizedBox(height: 5),

          // ── Ligne 4 : source + actions ────────────────────────────────────
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(r.source, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 9)),
            ),
            const Spacer(),
            // Copier URL
            InkWell(
              onTap: () => _copyUrl(r.baseServer),
              borderRadius: BorderRadius.circular(4),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                child: Icon(Icons.copy, size: 14, color: Colors.white38),
              ),
            ),
            const SizedBox(width: 4),
            // Scanner
            InkWell(
              onTap: () => _useAsServer(r),
              borderRadius: BorderRadius.circular(4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.5), width: 0.6),
                ),
                child: Text('SCANNER', style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 9, fontWeight: FontWeight.bold)),
              ),
            ),
          ]),
        ]),
      ),
    );
  }

  Widget _infoChip(IconData icon, String label, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 10, color: color),
      const SizedBox(width: 3),
      Text(label, style: TextStyle(color: color, fontSize: 9, fontFamily: 'monospace')),
    ],
  );

  String _truncate(String s, int max) => s.length > max ? '${s.substring(0, max)}…' : s;
}
