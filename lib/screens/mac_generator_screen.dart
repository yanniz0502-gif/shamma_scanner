import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../widgets/cockpit_header.dart';
import 'package:share_plus/share_plus.dart';
import '../services/translations.dart';

class MacGeneratorScreen extends StatefulWidget {
  final void Function(List<String> macs)? onMacsLoaded;
  final String language;
  const MacGeneratorScreen({super.key, this.onMacsLoaded, this.language = 'fr'});

  @override
  State<MacGeneratorScreen> createState() => _MacGeneratorScreenState();
}

class _MacGeneratorScreenState extends State<MacGeneratorScreen> {
  String t(String key) => Translations.t(widget.language, key);

  static const _ouis = [
    ('00:1A:79', 'MAG/Infomir STB'),
    ('00:1A:78', 'MAG Alternative 1'),
    ('00:1A:80', 'MAG Alternative 2'),
    ('00:1E:B8', 'MAG 322/324'),
    ('00:0C:C3', 'MAG 254'),
    ('00:23:BE', 'MAG 256'),
    ('00:1A:2B', 'Formuler STB'),
    ('AC:15:A2', 'MAG 420'),
    ('00:E0:4C', 'Realtek Network'),
    ('00:24:D7', 'IPTV Box Generic'),
    ('AC:83:F3', 'Android TV Box'),
    ('B8:27:EB', 'Raspberry Pi'),
    ('00:13:3B', 'Android Generic'),
    ('F0:79:59', 'Android TV Box 2'),
    ('00:17:88', 'Philips Consumer'),
    ('6C:19:8F', 'AzureWave Tech'),
    ('2C:56:DC', 'Murata Mfg'),
    ('00:50:C2', 'IEEE Standard'),
    ('84:7B:EB', 'Dell Inc'),
    ('AC:87:A3', 'Apple Inc'),
  ];

  final Set<String> _selected = {'00:1A:79'};
  final List<String> _customOuis = [];
  final _customCtrl = TextEditingController();
  String _mode = 'Cascade'; // Cascade | Random | Pattern
  int _count = 1000;
  final _countCtrl = TextEditingController(text: '1000');
  bool _generating = false;
  String _status = '';
  String? _lastFilePath;
  List<String> _lastMacs = [];

  String get _filename {
    final n = DateTime.now();
    String p(int v, [int w = 2]) => v.toString().padLeft(w, '0');
    return 'macs_${n.year}${p(n.month)}${p(n.day)}_${p(n.hour)}${p(n.minute)}${p(n.second)}';
  }

  @override
  void dispose() {
    _customCtrl.dispose();
    _countCtrl.dispose();
    super.dispose();
  }

  // ── Génération ──────────────────────────────────────────────────────────────

  List<String> _generate() {
    final allOuis = [
      ..._selected,
      ..._customOuis,
    ];
    if (allOuis.isEmpty) return [];
    final rng = Random();
    final macs = <String>{};
    int attempts = 0;
    final maxAttempts = _count * 10;

    if (_mode == 'Cascade') {
      // Distribute count evenly across OUIs, sequential last 3 bytes
      final perOui = (_count / allOuis.length).ceil();
      for (final oui in allOuis) {
        final parts = oui.split(':');
        int b4 = 0, b5 = 0, b6 = 0;
        for (int i = 0; i < perOui && macs.length < _count; i++) {
          final mac =
              '${parts[0]}:${parts[1]}:${parts[2]}:${_h(b4)}:${_h(b5)}:${_h(b6)}';
          macs.add(mac);
          b6++;
          if (b6 > 255) { b6 = 0; b5++; }
          if (b5 > 255) { b5 = 0; b4++; }
          if (b4 > 255) break;
        }
      }
    } else if (_mode == 'Random') {
      while (macs.length < _count && attempts++ < maxAttempts) {
        final oui = allOuis[rng.nextInt(allOuis.length)];
        final parts = oui.split(':');
        final mac =
            '${parts[0]}:${parts[1]}:${parts[2]}:${_h(rng.nextInt(256))}:${_h(rng.nextInt(256))}:${_h(rng.nextInt(256))}';
        macs.add(mac);
      }
    } else {
      // Pattern: increment by prime step (137) for variety
      const step = 137;
      int idx = 0;
      for (final oui in allOuis) {
        final parts = oui.split(':');
        int val = 0;
        final perOui = (_count / allOuis.length).ceil();
        for (int i = 0; i < perOui && macs.length < _count; i++) {
          final b4 = (val >> 16) & 0xFF;
          final b5 = (val >> 8) & 0xFF;
          final b6 = val & 0xFF;
          macs.add(
              '${parts[0]}:${parts[1]}:${parts[2]}:${_h(b4)}:${_h(b5)}:${_h(b6)}');
          val = (val + step * (idx + 1)) & 0xFFFFFF;
        }
        idx++;
      }
    }
    return macs.take(_count).toList();
  }

  String _h(int v) => v.toRadixString(16).padLeft(2, '0').toUpperCase();

  Future<void> _doGenerate() async {
    final c = int.tryParse(_countCtrl.text.trim()) ?? 1000;
    setState(() { _count = c.clamp(1, 999999); _generating = true; _status = t('mg_generating'); });

    final macs = await Future.microtask(_generate);
    if (macs.isEmpty) {
      setState(() { _generating = false; _status = 'Sélectionne au moins un préfixe OUI.'; });
      return;
    }

    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/${_filename}.txt');
    await file.writeAsString(macs.join('\n'));
    setState(() {
      _generating = false;
      _lastFilePath = file.path;
      _lastMacs = macs;
      _status = '✓ ${macs.length} MACs générés → ${file.path.split('/').last}';
    });
  }

  Future<void> _share() async {
    if (_lastFilePath == null) return;
    await Share.shareXFiles([XFile(_lastFilePath!)],
        subject: 'MACs générés — Shamma Scanner');
  }

  Future<void> _copyPath() async {
    if (_lastFilePath == null) return;
    await Clipboard.setData(ClipboardData(text: _lastFilePath!));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('mac_path_copied')),
        duration: Duration(seconds: 1),
        backgroundColor: Colors.green,
      ));
    }
  }

  Future<void> _saveToCombo() async {
    if (_lastMacs.isEmpty) return;
    final dir = await getApplicationSupportDirectory();
    final comboDir = Directory('${dir.path}/combos');
    await comboDir.create(recursive: true);
    final dest = File('${comboDir.path}/${_filename}.txt');
    await dest.writeAsString(_lastMacs.join('\n'));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('mg_saved').replaceAll('%1\$s', dest.uri.pathSegments.last)),
        duration: const Duration(seconds: 3),
        backgroundColor: Colors.amber[800],
      ));
    }
  }

  // ── UI ──────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title: Row(children: [
          const Icon(Icons.memory, color: Colors.amberAccent, size: 20),
          const SizedBox(width: 8),
          Text(t('mac_title'),
              style: TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 16)),
        ]),
        iconTheme: const IconThemeData(color: Colors.white70),
      ),
      body: LayoutBuilder(builder: (ctx, c) {
        final inner = ListView(padding: const EdgeInsets.all(14), children: [
        // Header COCKPIT (v6.9.39)
        CockpitHeader(title: t('mg_title'), accent: const Color(0xFFFF9EC6)),
        // ── OUI list ─────────────────────────────────────────────────────────
        _section('MAC Prefix (OUI)', Icons.tag),
        const SizedBox(height: 6),
        Row(children: [
          _chip('SELECT ALL', Colors.amberAccent, () {
            setState(() { _selected.addAll(_ouis.map((e) => e.$1)); });
          }),
          const SizedBox(width: 8),
          _chip('NONE', Colors.white38, () {
            setState(() { _selected.clear(); _customOuis.clear(); });
          }),
        ]),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: const Color(0xFF13133A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Column(children: [
            ..._ouis.map((oui) => _ouiRow(oui.$1, oui.$2, _selected.contains(oui.$1), (v) {
              setState(() { v ? _selected.add(oui.$1) : _selected.remove(oui.$1); });
            })),
            ..._customOuis.asMap().entries.map((e) => _ouiRow(
              e.value, 'Custom', true,
              (_) => setState(() => _customOuis.removeAt(e.key)),
              isCustom: true,
            )),
          ]),
        ),

        // ── Custom OUI ───────────────────────────────────────────────────────
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _customCtrl,
              style: const TextStyle(color: Colors.white, fontFamily: 'monospace'),
              decoration: InputDecoration(
                hintText: 'Custom: XX:XX:XX',
                hintStyle: const TextStyle(color: Colors.white38),
                filled: true,
                fillColor: const Color(0xFF13133A),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9A-Fa-f:]')),
                LengthLimitingTextInputFormatter(8),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amberAccent,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () {
              final raw = _customCtrl.text.trim().toUpperCase();
              final clean = raw.replaceAll(':', '');
              if (clean.length != 6) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(t('mg_format')),
                  backgroundColor: Colors.redAccent,
                  duration: const Duration(seconds: 2),
                ));
                return;
              }
              final formatted = '${clean.substring(0,2)}:${clean.substring(2,4)}:${clean.substring(4,6)}';
              setState(() { _customOuis.add(formatted); _customCtrl.clear(); });
            },
            child: const Text('+ ADD'),
          ),
        ]),

        // ── Generation Settings ───────────────────────────────────────────────
        const SizedBox(height: 18),
        _section('Generation Settings', Icons.settings),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: const Color(0xFF13133A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
            for (final m in ['Cascade', 'Random', 'Pattern'])
              GestureDetector(
                onTap: () => setState(() => _mode = m),
                child: Row(children: [
                  Radio<String>(
                    value: m, groupValue: _mode,
                    onChanged: (v) => setState(() => _mode = v!),
                    activeColor: Colors.amberAccent,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  Text(m, style: TextStyle(
                    color: _mode == m ? Colors.amberAccent : Colors.white54,
                    fontWeight: _mode == m ? FontWeight.bold : FontWeight.normal,
                  )),
                ]),
              ),
          ]),
        ),

        // ── Count ─────────────────────────────────────────────────────────────
        const SizedBox(height: 12),
        Row(children: [
          const SizedBox(width: 4),
          Text(t('mg_count'), style: const TextStyle(color: Colors.white70, fontSize: 14)),
          const SizedBox(width: 12),
          Expanded(child: TextField(
            controller: _countCtrl,
            keyboardType: TextInputType.number,
            style: const TextStyle(color: Colors.white),
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(
              filled: true,
              fillColor: const Color(0xFF13133A),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
              ),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
          )),
        ]),

        // ── Filename preview ──────────────────────────────────────────────────
        const SizedBox(height: 10),
        Row(children: [
          const SizedBox(width: 4),
          const Text('Filename :', style: TextStyle(color: Colors.white70, fontSize: 14)),
          const SizedBox(width: 12),
          Expanded(child: Text(_filename,
            style: const TextStyle(color: Colors.white38, fontFamily: 'monospace', fontSize: 12))),
        ]),

        // ── Bouton Générer ────────────────────────────────────────────────────
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amberAccent,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: _generating ? null : _doGenerate,
            icon: _generating
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                : const Icon(Icons.bolt),
            label: Text(_generating ? t('mg_generating') : t('mg_generate'),
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          ),
        ),

        // ── Status + actions ──────────────────────────────────────────────────
        if (_status.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF13133A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.amberAccent.withValues(alpha: 0.3)),
            ),
            child: Text(_status,
                style: const TextStyle(color: Colors.amberAccent, fontSize: 12, fontFamily: 'monospace')),
          ),
        ],
        if (_lastFilePath != null) ...[
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: Theme.of(context).colorScheme.primary),
                foregroundColor: Theme.of(context).colorScheme.primary,
              ),
              onPressed: _share,
              icon: const Icon(Icons.share, size: 16),
              label: Text(t('share')),
            )),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.white38),
                foregroundColor: Colors.white70,
              ),
              onPressed: _copyPath,
              icon: const Icon(Icons.copy, size: 16),
              label: Text(t('mg_path')),
            )),
          ]),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.amberAccent),
                foregroundColor: Colors.amberAccent,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: _saveToCombo,
              icon: const Icon(Icons.folder_copy_outlined, size: 16),
              label: Text(t('mac_save_combo'), style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
          if (widget.onMacsLoaded != null) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.greenAccent[700],
                  foregroundColor: Colors.black,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () {
                  widget.onMacsLoaded!(_lastMacs);
                  Navigator.pop(context);
                },
                icon: const Icon(Icons.check_circle_outline, size: 18),
                label: Text(t('mg_load_combo').replaceAll('%1\$s', '${_lastMacs.length}'),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              ),
            ),
          ],
        ],
        const SizedBox(height: 30),
      ]);
      if (c.maxWidth < 600) return inner;
      return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: inner));
    }),
    );
  }

  Widget _section(String title, IconData icon) => Row(children: [
    Icon(icon, color: Colors.amberAccent, size: 16),
    const SizedBox(width: 6),
    Text(title, style: const TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.5)),
  ]);

  Widget _chip(String label, Color color, VoidCallback onTap) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold)),
    ),
  );

  Widget _ouiRow(String oui, String label, bool checked, ValueChanged<bool> onChange, {bool isCustom = false}) =>
    InkWell(
      onTap: () => onChange(!checked),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(children: [
          Checkbox(
            value: checked,
            onChanged: (v) => onChange(v ?? false),
            activeColor: Colors.amberAccent,
            checkColor: Colors.black,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            side: const BorderSide(color: Colors.white38),
          ),
          const SizedBox(width: 6),
          Text('$oui  ', style: TextStyle(color: Colors.amberAccent, fontFamily: 'monospace', fontSize: 12, fontWeight: FontWeight.bold)),
          Expanded(child: Text('($label)', style: TextStyle(color: isCustom ? Theme.of(context).colorScheme.primary : Colors.white60, fontSize: 12))),
          if (isCustom)
            GestureDetector(
              onTap: () => onChange(false),
              child: const Icon(Icons.close, color: Colors.redAccent, size: 16),
            ),
        ]),
      ),
    );
}
