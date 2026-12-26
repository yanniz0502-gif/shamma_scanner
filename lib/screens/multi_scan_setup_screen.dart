import 'dart:collection';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/cockpit_header.dart';
import 'package:file_picker/file_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/urlscan_service.dart';
import '../services/translations.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import 'multi_dashboard_screen.dart';
import 'settings_screen.dart';

class MultiScanSetupScreen extends StatefulWidget {
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;
  final String scannerName;
  final List<UrlScanResult>? urlScanResults; // pré-rempli depuis URLScan

  const MultiScanSetupScreen({
    super.key,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    required this.scannerName,
    this.urlScanResults,
  });

  @override
  State<MultiScanSetupScreen> createState() => _MultiScanSetupScreenState();
}

class _MultiScanSetupScreenState extends State<MultiScanSetupScreen> {
  String t(String key) => Translations.t(widget.language, key);

  // Serveurs
  final List<_SrvEntry> _servers = [];
  final _manualCtrl = TextEditingController();

  // Combos
  List<String> _combos = [];
  String? _comboFile;
  String _comboType = ''; // 'MAC', 'Xtream', 'Mixte', ''

  // Config
  int _threads = 50;
  bool _useProxies = false;
  bool _extremeMode = false;

  static const _kComboPath    = 'multi_scan_combo_path';
  static const _kComboContent = 'multi_scan_combo_content';

  @override
  void initState() {
    super.initState();
    _loadFromUrlScan();
    _restoreCombo();
    _loadExtremeSetting();
  }

  Future<void> _loadExtremeSetting() async {
    final s = await ShammaSettings.load();
    if (!mounted) return;
    setState(() => _extremeMode = s[ShammaSettings.kExtreme] ?? false);
  }

  Future<void> _restoreCombo() async {
    final p = await SharedPreferences.getInstance();
    final path    = p.getString(_kComboPath) ?? '';
    final content = p.getString(_kComboContent) ?? '';
    if (content.isEmpty) return;
    final lines = content.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    if (!mounted) return;
    setState(() {
      _combos    = lines;
      _comboFile = path.isNotEmpty ? path.split(Platform.pathSeparator).last : 'combos (mémoire)';
      _comboType = _detectType(lines);
    });
  }

  Future<void> _saveCombo(List<String> lines, String name) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kComboPath, name);
    await p.setString(_kComboContent, lines.join('\n'));
  }

  String _detectType(List<String> lines) {
    if (lines.isEmpty) return '';
    final macRe = RegExp(r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$');
    int macs = 0, xtr = 0;
    for (final l in lines.take(50)) {
      if (macRe.hasMatch(l.trim())) macs++;
      else if (l.contains(':')) xtr++;
    }
    if (macs > 0 && xtr == 0) return 'MAC';
    if (xtr > 0 && macs == 0) return 'Xtream';
    if (macs > 0 && xtr > 0)  return 'Mixte';
    return 'Xtream';
  }

  @override
  void dispose() {
    _manualCtrl.dispose();
    super.dispose();
  }

  void _loadFromUrlScan() {
    final results = widget.urlScanResults;
    if (results == null) return;
    final seen = <String>{};
    for (final r in results) {
      if (seen.add(r.baseServer)) {
        _servers.add(_SrvEntry(
          url: r.baseServer,
          domain: r.domain,
          status: r.status,
          hasSlashC: r.hasSlashC,
          selected: r.hasSlashC || r.status == '200',
        ));
      }
    }
  }

  Future<void> _loadComboFile() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['txt']);
    if (result != null && result.files.single.path != null) {
      final lines = await File(result.files.single.path!).readAsLines();
      final raw = lines.map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
      final unique = LinkedHashSet<String>.from(raw).toList();
      final name = result.files.single.name;
      final type = _detectType(unique);
      setState(() {
        _combos    = unique;
        _comboFile = name;
        _comboType = type;
      });
      await _saveCombo(unique, result.files.single.path!);
    }
  }

  void _addManual() {
    final raw = _manualCtrl.text.trim();
    if (raw.isEmpty) return;
    final lines = raw.split(RegExp(r'[\r\n,;]+'));
    for (final l in lines) {
      final url = l.trim();
      if (url.isEmpty) continue;
      final full = url.startsWith('http') ? url : 'http://$url';
      final uri = Uri.tryParse(full);
      if (uri == null) continue;
      final port = uri.hasPort ? ':${uri.port}' : '';
      final base = '${uri.scheme}://${uri.host}$port';
      if (_servers.any((s) => s.url == base)) continue;
      _servers.add(_SrvEntry(url: base, domain: uri.host, status: '?', hasSlashC: false, selected: true));
    }
    _manualCtrl.clear();
    setState(() {});
  }

  int get _selectedCount => _servers.where((s) => s.selected).length;

  void _launch() {
    final selected = _servers.where((s) => s.selected).map((s) => s.url).toList();
    if (selected.isEmpty || _combos.isEmpty) return;
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => MultiDashboardScreen(
        servers: selected,
        combos: _combos,
        threads: _threads,
        language: widget.language,
        aiManager: widget.aiManager,
        telegram: widget.telegram,
        proxyManager: widget.proxyManager,
        // v6.9.41 — Mode extrême compatible avec les proxys : si la pool est
        // chargée et que l'utilisateur veut les utiliser, on respecte son choix
        // (avant on forçait useProxies=false en extrême, ce qui tapait 500
        // threads depuis l'IP réelle et la grillait en quelques secondes puis
        // affichait une bannière trompeuse « change de pool de proxys »).
        useProxies: _useProxies,
        scannerName: widget.scannerName,
        isExtreme: _extremeMode,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final canLaunch = _selectedCount > 0 && _combos.isNotEmpty;

    return Scaffold(      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        iconTheme: const IconThemeData(color: Colors.white70),
        title: Row(children: [
          Icon(Icons.blur_on, color: Theme.of(context).colorScheme.primary, size: 20),
          SizedBox(width: 8),
          Text(t('multi_scan_title'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 16)),
        ]),
      ),
      body: LayoutBuilder(builder: (ctx, c) {
        final inner = Column(children: [
        // Header COCKPIT (v6.9.40)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: CockpitHeader(title: t('ms_title'), accent: const Color(0xFFFFB86B)),
        ),
        // ── Résumé config ──────────────────────────────────────────────────
        Container(
          color: const Color(0xFF0A1520),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(children: [
            _chip(t('ms_servers_chip').replaceAll('%n', '$_selectedCount'), Theme.of(context).colorScheme.primary),
            const SizedBox(width: 8),
            _chip(t('ms_combos_chip').replaceAll('%n', '${_combos.length}'), Colors.greenAccent),
            const SizedBox(width: 8),
            if (_extremeMode) _chip(t('ms_extreme_chip'), Colors.redAccent),
            const Spacer(),
            ElevatedButton.icon(
              onPressed: canLaunch ? _launch : null,
              icon: const Icon(Icons.play_arrow, size: 18),
              label: Text(t('ms_launch').replaceAll('%n', '$_selectedCount')),
              style: ElevatedButton.styleFrom(
                backgroundColor: canLaunch ? Colors.green[700] : Colors.grey[800],
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              ),
            ),
          ]),
        ),

        Expanded(child: LayoutBuilder(builder: (context, constraints) {
          final narrow = constraints.maxWidth < 600;
          final pad = narrow ? 10.0 : 14.0;
          return SingleChildScrollView(
          padding: EdgeInsets.all(pad),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [

            // ── 1. Combo file ──────────────────────────────────────────────
            _sectionTitle('1. COMBO // FILE'),
            const SizedBox(height: 8),
            GestureDetector(
              onTap: _loadComboFile,
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF0D1A2A),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _comboFile != null ? Colors.greenAccent.withValues(alpha: 0.3) : const Color(0xFF1A2E42)),
                ),
                child: Stack(children: [
                  Positioned(
                    left: 0, top: 0, bottom: 0,
                    child: Container(
                      width: 3,
                      decoration: BoxDecoration(
                        color: _comboFile != null ? Colors.greenAccent : const Color(0xFF1A2E42),
                        borderRadius: const BorderRadius.only(topLeft: Radius.circular(10), bottomLeft: Radius.circular(10)),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 12, right: 12, top: 12, bottom: 12),
                    child: Row(children: [
                      Container(
                        width: 36, height: 36,
                        decoration: BoxDecoration(
                          color: _comboFile != null ? Colors.greenAccent.withValues(alpha: 0.12) : Colors.white.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.file_open, size: 18, color: _comboFile != null ? Colors.greenAccent : Colors.white38),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(
                          _comboFile != null ? _comboFile! : 'CHARGER COMBOS.TXT',
                          style: TextStyle(fontFamily: 'monospace', fontSize: 12, fontWeight: FontWeight.bold, color: _comboFile != null ? Colors.greenAccent : const Color(0xFF5A7A99), letterSpacing: 0.3),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          _comboFile != null ? '${_combos.length} entrées chargées' : 'user:pass ou MAC — un par ligne',
                          style: const TextStyle(fontSize: 10, color: Color(0xFF3A5A70)),
                        ),
                      ])),
                      if (_comboFile != null) ...[
                        if (_comboType.isNotEmpty)
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: (_comboType == 'MAC' ? Colors.orangeAccent : _comboType == 'Xtream' ? Theme.of(context).colorScheme.primary : Colors.purpleAccent).withValues(alpha: 0.15),
                              border: Border.all(color: (_comboType == 'MAC' ? Colors.orangeAccent : _comboType == 'Xtream' ? Theme.of(context).colorScheme.primary : Colors.purpleAccent).withValues(alpha: 0.6), width: 0.5),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(_comboType, style: TextStyle(color: _comboType == 'MAC' ? Colors.orangeAccent : _comboType == 'Xtream' ? Theme.of(context).colorScheme.primary : Colors.purpleAccent, fontSize: 9, fontWeight: FontWeight.bold)),
                          ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.greenAccent.withValues(alpha: 0.1),
                            border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.4), width: 0.5),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text('${_combos.length}', style: const TextStyle(color: Colors.greenAccent, fontSize: 10, fontWeight: FontWeight.bold, fontFamily: 'monospace')),
                        ),
                      ] else
                        const Icon(Icons.chevron_right, color: Color(0xFF3A5A70), size: 18),
                    ]),
                  ),
                ]),
              ),
            ),

            const SizedBox(height: 20),

            // ── 2. Serveurs ────────────────────────────────────────────────
            _sectionTitle('2. Serveurs cibles'),
            const SizedBox(height: 6),
            // Ajout manuel
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _manualCtrl,
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'monospace'),
                  decoration: InputDecoration(
                    hintText: 'http://server.com:8080  (un par ligne)',
                    hintStyle: const TextStyle(color: Colors.white38, fontSize: 11),
                    filled: true, fillColor: const Color(0xFF111E2B),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    isDense: true,
                  ),
                  maxLines: 3,
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _addManual,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.primary,
                  side: BorderSide(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.6), width: 0.8),
                  backgroundColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.07),
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                child: Text(t('ms_add'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
              ),
            ]),
            const SizedBox(height: 8),
            // Boutons sélection globale
            Row(children: [
              TextButton(onPressed: () => setState(() { for (var s in _servers) s.selected = true; }), child: Text(t('ms_select_all'))),
              TextButton(onPressed: () => setState(() { for (var s in _servers) s.selected = false; }), child: Text(t('ms_deselect_all'), style: const TextStyle(color: Colors.red))),
              const Spacer(),
              if (_servers.isNotEmpty)
                TextButton.icon(
                  icon: const Icon(Icons.delete_sweep, size: 14, color: Colors.red),
                  label: Text(t('ms_clear'), style: const TextStyle(color: Colors.red)),
                  onPressed: () => setState(() => _servers.clear()),
                ),
            ]),
            const SizedBox(height: 4),

            // Liste serveurs
            if (_servers.isEmpty)
              Container(
                height: 80,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: const Color(0xFF0A1520), borderRadius: BorderRadius.circular(8)),
                child: Text(t('ms_no_servers'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white38, fontSize: 11)),
              )
            else
              ListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _servers.length,
                itemBuilder: (_, i) {
                  final s = _servers[i];
                  return _buildServerRow(s, i);
                },
              ),

            const SizedBox(height: 20),

            // ── 3. Config ──────────────────────────────────────────────────
            _sectionTitle('3. Configuration'),
            const SizedBox(height: 10),
            Row(children: [
              const Icon(Icons.tune, size: 14, color: Colors.white54),
              const SizedBox(width: 6),
              Text(t('ms_threads_per'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
              Spacer(),
              Text('$_threads', style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold)),
            ]),
            // v6.9.42 — Slider actif en mode extrême aussi, max 500 au lieu
            // de 200 pour que l'utilisateur dose lui-même l'agressivité (avant
            // extrême forçait 500 sans choix possible, trop violent pour la
            // plupart des serveurs).
            Slider(
              value: _threads.clamp(10, _extremeMode ? 500 : 200).toDouble(),
              min: 10,
              max: _extremeMode ? 500 : 200,
              divisions: _extremeMode ? 49 : 19,
              activeColor: _extremeMode ? Colors.redAccent : Theme.of(context).colorScheme.primary,
              onChanged: (v) => setState(() => _threads = v.round()),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t('ms_use_proxies'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
              value: _useProxies,
              activeColor: Theme.of(context).colorScheme.primary,
              onChanged: (v) => setState(() => _useProxies = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Row(children: [
                const Icon(Icons.bolt, size: 14, color: Colors.yellowAccent),
                const SizedBox(width: 6),
                Text(t('ms_extreme_mode'), style: const TextStyle(color: Colors.orangeAccent, fontSize: 12)),
              ]),
              value: _extremeMode,
              activeColor: Colors.redAccent,
              onChanged: (v) async {
                setState(() => _extremeMode = v);
                final p = await SharedPreferences.getInstance();
                await p.setBool(ShammaSettings.kExtreme, v);
              },
            ),
          ]),
        );
        })),
      ]);
      if (c.maxWidth < 600) return inner;
      return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 720, minHeight: c.maxHeight, maxHeight: c.maxHeight),
        child: inner));
      }),
    );
  }

  Widget _buildServerRow(_SrvEntry s, int i) {
    final statusColor = s.status == '200' ? Colors.greenAccent
        : s.status == '?' ? Colors.grey
        : Colors.orange;
    final narrow = MediaQuery.of(context).size.width < 600;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      decoration: BoxDecoration(
        color: s.selected ? const Color(0xFF0D1A26) : const Color(0xFF0A0F14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: s.selected ? (s.hasSlashC ? Colors.greenAccent.withValues(alpha: 0.4) : Theme.of(context).colorScheme.primary.withValues(alpha: 0.2)) : Colors.white10,
          width: 0.6,
        ),
      ),
      child: Row(children: [
        SizedBox(
          width: narrow ? 32 : 40,
          child: Checkbox(
            value: s.selected,
            activeColor: Theme.of(context).colorScheme.primary,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: (v) => setState(() => s.selected = v ?? false),
          ),
        ),
        Expanded(
          child: GestureDetector(
            onTap: () => setState(() => s.selected = !s.selected),
            child: narrow
              ? Text(s.domain, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.domain, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                  Text(s.url, style: const TextStyle(color: Color(0xFF4A6080), fontSize: 10, fontFamily: 'monospace'), overflow: TextOverflow.ellipsis),
                ]),
          ),
        ),
        if (s.hasSlashC)
          Container(
            margin: const EdgeInsets.only(right: 3),
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
            decoration: BoxDecoration(color: Colors.green.withValues(alpha: 0.1), border: Border.all(color: Colors.green.withValues(alpha: 0.5), width: 0.5), borderRadius: BorderRadius.circular(3)),
            child: const Text('/c/', style: TextStyle(color: Colors.greenAccent, fontSize: 8)),
          ),
        Container(
          margin: const EdgeInsets.only(right: 3),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.1), border: Border.all(color: statusColor.withValues(alpha: 0.5), width: 0.5), borderRadius: BorderRadius.circular(3)),
          child: Text(s.status, style: TextStyle(color: statusColor, fontSize: 9, fontWeight: FontWeight.bold)),
        ),
        GestureDetector(
          onTap: () => setState(() => _servers.removeAt(i)),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Icon(Icons.close, size: 13, color: Colors.white38),
          ),
        ),
      ]),
    );
  }

  Widget _sectionTitle(String text) => Row(children: [
    Container(width: 2, height: 13, color: Theme.of(context).colorScheme.primary, margin: EdgeInsets.only(right: 7)),
    Text(text, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold,
        fontSize: 11, letterSpacing: 0.8, fontFamily: 'monospace')),
  ]);

  Widget _chip(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.1), border: Border.all(color: color.withValues(alpha: 0.4)), borderRadius: BorderRadius.circular(10)),
    child: Text(label, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold)),
  );
}

class _SrvEntry {
  final String url;
  final String domain;
  final String status;
  final bool hasSlashC;
  bool selected;
  _SrvEntry({required this.url, required this.domain, required this.status, required this.hasSlashC, required this.selected});
}
