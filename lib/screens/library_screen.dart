import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/account_library_service.dart';
import '../services/scanner_service.dart';
import '../services/translations.dart';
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
  final Set<String> _refreshing = {};
  final ScannerService _scanner = ScannerService();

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
      title: const Text('Supprimer ce compte ?', style: TextStyle(color: Colors.white)),
      content: Text(a.displayName, style: const TextStyle(color: Colors.white70)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
        TextButton(onPressed: () => Navigator.pop(c, true),
            child: const Text('Supprimer', style: TextStyle(color: Colors.redAccent))),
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
        content: Text('✓ ${a.displayName} mis à jour'),
        backgroundColor: Colors.greenAccent, duration: const Duration(seconds: 1)));
      return true;
    } catch (e) {
      if (!silent && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Erreur : $e'), backgroundColor: Colors.redAccent));
      return false;
    } finally {
      if (mounted) setState(() => _refreshing.remove(a.id));
    }
  }

  Future<void> _refreshAll() async {
    final targets = _accounts.where((a) => a.type != 'm3u').toList();
    if (targets.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('🔄 Rafraîchissement de ${targets.length} comptes...'),
      backgroundColor: Colors.cyanAccent, duration: const Duration(seconds: 2)));
    int ok = 0;
    for (final a in targets) {
      if (await _refreshOne(a, silent: true)) ok++;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('✓ $ok / ${targets.length} comptes mis à jour'),
      backgroundColor: Colors.greenAccent));
    _load();
  }

  Future<void> _rename(SavedAccount a) async {
    final ctrl = TextEditingController(text: a.label ?? '');
    final v = await showDialog<String>(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: const Text('Renommer', style: TextStyle(color: Colors.white)),
      content: TextField(
        controller: ctrl, autofocus: true,
        style: const TextStyle(color: Colors.white),
        decoration: const InputDecoration(
          hintText: 'Nom affiché',
          hintStyle: TextStyle(color: Colors.white38),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annuler')),
        TextButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('OK')),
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
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Bibliothèque copiée dans le presse-papiers'),
      backgroundColor: Colors.greenAccent));
  }

  Future<void> _importJson() async {
    final ctrl = TextEditingController();
    final v = await showDialog<String>(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: const Text('Importer JSON', style: TextStyle(color: Colors.white)),
      content: SizedBox(
        width: 400,
        child: TextField(
          controller: ctrl, maxLines: 8, autofocus: true,
          style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 10),
          decoration: const InputDecoration(hintText: 'Collez le JSON ici...',
              hintStyle: TextStyle(color: Colors.white38)),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annuler')),
        TextButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Importer')),
      ],
    ));
    if (v != null && v.isNotEmpty) {
      final n = await AccountLibraryService.importJson(v);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('$n comptes importés'),
        backgroundColor: n > 0 ? Colors.greenAccent : Colors.orangeAccent));
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filter.isEmpty ? _accounts
        : _accounts.where((a) => a.displayName.toLowerCase().contains(_filter.toLowerCase())
            || a.server.toLowerCase().contains(_filter.toLowerCase())).toList();
    return Scaffold(
      backgroundColor: const Color(0xFF0a0a0a),
      appBar: AppBar(
        backgroundColor: const Color(0xFF111),
        title: const Text('📚 Mes comptes', style: TextStyle(color: Colors.amber)),
        iconTheme: const IconThemeData(color: Colors.amber),
        actions: [
          IconButton(icon: const Icon(Icons.sync), onPressed: _refreshAll,
              tooltip: 'Rafraîchir tous les comptes'),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load, tooltip: 'Recharger'),
          IconButton(icon: const Icon(Icons.file_upload), onPressed: _importJson, tooltip: 'Importer'),
          IconButton(icon: const Icon(Icons.file_download), onPressed: _exportAll, tooltip: 'Exporter'),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: Colors.amber,
        foregroundColor: Colors.black,
        icon: const Icon(Icons.add),
        label: const Text('Ajouter', style: TextStyle(fontWeight: FontWeight.bold)),
        onPressed: () async {
          final added = await Navigator.push<bool>(context, MaterialPageRoute(
            builder: (_) => AddAccountScreen(language: widget.language)));
          if (added == true) _load();
        },
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.amber))
          : Column(children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: TextField(
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search, color: Colors.white38, size: 18),
                    hintText: 'Rechercher...',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true, fillColor: const Color(0xFF151515),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                  onChanged: (v) => setState(() => _filter = v),
                ),
              ),
              Expanded(child: filtered.isEmpty
                  ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: const [
                      Icon(Icons.library_books_outlined, size: 80, color: Colors.white24),
                      SizedBox(height: 16),
                      Text('Aucun compte sauvegardé',
                          style: TextStyle(color: Colors.white54, fontSize: 14)),
                      SizedBox(height: 8),
                      Padding(padding: EdgeInsets.symmetric(horizontal: 40),
                          child: Text(
                        'Depuis un hit, appuie sur "Sauvegarder dans ma bibliothèque".',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white38, fontSize: 12))),
                    ]))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: filtered.length,
                      itemBuilder: (_, i) => _accountCard(filtered[i]),
                    )),
            ]),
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
    return Card(
      color: const Color(0xFF151515),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: InkWell(
        onTap: () => _open(a),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(children: [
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
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'play', child: Text('▶ Lire', style: TextStyle(color: Colors.greenAccent))),
                if (a.type != 'm3u')
                  const PopupMenuItem(value: 'refresh', child: Text('🔄 Rafraîchir', style: TextStyle(color: Colors.cyanAccent))),
                const PopupMenuItem(value: 'rename', child: Text('✎ Renommer', style: TextStyle(color: Colors.white))),
                const PopupMenuItem(value: 'delete', child: Text('🗑 Supprimer', style: TextStyle(color: Colors.redAccent))),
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
}
