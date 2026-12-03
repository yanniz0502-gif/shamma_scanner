import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'proxy_screen.dart';
import '../services/translations.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/mac_generator.dart';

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
            title: const Text('⚠ Fichier très volumineux', style: TextStyle(color: Colors.orangeAccent)),
            content: Text(
              '${unique.length ~/ 1000}K combos détectés.\n\n'
              'Un scan complet pourrait prendre plusieurs jours et consommer '
              'beaucoup de RAM. Continuer ?',
              style: const TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annuler')),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.orange[800]),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Charger quand même'),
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
        SnackBar(content: Text('Erreur chargement : $e'), backgroundColor: Colors.red[800]));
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
        SnackBar(content: Text('Erreur chargement URL : $e'), backgroundColor: Colors.red[800]));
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
        title: Text('Aperçu — $source', style: const TextStyle(color: Colors.cyanAccent, fontSize: 14)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${items.length} identifiant(s) détecté(s)', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            const Text('5 premiers :', style: TextStyle(color: Colors.white54, fontSize: 11)),
            const SizedBox(height: 4),
            ...preview.map((p) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(p, style: const TextStyle(color: Colors.white70, fontFamily: 'monospace', fontSize: 11), overflow: TextOverflow.ellipsis),
            )),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annuler')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green[800]),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Charger'),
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
        content: Text('✓ ${items.length} identifiant(s) chargés'),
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
        const SnackBar(content: Text('Aucun identifiant trouvé dans ce fichier M3U.')));
      return;
    }
    await _showPreviewDialog(extracted, result.files.single.name);
  }

  void _showMacGeneratorDialog() {
    String selectedPrefix = MacGenerator.prefixes[0];
    int amount = 1000;
    bool manualMode = false;
    final customCtrl = TextEditingController();
    String? customError;

    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            // Préfixe effectif selon le mode
            String effectivePrefix() {
              if (manualMode) {
                return MacGenerator.normalizePrefix(customCtrl.text) ?? selectedPrefix;
              }
              return selectedPrefix;
            }

            return AlertDialog(
              title: const Text('🎲 Générateur de MAC'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // ── Toggle Marque / Manuel ──────────────────────────────
                    Container(
                      decoration: BoxDecoration(
                        color: Colors.white10,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: () => setDialogState(() { manualMode = false; customError = null; }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              decoration: BoxDecoration(
                                color: !manualMode ? Colors.purple[700] : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text('🏷 Marque', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ),
                        Expanded(
                          child: GestureDetector(
                            onTap: () => setDialogState(() { manualMode = true; }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              decoration: BoxDecoration(
                                color: manualMode ? Colors.orange[800] : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text('✏️ Manuel', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ),
                      ]),
                    ),
                    const SizedBox(height: 16),

                    // ── Mode Marque : dropdown ─────────────────────────────
                    if (!manualMode)
                      DropdownButtonFormField<String>(
                        value: selectedPrefix,
                        decoration: const InputDecoration(labelText: 'Marque MAG'),
                        items: MacGenerator.prefixes.map((p) {
                          return DropdownMenuItem(value: p, child: Text(MacGenerator.preview(p), style: const TextStyle(fontFamily: 'monospace', fontSize: 12)));
                        }).toList(),
                        onChanged: (v) {
                          if (v != null) setDialogState(() => selectedPrefix = v);
                        },
                      ),

                    // ── Mode Manuel : champ libre ──────────────────────────
                    if (manualMode) ...[
                      TextField(
                        controller: customCtrl,
                        decoration: InputDecoration(
                          labelText: 'Préfixe MAC (1–5 octets)',
                          hintText: 'ex: 00:1A:79:A1',
                          hintStyle: const TextStyle(color: Colors.white24, fontSize: 11),
                          errorText: customError,
                          suffixIcon: customCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 16),
                                onPressed: () { customCtrl.clear(); setDialogState(() => customError = null); })
                            : null,
                        ),
                        style: const TextStyle(fontFamily: 'monospace', letterSpacing: 1.2),
                        onChanged: (v) {
                          final norm = MacGenerator.normalizePrefix(v);
                          setDialogState(() => customError = norm == null && v.isNotEmpty
                              ? 'Format invalide — ex: 00:1A:79:A1'
                              : null);
                        },
                      ),
                      const SizedBox(height: 6),
                      // Prévisualisation en temps réel
                      Builder(builder: (_) {
                        final norm = MacGenerator.normalizePrefix(customCtrl.text);
                        if (norm == null) return const SizedBox.shrink();
                        final parts = norm.split(':').where((s) => s.isNotEmpty).length;
                        final wild = 6 - parts;
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
                          ),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(
                              MacGenerator.preview(norm),
                              style: const TextStyle(fontFamily: 'monospace', fontSize: 13, color: Colors.orangeAccent, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$parts octet${parts > 1 ? 's' : ''} fixé${parts > 1 ? 's' : ''} · $wild généré${wild > 1 ? 's' : ''} → ${wild * 8} bits de variation',
                              style: const TextStyle(color: Colors.white38, fontSize: 10),
                            ),
                          ]),
                        );
                      }),
                    ],

                    const SizedBox(height: 16),
                    TextFormField(
                      initialValue: amount.toString(),
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Nombre de MACs'),
                      onChanged: (v) {
                        final val = int.tryParse(v);
                        if (val != null) amount = val;
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () { customCtrl.dispose(); Navigator.pop(context); },
                  child: const Text('Annuler'),
                ),
                ElevatedButton(
                  onPressed: () {
                    String prefix = selectedPrefix;
                    if (manualMode) {
                      final norm = MacGenerator.normalizePrefix(customCtrl.text);
                      if (norm == null) {
                        setDialogState(() => customError = 'Format invalide — ex: 00:1A:79:A1');
                        return;
                      }
                      prefix = norm;
                    }
                    final generated = MacGenerator.generate(prefix, amount);
                    setState(() {
                      _combos = generated;
                      _fileName = 'Généré ($amount MACs — $prefix)';
                    });
                    customCtrl.dispose();
                    Navigator.pop(context);
                  },
                  child: const Text('Générer'),
                ),
              ],
            );
          }
        );
      }
    );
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

  @override
  Widget build(BuildContext context) {
    String t(String key) => Translations.t(widget.language, key);
    return Scaffold(
      appBar: AppBar(title: Text(t('combo_title'))),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ElevatedButton.icon(
              icon: _fileLoading
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.folder_open),
              label: Text(_fileLoading ? 'Chargement…' : t('load_combo')),
              onPressed: _fileLoading ? null : _loadCombo,
            ),
            const SizedBox(height: 10),
            ElevatedButton.icon(
              icon: const Icon(Icons.casino),
              label: const Text('🎲 Générer des MACs aléatoires'),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.purple[800]),
              onPressed: _showMacGeneratorDialog
            ),
            const SizedBox(height: 10),
            ElevatedButton.icon(
              icon: const Icon(Icons.playlist_add),
              label: const Text('📋 Extraire depuis M3U'),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.teal[800]),
              onPressed: _extractFromM3u,
            ),
            const SizedBox(height: 10),
            // ── Chargement depuis URL ──────────────────────────────────────
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _urlCtrl,
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                  decoration: InputDecoration(
                    hintText: 'https://... (M3U ou liste de combos)',
                    hintStyle: const TextStyle(color: Colors.white38, fontSize: 11),
                    prefixIcon: const Icon(Icons.link, color: Colors.blueAccent, size: 18),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 44,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent[700], padding: const EdgeInsets.symmetric(horizontal: 12)),
                  onPressed: _urlLoading ? null : _loadFromUrl,
                  child: _urlLoading
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.download, size: 18),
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
            ElevatedButton(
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
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.all(16)),
              child: Text(t('next')),
            ),
          ],
        ),
      ),
    );
  }
}