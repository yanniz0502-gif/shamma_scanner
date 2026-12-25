// ignore_for_file: avoid_print
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../services/translations.dart';
import '../widgets/cockpit_header.dart';

// ── Patterns d'extraction ──────────────────────────────────────────────────────
final _reUserPass = RegExp(
  r'(?:^|[^a-zA-Z0-9])([a-zA-Z0-9_.\-@+]{2,50}):([a-zA-Z0-9_.\-@!#$%^&*+=]{3,60})(?:$|[^a-zA-Z0-9])',
  multiLine: true,
);
final _reUrlCreds = RegExp(
  r'[?&](?:username|user|login|u)=([^&\s\r\n]+)[&;](?:password|pass|pwd|p)=([^&\s\r\n]+)',
  caseSensitive: false,
);
final _reMac = RegExp(
  r'([0-9A-Fa-f]{2}(?:[:\-][0-9A-Fa-f]{2}){5})',
);
// Protocoles à exclure des user:pass (évite les faux positifs)
const _kExcludeUsers = {
  'http', 'https', 'ftp', 'rtsp', 'rtmp', 'udp', 'tcp',
  'GET', 'POST', 'HEAD', 'OPTIONS', 'PUT', 'DELETE',
};

class ExtractorScreen extends StatefulWidget {
  final String language;
  const ExtractorScreen({super.key, required this.language});

  @override
  State<ExtractorScreen> createState() => _ExtractorScreenState();
}

class _ExtractorScreenState extends State<ExtractorScreen> {
  String t(String key) => Translations.t(widget.language, key);

  String? _filePath;
  bool _extractCreds = true;
  bool _extractMacs  = true;
  bool _dedup        = true;

  final List<String> _credentials = [];
  final List<String> _macs        = [];
  bool _done = false;

  void _extract(String content) {
    final creds = <String>{};
    final macs  = <String>{};

    // 1. Paires user:pass depuis URLs
    for (final m in _reUrlCreds.allMatches(content)) {
      creds.add('${m.group(1)}:${m.group(2)}');
    }

    // 2. Paires user:pass génériques
    if (_extractCreds) {
      for (final m in _reUserPass.allMatches(content)) {
        final u = m.group(1) ?? '';
        final p = m.group(2) ?? '';
        if (_kExcludeUsers.contains(u.toLowerCase())) continue;
        if (u.length < 3 || p.length < 3) continue;
        // Exclure si u ressemble à une IP ou MAC
        if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(u)) continue;
        creds.add('$u:$p');
      }
    }

    // 3. MACs
    if (_extractMacs) {
      for (final m in _reMac.allMatches(content)) {
        macs.add(m.group(0)!.toUpperCase().replaceAll('-', ':'));
      }
    }

    setState(() {
      _credentials
        ..clear()
        ..addAll(_dedup ? creds : creds.toList());
      _macs
        ..clear()
        ..addAll(_dedup ? macs : macs.toList());
      _done = true;
    });
  }

  Future<void> _pickAndExtract() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['txt', 'log', 'csv', 'json'],
    );
    if (res == null || res.files.isEmpty) return;
    final path = res.files.single.path!;
    setState(() { _filePath = path; _done = false; });
    try {
      final content = await File(path).readAsString();
      _extract(content);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur lecture : $e'), backgroundColor: Colors.red[800]),
        );
      }
    }
  }

  Future<void> _saveToCombo(List<String> lines, String suffix) async {
    if (lines.isEmpty) return;
    final dir = await getApplicationSupportDirectory();
    final comboDir = Directory('${dir.path}/combos');
    await comboDir.create(recursive: true);
    final ts = DateTime.now().millisecondsSinceEpoch;
    final dest = File('${comboDir.path}/extracted_${suffix}_$ts.txt');
    await dest.writeAsString(lines.join('\n'));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('✓ Sauvegardé → combos/extracted_${suffix}_$ts.txt'),
      backgroundColor: Colors.amber[800],
      duration: const Duration(seconds: 3),
    ));
  }

  Future<void> _copyToClipboard(List<String> lines) async {
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(t('ext_copied')), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasResults = _credentials.isNotEmpty || _macs.isNotEmpty;

    return LayoutBuilder(builder: (ctx, c) {
      final inner = Scaffold(
        appBar: AppBar(
          title: Text(t('ext_title')),
          backgroundColor: const Color(0xFF0d1a2a),
          actions: [
            if (hasResults) ...[
              if (_credentials.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.folder_copy_outlined, color: Colors.amberAccent),
                  tooltip: 'Sauvegarder user:pass dans combos/',
                  onPressed: () => _saveToCombo(_credentials, 'userpass'),
                ),
              if (_macs.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.memory, color: Colors.amberAccent),
                  tooltip: 'Sauvegarder MACs dans combos/',
                  onPressed: () => _saveToCombo(_macs, 'mac'),
                ),
              IconButton(
                icon: const Icon(Icons.share),
                tooltip: 'Partager résultats',
                onPressed: () async {
                  final all = [
                    if (_credentials.isNotEmpty) ...[
                      '=== USER:PASS (${_credentials.length}) ===',
                      ..._credentials,
                    ],
                    if (_macs.isNotEmpty) ...[
                      '=== MACs (${_macs.length}) ===',
                      ..._macs,
                    ],
                  ];
                  final dir = await getApplicationSupportDirectory();
                  final tmp = File('${dir.path}/extracted_tmp.txt');
                  await tmp.writeAsString(all.join('\n'));
                  await Share.shareXFiles([XFile(tmp.path)], subject: 'Extraction hits');
                },
              ),
            ],
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // Header COCKPIT (v6.9.40)
            const CockpitHeader(title: 'Extracteur', accent: Color(0xFFB8A6FF)),
            // ── Options ──────────────────────────────────────────────────────
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF0d1a2a),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.15)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t('ext_options'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 11, letterSpacing: 1.5, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  _optionRow(
                    'Extraire user:pass', Icons.person_outline, Theme.of(context).colorScheme.primary,
                    _extractCreds, (v) => setState(() => _extractCreds = v),
                  ),
                  _optionRow(
                    'Extraire adresses MAC', Icons.memory, Colors.amberAccent,
                    _extractMacs, (v) => setState(() => _extractMacs = v),
                  ),
                  _optionRow(
                    'Dédupliquer', Icons.filter_list, Colors.greenAccent,
                    _dedup, (v) => setState(() => _dedup = v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // ── Bouton choix fichier ──────────────────────────────────────────
            SizedBox(
              height: 50,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Color(0xFF0a3a5a),
                  foregroundColor: Theme.of(context).colorScheme.primary,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: _pickAndExtract,
                icon: const Icon(Icons.file_open_outlined),
                label: Text(
                  _filePath != null
                    ? _filePath!.split(RegExp(r'[\\/]')).last
                    : 'Choisir un fichier .txt',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),

            if (!_done && _filePath == null) ...[
              const SizedBox(height: 32),
              const Center(child: Text(
                'Sélectionnez un fichier de hits (.txt) pour en extraire les identifiants et adresses MAC.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white38),
              )),
            ],

            if (_done) ...[
              const SizedBox(height: 20),

              // ── Résultats user:pass ──────────────────────────────────────
              if (_extractCreds) _resultSection(
                title: 'USER:PASS',
                count: _credentials.length,
                items: _credentials,
                accentColor: Theme.of(context).colorScheme.primary,
                icon: Icons.person,
                onSave: () => _saveToCombo(_credentials, 'userpass'),
                onCopy: () => _copyToClipboard(_credentials),
              ),

              if (_extractCreds && _macs.isNotEmpty) const SizedBox(height: 16),

              // ── Résultats MACs ────────────────────────────────────────────
              if (_extractMacs) _resultSection(
                title: 'ADRESSES MAC',
                count: _macs.length,
                items: _macs,
                accentColor: Colors.amberAccent,
                icon: Icons.memory,
                onSave: () => _saveToCombo(_macs, 'mac'),
                onCopy: () => _copyToClipboard(_macs),
              ),

              if (!hasResults)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: Text(t('ext_no_results'), style: const TextStyle(color: Colors.white38))),
                ),
            ],
          ],
        ),
      );
      if (c.maxWidth < 600) return inner;
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: inner,
        ),
      );
    });
  }

  Widget _optionRow(String label, IconData icon, Color color, bool val, ValueChanged<bool> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        Icon(icon, size: 16, color: color.withValues(alpha: 0.7)),
        const SizedBox(width: 8),
        Expanded(child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13))),
        Switch(
          value: val,
          onChanged: onChanged,
          activeColor: color,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ]),
    );
  }

  Widget _resultSection({
    required String title,
    required int count,
    required List<String> items,
    required Color accentColor,
    required IconData icon,
    required VoidCallback onSave,
    required VoidCallback onCopy,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0d1a2a),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accentColor.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(children: [
              Icon(icon, size: 16, color: accentColor),
              const SizedBox(width: 8),
              Text('$title ($count)', style: TextStyle(color: accentColor, fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
              const Spacer(),
              if (count > 0) ...[
                InkWell(
                  onTap: onCopy,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(children: [
                      const Icon(Icons.copy, size: 14, color: Colors.white38),
                      const SizedBox(width: 4),
                      Text(t('ext_copy'), style: const TextStyle(color: Colors.white38, fontSize: 11)),
                    ]),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: onSave,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(children: [
                      Icon(Icons.folder_copy_outlined, size: 14, color: accentColor),
                      const SizedBox(width: 4),
                      Text(t('ext_save'), style: TextStyle(color: accentColor, fontSize: 11)),
                    ]),
                  ),
                ),
              ],
            ]),
          ),
          const Divider(height: 1, color: Colors.white10),
          if (count == 0)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(t('ext_no_results_short'), style: const TextStyle(color: Colors.white30, fontSize: 12)),
            )
          else
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: items.length > 200 ? 201 : items.length,
              itemBuilder: (_, i) {
                if (i == 200) {
                  return Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text('... et ${items.length - 200} autres', style: const TextStyle(color: Colors.white30, fontSize: 11)),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
                  child: Text(
                    items[i],
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Colors.white70),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
