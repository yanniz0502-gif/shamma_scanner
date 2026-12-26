import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'thread_screen.dart';
import '../widgets/cockpit_header.dart';
import '../services/translations.dart';
import '../services/proxy_scraper.dart';
import '../services/proxy_checker.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ProxyScreen extends StatefulWidget {
  final String server;
  final String serverType;
  final List<String> combos;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;
  final String scannerName;
  final String? comboFileName;
  final String? portalEndpoint;
  final String? forcedUaName;

  /// Mode autonome (lancé depuis le menu d'accueil, pas dans le flow de scan) :
  /// masque le bouton « Suivant » et affiche à la place des actions d'export
  /// pour permettre de sauvegarder le pool de proxys sur disque.
  final bool standalone;

  const ProxyScreen({
    super.key,
    required this.server,
    required this.serverType,
    required this.combos,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    required this.scannerName,
    this.comboFileName,
    this.portalEndpoint,
    this.forcedUaName,
    this.standalone = false,
  });

  @override
  State<ProxyScreen> createState() => _ProxyScreenState();
}

class _ProxyScreenState extends State<ProxyScreen> {
  String t(String key) => Translations.t(widget.language, key);

  final _pasteCtrl = TextEditingController();
  final _checkLimitCtrl = TextEditingController(text: '5000');
  // Limite de téléchargement scraping (0 = illimité, par défaut 2000).
  final _scrapeLimitCtrl = TextEditingController(text: '2000');
  final _checker = ProxyChecker();

  int _proxyCount = 0;
  bool _isScraping = false;
  bool _isChecking = false;
  bool _wantProxies = true;

  // Types sélectionnés pour le scraping
  final Set<String> _selectedTypes = {'http', 'https', 'elite', 'socks4', 'socks5'};

  // Pays sélectionnés (vide = tous)
  final Set<String> _selectedCountries = {};

  // Filtre vitesse (ms) — 0 = désactivé
  int _speedThreshold = 0;

  // Auto-refresh
  bool _autoRefresh = true;

  // Progression du check
  int _checkDone = 0;
  int _checkTotal = 0;
  int _checkActive = 0;
  int _checkDead = 0;  // proxies morts après vérification

  @override
  void initState() {
    super.initState();
    _loadAutoRefreshPref();
  }

  Future<void> _loadAutoRefreshPref() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getBool('proxy_auto_refresh') ?? true;
      if (mounted) setState(() => _autoRefresh = v);
      ProxyScraper.autoRefreshEnabled = v;
      ProxyScraper.autoRefreshTypes = _selectedTypes.toList();
    } catch (_) {}
  }

  Future<void> _saveAutoRefreshPref(bool v) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('proxy_auto_refresh', v);
    } catch (_) {}
  }

  @override
  void dispose() {
    _pasteCtrl.dispose();
    _checkLimitCtrl.dispose();
    _scrapeLimitCtrl.dispose();
    _checker.cancel();
    super.dispose();
  }

  void _unfocus() => FocusScope.of(context).requestFocus(FocusNode());

  // ── Chargement ────────────────────────────────────────────────

  void _loadPastedProxies() {
    _unfocus();
    final lines = _pasteCtrl.text.split(RegExp(r'[\r\n]+'));
    widget.proxyManager.loadFromLines(lines);
    setState(() => _proxyCount = widget.proxyManager.total);
    _snack('$_proxyCount ${Translations.t(widget.language, 'proxy_loaded')}');
  }

  /// Sauvegarde le pool courant vers un fichier texte (1 proxy/ligne).
  /// Sur Windows ouvre une boîte « Enregistrer sous », sur Android écrit dans
  /// le dossier Documents de l'app puis propose le partage via share_plus.
  Future<void> _saveProxiesToFile() async {
    final proxies = widget.proxyManager.proxyList;
    if (proxies.isEmpty) {
      _snack('Aucun proxy à sauvegarder');
      return;
    }
    final content = proxies.join('\n');
    final ts = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    final defaultName = 'shamma_proxies_$ts.txt';
    try {
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        final path = await FilePicker.platform.saveFile(
          dialogTitle: 'Sauvegarder les proxys',
          fileName: defaultName,
          type: FileType.custom, allowedExtensions: ['txt'],
        );
        if (path == null) return;
        await File(path).writeAsString(content);
        _snack('${proxies.length} proxys sauvegardés → $path');
      } else {
        final dir = await getApplicationDocumentsDirectory();
        final f = File('${dir.path}/$defaultName');
        await f.writeAsString(content);
        await Share.shareXFiles([XFile(f.path)],
            subject: '${proxies.length} proxys — Shamma Scanner');
      }
    } catch (e) {
      _snack('Erreur sauvegarde : $e');
    }
  }

  Future<void> _loadProxiesFromFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['txt'],
    );
    if (result != null && result.files.single.path != null) {
      final lines = await File(result.files.single.path!).readAsLines();
      widget.proxyManager.loadFromLines(lines);
      setState(() => _proxyCount = widget.proxyManager.total);
    }
  }

  Future<void> _fetchFreeProxies() async {
    _unfocus();
    setState(() { _isScraping = true; });
    final scraped = await ProxyScraper.fetchFreeQuick();
    widget.proxyManager.loadFromLines(scraped);
    if (mounted) {
      setState(() {
        _proxyCount = widget.proxyManager.total;
        _isScraping = false;
      });
      _snack('$_proxyCount proxies gratuits récupérés ⚡ — appuyez sur Vérifier pour filtrer les actifs');
    }
  }

  Future<void> _autoScrape() async {
    _unfocus();
    setState(() { _isScraping = true; });
    ProxyScraper.selectedCountries = _selectedCountries.toList();
    final maxN = int.tryParse(_scrapeLimitCtrl.text.trim()) ?? 0;
    final scraped = await ProxyScraper.scrapeByTypes(_selectedTypes.toList(), maxProxies: maxN);
    widget.proxyManager.loadFromLines(scraped);
    if (mounted) {
      setState(() {
        _proxyCount = widget.proxyManager.total;
        _isScraping = false;
      });
      final suffix = maxN > 0 ? ' (limite $maxN)' : ' (illimité)';
      _snack('$_proxyCount proxies récupérés$suffix — appuyez sur Vérifier pour filtrer les actifs');
    }
  }

  /// Flow OvAin : télécharge → teste → sépare actifs/morts en 1 clic.
  /// Les actifs restent dans le pool, les morts sont jetés.
  Future<void> _autoPrepare() async {
    _unfocus();
    // Étape 1 : scrape
    setState(() {
      _isScraping = true;
      _checkDone = 0;
      _checkTotal = 0;
      _checkActive = 0;
      _checkDead = 0;
    });
    ProxyScraper.selectedCountries = _selectedCountries.toList();
    final maxN = int.tryParse(_scrapeLimitCtrl.text.trim()) ?? 2000;
    final scraped = await ProxyScraper.scrapeByTypes(
        _selectedTypes.toList(), maxProxies: maxN);
    widget.proxyManager.loadFromLines(scraped);
    if (!mounted) return;
    setState(() {
      _proxyCount = widget.proxyManager.total;
      _isScraping = false;
    });
    if (_proxyCount == 0) {
      _snack('Aucun proxy téléchargé — essaie d\'élargir pays/types', error: true);
      return;
    }
    _snack('⬇ $_proxyCount proxies téléchargés — test en cours…');

    // Étape 2 : check
    final limitStr = _checkLimitCtrl.text.trim();
    final limit = int.tryParse(limitStr);
    final all = widget.proxyManager.proxyList.toList();
    final raw = (limit != null && limit > 0 && limit < all.length)
        ? all.take(limit).toList() : all;
    setState(() {
      _isChecking = true;
      _checkDone = 0;
      _checkTotal = raw.length;
      _checkActive = 0;
    });
    final checked = await _checker.checkAll(
      raw,
      concurrency: 200,
      onProgress: (done, total, active) {
        if (mounted) setState(() { _checkDone = done; _checkActive = active; });
      },
    );
    widget.proxyManager.loadChecked(checked, totalChecked: raw.length);
    if (!mounted) return;
    setState(() {
      _proxyCount = widget.proxyManager.total;
      _isChecking = false;
      _checkDead = _checkTotal - checked.length;
    });
    if (checked.isEmpty) {
      _snack('⚠ Aucun proxy actif — relance avec un pays plus large',
          error: true);
    } else {
      _snack('✓ ${checked.length} proxies actifs · ${_checkDead} morts écartés — prêt à scanner');
    }
  }

  // ── Vérification ──────────────────────────────────────────────

  Future<void> _checkProxies() async {
    _unfocus();
    if (_proxyCount == 0) return;
    final limit = int.tryParse(_checkLimitCtrl.text.trim());
    final all = widget.proxyManager.proxyList.toList();
    final raw = (limit != null && limit > 0 && limit < all.length) ? all.take(limit).toList() : all;
    setState(() {
      _isChecking = true;
      _checkDone = 0;
      _checkTotal = raw.length;
      _checkActive = 0;
    });

    final checked = await _checker.checkAll(
      raw,
      concurrency: 200,
      onProgress: (done, total, active) {
        if (mounted) setState(() { _checkDone = done; _checkActive = active; });
      },
    );

    widget.proxyManager.loadChecked(checked, totalChecked: raw.length);
    if (mounted) {
      setState(() {
        _proxyCount = widget.proxyManager.total;
        _isChecking = false;
        _checkDead = _checkTotal - checked.length;
      });
      if (checked.isEmpty) {
        _snack('Aucun proxy actif trouvé. Essayez d\'en récupérer d\'autres.', error: true);
      } else {
        _snack('${checked.length} proxies actifs conservés ✓');
      }
    }
  }

  void _cancelCheck() {
    _checker.cancel();
    if (mounted) setState(() => _isChecking = false);
  }

  // ── Navigation ────────────────────────────────────────────────

  void _nextStep() {
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => ThreadScreen(
        server: widget.server,
        serverType: widget.serverType,
        combos: widget.combos,
        proxyManager: widget.proxyManager,
        language: widget.language,
        aiManager: widget.aiManager,
        telegram: widget.telegram,
        useProxies: _wantProxies && _proxyCount > 0,
        scannerName: widget.scannerName,
        comboFileName: widget.comboFileName,
        portalEndpoint: widget.portalEndpoint,
        forcedUaName: widget.forcedUaName,
      ),
    ));
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.red[800] : null,
    ));
  }

  // ── UI ────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final busy = _isScraping || _isChecking;

    return GestureDetector(
      onTap: _unfocus,
      child: Scaffold(        appBar: AppBar(
          backgroundColor: Theme.of(context).colorScheme.surface,
          iconTheme: const IconThemeData(color: Colors.white70),
          title: Row(children: [
            const Icon(Icons.shield_outlined, color: Colors.purpleAccent, size: 20),
            const SizedBox(width: 8),
            Text(t('proxy_title'),
                style: const TextStyle(color: Colors.purpleAccent, fontWeight: FontWeight.bold, fontSize: 16)),
          ]),
          actions: [
            // En mode autonome (depuis le menu d'accueil) on expose un export
            // pour sauvegarder le pool courant vers un fichier .txt et le
            // partager ailleurs — c'est la fonction qui manquait.
            if (widget.standalone)
              IconButton(
                icon: const Icon(Icons.save_alt, color: Colors.purpleAccent),
                tooltip: 'Sauvegarder les proxys',
                onPressed: _proxyCount > 0 ? _saveProxiesToFile : null,
              ),
          ],
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
                horizontal: ((MediaQuery.sizeOf(context).width - 720) / 2)
                    .clamp(16.0, double.infinity),
                vertical: 16,
              ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header COCKPIT (v6.9.39)
                const CockpitHeader(title: 'Gestion des proxys', accent: Color(0xFF00E5FF)),
                // ── Panneau stats proxies ─────────────────────
                _buildProxyStatsPanel(),
                const SizedBox(height: 16),
                const Divider(),

                // ── Vouloir des proxies ? ──────────────────────
                // En mode autonome (gestion depuis le menu) on ne demande pas
                // « voulez-vous des proxys » : c'est précisément la raison de
                // l'écran. Le toggle reste pour le flow de scan.
                if (!widget.standalone) ...[
                  Text(t('proxy_use_q'),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      ChoiceChip(
                        label: const Text('OUI'),
                        selected: _wantProxies,
                        onSelected: (_) => setState(() => _wantProxies = true),
                      ),
                      ChoiceChip(
                        label: const Text('NON'),
                        selected: !_wantProxies,
                        onSelected: (_) => setState(() => _wantProxies = false),
                      ),
                    ],
                  ),
                ],

                if (_wantProxies) ...[
                  const SizedBox(height: 20),
                  const Divider(),

                  // ── Sélection des types ────────────────────────
                  Text(t('proxy_types'),
                      style: TextStyle(fontWeight: FontWeight.w600, color: Colors.grey.shade300)),
                  const SizedBox(height: 8),
                  _buildTypeSelector(),
                  const SizedBox(height: 16),

                  // ── Sélection du pays ──────────────────────────
                  Row(children: [
                    const Icon(Icons.public, size: 14, color: Colors.purpleAccent),
                    const SizedBox(width: 6),
                    Text(t('proxy_countries'),
                        style: TextStyle(fontWeight: FontWeight.w600, color: Colors.grey.shade300)),
                    const SizedBox(width: 8),
                    if (_selectedCountries.isEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.purpleAccent.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Text('Tous', style: TextStyle(fontSize: 11, color: Colors.purpleAccent)),
                      )
                    else
                      Text('${_selectedCountries.length} pays', style: const TextStyle(fontSize: 11, color: Colors.orangeAccent)),
                  ]),
                  const SizedBox(height: 8),
                  _buildCountrySelector(),
                  const SizedBox(height: 14),

                  // ── Auto-préparer (style OvAin) ─────────────────
                  // 1 clic → télécharge → teste → sépare actifs/morts.
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Colors.deepPurple.shade700, Colors.purple.shade400],
                      ),
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: [BoxShadow(
                        color: Colors.purple.withValues(alpha: 0.35),
                        blurRadius: 8, offset: const Offset(0, 2),
                      )],
                    ),
                    child: ElevatedButton.icon(
                      icon: busy
                          ? const SizedBox(width: 20, height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                          : const Icon(Icons.auto_fix_high, size: 22),
                      label: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(
                          busy
                              ? (_isScraping
                                  ? '⬇ Téléchargement…'
                                  : 'Test ${_checkDone}/${_checkTotal} · actifs: $_checkActive')
                              : 'Auto-préparer les proxies',
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                        ),
                        if (!busy)
                          const Text(
                            'télécharge · teste · sépare actifs — prêt à scanner',
                            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w400),
                          ),
                      ]),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        shadowColor: Colors.transparent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: busy ? null : _autoPrepare,
                    ),
                  ),
                  if (_isChecking && _checkTotal > 0) ...[
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: _checkDone / _checkTotal,
                      backgroundColor: Colors.white12,
                      valueColor: const AlwaysStoppedAnimation(Colors.purpleAccent),
                      minHeight: 3,
                    ),
                  ],
                  const SizedBox(height: 14),

                  // ── Proxys gratuits rapides ───────────────────
                  ElevatedButton.icon(
                    icon: _isScraping
                        ? const SizedBox(width: 18, height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.bolt),
                    label: Text(_isScraping ? 'Téléchargement...' : '⚡ Proxys Gratuits (sources publiques)'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1a3a1a),
                      foregroundColor: Colors.greenAccent,
                      side: const BorderSide(color: Colors.greenAccent, width: 1),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: busy ? null : _fetchFreeProxies,
                  ),
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '8 sources publiques connues · HTTP + SOCKS4 + SOCKS5 · rapide',
                      style: TextStyle(fontSize: 10, color: Colors.white38),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: 10),

                  // ── Limite de téléchargement scraping ─────────
                  Row(children: [
                    const Icon(Icons.filter_list, size: 16, color: Colors.white54),
                    const SizedBox(width: 6),
                    const Text('Limite téléchargement',
                        style: TextStyle(color: Colors.white54, fontSize: 12)),
                    const Spacer(),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: _scrapeLimitCtrl,
                        enabled: !busy,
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
                    padding: const EdgeInsets.only(top: 4, bottom: 6),
                    child: Wrap(spacing: 6, children: [
                      for (final n in const [500, 1000, 2000, 5000, 10000, 0])
                        ActionChip(
                          label: Text(n == 0 ? '∞' : '$n',
                              style: const TextStyle(fontSize: 11, color: Colors.cyanAccent)),
                          onPressed: busy ? null : () => setState(() => _scrapeLimitCtrl.text = '$n'),
                          backgroundColor: const Color(0xFF14182A),
                          side: const BorderSide(color: Colors.white12),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                        ),
                    ]),
                  ),

                  // ── Auto-scrape ───────────────────────────────
                  ElevatedButton.icon(
                    icon: _isScraping
                        ? const SizedBox(width: 18, height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.download),
                    label: Text(_isScraping ? 'Téléchargement...' : 'Auto-Scrape (toutes les sources)'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue[900],
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: busy ? null : _autoScrape,
                  ),
                  const SizedBox(height: 8),

                  // ── Charger fichier ───────────────────────────
                  OutlinedButton.icon(
                    icon: const Icon(Icons.folder_open),
                    label: Text(t('load_proxy')),
                    onPressed: busy ? null : _loadProxiesFromFile,
                  ),
                  const SizedBox(height: 8),

                  // ── Coller ────────────────────────────────────
                  TextField(
                    controller: _pasteCtrl,
                    maxLines: 3,
                    minLines: 2,
                    style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                    decoration: InputDecoration(
                      labelText: t('paste_proxies'),
                      hintText: 'host:port  ou  user:pass@host:port',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.content_paste_go, size: 18),
                    label: Text(t('use_pasted_proxies')),
                    onPressed: busy ? null : _loadPastedProxies,
                  ),

                  const SizedBox(height: 16),
                  const Divider(),

                  // ── Résumé vitesse (après check) ─────────────
                  if (_checkTotal > 0 && widget.proxyManager.verifiedCount > 0)
                    _buildSpeedSummary(),
                  if (_checkTotal > 0 && widget.proxyManager.verifiedCount > 0)
                    const SizedBox(height: 10),

                  // ── Badge compte ──────────────────────────────
                  if (_proxyCount > 0) ...[
                    _buildCountBadge(),
                    const SizedBox(height: 10),

                    // ── Quantité à vérifier ───────────────────────
                    Row(children: [
                      const Icon(Icons.tune, size: 14, color: Colors.orangeAccent),
                      const SizedBox(width: 6),
                      Text('${t('proxy_verify_btn')} ($_proxyCount) :',
                          style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    ]),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _checkLimitCtrl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'ex: 5000  (vide = tous)',
                        border: const OutlineInputBorder(),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        suffixText: '/ $_proxyCount',
                        suffixStyle: const TextStyle(color: Colors.grey, fontSize: 11),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],

                  // ── Bouton Vérifier ───────────────────────────
                  if (_proxyCount > 0 && !_isChecking)
                    ElevatedButton.icon(
                      icon: const Icon(Icons.verified_outlined),
                      label: Text(t('proxy_verify_btn')),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green[700],
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: _isScraping ? null : _checkProxies,
                    ),

                  // ── Barre de progression check ─────────────────
                  if (_isChecking) _buildCheckProgress(),

                  // ── Liste proxies ─────────────────────────────
                  if (_proxyCount > 0 && !_isChecking) ...[
                    const SizedBox(height: 10),
                    _buildProxyList(),
                  ],
                ],

                const SizedBox(height: 20),

                // ── Auto-recharge des proxies ─────────────────
                // Option 100 % liée au scan (« re-scrape auto quand le pool
                // s'épuise pendant le scan »), hors sujet en mode gestion.
                if (!widget.standalone)
                GestureDetector(
                  onTap: () {
                    setState(() => _autoRefresh = !_autoRefresh);
                    ProxyScraper.autoRefreshEnabled = _autoRefresh;
                    ProxyScraper.autoRefreshTypes = _selectedTypes.toList();
                    _saveAutoRefreshPref(_autoRefresh);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: _autoRefresh
                          ? Colors.teal.withValues(alpha: 0.08)
                          : Colors.grey.withValues(alpha: 0.05),
                      border: Border.all(
                        color: _autoRefresh
                            ? Colors.tealAccent.withValues(alpha: 0.5)
                            : Colors.grey.withValues(alpha: 0.2),
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(children: [
                      Icon(Icons.autorenew, color: _autoRefresh ? Colors.tealAccent : Colors.grey, size: 18),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '🔄 Auto-recharge proxies',
                            style: TextStyle(
                              color: _autoRefresh ? Colors.tealAccent : Colors.grey,
                              fontWeight: _autoRefresh ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                          const Text(
                            'Re-scrape auto quand le pool s\'épuise pendant le scan',
                            style: TextStyle(color: Colors.white38, fontSize: 10),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Switch(
                        value: _autoRefresh,
                        onChanged: (v) {
                          setState(() => _autoRefresh = v);
                          ProxyScraper.autoRefreshEnabled = v;
                          ProxyScraper.autoRefreshTypes = _selectedTypes.toList();
                          _saveAutoRefreshPref(v);
                        },
                        activeColor: Colors.tealAccent,
                      ),
                    ]),
                  ),
                ),

                const SizedBox(height: 10),
                // En mode autonome, pas de « Suivant » vers un scan — on
                // propose à la place un bouton d'export clair, cohérent avec
                // la raison d'être de l'écran : gérer le pool de proxys.
                if (widget.standalone)
                  ElevatedButton.icon(
                    onPressed: (busy || _proxyCount == 0) ? null : _saveProxiesToFile,
                    icon: const Icon(Icons.save_alt),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.all(16),
                      backgroundColor: Colors.purpleAccent,
                      foregroundColor: Colors.black,
                    ),
                    label: const Text('Sauvegarder les proxys',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                  )
                else
                  ElevatedButton(
                    onPressed: busy ? null : _nextStep,
                    style: ElevatedButton.styleFrom(padding: const EdgeInsets.all(16)),
                    child: Text(t('next')),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Widgets helpers ───────────────────────────────────────────

  Widget _buildProxyStatsPanel() {
    final pm = widget.proxyManager;
    final total = pm.total;
    final verified = pm.verifiedCount;
    final unverified = pm.unverifiedCount;
    final used = pm.usedCount;
    final last = pm.lastUsed;
    final hasAny = total > 0;
    final wasChecked = _checkTotal > 0;
    final dead = wasChecked ? _checkDead : unverified;

    // Latence moyenne sur les vérifiés
    int avgLatency = 0;
    if (verified > 0) {
      final proxies = pm.proxyList;
      int sum = 0;
      int count = 0;
      for (final p in proxies) {
        final lat = pm.latencyOf(p);
        if (lat != null) { sum += lat; count++; }
      }
      if (count > 0) avgLatency = sum ~/ count;
    }

    final latColor = avgLatency == 0
        ? Colors.grey
        : avgLatency < 500 ? Colors.greenAccent : avgLatency < 1500 ? Colors.orangeAccent : Colors.redAccent;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: 0.04),
        border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.vpn_lock, color: Colors.blueAccent, size: 15),
            const SizedBox(width: 8),
            Text(t('proxy_state_header'), style: const TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold, fontSize: 13)),
          ]),
          const SizedBox(height: 10),

          // ── 4 tuiles stats ────────────────────────────────
          Row(children: [
            _proxyStatBox(
              wasChecked ? '$_checkTotal' : '$total',
              'Total',
              Colors.blueAccent,
              Icons.format_list_numbered,
            ),
            const SizedBox(width: 6),
            _proxyStatBox(
              '$verified',
              'Actifs ✓',
              verified > 0 ? Colors.greenAccent : Colors.grey,
              Icons.check_circle_outline,
            ),
            const SizedBox(width: 6),
            _proxyStatBox(
              '$dead',
              wasChecked ? 'Morts ✗' : 'Non vérif.',
              dead > 0 ? Colors.redAccent : Colors.grey,
              wasChecked ? Icons.cancel_outlined : Icons.help_outline,
            ),
            SizedBox(width: 6),
            _proxyStatBox('$used', 'Utilisés', Theme.of(context).colorScheme.primary, Icons.swap_horiz),
          ]),

          if (hasAny) ...[
            const SizedBox(height: 10),
            const Divider(color: Colors.white12, height: 1),
            const SizedBox(height: 8),

            // Latence moyenne
            if (verified > 0)
              Row(children: [
                Icon(Icons.speed, size: 13, color: latColor),
                const SizedBox(width: 6),
                Text('${t('proxy_avg_latency')} ', style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
                Text('${avgLatency}ms',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: latColor, fontFamily: 'monospace')),
              ]),

            // Barre active/total
            if (total > 0) ...[
              const SizedBox(height: 6),
              () {
                final denom = wasChecked ? _checkTotal : total;
                final pct = denom > 0 ? verified / denom : 0.0;
                return Row(children: [
                  Text('${t('proxy_active_count')} ', style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
                  Text('$verified / $denom',
                      style: const TextStyle(fontSize: 11, color: Colors.white60, fontFamily: 'monospace')),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: pct,
                        minHeight: 6,
                        backgroundColor: Colors.grey.shade800,
                        valueColor: const AlwaysStoppedAnimation<Color>(Colors.greenAccent),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text('${(pct * 100).toStringAsFixed(0)}%',
                      style: const TextStyle(fontSize: 11, color: Colors.greenAccent)),
                ]);
              }(),
            ],

            // Dernier proxy utilisé
            if (last != null) ...[
              const SizedBox(height: 6),
              Row(children: [
                Icon(Icons.arrow_right_alt, size: 13, color: Colors.grey.shade600),
                const SizedBox(width: 6),
                Text('${t('proxy_last_used')} ', style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
                Expanded(
                  child: Text(
                    last,
                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.primary, fontFamily: 'monospace'),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ]),
            ],
            // v6.9.46 — Bouton Diagnostic du pool : compile stats + verdict
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.analytics_outlined, size: 14),
                label: const Text('Diagnostic du pool',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.5)),
                onPressed: () => _showPoolDiagnostic(
                    total: total,
                    verified: verified,
                    dead: dead,
                    avgLatency: avgLatency,
                    wasChecked: wasChecked),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.cyanAccent,
                  side: const BorderSide(color: Colors.cyanAccent, width: 0.8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  minimumSize: const Size(0, 30),
                ),
              ),
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Aucun proxy chargé — utilisez le scraping ou chargez un fichier ci-dessous.',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
              ),
            ),
        ],
      ),
    );
  }

  // v6.9.46 — Diagnostic complet du pool : affiche un verdict compréhensible
  // avec latences min/max/médiane, % d'actifs et une recommandation claire.
  void _showPoolDiagnostic({
    required int total,
    required int verified,
    required int dead,
    required int avgLatency,
    required bool wasChecked,
  }) {
    final pm = widget.proxyManager;
    // Collecter toutes les latences connues pour min/max/médiane
    final lats = <int>[];
    for (final p in pm.proxyList) {
      final l = pm.latencyOf(p);
      if (l != null) lats.add(l);
    }
    lats.sort();
    final denom = wasChecked ? total : pm.total;
    final activeRate = denom > 0 ? (verified * 100 / denom) : 0.0;

    // Verdict
    String verdict;
    Color verdictColor;
    String recommendation;
    if (!wasChecked) {
      verdict = 'POOL NON VÉRIFIÉ';
      verdictColor = Colors.orangeAccent;
      recommendation = 'Lance d\'abord le bouton « Vérifier » en bas de l\'écran pour savoir combien de proxys répondent vraiment. Un proxy chargé n\'est pas un proxy actif.';
    } else if (verified == 0) {
      verdict = 'POOL MORT';
      verdictColor = Colors.redAccent;
      recommendation = 'Aucun proxy ne répond. Change de source (plusieurs sources dans l\'onglet Scraping), élargis le pays, ou charge un fichier de proxys payant/récent. Les listes publiques gratuites changent toutes les heures.';
    } else if (activeRate < 5) {
      verdict = 'POOL MÉDIOCRE';
      verdictColor = Colors.orangeAccent;
      recommendation = 'Moins de 5 % des proxys répondent — pool peu exploitable. Cumule plusieurs sources ou charge un fichier de proxys récents. Avec ${verified} actifs, les scans à ${(verified*3).clamp(10,500)}+ threads vont saturer rapidement.';
    } else if (avgLatency > 2000) {
      verdict = 'POOL LENT';
      verdictColor = Colors.orangeAccent;
      recommendation = 'Les proxys répondent mais mettent plus de 2 s en moyenne. Baisse le nombre de threads (ou augmente le timeout réseau dans les Réglages). Un proxy qui met 3 s à se connecter sature vite si tu lui envoies 10 requêtes en parallèle.';
    } else if (activeRate > 40 && avgLatency < 1000) {
      verdict = 'POOL EXCELLENT';
      verdictColor = Colors.greenAccent;
      recommendation = 'Pool rapide et dense. Tu peux pousser le nombre de threads sans problème. Si tu as quand même des fails pendant le scan, le problème est côté serveur cible (WAF, rate-limit du portail) — pas du pool.';
    } else {
      verdict = 'POOL CORRECT';
      verdictColor = Colors.lightGreenAccent;
      recommendation = 'Pool utilisable. Pour un scan serein, vise ~3 threads par proxy actif. Au-delà, tu les satures.';
    }

    showDialog(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF0a0a0a),
      title: Row(children: [
        Icon(Icons.analytics_outlined, color: verdictColor, size: 20),
        const SizedBox(width: 8),
        const Text('Diagnostic du pool', style: TextStyle(color: Colors.white, fontSize: 16)),
      ]),
      content: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          // Verdict en gros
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
          const SizedBox(height: 14),
          // Stats détaillées
          _diagRow('Total chargés', '$total'),
          _diagRow('Vérifiés actifs', '$verified'),
          _diagRow('Morts écartés', '$dead'),
          _diagRow('Taux d\'actifs', '${activeRate.toStringAsFixed(1)} %'),
          if (verified > 0) ...[
            const Divider(color: Colors.white12, height: 20),
            _diagRow('Latence moyenne', '${avgLatency} ms'),
            if (lats.isNotEmpty) ...[
              _diagRow('Latence min', '${lats.first} ms'),
              _diagRow('Latence médiane', '${lats[lats.length ~/ 2]} ms'),
              _diagRow('Latence max', '${lats.last} ms'),
            ],
          ],
          const SizedBox(height: 14),
          // Recommandation
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('RECOMMANDATION',
                  style: TextStyle(color: Colors.cyanAccent, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(recommendation,
                  style: const TextStyle(color: Colors.white70, fontSize: 12, height: 1.4)),
            ]),
          ),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Fermer', style: TextStyle(color: Colors.white54)),
        ),
      ],
    ));
  }

  Widget _diagRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Text(label, style: const TextStyle(color: Colors.white54, fontSize: 12)),
      Text(value, style: const TextStyle(color: Colors.white, fontSize: 12,
          fontWeight: FontWeight.bold, fontFamily: 'monospace')),
    ]),
  );

  Widget _proxyStatBox(String value, String label, Color color, IconData icon) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.07),
          border: Border.all(color: color.withValues(alpha: 0.3)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(height: 2),
            Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: color)),
            Text(label, style: const TextStyle(fontSize: 8, color: Colors.grey), textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  Widget _buildTypeSelector() {
    const types = ['http', 'https', 'elite', 'residential', 'mobile', 'forge', 'socks4', 'socks5'];
    const labels = {
      'http': 'HTTP', 'https': 'HTTPS', 'elite': 'ÉLITE',
      'residential': 'RÉSIDENTIEL', 'mobile': 'MOBILE', 'forge': 'FORGE',
      'socks4': 'SOCKS4', 'socks5': 'SOCKS5',
    };
    const descs = {
      'http': '~43 sources', 'https': 'Chiffré TLS', 'elite': 'Anonymat total',
      'residential': 'IP réelle', 'mobile': '4G / LTE', 'forge': 'Synthétique',
      'socks4': '~24 sources', 'socks5': '~44 sources',
    };
    const clrs = {
      'http':        Color(0xFF3498DB), 'https':       Color(0xFF1ABC9C),
      'elite':       Color(0xFF00B4D8), 'residential': Color(0xFF2ECC71),
      'mobile':      Color(0xFF5DADE2), 'forge':       Color(0xFFE67E22),
      'socks4':      Color(0xFFFFB300), 'socks5':      Color(0xFF9B59B6),
    };
    const icns = {
      'http': Icons.language, 'https': Icons.lock, 'elite': Icons.security,
      'residential': Icons.home, 'mobile': Icons.phone_android, 'forge': Icons.build,
      'socks4': Icons.hub, 'socks5': Icons.account_tree,
    };
    final busy = _isScraping || _isChecking;
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 2.8,
      children: types.map((type) {
        final sel = _selectedTypes.contains(type);
        final clr = clrs[type]!;
        return GestureDetector(
          onTap: busy ? null : () => setState(() { if (sel) _selectedTypes.remove(type); else _selectedTypes.add(type); }),
          child: Container(
            decoration: BoxDecoration(
              color: sel ? const Color(0xFF0E2235) : const Color(0xFF0D1A2A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: sel ? clr.withValues(alpha: 0.35) : const Color(0xFF1A2E42)),
            ),
            child: Stack(children: [
              Positioned(
                left: 0, top: 0, bottom: 0,
                child: Container(
                  width: 3,
                  decoration: BoxDecoration(
                    color: sel ? clr : Colors.transparent,
                    borderRadius: const BorderRadius.only(topLeft: Radius.circular(10), bottomLeft: Radius.circular(10)),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 10, right: 8, top: 7, bottom: 7),
                child: Row(children: [
                  Container(
                    width: 28, height: 28,
                    decoration: BoxDecoration(
                      color: sel ? clr.withValues(alpha: 0.15) : Colors.white.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icns[type], size: 15, color: sel ? clr : Colors.white38),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(labels[type]!, style: TextStyle(fontFamily: 'monospace', fontSize: 11, fontWeight: FontWeight.bold, color: sel ? clr : const Color(0xFF5A7A99), letterSpacing: 0.3)),
                      Text(descs[type]!, style: const TextStyle(fontSize: 9, color: Color(0xFF3A5A70))),
                    ],
                  )),
                  Container(
                    width: 16, height: 16,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: sel ? clr.withValues(alpha: 0.2) : Colors.transparent,
                      border: Border.all(color: sel ? clr : const Color(0xFF3A5A70), width: 1.5),
                    ),
                    child: sel ? Icon(Icons.check, size: 10, color: clr) : null,
                  ),
                ]),
              ),
            ]),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildSpeedSummary() {
    final pm = widget.proxyManager;
    final fast   = pm.fastCount;
    final medium = pm.mediumCount;
    final slow   = pm.slowCount;
    final total  = fast + medium + slow;
    if (total == 0) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0A1A0A),
        border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.3)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.speed, size: 14, color: Colors.greenAccent),
            const SizedBox(width: 6),
            Text(t('proxy_speed_header'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.greenAccent)),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            _speedTile('🟢 Rapide', fast,   '< 500 ms',  Colors.greenAccent),
            const SizedBox(width: 6),
            _speedTile('🟡 Moyen',  medium, '500-1500 ms', Colors.orangeAccent),
            const SizedBox(width: 6),
            _speedTile('🔴 Lent',   slow,   '> 1500 ms', Colors.redAccent),
          ]),
          const SizedBox(height: 10),
          // Sélecteur de seuil + bouton filtrer
          Row(children: [
            Text('${t('proxy_keep')} ', style: const TextStyle(fontSize: 12, color: Colors.white70)),
            const SizedBox(width: 6),
            ...[ 500, 1000, 1500 ].map((ms) {
              final sel = _speedThreshold == ms;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: GestureDetector(
                  onTap: () => setState(() => _speedThreshold = sel ? 0 : ms),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: sel ? Colors.green.withValues(alpha: 0.2) : const Color(0xFF0D1A2A),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: sel ? Colors.greenAccent : const Color(0xFF1A2E42),
                        width: sel ? 1.5 : 1,
                      ),
                    ),
                    child: Text('< $ms ms',
                      style: TextStyle(fontSize: 11, color: sel ? Colors.greenAccent : const Color(0xFF5A7A99),
                          fontWeight: sel ? FontWeight.w600 : FontWeight.normal)),
                  ),
                ),
              );
            }),
          ]),
          if (_speedThreshold > 0) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.filter_alt, size: 15),
                label: Text('${t('proxy_keep')} < $_speedThreshold ms'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green[800],
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  textStyle: const TextStyle(fontSize: 12),
                ),
                onPressed: () {
                  final removed = widget.proxyManager.keepFastOnly(_speedThreshold);
                  setState(() {
                    _proxyCount = widget.proxyManager.total;
                    _speedThreshold = 0;
                  });
                  _snack('$removed proxies lents supprimés — $_proxyCount restants ✓');
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _speedTile(String label, int count, String range, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.07),
          border: Border.all(color: color.withValues(alpha: 0.3)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            Text(count.toString(), style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color)),
            Text(label, style: const TextStyle(fontSize: 9, color: Colors.white70), textAlign: TextAlign.center),
            Text(range, style: const TextStyle(fontSize: 8, color: Colors.white38), textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  Widget _buildCountrySelector() {
    final busy = _isScraping || _isChecking;
    final countries = ProxyScraper.countryMeta;

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: countries.entries.map((e) {
        final code = e.key;
        final flag = e.value[0];
        final name = e.value[1];

        // "Tous" = sélectionné quand _selectedCountries est vide
        final isAll = code == 'ALL';
        final sel = isAll ? _selectedCountries.isEmpty : _selectedCountries.contains(code);

        return GestureDetector(
          onTap: busy ? null : () {
            setState(() {
              if (isAll) {
                _selectedCountries.clear();
              } else {
                if (sel) {
                  _selectedCountries.remove(code);
                } else {
                  _selectedCountries.add(code);
                }
              }
            });
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: sel
                  ? (isAll ? Colors.purple.withValues(alpha: 0.25) : Colors.indigo.withValues(alpha: 0.25))
                  : const Color(0xFF0D1A2A),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: sel
                    ? (isAll ? Colors.purpleAccent : Colors.indigoAccent)
                    : const Color(0xFF1A2E42),
                width: sel ? 1.5 : 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(flag, style: const TextStyle(fontSize: 14)),
                const SizedBox(width: 5),
                Text(
                  name,
                  style: TextStyle(
                    fontSize: 11,
                    color: sel ? Colors.white : const Color(0xFF5A7A99),
                    fontWeight: sel ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
                if (sel && !isAll) ...[
                  const SizedBox(width: 4),
                  Icon(Icons.close, size: 11, color: Colors.indigoAccent.withValues(alpha: 0.8)),
                ],
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildCountBadge() {
    final hasLatency = widget.proxyManager.latencyOf(widget.proxyManager.proxyList.first) != null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.green.withValues(alpha: 0.12),
        border: Border.all(color: Colors.green.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle, color: Colors.green, size: 15),
          const SizedBox(width: 6),
          Text(
            '$_proxyCount ${Translations.t(widget.language, 'proxy_loaded')}',
            style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold),
          ),
          if (hasLatency) ...[
            const SizedBox(width: 10),
            const Icon(Icons.verified, color: Colors.greenAccent, size: 13),
            const SizedBox(width: 3),
            Text(t('proxy_verified'), style: const TextStyle(color: Colors.greenAccent, fontSize: 11)),
          ],
        ],
      ),
    );
  }

  Widget _buildCheckProgress() {
    final pct = _checkTotal > 0 ? _checkDone / _checkTotal : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                'Vérification : $_checkDone / $_checkTotal  •  $_checkActive actifs',
                style: const TextStyle(fontSize: 13),
              ),
            ),
            TextButton.icon(
              icon: const Icon(Icons.stop, size: 16, color: Colors.redAccent),
              label: Text(t('cancel'), style: const TextStyle(color: Colors.redAccent)),
              onPressed: _cancelCheck,
            ),
          ],
        ),
        const SizedBox(height: 6),
        LinearProgressIndicator(
          value: pct,
          backgroundColor: Colors.grey.shade800,
          valueColor: const AlwaysStoppedAnimation<Color>(Colors.greenAccent),
          minHeight: 6,
          borderRadius: BorderRadius.circular(3),
        ),
        const SizedBox(height: 4),
        Text(
          '${(pct * 100).toStringAsFixed(1)} %  —  taux : ${_checkDone > 0 ? (_checkActive * 100 ~/ _checkDone) : 0} % actifs',
          style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
        ),
        const SizedBox(height: 10),
      ],
    );
  }

  Widget _buildProxyList() {
    final list = widget.proxyManager.proxyList;
    final shown = list.take(80).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 200,
          decoration: BoxDecoration(
            color: const Color(0xFF141414),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.grey.shade800, width: 0.5),
          ),
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            itemCount: shown.length,
            itemBuilder: (ctx, i) {
              final proxy = shown[i];
              final latency = widget.proxyManager.latencyOf(proxy);
              final latColor = latency == null
                  ? Colors.grey
                  : latency < 1500 ? Colors.greenAccent : Colors.orangeAccent;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Container(
                      width: 22, height: 18,
                      decoration: BoxDecoration(
                        color: Colors.blue.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Center(
                        child: Text('${i + 1}',
                            style: const TextStyle(color: Colors.blueAccent, fontSize: 9)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        proxy,
                        style: TextStyle(
                          fontFamily: 'monospace', fontSize: 11,
                          color: Colors.grey.shade300,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (latency != null) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: latColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              latency < 500 ? '🟢' : latency < 1500 ? '🟡' : '🔴',
                              style: const TextStyle(fontSize: 8),
                            ),
                            const SizedBox(width: 2),
                            Text(
                              '${latency}ms',
                              style: TextStyle(fontSize: 9, color: latColor, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                      ),
                    ] else
                      Container(
                        width: 8, height: 8,
                        decoration: const BoxDecoration(
                          color: Colors.grey, shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        if (list.length > 80)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '... et ${list.length - 80} autres',
              style: const TextStyle(color: Colors.grey, fontSize: 11),
            ),
          ),
      ],
    );
  }
}
