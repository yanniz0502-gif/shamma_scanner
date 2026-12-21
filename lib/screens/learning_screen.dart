import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import '../services/mac_learning_service.dart';
import '../services/proxy_manager.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import 'dashboard_screen.dart';

class LearningScreen extends StatefulWidget {
  // Params optionnels pour lancer un scan direct depuis la base
  final ProxyManager? proxyManager;
  final AIManager? aiManager;
  final TelegramNotifier? telegram;
  final String language;
  final String? scannerName;
  final bool useProxies;

  const LearningScreen({
    super.key,
    this.proxyManager,
    this.aiManager,
    this.telegram,
    this.language = 'fr',
    this.scannerName,
    this.useProxies = false,
  });
  @override
  State<LearningScreen> createState() => _LearningScreenState();
}

class _LearningScreenState extends State<LearningScreen> {
  Map<String, _ServerStats> _servers = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('mac_learning_v1') ?? '{}';
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final out = <String, _ServerStats>{};
    map.forEach((k, v) {
      final j = v as Map<String, dynamic>;
      final p3 = (j['p3'] as Map<String, dynamic>? ?? {}).map((k, v) => MapEntry(k, v as int));
      final p4 = (j['p4'] as Map<String, dynamic>? ?? {}).map((k, v) => MapEntry(k, v as int));
      out[k] = _ServerStats(
        total: j['total'] as int? ?? 0,
        lastSeen: DateTime.fromMillisecondsSinceEpoch(j['ts'] as int? ?? 0),
        prefix3: p3, prefix4: p4,
      );
    });
    if (mounted) setState(() { _servers = out; _loading = false; });
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: const Text('Vider la base ?', style: TextStyle(color: Colors.white)),
      content: const Text('Tous les préfixes appris seront perdus.',
          style: TextStyle(color: Colors.white70)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
        TextButton(onPressed: () => Navigator.pop(c, true),
            child: const Text('Vider', style: TextStyle(color: Colors.redAccent))),
      ],
    ));
    if (ok == true) {
      await MacLearningService.clearAll();
      _load();
    }
  }

  Future<void> _launchDirectScan(String server) async {
    final macs = await MacLearningService.generateNeighborMacs(server, perPrefix: 50);
    if (!mounted) return;
    if (macs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Aucun préfixe disponible pour ce serveur')));
      return;
    }
    // Choix nombre de threads
    int threads = 25;
    final go = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(
      builder: (c, setLocal) => AlertDialog(
        backgroundColor: const Color(0xFF111),
        title: Text('🚀 Scan direct — ${macs.length} voisins',
            style: const TextStyle(color: Colors.cyanAccent, fontSize: 14)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(server, style: const TextStyle(color: Colors.white70, fontSize: 11, fontFamily: 'monospace')),
          const SizedBox(height: 16),
          Row(children: [
            const Icon(Icons.speed, color: Colors.white54, size: 16),
            const SizedBox(width: 8),
            Text('Threads : $threads', style: const TextStyle(color: Colors.white, fontSize: 13)),
          ]),
          Slider(
            value: threads.toDouble(),
            min: 5, max: 100, divisions: 19,
            activeColor: Colors.cyanAccent,
            onChanged: (v) => setLocal(() => threads = v.round()),
          ),
          const SizedBox(height: 8),
          Text('Les combos générés sont des MAC voisins des préfixes déjà appris.',
              style: TextStyle(color: Colors.white38, fontSize: 10),
              textAlign: TextAlign.center),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
          TextButton(onPressed: () => Navigator.pop(c, true),
              child: const Text('Lancer', style: TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold))),
        ],
      ),
    ));
    if (go != true || !mounted) return;

    // DashboardScreen attend des combos = MAC seules (le serveur vient de widget.server).
    // Ne PAS préfixer par "$server " : checkAccount recevrait "server mac" comme
    // combo et le rejetterait aussitôt (MAC non valide) → scan fantôme en 10 s.
    final combos = List<String>.from(macs);

    // Fallbacks : si on n'a pas reçu les managers, en créer de vides
    final pm = widget.proxyManager ?? ProxyManager();
    final am = widget.aiManager ?? AIManager();
    final tg = widget.telegram ?? TelegramNotifier();

    Navigator.push(context, MaterialPageRoute(builder: (_) => DashboardScreen(
      server: server,
      serverType: 'mag',
      combos: combos,
      proxyManager: pm,
      threads: threads,
      language: widget.language,
      aiManager: am,
      telegram: tg,
      useProxies: widget.useProxies && pm.enabled,
      scannerName: widget.scannerName ?? 'Shamma',
      comboFileName: 'voisins_${Uri.parse(server).host}.txt',
    )));
  }

  Future<void> _generateNeighbors(String server) async {
    final macs = await MacLearningService.generateNeighborMacs(server, perPrefix: 50);
    if (!mounted) return;
    if (macs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Aucun préfixe disponible')));
      return;
    }
    // Export dans presse-papiers / fichier temporaire pour réimport
    final buf = StringBuffer();
    for (final m in macs) { buf.writeln('$server $m'); }
    await showDialog(context: context, builder: (c) => AlertDialog(
      backgroundColor: const Color(0xFF111),
      title: Text('${macs.length} voisins générés', style: const TextStyle(color: Colors.cyanAccent)),
      content: SizedBox(
        width: double.maxFinite,
        height: 400,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Serveur : $server', style: const TextStyle(color: Colors.white70, fontSize: 11)),
          const SizedBox(height: 8),
          const Text('Copie ce lot et relance un scan dessus :',
              style: TextStyle(color: Colors.white54, fontSize: 11)),
          const SizedBox(height: 6),
          Expanded(child: SingleChildScrollView(
            child: SelectableText(buf.toString(),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 10, color: Colors.greenAccent)),
          )),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK')),
      ],
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0a0a0a),
      appBar: AppBar(
        backgroundColor: const Color(0xFF111),
        title: const Text('🧠 Base d\'apprentissage', style: TextStyle(color: Colors.cyanAccent)),
        iconTheme: const IconThemeData(color: Colors.cyanAccent),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
          IconButton(icon: const Icon(Icons.delete_outline, color: Colors.redAccent), onPressed: _clearAll),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.cyanAccent))
          : _servers.isEmpty
              ? const Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.psychology_outlined, size: 80, color: Colors.white24),
                  SizedBox(height: 16),
                  Text('Aucun apprentissage pour l\'instant',
                      style: TextStyle(color: Colors.white54, fontSize: 14)),
                  SizedBox(height: 8),
                  Padding(padding: EdgeInsets.symmetric(horizontal: 32),
                      child: Text(
                    'Chaque hit MAG mémorise automatiquement son préfixe.\nPlus tu scannes, plus Shamma devient précis.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white38, fontSize: 12))),
                ]))
              : Column(children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    color: const Color(0xFF151515),
                    child: Row(children: [
                      _stat('Serveurs', '${_servers.length}', Colors.cyanAccent),
                      _stat('Hits totaux',
                          '${_servers.values.fold<int>(0, (a, s) => a + s.total)}',
                          Colors.greenAccent),
                      _stat('Préfixes /16',
                          '${_servers.values.fold<int>(0, (a, s) => a + s.prefix4.length)}',
                          Colors.orangeAccent),
                    ]),
                  ),
                  Expanded(child: ListView.builder(
                    padding: const EdgeInsets.all(8),
                    itemCount: _servers.length,
                    itemBuilder: (_, i) {
                      final entry = _servers.entries.toList()[i];
                      return _serverCard(entry.key, entry.value);
                    },
                  )),
                ]),
    );
  }

  Widget _stat(String label, String value, Color color) => Expanded(
    child: Column(children: [
      Text(value, style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.bold)),
      Text(label, style: const TextStyle(color: Colors.white54, fontSize: 10)),
    ]),
  );

  Widget _serverCard(String server, _ServerStats s) {
    final top4 = s.prefix4.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final top3 = s.prefix3.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final ago = DateTime.now().difference(s.lastSeen);
    final agoStr = ago.inDays > 0 ? 'il y a ${ago.inDays}j'
                 : ago.inHours > 0 ? 'il y a ${ago.inHours}h'
                 : 'il y a ${ago.inMinutes}min';
    return Card(
      color: const Color(0xFF151515),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.dns, size: 16, color: Colors.cyanAccent),
            const SizedBox(width: 6),
            Expanded(child: Text(server,
                style: const TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'monospace'))),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.greenAccent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text('${s.total} hits',
                  style: const TextStyle(color: Colors.greenAccent, fontSize: 11,
                      fontWeight: FontWeight.bold)),
            ),
          ]),
          const SizedBox(height: 4),
          Text(agoStr, style: const TextStyle(color: Colors.white38, fontSize: 10)),
          const SizedBox(height: 10),
          if (top4.isNotEmpty) ...[
            const Text('Top préfixes /16 :',
                style: TextStyle(color: Colors.white54, fontSize: 10)),
            const SizedBox(height: 4),
            Wrap(spacing: 4, runSpacing: 4, children: top4.take(8).map((e) =>
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.orangeAccent.withValues(alpha: 0.12),
                  border: Border.all(color: Colors.orangeAccent.withValues(alpha: 0.4), width: 0.5),
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Text('${e.key} (${e.value})',
                    style: const TextStyle(color: Colors.orangeAccent, fontSize: 10,
                        fontFamily: 'monospace')),
              )).toList(),
            ),
          ],
          if (top3.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Text('Top préfixes /24 :',
                style: TextStyle(color: Colors.white54, fontSize: 10)),
            const SizedBox(height: 4),
            Wrap(spacing: 4, runSpacing: 4, children: top3.take(6).map((e) =>
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.cyanAccent.withValues(alpha: 0.12),
                  border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.4), width: 0.5),
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Text('${e.key} (${e.value})',
                    style: const TextStyle(color: Colors.cyanAccent, fontSize: 10,
                        fontFamily: 'monospace')),
              )).toList(),
            ),
          ],
          const SizedBox(height: 10),
          SizedBox(width: double.infinity, child: ElevatedButton.icon(
            onPressed: () => _launchDirectScan(server),
            icon: const Icon(Icons.rocket_launch, size: 16),
            label: const Text('Scanner les voisins maintenant'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.greenAccent[700],
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(vertical: 10),
            ),
          )),
          const SizedBox(height: 6),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: () => _generateNeighbors(server),
            icon: const Icon(Icons.copy, size: 14),
            label: const Text('Copier la liste (250 MACs)', style: TextStyle(fontSize: 12)),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.cyanAccent,
              side: const BorderSide(color: Colors.cyanAccent, width: 0.5),
              padding: const EdgeInsets.symmetric(vertical: 6),
            ),
          )),
        ]),
      ),
    );
  }
}

class _ServerStats {
  final int total;
  final DateTime lastSeen;
  final Map<String, int> prefix3;
  final Map<String, int> prefix4;
  _ServerStats({required this.total, required this.lastSeen,
    required this.prefix3, required this.prefix4});
}
