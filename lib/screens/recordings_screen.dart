import 'dart:io';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/recording_service.dart';
import '../services/translations.dart';

class RecordingsScreen extends StatefulWidget {
  final String language;
  const RecordingsScreen({super.key, this.language = 'fr'});
  @override
  State<RecordingsScreen> createState() => _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  String t(String k) => Translations.t(widget.language, k);
  List<Map<String, dynamic>> _recordings = [];
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() => _loading = true);
    final l = await RecordingService.list();
    if (mounted) setState(() { _recordings = l; _loading = false; });
  }

  Future<void> _delete(String id) async {
    await RecordingService.delete(id);
    _load();
  }

  Future<void> _play(String path) async {
    final uri = Uri.file(path);
    if (!await launchUrl(uri)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${t('rc_cant_open')} : $path')));
    }
  }

  String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    if (b < 1024 * 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  String _fmtDur(int startMs, int endMs) {
    final s = (endMs - startMs) ~/ 1000;
    final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
    if (h > 0) return '${h}h${m.toString().padLeft(2, '0')}m';
    return '${m}m${sec.toString().padLeft(2, '0')}s';
  }

  String _fmtDate(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year} '
           '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0a0a0a),
      appBar: AppBar(
        backgroundColor: const Color(0xFF111),
        title: Text('📼 ${t('set_my_recordings')}', style: const TextStyle(color: Colors.redAccent)),
        iconTheme: const IconThemeData(color: Colors.redAccent),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.redAccent))
          : _recordings.isEmpty
              ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.videocam_off, size: 80, color: Colors.white24),
                  const SizedBox(height: 16),
                  Text(t('rc_none'), style: const TextStyle(color: Colors.white54)),
                  const SizedBox(height: 8),
                  const Padding(padding: EdgeInsets.symmetric(horizontal: 40),
                      child: Text(
                    'Appuie sur le bouton rouge dans le lecteur pour enregistrer un flux.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white38, fontSize: 12))),
                ]))
              : ListView.builder(
                  padding: const EdgeInsets.all(8),
                  itemCount: _recordings.length,
                  itemBuilder: (_, i) {
                    final r = _recordings[i];
                    final path = r['path'] as String;
                    final exists = File(path).existsSync();
                    return Card(
                      color: const Color(0xFF151515),
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Row(children: [
                          Container(
                            width: 40, height: 40,
                            decoration: BoxDecoration(
                              color: Colors.redAccent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.movie, color: Colors.redAccent, size: 20),
                          ),
                          const SizedBox(width: 12),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(r['channel']?.toString() ?? '?',
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
                            const SizedBox(height: 2),
                            Text('${_fmtDate(r['started'] as int)} · ${_fmtDur(r['started'] as int, r['ended'] as int)} · ${_fmtBytes(r['bytes'] as int)}',
                                style: const TextStyle(color: Colors.white54, fontSize: 10)),
                            if (!exists)
                              Text(t('rc_missing'),
                                  style: TextStyle(color: Colors.orangeAccent, fontSize: 10)),
                          ])),
                          IconButton(
                            icon: const Icon(Icons.play_arrow, color: Colors.greenAccent, size: 20),
                            onPressed: exists ? () => _play(path) : null,
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 20),
                            onPressed: () => _delete(r['id'] as String),
                          ),
                        ]),
                      ),
                    );
                  }),
    );
  }
}
