import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../services/account_library_service.dart';
import '../services/scanner_service.dart';
import '../services/translations.dart';
import '../widgets/cockpit_header.dart';
import 'player_screen.dart';
import 'add_account_screen.dart';

class LibraryScreen extends StatefulWidget {
  final String language;
  const LibraryScreen({super.key, this.language = 'fr'});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String t(String k) => Translations.t(widget.language, k);

  List<SavedAccount> _accounts = [];
  bool _loading = true;
  String _filter = '';
  // v6.9.44 — Tri et filtre type pour la bibliothèque
  String _sortMode = 'added_desc'; // added_desc, used_desc, name_asc, channels_desc
  String _typeFilter = 'all';       // all, mag, xtream, m3u
  // v6.9.95 — Onglet principal : 'manual' (comptes ajoutés à la main) ou 'hit'
  // (sauvegardés depuis un scan). Les anciens comptes sans champ source sont
  // traités comme 'hit' par défaut (migration douce côté modèle).
  String _sourceTab = 'manual';     // manual | hit
  // v6.9.96 — Sélection multiple pour suppression en lot.
  bool _selectionMode = false;
  final Set<String> _selected = {};
  final Set<String> _refreshing = {};
  final ScannerService _scanner = ScannerService();

  List<SavedAccount> _applyFiltersAndSort(List<SavedAccount> src) {
    Iterable<SavedAccount> it = src;
    // v6.9.95 — filtre par origine (onglet Mes comptes / Mes hits)
    it = it.where((a) => a.source == _sourceTab);
    if (_typeFilter != 'all') {
      it = it.where((a) => a.type == _typeFilter);
    }
    if (_filter.isNotEmpty) {
      final f = _filter.toLowerCase();
      it = it.where((a) => a.displayName.toLowerCase().contains(f)
          || a.server.toLowerCase().contains(f));
    }
    final list = it.toList();
    switch (_sortMode) {
      case 'used_desc':
        list.sort((a, b) => b.lastUsedMs.compareTo(a.lastUsedMs));
        break;
      case 'name_asc':
        list.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
        break;
      case 'channels_desc':
        int tot(SavedAccount x) => (x.liveCount ?? 0) + (x.vodCount ?? 0) + (x.seriesCount ?? 0);
        list.sort((a, b) => tot(b).compareTo(tot(a)));
        break;
      case 'added_desc':
      default:
        list.sort((a, b) => b.addedMs.compareTo(a.addedMs));
    }
    return list;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final list = await AccountLibraryService.list();
    if (mounted) setState(() { _accounts = list; _loading = false; });
  }

  Future<void> _open(SavedAccount a) async {
    await AccountLibraryService.markUsed(a.id);
    if (!mounted) return;
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => PlayerScreen(hit: a.toHit(), language: widget.language),
    ));
  }

  Future<void> _delete(SavedAccount a) async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: Text(t('lib_delete_account_q'), style: const TextStyle(color: Colors.white)),
      content: Text(a.displayName, style: const TextStyle(color: Colors.white70)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('cancel'))),
        TextButton(onPressed: () => Navigator.pop(c, true),
            child: Text(t('delete_btn'), style: const TextStyle(color: Colors.redAccent))),
      ],
    ));
    if (ok == true) {
      await AccountLibraryService.remove(a.id);
      _load();
    }
  }

  /// Re-check le compte via le scanner et met à jour expires/counts dans la biblio.
  /// Pour M3U : rien à faire (pas de concept d'expiration).
  Future<bool> _refreshOne(SavedAccount a, {bool silent = false}) async {
    if (a.type == 'm3u') return false;
    if (_refreshing.contains(a.id)) return false;
    setState(() => _refreshing.add(a.id));
    try {
      String combo;
      if (a.type == 'mag') {
        combo = a.mac ?? '';
      } else {
        combo = '${a.user ?? ''}:${a.password ?? ''}';
      }
      if (combo.trim().isEmpty || combo == ':') return false;
      final res = await _scanner.checkAccount(a.server, combo, a.type, null);
      if (res['valid'] != true) {
        if (!silent && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('✗ ${a.displayName} : ${res['reason'] ?? 'Échec'}'),
          backgroundColor: Colors.orangeAccent));
        return false;
      }
      // Reconstruire un hit et ré-injecter : add() enrichit les champs manquants
      final hit = Map<String, dynamic>.from(res);
      hit['type'] = a.type;
      hit['host'] = a.server;
      if (a.mac != null) hit['mac'] = a.mac;
      if (a.user != null) hit['user'] = a.user;
      if (a.password != null) hit['pass'] = a.password;
      // Forcer la mise à jour même si expires existait déjà
      await AccountLibraryService.updateFromHit(a.id, hit);
      if (!silent && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('lb_updated').replaceAll('%1\$s', a.displayName)),
        backgroundColor: Colors.greenAccent, duration: const Duration(seconds: 1)));
      return true;
    } catch (e) {
      if (!silent && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${t('error_prefix')}$e'), backgroundColor: Colors.redAccent));
      return false;
    } finally {
      if (mounted) setState(() => _refreshing.remove(a.id));
    }
  }

  Future<void> _refreshAll() async {
    final targets = _accounts.where((a) => a.type != 'm3u').toList();
    if (targets.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(t('lb_refreshing').replaceAll('%1\$s', '${targets.length}')),
      backgroundColor: Colors.cyanAccent, duration: const Duration(seconds: 2)));
    int ok = 0;
    for (final a in targets) {
      if (await _refreshOne(a, silent: true)) ok++;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(t('lb_refreshed').replaceAll('%1\$s', '$ok').replaceAll('%2\$s', '${targets.length}')),
      backgroundColor: Colors.greenAccent));
    _load();
  }

  Future<void> _rename(SavedAccount a) async {
    final ctrl = TextEditingController(text: a.label ?? '');
    final v = await showDialog<String>(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: Text(t('rename_btn'), style: const TextStyle(color: Colors.white)),
      content: TextField(
        controller: ctrl, autofocus: true,
        style: const TextStyle(color: Colors.white),
        decoration: InputDecoration(
          hintText: t('lb_name_shown_hint'),
          hintStyle: const TextStyle(color: Colors.white38),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(t('cancel'))),
        TextButton(onPressed: () => Navigator.pop(c, ctrl.text), child: Text(t('ok_btn'))),
      ],
    ));
    if (v != null) {
      await AccountLibraryService.update(a.id, label: v);
      _load();
    }
  }

  Future<void> _exportAll() async {
    final json = await AccountLibraryService.exportJson();
    await Clipboard.setData(ClipboardData(text: json));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(t('lib_copied_msg')),
      backgroundColor: Colors.greenAccent));
  }

  Future<void> _importJson() async {
    final ctrl = TextEditingController();
    final v = await showDialog<String>(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: Text(t('lib_import_json'), style: const TextStyle(color: Colors.white)),
      content: SizedBox(
        width: 400,
        child: TextField(
          controller: ctrl, maxLines: 8, autofocus: true,
          style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 10),
          decoration: InputDecoration(hintText: t('lb_paste_json_hint'),
              hintStyle: const TextStyle(color: Colors.white38)),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(t('cancel'))),
        TextButton(onPressed: () => Navigator.pop(c, ctrl.text), child: Text(t('import_btn'))),
      ],
    ));
    if (v != null && v.isNotEmpty) {
      final n = await AccountLibraryService.importJson(v);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('lb_imported').replaceAll('%1\$s', '$n')),
        backgroundColor: n > 0 ? Colors.greenAccent : Colors.orangeAccent));
      _load();
    }
  }

  // v6.9.96 — Entrer/sortir du mode sélection multiple.
  void _toggleSelection(String id) {
    setState(() {
      if (_selected.contains(id)) {
        _selected.remove(id);
        if (_selected.isEmpty) _selectionMode = false;
      } else {
        _selected.add(id);
      }
    });
  }

  void _enterSelectionMode(String firstId) {
    setState(() {
      _selectionMode = true;
      _selected.add(firstId);
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selected.clear();
    });
  }

  Future<void> _selectAllVisible(List<SavedAccount> visible) async {
    setState(() {
      if (_selected.length == visible.length) {
        _selected.clear();
        _selectionMode = false;
      } else {
        _selected.addAll(visible.map((a) => a.id));
        _selectionMode = true;
      }
    });
  }

  Future<void> _deleteSelected() async {
    if (_selected.isEmpty) return;
    final n = _selected.length;
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: Text(t('lib_delete_selected_q').replaceAll('%n', '$n'),
          style: const TextStyle(color: Colors.white)),
      content: Text(t('lib_delete_selected_hint'),
          style: const TextStyle(color: Colors.white70)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('cancel'))),
        TextButton(onPressed: () => Navigator.pop(c, true),
            child: Text(t('delete_btn'), style: const TextStyle(color: Colors.redAccent))),
      ],
    ));
    if (ok != true) return;
    final removed = await AccountLibraryService.removeMany(_selected);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(t('lib_deleted_n').replaceAll('%n', '$removed')),
      backgroundColor: Colors.redAccent));
    _exitSelectionMode();
    _load();
  }

  Future<void> _clearCurrentTab() async {
    final n = _accounts.where((a) => a.source == _sourceTab).length;
    if (n == 0) return;
    final tabLabel = _sourceTab == 'manual' ? t('lib_tab_accounts') : t('lib_tab_hits');
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: Text(t('lib_clear_tab_q').replaceAll('%tab', tabLabel).replaceAll('%n', '$n'),
          style: const TextStyle(color: Colors.white)),
      content: Text(t('lib_clear_tab_hint'),
          style: const TextStyle(color: Colors.orangeAccent)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('cancel'))),
        TextButton(onPressed: () => Navigator.pop(c, true),
            child: Text(t('delete_btn'), style: const TextStyle(color: Colors.redAccent))),
      ],
    ));
    if (ok != true) return;
    final removed = await AccountLibraryService.removeBySource(_sourceTab);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(t('lib_deleted_n').replaceAll('%n', '$removed')),
      backgroundColor: Colors.redAccent));
    _exitSelectionMode();
    _load();
  }

  Future<void> _moveSource(SavedAccount a, String newSource) async {
    await AccountLibraryService.update(a.id, source: newSource);
    if (!mounted) return;
    final lbl = newSource == 'manual' ? t('lib_tab_accounts') : t('lib_tab_hits');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('↪ ${a.displayName}  →  $lbl'),
      backgroundColor: Colors.cyanAccent, duration: const Duration(seconds: 2)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _applyFiltersAndSort(_accounts);
    final inSource = _accounts.where((a) => a.source == _sourceTab);
    final countByType = <String,int>{
      'all': inSource.length,
      'mag': inSource.where((a) => a.type == 'mag').length,
      'xtream': inSource.where((a) => a.type == 'xtream').length,
      'm3u': inSource.where((a) => a.type == 'm3u').length,
    };
    final manualCount = _accounts.where((a) => a.source == 'manual').length;
    final hitCount = _accounts.where((a) => a.source == 'hit').length;
    return Scaffold(
      backgroundColor: const Color(0xFF0a0a0a),
      appBar: _selectionMode
          ? AppBar(
              backgroundColor: Colors.redAccent.withValues(alpha: 0.25),
              iconTheme: const IconThemeData(color: Colors.white),
              leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: _exitSelectionMode,
                tooltip: t('cancel'),
              ),
              title: Text('${_selected.length} ${t('lib_selected')}',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              actions: [
                IconButton(
                  icon: const Icon(Icons.select_all),
                  onPressed: () => _selectAllVisible(filtered),
                  tooltip: t('lib_select_all'),
                ),
                IconButton(
                  icon: const Icon(Icons.delete, color: Colors.redAccent),
                  onPressed: _selected.isEmpty ? null : _deleteSelected,
                  tooltip: t('delete_btn'),
                ),
              ],
            )
          : AppBar(
              backgroundColor: const Color(0xFF111),
              title: Text('📚 ${t('set_my_accounts')}', style: const TextStyle(color: Colors.amber)),
              iconTheme: const IconThemeData(color: Colors.amber),
              actions: [
                IconButton(icon: const Icon(Icons.sync), onPressed: _refreshAll,
                    tooltip: t('lb_refresh_all')),
                IconButton(icon: const Icon(Icons.refresh), onPressed: _load, tooltip: t('g_reload')),
                IconButton(icon: const Icon(Icons.file_upload), onPressed: _importJson, tooltip: t('import_btn')),
                IconButton(icon: const Icon(Icons.file_download), onPressed: _exportAll, tooltip: t('g_export')),
                // v6.9.96 — menu avec actions sur l'onglet courant
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert),
                  color: const Color(0xFF151515),
                  onSelected: (v) {
                    if (v == 'select') setState(() => _selectionMode = true);
                    if (v == 'clear_tab') _clearCurrentTab();
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'select',
                        child: Text('☑ ${t('lib_select_multiple')}',
                            style: const TextStyle(color: Colors.white))),
                    PopupMenuItem(value: 'clear_tab',
                        child: Text('🗑 ${t('lib_clear_tab')}',
                            style: const TextStyle(color: Colors.redAccent))),
                  ],
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: Colors.amber,
        foregroundColor: Colors.black,
        icon: const Icon(Icons.add),
        label: Text(t('add'), style: const TextStyle(fontWeight: FontWeight.bold)),
        onPressed: () async {
          final added = await Navigator.push<bool>(context, MaterialPageRoute(
            builder: (_) => AddAccountScreen(language: widget.language)));
          if (added == true) _load();
        },
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.amber))
          : Column(children: [
              // Header COCKPIT (v6.9.44)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                child: CockpitHeader(title: t('lib_title'), accent: const Color(0xFFFF9EC6)),
              ),
              // v6.9.95 — Onglets Mes comptes / Mes hits
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                child: Row(children: [
                  Expanded(child: _sourceTabButton('manual',
                      '👤 ${t('lib_tab_accounts')}', manualCount, Colors.amber)),
                  const SizedBox(width: 8),
                  Expanded(child: _sourceTabButton('hit',
                      '🎯 ${t('lib_tab_hits')}', hitCount, Colors.greenAccent)),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search, color: Colors.white38, size: 18),
                        hintText: t('src_search_hint'),
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true, fillColor: const Color(0xFF151515),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                      onChanged: (v) => setState(() => _filter = v),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Menu tri (v6.9.44)
                  PopupMenuButton<String>(
                    initialValue: _sortMode,
                    tooltip: t('sort_tooltip'),
                    color: const Color(0xFF151515),
                    icon: const Icon(Icons.sort, color: Colors.amber),
                    onSelected: (v) => setState(() => _sortMode = v),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'added_desc',
                          child: Text(t('lib_sort_date_added'), style: const TextStyle(color: Colors.white))),
                      PopupMenuItem(value: 'used_desc',
                          child: Text(t('lib_sort_last_used'), style: const TextStyle(color: Colors.white))),
                      PopupMenuItem(value: 'name_asc',
                          child: Text(t('lib_sort_name_az'), style: const TextStyle(color: Colors.white))),
                      PopupMenuItem(value: 'channels_desc',
                          child: Text(t('lib_sort_channels'), style: const TextStyle(color: Colors.white))),
                    ],
                  ),
                ]),
              ),
              // Chips filtre par type (v6.9.44)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                child: Row(children: [
                  for (final tt in const [
                    ['all', 'Tous'],
                    ['mag', 'MAG'],
                    ['xtream', 'Xtream'],
                    ['m3u', 'M3U'],
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: FilterChip(
                        label: Text('${tt[1]} · ${countByType[tt[0]] ?? 0}',
                            style: TextStyle(color: _typeFilter == tt[0] ? Colors.black : Colors.white70,
                                fontSize: 11, fontWeight: FontWeight.w600)),
                        selected: _typeFilter == tt[0],
                        backgroundColor: const Color(0xFF151515),
                        selectedColor: Colors.amber,
                        checkmarkColor: Colors.black,
                        side: BorderSide(color: _typeFilter == tt[0] ? Colors.amber : Colors.white12),
                        onSelected: (_) => setState(() => _typeFilter = tt[0]),
                      ),
                    ),
                ]),
              ),
              Expanded(child: filtered.isEmpty
                  ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.library_books_outlined, size: 80, color: Colors.white24),
                      const SizedBox(height: 16),
                      Text(t('lib_no_accounts'),
                          style: const TextStyle(color: Colors.white54, fontSize: 14)),
                      const SizedBox(height: 8),
                      Padding(padding: const EdgeInsets.symmetric(horizontal: 40),
                          child: Text(
                        t('lib_no_accounts_hint'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white38, fontSize: 12))),
                    ]))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: filtered.length,
                      itemBuilder: (_, i) => _accountCard(filtered[i]),
                    )),
            ]),
    );
  }

  // v6.9.95 — Bouton d'onglet (Mes comptes / Mes hits).
  Widget _sourceTabButton(String key, String label, int count, Color accent) {
    final selected = _sourceTab == key;
    return InkWell(
      onTap: () => setState(() => _sourceTab = key),
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.18) : const Color(0xFF151515),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? accent : Colors.white12,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(label, style: TextStyle(
              color: selected ? accent : Colors.white70,
              fontWeight: selected ? FontWeight.bold : FontWeight.w500,
              fontSize: 13)),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: selected ? accent.withValues(alpha: 0.3) : Colors.white12,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text('$count', style: TextStyle(
                color: selected ? accent : Colors.white54,
                fontSize: 11, fontWeight: FontWeight.bold)),
          ),
        ]),
      ),
    );
  }

  Widget _accountCard(SavedAccount a) {
    final icon = a.type == 'xtream' ? Icons.api
               : a.type == 'm3u' ? Icons.list_alt
               : Icons.settings_input_antenna;
    final color = a.type == 'xtream' ? Colors.cyanAccent
                : a.type == 'm3u' ? Colors.purpleAccent
                : Colors.greenAccent;
    final totalCh = (a.liveCount ?? 0) + (a.vodCount ?? 0) + (a.seriesCount ?? 0);
    final isSelected = _selected.contains(a.id);
    return Card(
      color: isSelected
          ? Colors.redAccent.withValues(alpha: 0.15)
          : const Color(0xFF151515),
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: isSelected ? Colors.redAccent : Colors.transparent,
          width: isSelected ? 1.5 : 0,
        ),
      ),
      child: InkWell(
        onTap: _selectionMode ? () => _toggleSelection(a.id) : () => _open(a),
        onLongPress: () {
          if (_selectionMode) {
            _toggleSelection(a.id);
          } else {
            _enterSelectionMode(a.id);
          }
        },
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(children: [
            if (_selectionMode) ...[
              Checkbox(
                value: isSelected,
                onChanged: (_) => _toggleSelection(a.id),
                activeColor: Colors.redAccent,
                checkColor: Colors.white,
                side: const BorderSide(color: Colors.white54),
              ),
              const SizedBox(width: 4),
            ],
            Container(
              width: 40, height: 40,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(a.displayName, style: const TextStyle(color: Colors.white,
                  fontWeight: FontWeight.w600, fontSize: 13), overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Text(a.server, style: const TextStyle(color: Colors.white54,
                  fontSize: 10, fontFamily: 'monospace'), overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              Wrap(spacing: 6, children: [
                if (a.liveCount != null) _chip('${a.liveCount} LIVE', Colors.greenAccent),
                if (a.vodCount != null) _chip('${a.vodCount} VOD', Colors.orangeAccent),
                if (a.seriesCount != null) _chip('${a.seriesCount} séries', Colors.purpleAccent),
                if (totalCh == 0) _chip('—', Colors.white38),
                if (a.expires != null && a.expires!.isNotEmpty && a.expires != 'Inconnu')
                  _chip('Exp: ${a.expires}', Colors.cyanAccent),
              ]),
            ])),
            if (_refreshing.contains(a.id))
              const SizedBox(width: 18, height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.cyanAccent)),
            // Bouton « i » PRL (v6.9.26) : ouvre la fiche détail complète du
            // compte, comme le bouton info du Dashboard sur chaque hit.
            IconButton(
              icon: const Icon(Icons.info_outline, color: Color(0xFF00E5FF), size: 18),
              tooltip: t('g_detail_sheet'),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: () => _showAccountDetail(a),
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert, color: Colors.white54, size: 18),
              color: const Color(0xFF151515),
              onSelected: (v) async {
                if (v == 'rename') _rename(a);
                if (v == 'delete') _delete(a);
                if (v == 'play') _open(a);
                if (v == 'refresh') {
                  final ok = await _refreshOne(a);
                  if (ok) _load();
                }
                if (v == 'move_manual') _moveSource(a, 'manual');
                if (v == 'move_hit') _moveSource(a, 'hit');
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'play', child: Text('▶ ${t('g_read')}', style: const TextStyle(color: Colors.greenAccent))),
                if (a.type != 'm3u')
                  PopupMenuItem(value: 'refresh', child: Text('🔄 ${t('refresh_btn')}', style: const TextStyle(color: Colors.cyanAccent))),
                PopupMenuItem(value: 'rename', child: Text('✎ ${t('rename_btn')}', style: const TextStyle(color: Colors.white))),
                // v6.9.95 — Déplacer vers l'autre onglet
                if (a.source == 'hit')
                  PopupMenuItem(value: 'move_manual',
                      child: Text('↪ ${t('lib_move_to_accounts')}', style: const TextStyle(color: Colors.amber))),
                if (a.source == 'manual')
                  PopupMenuItem(value: 'move_hit',
                      child: Text('↪ ${t('lib_move_to_hits')}', style: const TextStyle(color: Colors.greenAccent))),
                PopupMenuItem(value: 'delete', child: Text('🗑 ${t('delete_btn')}', style: const TextStyle(color: Colors.redAccent))),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  Widget _chip(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      border: Border.all(color: color.withValues(alpha: 0.4), width: 0.5),
      borderRadius: BorderRadius.circular(3),
    ),
    child: Text(text, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w600)),
  );

  /// Fiche détail complète d'un compte sauvegardé — répond à la demande
  /// d'avoir le même bouton « i » qu'au Dashboard, mais pour la Bibliothèque.
  /// Affiche : type, serveur, credentials, expiration, live/VOD/séries, URL
  /// M3U générée avec copie et partage, bouton Lire (v6.9.26).
  void _showAccountDetail(SavedAccount a) {
    final isMag = a.type == 'mag';
    final isXtream = a.type == 'xtream';
    final credential = isMag ? (a.mac ?? '?')
                     : isXtream ? '${a.user ?? '?'} : ${a.password ?? '?'}'
                     : (a.m3uUrl ?? '?');
    final m3uGenerated = isXtream && a.user != null && a.password != null
        ? '${a.server}/get.php?username=${a.user}&password=${a.password}&type=m3u_plus'
        : a.m3uUrl;
    final total = (a.liveCount ?? 0) + (a.vodCount ?? 0) + (a.seriesCount ?? 0);
    final typeColor = isMag ? Colors.green : isXtream ? Colors.cyanAccent : Colors.purpleAccent;
    final typeLabel = isMag ? 'MAG / STALKER' : isXtream ? 'XTREAM' : 'M3U';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => DraggableScrollableSheet(
        expand: false, initialChildSize: 0.6, maxChildSize: 0.92,
        builder: (_, ctrl) => ListView(controller: ctrl, padding: const EdgeInsets.all(20), children: [
          Center(child: Container(width: 40, height: 4,
              decoration: BoxDecoration(color: Colors.grey.shade700, borderRadius: BorderRadius.circular(2)))),
          const SizedBox(height: 16),
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: typeColor, borderRadius: BorderRadius.circular(6)),
              child: Text(typeLabel,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11)),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(a.displayName,
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                overflow: TextOverflow.ellipsis)),
          ]),
          const SizedBox(height: 16),
          _detailRow('Credential', credential, Colors.greenAccent),
          _detailRow(t('server'), a.server, Colors.yellow),
          if (a.expires != null && a.expires!.isNotEmpty && a.expires != 'Inconnu')
            _detailRow('Expire', a.expires!, Colors.orangeAccent),
          if (a.liveCount != null)   _detailRow('Live',   '${a.liveCount}',   Colors.cyanAccent),
          if (a.vodCount != null)    _detailRow('VOD',    '${a.vodCount}',    Colors.cyanAccent),
          if (a.seriesCount != null) _detailRow('Séries', '${a.seriesCount}', Colors.cyanAccent),
          if (total > 0)             _detailRow('Total chaînes', '$total', Colors.white70),
          _detailRow('Ajouté',  _fmtDate(a.addedMs),    Colors.white54),
          _detailRow('Dernière lecture', _fmtDate(a.lastUsedMs), Colors.white54),
          if (a.notes != null && a.notes!.isNotEmpty)
            _detailRow('Notes', a.notes!, Colors.white60),

          // ── Catégories disponibles (v6.9.28) ─────────────────────────
          // Snapshot des bouquets vus au moment du hit : Live / VOD / Séries
          // en chips façon Dashboard, puis pays détectés depuis les Live.
          if ((a.liveCats != null && a.liveCats!.isNotEmpty)
              || (a.vodCats != null && a.vodCats!.isNotEmpty)
              || (a.seriesCats != null && a.seriesCats!.isNotEmpty)) ...[
            const SizedBox(height: 14),
            const Divider(color: Colors.white12),
            const SizedBox(height: 6),
            Text(t('dash_categories'),
                style: TextStyle(fontSize: 11, color: Colors.grey.shade400,
                    fontWeight: FontWeight.bold, letterSpacing: 0.5)),
            const SizedBox(height: 8),
            if (a.liveCats != null && a.liveCats!.isNotEmpty)
              _catBlock('📺 Live', a.liveCats!, Colors.cyanAccent),
            if (a.vodCats != null && a.vodCats!.isNotEmpty)
              _catBlock('🎬 VOD', a.vodCats!, Colors.pinkAccent),
            if (a.seriesCats != null && a.seriesCats!.isNotEmpty)
              _catBlock('📼 Séries', a.seriesCats!, Colors.purpleAccent),
            // Pays détectés depuis les catégories Live
            if (a.liveCats != null && a.liveCats!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(t('dash_countries_detected'),
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade400,
                      fontWeight: FontWeight.bold, letterSpacing: 0.5)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: _detectCountries(a.liveCats!)
                  .entries.map((e) => Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.05),
                  border: Border.all(color: Colors.white24, width: 0.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text('${e.key}  ${e.value} cat.',
                    style: const TextStyle(color: Colors.white70, fontSize: 10)),
              )).toList()),
            ],
          ],

          if (m3uGenerated != null) ...[
            const SizedBox(height: 14),
            const Divider(color: Colors.white12),
            const SizedBox(height: 6),
            Text(t('dash_m3u_link'), style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.white12),
              ),
              child: Text(m3uGenerated,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: Colors.white70)),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: ElevatedButton.icon(
                icon: const Icon(Icons.copy, size: 16),
                label: Text(t('copy_btn')),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.teal[700]),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: m3uGenerated));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(t('lb_m3u_copied')), duration: const Duration(seconds: 2)));
                },
              )),
              const SizedBox(width: 10),
              Expanded(child: ElevatedButton.icon(
                icon: const Icon(Icons.share, size: 16),
                label: Text(t('share')),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.indigo[700]),
                onPressed: () => Share.share('$credential\n$m3uGenerated'),
              )),
            ]),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              icon: const Icon(Icons.play_circle_fill, size: 20, color: Colors.black),
              label: Text(t('player_btn'), style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, letterSpacing: 1)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.cyanAccent,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () { Navigator.pop(context); _open(a); },
            ),
          ),
          const SizedBox(height: 10),
          Center(child: Text('by PRL',
              style: TextStyle(color: const Color(0xFFCD7F32).withValues(alpha: 0.7),
                  fontSize: 10, fontStyle: FontStyle.italic, letterSpacing: 2, fontWeight: FontWeight.bold))),
          const SizedBox(height: 10),
        ]),
      ),
    );
  }

  Widget _detailRow(String label, String value, Color valueColor) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: 110, child: Text(label,
          style: TextStyle(color: Colors.grey.shade400, fontSize: 12))),
      Expanded(child: SelectableText(value,
          style: TextStyle(color: valueColor, fontFamily: 'monospace', fontSize: 12))),
    ]),
  );

  /// Chips d'une section de catégories (Live/VOD/Séries) — reprend le style
  /// des chips du Dashboard : jusqu'à 20 visibles puis "+N".
  Widget _catBlock(String title, List<String> cats, Color accent) {
    const maxVisible = 20;
    final shown = cats.length > maxVisible ? cats.sublist(0, maxVisible) : cats;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$title  ·  ${cats.length}',
            style: TextStyle(fontSize: 10, color: accent.withValues(alpha: 0.85),
                fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Wrap(spacing: 4, runSpacing: 4, children: [
          ...shown.map((c) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.08),
              border: Border.all(color: accent.withValues(alpha: 0.3)),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(c,
                style: TextStyle(fontSize: 9, color: accent.withValues(alpha: 0.9))),
          )),
          if (cats.length > maxVisible) Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text('+${cats.length - maxVisible}',
                style: const TextStyle(fontSize: 9, color: Colors.white38)),
          ),
        ]),
      ]),
    );
  }

  /// Détecte les pays à partir des noms de bouquets Live (même règles que
  /// Dashboard). Retourne {drapeau+code: nombre_de_catégories}.
  Map<String, int> _detectCountries(List<String> cats) {
    final upper = cats.map((c) => c.toUpperCase()).toList();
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
    return Map.fromEntries(
      result.entries.toList()..sort((a, b) => b.value.compareTo(a.value)),
    );
  }

  String _fmtDate(int ms) {
    if (ms <= 0) return '—';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final yy = d.year.toString().padLeft(4, '0');
    final mm = d.month.toString().padLeft(2, '0');
    final dd = d.day.toString().padLeft(2, '0');
    final hh = d.hour.toString().padLeft(2, '0');
    final mi = d.minute.toString().padLeft(2, '0');
    return '$yy-$mm-$dd  $hh:$mi';
  }
}
