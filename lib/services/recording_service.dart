// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Enregistrement local des flux IPTV (DVR).
/// Pipe le flux HTTP vers un fichier local en streaming (sans mémoire).
///
/// Supporte principalement les flux LIVE (TS/MPEG-TS). Pour les VOD HLS
/// (.m3u8 → segments), capture seulement le MPEG-TS brut : à relire avec
/// VLC ou ffmpeg pour conversion en MP4 propre si besoin.
class RecordingService {
  static const _storageKey = 'recordings_index_v1';

  static final Map<String, _ActiveRecording> _active = {};

  /// Démarre un enregistrement. Retourne l'ID unique.
  static Future<String?> start({
    required String streamUrl,
    required String channelName,
    Map<String, String>? headers,
  }) async {
    try {
      final dir = await _recordingsDir();
      final ts = DateTime.now();
      final fname = '${_sanitize(channelName)}_${ts.millisecondsSinceEpoch}.ts';
      final path = '${dir.path}${Platform.pathSeparator}$fname';
      final file = File(path);
      final sink = file.openWrite();

      final client = http.Client();
      final req = http.Request('GET', Uri.parse(streamUrl));
      if (headers != null) req.headers.addAll(headers);
      final resp = await client.send(req).timeout(const Duration(seconds: 15));

      if (resp.statusCode != 200 && resp.statusCode != 206) {
        await sink.close(); await file.delete();
        client.close();
        print('[REC] HTTP ${resp.statusCode} refusé');
        return null;
      }

      final id = 'rec_${ts.millisecondsSinceEpoch}';
      final rec = _ActiveRecording(
        id: id, channelName: channelName, path: path,
        startedMs: ts.millisecondsSinceEpoch,
        file: file, sink: sink, client: client,
      );
      _active[id] = rec;

      rec.subscription = resp.stream.listen(
        (chunk) { sink.add(chunk); rec.bytes += chunk.length; },
        onDone: () => _finalize(id, graceful: true),
        onError: (_) => _finalize(id, graceful: false),
        cancelOnError: true,
      );

      print('[REC] Démarré $id → $path');
      return id;
    } catch (e) {
      print('[REC] Erreur démarrage : $e');
      return null;
    }
  }

  static Future<void> stop(String id) async => _finalize(id, graceful: true);

  static Future<void> _finalize(String id, {required bool graceful}) async {
    final rec = _active.remove(id);
    if (rec == null) return;
    try { await rec.subscription?.cancel(); } catch (_) {}
    try { await rec.sink.close(); } catch (_) {}
    try { rec.client.close(); } catch (_) {}
    // Indexer
    final info = {
      'id': id, 'channel': rec.channelName, 'path': rec.path,
      'started': rec.startedMs, 'ended': DateTime.now().millisecondsSinceEpoch,
      'bytes': rec.bytes, 'graceful': graceful,
    };
    await _saveToIndex(info);
    print('[REC] Fini $id : ${rec.bytes} octets');
  }

  static bool isRecording(String channelName) =>
      _active.values.any((r) => r.channelName == channelName);

  static String? activeIdFor(String channelName) =>
      _active.values.where((r) => r.channelName == channelName).map((r) => r.id).firstOrNull;

  static int activeBytes(String id) => _active[id]?.bytes ?? 0;

  static Future<List<Map<String, dynamic>>> list() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey) ?? '[]';
    try {
      final list = jsonDecode(raw) as List;
      // Filtre fichiers disparus
      final out = <Map<String, dynamic>>[];
      for (final e in list) {
        final m = e as Map<String, dynamic>;
        if (File(m['path'] as String).existsSync()) out.add(m);
      }
      if (out.length != list.length) {
        await prefs.setString(_storageKey, jsonEncode(out));
      }
      out.sort((a, b) => (b['started'] as int).compareTo(a['started'] as int));
      return out;
    } catch (_) {
      return [];
    }
  }

  static Future<void> delete(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final all = await list();
    final rec = all.firstWhere((r) => r['id'] == id, orElse: () => {});
    if (rec.isNotEmpty) {
      try { File(rec['path'] as String).deleteSync(); } catch (_) {}
    }
    final filtered = all.where((r) => r['id'] != id).toList();
    await prefs.setString(_storageKey, jsonEncode(filtered));
  }

  // ── Interne ──────────────────────────────────────────────────────────────

  static Future<Directory> _recordingsDir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}ShammaRecordings');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static String _sanitize(String s) =>
      s.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_').trim();

  static Future<void> _saveToIndex(Map<String, dynamic> info) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey) ?? '[]';
    try {
      final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
      list.add(info);
      await prefs.setString(_storageKey, jsonEncode(list));
    } catch (_) {
      await prefs.setString(_storageKey, jsonEncode([info]));
    }
  }
}

class _ActiveRecording {
  final String id;
  final String channelName;
  final String path;
  final int startedMs;
  final File file;
  final IOSink sink;
  final http.Client client;
  StreamSubscription? subscription;
  int bytes = 0;

  _ActiveRecording({
    required this.id, required this.channelName, required this.path,
    required this.startedMs, required this.file, required this.sink,
    required this.client,
  });
}
