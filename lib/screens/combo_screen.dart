import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'proxy_screen.dart';
import 'mac_generator_screen.dart';
import '../services/translations.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';

// ── Extracteur M3U : extrait MACs ou user:pass@server depuis un fichier M3U ──
class M3uExtractor {
  static List<String> extract(String content) {
    final results = <String>{};
    // Regex MAC address (format colon ou tiret)
    final macReg = RegExp(r'(?:[0-9A-Fa-f]{2}[:\-]){5}[0-9A-Fa-f]{2}');
    // Regex Xtream dans URL : /user/pass/streamid
    final xtreamReg = RegExp(r'https?://[^/\s]+/([^/\s]+)/([^/\s]+)/\d+');
    // Regex get.php?username=U&password=P
    final getPhpReg = RegExp(r'username=([^&\s]+)&password=([^&\s\n]+)');
    // Regex host:port/user/pass (sans streamid)
    final plainReg  = RegExp(r'https?://([^/\s]+)/([^/\s:]{2,})/([^/\s:]{2,})(?:/|$|\s)');

    for (final line in content.split(RegExp(r'[\r\n]+'))) {
      final l = line.trim();
      if (l.isEmpty || l.startsWith('#')) {
        // MACs peuvent apparaître dans les attributs EXTINF
        for (final m in macReg.allMatches(l)) results.add(m.group(0)!.toUpperCase().replaceAll('-', ':'));
        continue;
      }
      // Priorité 1 : get.php
      final gm = getPhpReg.firstMatch(l);
      if (gm != null) {
        results.add('${gm.group(1)}:${gm.group(2)}');
        continue;
      }
      // Priorité 2 : Xtream /user/pass/streamid
      final xm = xtreamReg.firstMatch(l);
      if (xm != null) {
        results.add('${xm.group(1)}:${xm.group(2)}');
        continue;
      }
      // Priorité 3 : URL générique host/user/pass
      final pm = plainReg.firstMatch(l);
      if (pm != null) {
        final u = pm.group(2)!;
        final p = pm.group(3)!;
        if (u.length > 2 && p.length > 2) results.add('$u:$p');
        continue;
      }
      // Priorité 4 : MAC dans les URLs
      for (final m in macReg.allMatches(l)) results.add(m.group(0)!.toUpperCase().replaceAll('-', ':'));
    }
    return results.toList();
  }

  /// Déduplication par hôte : un seul user:pass par domaine/IP
  static List<String> deduplicateByHost(List<String> combos) {
    final seen = <String>{};
    final out = <String>[];
    for (final c in combos) {
      // Pour user:pass, extraire le nom (1er segment) comme clé approximative
      final key = c.split(':').first.toLowerCase();
      if (seen.add(key)) out.add(c);
    }
    return out;
  }
}

// Fonction top-level pour compute() — parse + déduplique dans un isolate.
// HashSet (pas LinkedHashSet) : pas de doublon de pointeurs de liste liée,
// 2× moins de mémoire pour 1M+ entrées.
List<String> _parseComboFileIsolate(String filePath) {
  final seen = <String>{};
  final result = <String>[];
  for (final line in File(filePath).readAsLinesSync()) {
    final t = line.trim();
    if (t.isNotEmpty && seen.add(t)) result.add(t);
  }
  return result;
}

class ComboScreen extends StatefulWidget {
  final String server;
  final String serverType;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;
  final String scannerName;
  final String? portalEndpoint;
  final String? forcedUaName;

  const ComboScreen({
    super.key,
    required this.server,
    required this.serverType,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    required this.scannerName,
    this.portalEndpoint,
    this.forcedUaName,
  });
  
  @override
  State<ComboScreen> createState() => _ComboScreenState();
}

class _ComboScreenState extends State<ComboScreen> {
  String t(String key) => Translations.t(widget.language, key);

  List<String> _combos = [];
  String? _fileName;
  int _removedDuplicates = 0;
  final _urlCtrl = TextEditingController();
  bool _urlLoading = false;
  bool _fileLoading = false; // chargement fichier dans isolate

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCombo() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['txt']);
    if (result == null || result.files.single.path == null) return;
    final path = result.files.single.path!;
    final fileName = result.files.single.name;
    setState(() => _fileLoading = true);
    try {
      // compute() déporte le parsing dans un isolate : UI ne gèle plus
      final unique = await compute(_parseComboFileIsolate, path);
      if (!mounted) return;
      // Avertissement si > 500 000 combos
      if (unique.length > 500000 && mounted) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: Colors.grey[900],
            title: Text(t('combo_large_file'), style: const TextStyle(color: Colors.orangeAccent)),
            content: Text(
              '${unique.length ~/ 1000}K combos détectés.\n\n'
              'Un scan complet pourrait prendre plusieurs jours et consommer '
              'beaucoup de RAM. Continuer ?',
              style: const TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('cancel'))),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.orange[800]),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t('combo_load_anyway')),
              ),
            ],
          ),
        ) ?? false;
        if (!ok || !mounted) return;
      }
      setState(() {
        _combos = unique;
        _fileName = fileName;
        _removedDuplicates = 0;
      });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${t('cb_load_error')}$e'), backgroundColor: Colors.red[800]));
    } finally {
      if (mounted) setState(() => _fileLoading = false);
    }
  }

  Future<void> _loadFromUrl() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) return;
    setState(() => _urlLoading = true);
    try {
      final resp = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
      final content = resp.body;

      // Auto-détection format
      final extracted = M3uExtractor.extract(content);
      if (extracted.isNotEmpty) {
        await _showPreviewDialog(extracted, 'URL M3U');
        return;
      }
      // Sinon traiter comme liste de combos brute
      final lines = content.split(RegExp(r'[\r\n]+'))
          .map((l) => l.trim()).where((l) => l.isNotEmpty && !l.startsWith('#')).toList();
      final _seen = <String>{};
      final unique = lines.where(_seen.add).toList();
      await _showPreviewDialog(unique, 'URL brute');
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${t('cb_load_url_error')}$e'), backgroundColor: Colors.red[800]));
    } finally {
      if (mounted) setState(() => _urlLoading = false);
    }
  }

  Future<void> _showPreviewDialog(List<String> items, String source) async {
    if (!mounted) return;
    final preview = items.take(5).toList();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.grey[900],
        title: Text(t('cb_preview').replaceAll('%1\$s', source), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 14)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t('cb_detected').replaceAll('%1\$s', '${items.length}'), style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            Text(t('combo_preview_first'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
            const SizedBox(height: 4),
            ...preview.map((p) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(p, style: const TextStyle(color: Colors.white70, fontFamily: 'monospace', fontSize: 11), overflow: TextOverflow.ellipsis),
            )),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('cancel'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green[800]),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('load')),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      setState(() {
        _combos = items;
        _fileName = '$source → ${items.length} combos';
        _removedDuplicates = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: Colors.green[800],
        content: Text(t('cb_loaded').replaceAll('%1\$s', '${items.length}')),
        duration: const Duration(seconds: 2),
      ));
    }
  }

  Future<void> _extractFromM3u() async {
    FilePickerResult? result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['m3u', 'm3u8', 'txt'],
    );
    if (result == null || result.files.single.path == null) return;
    final file = File(result.files.single.path!);
    final content = await file.readAsString();
    final extracted = M3uExtractor.extract(content);
    if (extracted.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('combo_no_ids'))));
      return;
    }
    await _showPreviewDialog(extracted, result.files.single.name);
  }


  Widget _comboBadge(String value, String label, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          border: Border.all(color: color.withValues(alpha: 0.4)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(children: [
          Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color)),
          Text(label, style: const TextStyle(fontSize: 10, color: Colors.grey), textAlign: TextAlign.center),
        ]),
      ),
    );
  }

  Widget _comboActionButton({
    required Widget icon,
    required String label,
    String? sublabel,
    required Color borderColor,
    required Color textColor,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFF13133A),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: onTap == null ? Colors.white12 : borderColor.withValues(alpha: 0.6),
            width: 0.8,
          ),
        ),
        child: Row(children: [
          icon,
          const SizedBox(width: 12),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TextStyle(
                color: onTap == null ? Colors.white38 : textColor,
                fontWeight: FontWeight.bold, fontSize: 14,
              )),
              if (sublabel != null)
                Text(sublabel, style: const TextStyle(color: Colors.white38, fontSize: 11)),
            ],
          )),
          Icon(Icons.chevron_right, color: onTap == null ? Colors.white12 : borderColor.withValues(alpha: 0.6), size: 20),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title: Row(children: [
          Icon(Icons.tune, color: Theme.of(context).colorScheme.primary, size: 20),
          const SizedBox(width: 8),
          Text(t('combo_title'),
              style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 16)),
        ]),
        iconTheme: const IconThemeData(color: Colors.white70),
      ),
      body: LayoutBuilder(builder: (ctx, c) {
        final inner = Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Bouton Charger fichier ─────────────────────────────────────
            _comboActionButton(
              icon: _fileLoading
                  ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Theme.of(context).colorScheme.primary))
                  : Icon(Icons.folder_open, color: Theme.of(context).colorScheme.primary, size: 20),
              label: _fileLoading ? 'Chargement…' : t('load_combo'),
              borderColor: Theme.of(context).colorScheme.primary,
              textColor: Theme.of(context).colorScheme.primary,
              onTap: _fileLoading ? null : _loadCombo,
            ),
            const SizedBox(height: 10),
            // ── Bouton MAC Generator ───────────────────────────────────────
            _comboActionButton(
              icon: const Icon(Icons.memory, color: Colors.amberAccent, size: 20),
              label: 'MAC Generator',
              sublabel: 'Générer des adresses MAC',
              borderColor: Colors.amberAccent,
              textColor: Colors.amberAccent,
              onTap: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => MacGeneratorScreen(
                  language: widget.language,
                  onMacsLoaded: (macs) {
                    setState(() {
                      _combos = macs;
                      _fileName = 'MAC Generator (${macs.length} adresses)';
                      _removedDuplicates = 0;
                    });
                  },
                ),
              )),
            ),
            const SizedBox(height: 10),
            // ── Bouton M3U ────────────────────────────────────────────────
            _comboActionButton(
              icon: const Icon(Icons.playlist_add, color: Colors.tealAccent, size: 20),
              label: 'Extraire depuis M3U',
              sublabel: 'MACs & combos Xtream',
              borderColor: Colors.tealAccent,
              textColor: Colors.tealAccent,
              onTap: _extractFromM3u,
            ),
            const SizedBox(height: 10),
            // ── Chargement depuis URL ──────────────────────────────────────
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _urlCtrl,
                  style: const TextStyle(fontSize: 12, color: Colors.white, fontFamily: 'monospace'),
                  decoration: InputDecoration(
                    hintText: 'https://... (M3U ou liste de combos)',
                    hintStyle: const TextStyle(color: Colors.white38, fontSize: 11),
                    prefixIcon: const Icon(Icons.link, color: Colors.blueAccent, size: 18),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    filled: true,
                    fillColor: const Color(0xFF13133A),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: Colors.blueAccent.withValues(alpha: 0.3)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: Colors.blueAccent.withValues(alpha: 0.3)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: Colors.blueAccent),
                    ),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 44,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF13133A),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    side: BorderSide(color: Colors.blueAccent.withValues(alpha: 0.6)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: _urlLoading ? null : _loadFromUrl,
                  child: _urlLoading
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.blueAccent))
                      : const Icon(Icons.download, size: 18, color: Colors.blueAccent),
                ),
              ),
            ]),

            const SizedBox(height: 20),
            if (_fileName != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.08),
                  border: Border.all(color: Colors.green.withValues(alpha: 0.4)),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      const Icon(Icons.insert_drive_file, color: Colors.amberAccent, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _fileName!,
                          style: const TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 14),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ]),
                    const SizedBox(height: 8),
                    Row(children: [
                      _comboBadge('${_combos.length}', 'Combos uniques', Colors.greenAccent),
                      const SizedBox(width: 8),
                      if (_removedDuplicates > 0)
                        _comboBadge('$_removedDuplicates', 'Doublons retirés', Colors.orangeAccent)
                      else
                        _comboBadge('0', 'Doublons', Colors.grey),
                    ]),
                  ],
                ),
              ),
            ],
            const Spacer(),
            SizedBox(
              height: 50,
              child: ElevatedButton.icon(
                onPressed: _combos.isEmpty ? null : () {
                  Navigator.push(context, MaterialPageRoute(
                    builder: (_) => ProxyScreen(
                      server: widget.server,
                      serverType: widget.serverType,
                      combos: _combos,
                      language: widget.language,
                      aiManager: widget.aiManager,
                      telegram: widget.telegram,
                      proxyManager: widget.proxyManager,
                      scannerName: widget.scannerName,
                      comboFileName: _fileName,
                      portalEndpoint: widget.portalEndpoint,
                      forcedUaName: widget.forcedUaName,
                    )
                  ));
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: _combos.isEmpty ? Color(0xFF1A1A2E) : Theme.of(context).colorScheme.primary,
                  foregroundColor: _combos.isEmpty ? Colors.white38 : Colors.black,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  side: BorderSide(
                    color: _combos.isEmpty ? Colors.white12 : Theme.of(context).colorScheme.primary,
                  ),
                ),
                icon: const Icon(Icons.arrow_forward_ios, size: 16),
                label: Text(t('next'), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              ),
            ),
          ],
        ),
      );
      if (c.maxWidth < 600) return inner;
      return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 720, minHeight: c.maxHeight, maxHeight: c.maxHeight),
        child: inner));
    }),
    );
  }
}