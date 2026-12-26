import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/translations.dart';
import '../widgets/cockpit_header.dart';
import '../services/server_info_service.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import 'server_type_screen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// URL Checker — analyse complète d'un ou plusieurs serveurs IPTV
// ─────────────────────────────────────────────────────────────────────────────

class UrlCheckerScreen extends StatefulWidget {
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;

  const UrlCheckerScreen({
    super.key,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
  });

  @override
  State<UrlCheckerScreen> createState() => _UrlCheckerScreenState();
}

class _UrlCheckerScreenState extends State<UrlCheckerScreen> {
  String t(String key) => Translations.t(widget.language, key);

  final _inputCtrl = TextEditingController();
  final _inputFocus = FocusNode();

  // Résultats : url → {info, loading, error}
  final Map<String, _CheckResult> _results = {};
  List<String> _queue = [];

  // Historique persisté
  List<String> _history = [];

  static const _maxHistory = 30;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  // ── Persistance ─────────────────────────────────────────────────────────────

  Future<void> _loadHistory() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('url_checker_history');
      if (raw != null) {
        final list = (jsonDecode(raw) as List).map((e) => e.toString()).toList();
        if (mounted) setState(() => _history = list);
      }
    } catch (_) {}
  }

  Future<void> _saveHistory() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('url_checker_history', jsonEncode(_history));
    } catch (_) {}
  }

  void _addToHistory(String url) {
    _history.removeWhere((h) => h == url);
    _history.insert(0, url);
    if (_history.length > _maxHistory) _history = _history.sublist(0, _maxHistory);
    _saveHistory();
  }

  // ── Analyse ─────────────────────────────────────────────────────────────────

  List<String> _parseUrls(String raw) {
    final parts = raw
        .split(RegExp(r'[\n,;]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    return parts;
  }

  Future<void> _checkAll() async {
    _inputFocus.unfocus();
    final urls = _parseUrls(_inputCtrl.text);
    if (urls.isEmpty) return;

    setState(() {
      _queue = urls;
      for (final u in urls) {
        _results[u] = _CheckResult.loading();
        _addToHistory(u);
      }
    });

    // Analyse en parallèle (max 4 simultanées) — timeout global 50 s / URL
    final semaphore = <Future>[];
    for (final url in urls) {
      final f = ServerInfoService.analyze(url)
          .timeout(const Duration(seconds: 50),
              onTimeout: () => throw TimeoutException(t('uc_timeout_50'), const Duration(seconds: 50)))
          .then((info) {
        if (mounted) setState(() => _results[url] = _CheckResult.done(info));
      }).catchError((e) {
        if (mounted) setState(() => _results[url] = _CheckResult.error(e is TimeoutException ? t('uc_timeout_desc') : '$e'));
      });
      semaphore.add(f);
      if (semaphore.length >= 4) {
        await Future.wait(semaphore);
        semaphore.clear();
      }
    }
    if (semaphore.isNotEmpty) await Future.wait(semaphore);
  }

  void _checkSingle(String url) {
    _inputCtrl.text = url;
    _checkAll();
  }

  void _clearResults() {
    setState(() { _results.clear(); _queue.clear(); });
  }

  // ── UI ───────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final hasResults = _results.isNotEmpty;

    return GestureDetector(
      onTap: _inputFocus.unfocus,
      child: Scaffold(        appBar: AppBar(
          backgroundColor: Theme.of(context).colorScheme.surface,
          iconTheme: const IconThemeData(color: Colors.white70),
          title: const Row(children: [
            Icon(Icons.link, color: Colors.tealAccent, size: 20),
            SizedBox(width: 8),
            Text('URL Checker', style: TextStyle(fontSize: 16, color: Colors.tealAccent, fontWeight: FontWeight.bold)),
          ]),
          actions: [
            if (hasResults)
              IconButton(
                icon: const Icon(Icons.delete_sweep_outlined, size: 20),
                tooltip: t('uc_clear'),
                onPressed: _clearResults,
              ),
          ],
        ),
        body: LayoutBuilder(builder: (ctx, c) {
          final inner = Column(children: [
          // Header COCKPIT (v6.9.39)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: CockpitHeader(title: t('uc_appbar'), accent: const Color(0xFF7DFFB2)),
          ),
          // ── Zone de saisie ────────────────────────────────────────────────
          Container(
            color: const Color(0xFF0A1520),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(children: [
              TextField(
                controller: _inputCtrl,
                focusNode: _inputFocus,
                maxLines: 4,
                minLines: 2,
                style: const TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'monospace'),
                decoration: InputDecoration(
                  hintText: 'http://host:port\nhttp://foli.live:8789/c/\nhttp://ottplus.ottpro2.org, http://400400.fyi:8080/c/',
                  hintStyle: const TextStyle(color: Colors.white24, fontSize: 11),
                  filled: true,
                  fillColor: const Color(0xFF111E2B),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                  contentPadding: const EdgeInsets.all(10),
                  suffixIcon: _inputCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 16, color: Colors.white38),
                          onPressed: () { _inputCtrl.clear(); setState(() {}); },
                        )
                      : null,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _checkAll,
                  icon: const Icon(Icons.search, size: 16),
                  label: Text(() {
                    final n = _parseUrls(_inputCtrl.text).length;
                    if (n == 0) return t('uc_analyze_0');
                    if (n == 1) return t('uc_analyze_1');
                    return t('uc_analyze_n').replaceAll('%n', '$n');
                  }()),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.teal[700],
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 11),
                  ),
                ),
              ),
            ]),
          ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              children: [
                // ── Résultats ─────────────────────────────────────────────
                for (final url in _queue)
                  if (_results.containsKey(url))
                    _ResultCard(
                      url: url,
                      result: _results[url]!,
                      language: widget.language,
                      aiManager: widget.aiManager,
                      telegram: widget.telegram,
                      proxyManager: widget.proxyManager,
                    ),

                // ── Historique ────────────────────────────────────────────
                if (_history.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(children: [
                    const Icon(Icons.history, size: 13, color: Colors.white38),
                    const SizedBox(width: 6),
                    Text(t('uc_history'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 0.8)),
                    const Spacer(),
                    GestureDetector(
                      onTap: () async {
                        setState(() => _history.clear());
                        final p = await SharedPreferences.getInstance();
                        await p.remove('url_checker_history');
                      },
                      child: Text(t('uc_clear'), style: const TextStyle(color: Colors.red, fontSize: 10)),
                    ),
                  ]),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 6, children: _history.map((url) {
                    final uri = Uri.tryParse(url);
                    final label = uri != null ? (uri.host + (uri.hasPort && uri.port != 80 && uri.port != 443 ? ':${uri.port}' : '')) : url;
                    return ActionChip(
                      avatar: const Icon(Icons.link, size: 12),
                      label: Text(label, style: const TextStyle(fontSize: 10, fontFamily: 'monospace')),
                      onPressed: () => _checkSingle(url),
                      backgroundColor: const Color(0xFF0D1A26),
                      side: const BorderSide(color: Colors.white12, width: 0.5),
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                    );
                  }).toList()),
                ],
              ],
            ),
          ),
          ]);
          if (c.maxWidth < 600) return inner;
          return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 720, minHeight: c.maxHeight, maxHeight: c.maxHeight),
            child: inner));
        }),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────

class _CheckResult {
  final bool loading;
  final ServerInfo? info;
  final String? error;

  const _CheckResult._({required this.loading, this.info, this.error});
  factory _CheckResult.loading() => const _CheckResult._(loading: true);
  factory _CheckResult.done(ServerInfo info) => _CheckResult._(loading: false, info: info);
  factory _CheckResult.error(String e) => _CheckResult._(loading: false, error: e);
}

// ─────────────────────────────────────────────────────────────────────────────

class _ResultCard extends StatefulWidget {
  final String url;
  final _CheckResult result;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;

  const _ResultCard({
    required this.url,
    required this.result,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
  });

  @override
  State<_ResultCard> createState() => _ResultCardState();
}

class _ResultCardState extends State<_ResultCard> {
  String t(String key) => Translations.t(widget.language, key);

  bool _uaExpanded = false;
  Timer? _elapsedTimer;
  int _elapsedSec = 0;

  @override
  void initState() {
    super.initState();
    if (widget.result.loading) {
      _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => _elapsedSec++);
      });
    }
  }

  @override
  void didUpdateWidget(_ResultCard old) {
    super.didUpdateWidget(old);
    if (!widget.result.loading) {
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
    }
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    super.dispose();
  }

  String get _host {
    final uri = Uri.tryParse(widget.url);
    if (uri == null) return widget.url;
    return uri.host + (uri.hasPort && uri.port != 80 && uri.port != 443 ? ':${uri.port}' : '');
  }

  // ── Évaluation sécurité ──────────────────────────────────────────────────
  List<_SecEntry> _security(ServerInfo i) {
    final list = <_SecEntry>[];
    // HTTPS
    if (widget.url.startsWith('https')) {
      list.add(_SecEntry('HTTPS', t('uc_sec_https_ok'), true));
    } else {
      list.add(_SecEntry(t('uc_sec_http_clear_label'), t('uc_sec_http_clear'), false));
    }
    // Endpoints exposés
    if (i.detectedType == 'xtream') {
      list.add(_SecEntry('/player_api.php${t('uc_sec_exposed_suffix')}', t('uc_sec_xtream_desc'), false));
    }
    if (i.detectedPortalPath.isNotEmpty) {
      list.add(_SecEntry('${i.detectedPortalPath}${t('uc_sec_exposed_suffix')}', t('uc_sec_stalker_desc'), false));
    }
    // Ports
    final dangerPorts = i.openPorts.where((p) => ['8080', '2082', '25461'].contains(p)).toList();
    if (dangerPorts.isNotEmpty) {
      list.add(_SecEntry(t('uc_sec_ports_label').replaceAll('%1', dangerPorts.join(', ')), t('uc_sec_ports_desc'), false));
    }
    // Connexions actives
    if (i.activeCons != null && i.maxCons != null && i.maxCons! > 0) {
      final ratio = i.activeCons! / i.maxCons!;
      final consLabel = t('uc_active_conn').replaceAll('%1', '${i.activeCons}').replaceAll('%2', '${i.maxCons}');
      if (ratio < 0.5) {
        list.add(_SecEntry('$consLabel (${(ratio * 100).toStringAsFixed(0)}%)', t('uc_sec_low_load'), false));
      } else if (ratio > 0.9) {
        list.add(_SecEntry(consLabel, t('uc_sec_saturated'), true));
      } else {
        list.add(_SecEntry(consLabel, t('uc_sec_moderate'), null));
      }
    }
    return list;
  }

  void _copyReport(ServerInfo i) {
    final buf = StringBuffer();
    buf.writeln('=== URL Checker — ${_host} ===');
    buf.writeln('URL       : ${widget.url}');
    buf.writeln('IP        : ${i.ip}');
    buf.writeln('Pays      : ${i.country} (${i.countryCode})');
    buf.writeln('Ville     : ${i.city}, ${i.region}');
    buf.writeln('FAI       : ${i.isp}');
    buf.writeln('Latence   : ${i.latencyMs >= 0 ? '${i.latencyMs} ms' : 'N/A'}');
    buf.writeln('HTTP      : ${i.httpStatus}');
    buf.writeln('Serveur   : ${i.serverSoftware}');
    buf.writeln('Type      : ${i.detectedType.toUpperCase()}');
    buf.writeln('Panel     : ${i.panelSoftware.isNotEmpty ? i.panelSoftware : '?'}');
    if (i.detectedPortalPath.isNotEmpty) buf.writeln('Portail   : ${i.detectedPortalPath}');
    if (i.portalVersion.isNotEmpty) buf.writeln('Version   : ${i.portalVersion}');
    if (i.activeCons != null) buf.writeln('Connexions: ${i.activeCons}/${i.maxCons}');
    if (i.openPorts.isNotEmpty) buf.writeln('Ports     : ${i.openPorts.join(', ')}');
    if (i.hasWaf) buf.writeln('WAF       : ${i.wafType}');
    if (i.isHoneypot) buf.writeln('HONEYPOT  : OUI (token=${i.honeypotToken})');
    if (i.contentEndpoint.isNotEmpty) buf.writeln('Contenu   : ${i.contentEndpoint}');
    if (i.liveChannelsSample > 0) buf.writeln('Live échantillon : ${i.liveChannelsSample} chaînes');
    if (i.recommendedUa.isNotEmpty) buf.writeln('UA recommandé : ${i.recommendedUa}');
    buf.writeln('Threads   : ${i.recommendedThreads}');
    buf.writeln('Proxy     : ${i.recommendedUseProxy ? 'OUI' : 'Optionnel'}');
    for (final tip in i.scanTips) buf.writeln('  • $tip');
    Clipboard.setData(ClipboardData(text: buf.toString()));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(t('uc_report_copied')), duration: const Duration(seconds: 1)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.result;

    // ── Chargement ─────────────────────────────────────────────────────────
    if (r.loading) {
      return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF0D1A26),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white12),
        ),
        child: Row(children: [
          const SizedBox(width: 16, height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.tealAccent)),
          const SizedBox(width: 10),
          Expanded(child: Text(_host, style: const TextStyle(color: Colors.white54, fontFamily: 'monospace', fontSize: 12))),
          Text(t('uc_analyzing').replaceAll('%n', '${_elapsedSec}'), style: const TextStyle(color: Colors.white38, fontSize: 10)),
        ]),
      );
    }

    // ── Erreur ─────────────────────────────────────────────────────────────
    if (r.error != null) {
      return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.red.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
        ),
        child: Row(children: [
          const Icon(Icons.error_outline, color: Colors.redAccent, size: 16),
          const SizedBox(width: 8),
          Expanded(child: Text(_host, style: const TextStyle(color: Colors.redAccent, fontFamily: 'monospace', fontSize: 12))),
          const SizedBox(width: 6),
          Text(r.error!, style: const TextStyle(color: Colors.red, fontSize: 10)),
        ]),
      );
    }

    // ── Résultat complet ───────────────────────────────────────────────────
    final info = r.info!;
    final flag = ServerInfoService.flagEmoji(info.countryCode);
    final sec = _security(info);
    final secOk = sec.where((s) => s.ok == true).length;
    final secBad = sec.where((s) => s.ok == false).length;

    // Couleur bordure selon type détecté
    final borderColor = info.detectedType == 'mag'
        ? Colors.blueAccent.withValues(alpha: 0.5)
        : info.detectedType == 'xtream'
            ? Colors.purpleAccent.withValues(alpha: 0.5)
            : Colors.teal.withValues(alpha: 0.3);

    // Couleur latence
    final latColor = info.latencyMs < 0 ? Colors.grey
        : info.latencyMs < 300 ? Colors.greenAccent
        : info.latencyMs < 800 ? Colors.orangeAccent : Colors.redAccent;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1A26),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: 0.8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [

        // ── En-tête ───────────────────────────────────────────────────────
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: const Color(0xFF0A1520),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // ── Gros badge statut global ───────────────────────────────
            _buildAliveBadge(info),
            const SizedBox(height: 6),
            // ── Score PRL + Anti-bot (v6.9.27) ─────────────────────────
            // Score de santé sur 100 calculé à partir de HTTPS + absence
            // d'anti-bot + latence + HTTP status + non-honeypot. Et si un
            // WAF est détecté on le marque clairement (CF, DDoS-Guard…).
            _buildScoreAndWafRow(info),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_host, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13, fontFamily: 'monospace')),
                Text(widget.url, style: const TextStyle(color: Colors.white38, fontSize: 9, fontFamily: 'monospace'), overflow: TextOverflow.ellipsis),
              ])),
              const SizedBox(width: 6),
              // Type badge
              if (info.panelSoftware.isNotEmpty)
                _badge(info.panelSoftware.length > 12 ? info.panelSoftware.substring(0, 12) : info.panelSoftware, Colors.purple),
              if (info.panelSoftware.isEmpty && info.detectedType != 'unknown')
                _badge(info.detectedType.toUpperCase(), info.detectedType == 'mag' ? Colors.blue : Colors.deepPurple),
              const SizedBox(width: 4),
              // HTTP status
              _badge('HTTP ${info.httpStatus}', _httpColor(info.httpStatus)),
            ]),
          ]),
        ),

        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [

            // ── Ligne géo + réseau ────────────────────────────────────────
            Wrap(spacing: 10, runSpacing: 6, children: [
              _chip(Icons.router, info.ip, Theme.of(context).colorScheme.primary),
              _chip(Icons.flag_outlined, '$flag ${info.country}', Colors.white70),
              _chip(Icons.location_city, '${info.city}', Colors.white54),
              _chip(Icons.business, _trunc(info.isp, 20), Colors.blueAccent),
              _chip(Icons.speed, info.latencyMs >= 0 ? '${info.latencyMs} ms' : 'N/A', latColor),
              if (info.serverSoftware != '?')
                _chip(Icons.dns, _trunc(info.serverSoftware, 16), Colors.amberAccent),
              if (info.openPorts.isNotEmpty)
                _chip(Icons.settings_ethernet, 'Ports: ${info.openPorts.join(' ')}', Colors.greenAccent),
              if (info.xtreamTimezone != null)
                _chip(Icons.access_time, info.xtreamTimezone!, Colors.white38),
            ]),

            // ── Portail Stalker ───────────────────────────────────────────
            if (info.detectedPortalPath.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.blue.withValues(alpha: 0.08),
                  border: Border.all(color: Colors.blueAccent.withValues(alpha: 0.3)),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(children: [
                  const Icon(Icons.link, size: 12, color: Colors.blueAccent),
                  const SizedBox(width: 6),
                  Expanded(child: Text(info.detectedPortalPath,
                      style: const TextStyle(color: Colors.blueAccent, fontSize: 11, fontFamily: 'monospace'))),
                  if (info.portalVersion.isNotEmpty)
                    Text('v${info.portalVersion}', style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ]),
              ),
            ],

            // ── Connexions Xtream ─────────────────────────────────────────
            if (info.activeCons != null && info.maxCons != null) ...[
              const SizedBox(height: 8),
              _connBar(info.activeCons!, info.maxCons!),
            ],

            // ── Sécurité ─────────────────────────────────────────────────
            const SizedBox(height: 10),
            Row(children: [
              const Icon(Icons.security, size: 12, color: Colors.white38),
              const SizedBox(width: 6),
              Text(t('uc_security'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 0.8)),
              const SizedBox(width: 8),
              if (secOk > 0) _badge('$secOk ✓', Colors.green),
              const SizedBox(width: 4),
              if (secBad > 0) _badge('$secBad ✗', Colors.red),
            ]),
            const SizedBox(height: 6),
            for (final s in sec) _secRow(s),

            // ── UA Compat (MAG seulement) ─────────────────────────────────
            if (info.uaCompatibility.isNotEmpty) ...[
              const SizedBox(height: 10),
              GestureDetector(
                onTap: () => setState(() => _uaExpanded = !_uaExpanded),
                child: Row(children: [
                  const Icon(Icons.devices, size: 12, color: Colors.white38),
                  const SizedBox(width: 6),
                  Text(t('uc_ua_compat'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 0.8)),
                  const SizedBox(width: 6),
                  Text(
                    t('uc_models_ok')
                        .replaceAll('%1', '${info.uaCompatibility.values.where((c) => c == 200).length}')
                        .replaceAll('%2', '${info.uaCompatibility.length}'),
                    style: const TextStyle(color: Colors.tealAccent, fontSize: 10),
                  ),
                  const Spacer(),
                  Icon(_uaExpanded ? Icons.expand_less : Icons.expand_more, size: 16, color: Colors.white38),
                ]),
              ),
              if (_uaExpanded) ...[
                const SizedBox(height: 6),
                _uaMatrix(info),
              ],
            ],

            // ── Analyse avancée (v6.6.95) ───────────────────────────────
            if (info.isHoneypot || info.hasWaf || info.scanTips.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(children: [
                Icon(info.isHoneypot ? Icons.warning_amber_rounded : Icons.lightbulb_outline,
                     size: 12, color: info.isHoneypot ? Colors.redAccent : Colors.amberAccent),
                const SizedBox(width: 6),
                Text(info.isHoneypot ? t('uc_honeypot_detected') : t('uc_scan_reco'),
                     style: TextStyle(
                       color: info.isHoneypot ? Colors.redAccent : Colors.amberAccent,
                       fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.8)),
              ]),
              const SizedBox(height: 4),
              if (info.isHoneypot) Container(
                padding: const EdgeInsets.all(6),
                margin: const EdgeInsets.only(bottom: 4),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: Colors.redAccent.withValues(alpha: 0.5)),
                ),
                child: Text('${t('uc_sentinel_token')}${info.honeypotToken.length > 32 ? info.honeypotToken.substring(0,32)+"…" : info.honeypotToken}',
                     style: const TextStyle(color: Colors.redAccent, fontSize: 9, fontFamily: 'monospace')),
              ),
              for (final tip in info.scanTips) Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(tip, style: const TextStyle(color: Colors.white70, fontSize: 10)),
              ),
              if (!info.isHoneypot) ...[
                const SizedBox(height: 4),
                Row(children: [
                  _chip(Icons.hub, 'Threads: ${info.recommendedThreads}', Colors.cyanAccent),
                  const SizedBox(width: 10),
                  if (info.recommendedUa.isNotEmpty)
                    _chip(Icons.devices, 'UA: ${info.recommendedUa}', Colors.greenAccent),
                  const SizedBox(width: 10),
                  _chip(info.recommendedUseProxy ? Icons.vpn_lock : Icons.vpn_lock_outlined,
                        info.recommendedUseProxy ? t('uc_proxy_yes') : t('uc_proxy_optional'),
                        info.recommendedUseProxy ? Colors.orangeAccent : Colors.white54),
                ]),
              ],
            ],

            // ── Actions ───────────────────────────────────────────────────
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.search, size: 14),
                  label: Text(t('uc_scan'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: info.isHoneypot ? Colors.red.shade900 : Theme.of(context).colorScheme.primary,
                    foregroundColor: Colors.black87,
                    padding: const EdgeInsets.symmetric(vertical: 9),
                  ),
                  onPressed: () => Navigator.push(context, MaterialPageRoute(
                    builder: (_) => ServerTypeScreen(
                      server: widget.url,
                      language: widget.language,
                      aiManager: widget.aiManager,
                      telegram: widget.telegram,
                      proxyManager: widget.proxyManager,
                      scannerName: 'URL Checker',
                      initialType: info.suggestedScanType,
                      initialPortalEndpoint: info.detectedPortalPath.isNotEmpty ? info.detectedPortalPath : null,
                    ),
                  )),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 14),
                label: const Text('Copier', style: TextStyle(fontSize: 11)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white54,
                  side: const BorderSide(color: Colors.white24, width: 0.6),
                  padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 12),
                ),
                onPressed: () => _copyReport(info),
              ),
            ]),

          ]),
        ),
      ]),
    );
  }

  // ── Widgets helpers ─────────────────────────────────────────────────────────

  /// Gros badge statut global : ACTIF / INACTIF / BLOQUÉ / LENT
  /// Lit httpStatus, latencyMs, detectedType pour produire un verdict clair.
  Widget _buildAliveBadge(ServerInfo info) {
    final code = info.httpStatus;
    final lat = info.latencyMs;
    String label;
    String subtitle;
    IconData icon;
    Color color;

    // Un portail IPTV détecté (version.js/xpcom trouvés, handshake, panel…) est
    // la vérité terrain : si la détection a réussi, le serveur EST joignable et
    // vivant, même si la racine "/" renvoie 401/403/404/5xx — beaucoup de
    // portails (fronts CDN "CDN PROXY SERVICE", Ministra, etc.) renvoient
    // volontairement une erreur sur "/" tout en servant /c/ et le handshake.
    // Cette branche passe donc AVANT les verdicts basés sur le code racine.
    final hasPortal = info.detectedType == 'mag' || info.detectedType == 'xtream' ||
                      info.detectedPortalPath.isNotEmpty || info.panelSoftware.isNotEmpty;
    if (hasPortal) {
      final slow = lat > 3000;
      label = slow ? t('uc_alive_active_slow') : t('uc_alive_active');
      final typeStr = info.detectedType == 'unknown' ? 'IPTV' : info.detectedType.toUpperCase();
      final rootNote = (code >= 400 || code <= 0)
          ? t('uc_root_note').replaceAll('%1', code <= 0 ? '—' : '$code')
          : '';
      subtitle = slow
          ? t('uc_portal_slow').replaceAll('%1', typeStr).replaceAll('%2', '$lat').replaceAll('%3', rootNote)
          : t('uc_portal_ready').replaceAll('%1', typeStr).replaceAll('%2', rootNote);
      icon = slow ? Icons.speed : Icons.check_circle;
      color = slow ? Colors.yellowAccent : Colors.greenAccent;
    } else if (code == 0 || code == -1) {
      label = t('uc_alive_inactive');
      subtitle = t('uc_no_response');
      icon = Icons.cloud_off;
      color = Colors.redAccent;
    } else if (code == 401 || code == 403 || code == 407) {
      label = t('uc_alive_blocked');
      subtitle = t('uc_blocked_desc').replaceAll('%1', '$code');
      icon = Icons.block;
      color = Colors.orange;
    } else if (code == 429 || code == 503) {
      label = t('uc_alive_ratelimit');
      subtitle = t('uc_ratelimit_desc').replaceAll('%1', '$code');
      icon = Icons.hourglass_bottom;
      color = Colors.amber;
    } else if (code >= 500) {
      label = t('uc_alive_error');
      subtitle = t('uc_server_error_desc').replaceAll('%1', '$code');
      icon = Icons.error;
      color = Colors.redAccent;
    } else if (code == 404) {
      label = t('uc_alive_inactive');
      subtitle = t('uc_404_desc');
      icon = Icons.help_outline;
      color = Colors.orangeAccent;
    } else if (lat > 3000) {
      label = t('uc_alive_active_slow');
      subtitle = t('uc_slow_desc').replaceAll('%1', '$lat');
      icon = Icons.speed;
      color = Colors.yellowAccent;
    } else {
      label = t('uc_alive_uncertain');
      subtitle = t('uc_uncertain_desc').replaceAll('%1', '$code');
      icon = Icons.help;
      color = Colors.white54;
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color.withValues(alpha: 0.6), width: 1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold, letterSpacing: 1)),
          Text(subtitle, style: TextStyle(color: color.withValues(alpha: 0.85), fontSize: 10)),
        ])),
      ]),
    );
  }

  /// Score de santé PRL sur 100 — synthèse rapide de la qualité du portail.
  /// Pondération : HTTPS (15), absence d'anti-bot (25), non-honeypot (20),
  /// HTTP 2xx/3xx (15), latence (15), type reconnu (10). Un serveur HTTP
  /// nu, sans anti-bot, répondant 200 en 150 ms et exposant un portail
  /// connu atteindra 95-100 ; un serveur CF-protégé 403 chutera à ~25.
  int _computeScore(ServerInfo i) {
    int score = 0;
    // HTTPS (15)
    if (widget.url.startsWith('https')) score += 15;
    else score += 7;
    // Anti-bot (25) — pas de WAF = plein score
    if (!i.hasWaf) score += 25;
    // Honeypot (20) — pas un piège = plein score
    if (!i.isHoneypot) score += 20;
    // HTTP status (15)
    final s = i.httpStatus;
    if (s >= 200 && s < 400) score += 15;
    else if (s == 401 || s == 403) score += 8;
    // Latence (15)
    final ms = i.latencyMs;
    if (ms < 0) score += 0;
    else if (ms < 200) score += 15;
    else if (ms < 500) score += 11;
    else if (ms < 1000) score += 7;
    else if (ms < 2000) score += 3;
    // Type reconnu (10)
    if (i.detectedType == 'xtream' || i.detectedType == 'mag') score += 10;
    return score.clamp(0, 100);
  }

  Color _scoreColor(int s) =>
      s >= 80 ? const Color(0xFF7DFFB2)
    : s >= 60 ? const Color(0xFFFFD86B)
    : s >= 40 ? const Color(0xFFFFB86B)
              : const Color(0xFFFF6B6B);

  /// Ligne entête : chip score grand + chip anti-bot clair si WAF détecté.
  Widget _buildScoreAndWafRow(ServerInfo info) {
    final score = _computeScore(info);
    final color = _scoreColor(score);
    final verdict = score >= 80 ? 'EXCELLENT'
                  : score >= 60 ? 'BON'
                  : score >= 40 ? 'MOYEN'
                                : 'FAIBLE';
    return Row(children: [
      // Chip score : grand chiffre + /100 + verdict
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [
            color.withValues(alpha: 0.18),
            color.withValues(alpha: 0.05),
          ]),
          border: Border.all(color: color.withValues(alpha: 0.55), width: 0.8),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.verified_outlined, size: 14, color: Color(0xFFCD7F32)),
          const SizedBox(width: 5),
          Text('$score',
              style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.w900,
                  fontFamily: 'monospace', letterSpacing: -0.5, height: 1)),
          Text('/100',
              style: TextStyle(color: color.withValues(alpha: 0.6), fontSize: 9, fontFamily: 'monospace')),
          const SizedBox(width: 6),
          Text(verdict,
              style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.bold, letterSpacing: 1)),
        ]),
      ),
      const SizedBox(width: 6),
      // Chip anti-bot si WAF détecté — rouge, bien visible
      if (info.hasWaf) Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xFFFF6B6B).withValues(alpha: 0.12),
          border: Border.all(color: const Color(0xFFFF6B6B).withValues(alpha: 0.6), width: 0.8),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.shield_outlined, size: 12, color: Color(0xFFFF6B6B)),
          const SizedBox(width: 4),
          Text(info.wafType.isNotEmpty ? info.wafType.toUpperCase() : 'ANTI-BOT',
              style: const TextStyle(color: Color(0xFFFF6B6B), fontSize: 10,
                  fontWeight: FontWeight.bold, letterSpacing: 0.8)),
        ]),
      ),
      if (!info.hasWaf) Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xFF7DFFB2).withValues(alpha: 0.10),
          border: Border.all(color: const Color(0xFF7DFFB2).withValues(alpha: 0.4), width: 0.6),
          borderRadius: BorderRadius.circular(6),
        ),
        child: const Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.check_circle_outline, size: 12, color: Color(0xFF7DFFB2)),
          SizedBox(width: 4),
          Text('NO-WAF',
              style: TextStyle(color: Color(0xFF7DFFB2), fontSize: 10,
                  fontWeight: FontWeight.bold, letterSpacing: 0.8)),
        ]),
      ),
    ]);
  }

  Widget _badge(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.15),
      border: Border.all(color: color.withValues(alpha: 0.5), width: 0.6),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(label, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.bold)),
  );

  Widget _chip(IconData icon, String label, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 10, color: color.withValues(alpha: 0.8)),
      const SizedBox(width: 3),
      Text(label, style: TextStyle(color: color, fontSize: 9, fontFamily: 'monospace')),
    ],
  );

  Widget _secRow(_SecEntry s) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(children: [
      Icon(
        s.ok == true ? Icons.check_circle_outline : s.ok == false ? Icons.cancel_outlined : Icons.info_outline,
        size: 12,
        color: s.ok == true ? Colors.greenAccent : s.ok == false ? Colors.redAccent : Colors.orangeAccent,
      ),
      const SizedBox(width: 6),
      Expanded(child: Text(s.label, style: TextStyle(
        color: s.ok == true ? Colors.greenAccent : s.ok == false ? Colors.red[300] : Colors.orangeAccent,
        fontSize: 10,
      ))),
      Text(s.detail, style: const TextStyle(color: Colors.white38, fontSize: 9), overflow: TextOverflow.ellipsis),
    ]),
  );

  Widget _connBar(int active, int max) {
    final ratio = max > 0 ? (active / max).clamp(0.0, 1.0) : 0.0;
    final barColor = ratio < 0.5 ? Colors.greenAccent : ratio < 0.85 ? Colors.orangeAccent : Colors.redAccent;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(t('uc_active_conn').replaceAll('%1', '$active').replaceAll('%2', '$max'),
            style: TextStyle(color: barColor, fontSize: 10, fontFamily: 'monospace')),
        const SizedBox(width: 6),
        Text('(${(ratio * 100).toStringAsFixed(0)}%)',
            style: const TextStyle(color: Colors.white38, fontSize: 10)),
      ]),
      const SizedBox(height: 4),
      ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: LinearProgressIndicator(
          value: ratio,
          backgroundColor: Colors.white12,
          valueColor: AlwaysStoppedAnimation(barColor),
          minHeight: 4,
        ),
      ),
    ]);
  }

  Widget _uaMatrix(ServerInfo info) {
    final entries = info.uaCompatibility.entries.toList()
      ..sort((a, b) => (b.value == 200 ? 1 : 0) - (a.value == 200 ? 1 : 0));
    return Wrap(spacing: 5, runSpacing: 5, children: entries.map((e) {
      final ok = e.value == 200;
      final latMs = info.uaLatencyMs[e.key];
      final latLabel = (latMs != null && latMs >= 0) ? '  ${latMs}ms' : '';
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: ok ? Colors.green.withValues(alpha: 0.1) : Colors.red.withValues(alpha: 0.08),
          border: Border.all(color: ok ? Colors.greenAccent.withValues(alpha: 0.4) : Colors.red.withValues(alpha: 0.2), width: 0.6),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          '${ok ? '✓' : '✗'} ${e.key}$latLabel',
          style: TextStyle(color: ok ? Colors.greenAccent : Colors.red[300], fontSize: 9, fontFamily: 'monospace'),
        ),
      );
    }).toList());
  }

  Color _httpColor(int code) {
    if (code == 200) return Colors.green;
    if (code == 512) return Theme.of(context).colorScheme.primary;
    if (code == 404) return Colors.orange;
    if (code >= 400 && code < 500) return Colors.orangeAccent;
    if (code >= 500) return Colors.redAccent;
    if (code > 200 && code < 400) return Colors.blueAccent;
    return Colors.grey;
  }

  String _trunc(String s, int max) => s.length > max ? '${s.substring(0, max)}…' : s;
}

class _SecEntry {
  final String label;
  final String detail;
  final bool? ok; // true=bon, false=mauvais, null=neutre
  const _SecEntry(this.label, this.detail, this.ok);
}
