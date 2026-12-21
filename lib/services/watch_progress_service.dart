// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Sauvegarde locale de la position de lecture d'un VOD/épisode.
/// Pas de sync cloud. TTL 90 jours. Max 200 entrées (FIFO).
class WatchProgressService {
  static const _storageKey = 'watch_progress_v1';
  static const _maxEntries = 200;
  static const _ttlMs = 90 * 24 * 60 * 60 * 1000;

  static Map<String, _Entry> _cache = {};
  static bool _loaded = false;

  static Future<void> _ensureLoaded() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey) ?? '{}';
      final map = jsonDecode(raw) as Map<String, dynamic>;
      _cache = map.map((k, v) => MapEntry(k, _Entry.fromJson(v as Map<String, dynamic>)));
      // Purger anciens
      final cutoff = DateTime.now().millisecondsSinceEpoch - _ttlMs;
      _cache.removeWhere((_, e) => e.updatedMs < cutoff);
    } catch (e) {
      print('[WATCH] load err: $e');
    }
    _loaded = true;
  }

  static Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    // Garder les 200 plus récents
    if (_cache.length > _maxEntries) {
      final sorted = _cache.entries.toList()
        ..sort((a, b) => b.value.updatedMs.compareTo(a.value.updatedMs));
      _cache = Map.fromEntries(sorted.take(_maxEntries));
    }
    final json = _cache.map((k, v) => MapEntry(k, v.toJson()));
    await prefs.setString(_storageKey, jsonEncode(json));
  }

  /// Clef stable : type + server + stream_id|cmd|url.
  static String _key(String url, {String? seriesId, String? episodeId}) {
    if (seriesId != null && episodeId != null) return 'series:$seriesId:$episodeId';
    return 'url:$url';
  }

  /// Sauvegarde la position (secondes) + durée totale (si connue).
  /// Au-delà de 95% on considère "vu" → on efface l'entrée au lieu de la sauver.
  static Future<void> save({
    required String url,
    required String title,
    required int positionSec,
    int durationSec = 0,
    String? posterUrl,
    String? seriesId,
    String? episodeId,
    String? seriesTitle,
  }) async {
    await _ensureLoaded();
    final key = _key(url, seriesId: seriesId, episodeId: episodeId);
    if (durationSec > 30 && positionSec >= (durationSec * 0.95).round()) {
      _cache.remove(key);
      await _save();
      return;
    }
    if (positionSec < 10) return; // pas la peine de sauver si < 10s
    _cache[key] = _Entry(
      url: url, title: title, position: positionSec,
      duration: durationSec, posterUrl: posterUrl,
      seriesId: seriesId, episodeId: episodeId, seriesTitle: seriesTitle,
      updatedMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _save();
  }

  static Future<int?> getPosition(String url, {String? seriesId, String? episodeId}) async {
    await _ensureLoaded();
    final e = _cache[_key(url, seriesId: seriesId, episodeId: episodeId)];
    return e?.position;
  }

  /// Entrées "Reprendre" triées par récence (10 par défaut).
  static Future<List<WatchEntry>> recent({int limit = 10}) async {
    await _ensureLoaded();
    final list = _cache.values.toList()
      ..sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
    return list.take(limit).map((e) => WatchEntry(
      url: e.url, title: e.title, position: e.position,
      duration: e.duration, posterUrl: e.posterUrl,
      seriesId: e.seriesId, episodeId: e.episodeId, seriesTitle: e.seriesTitle,
      updatedMs: e.updatedMs,
    )).toList();
  }

  static Future<void> clear(String url, {String? seriesId, String? episodeId}) async {
    await _ensureLoaded();
    _cache.remove(_key(url, seriesId: seriesId, episodeId: episodeId));
    await _save();
  }

  static Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    _cache.clear();
    _loaded = false;
  }

  static Future<int> count() async {
    await _ensureLoaded();
    return _cache.length;
  }
}

class _Entry {
  final String url;
  final String title;
  final int position;
  final int duration;
  final String? posterUrl;
  final String? seriesId;
  final String? episodeId;
  final String? seriesTitle;
  final int updatedMs;

  _Entry({
    required this.url, required this.title, required this.position,
    required this.duration, required this.updatedMs,
    this.posterUrl, this.seriesId, this.episodeId, this.seriesTitle,
  });

  factory _Entry.fromJson(Map<String, dynamic> j) => _Entry(
    url: j['url']?.toString() ?? '',
    title: j['title']?.toString() ?? '',
    position: j['pos'] as int? ?? 0,
    duration: j['dur'] as int? ?? 0,
    posterUrl: j['poster']?.toString(),
    seriesId: j['sid']?.toString(),
    episodeId: j['eid']?.toString(),
    seriesTitle: j['sttl']?.toString(),
    updatedMs: j['ts'] as int? ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'url': url, 'title': title, 'pos': position, 'dur': duration,
    if (posterUrl != null) 'poster': posterUrl,
    if (seriesId != null) 'sid': seriesId,
    if (episodeId != null) 'eid': episodeId,
    if (seriesTitle != null) 'sttl': seriesTitle,
    'ts': updatedMs,
  };
}

class WatchEntry {
  final String url;
  final String title;
  final int position;
  final int duration;
  final String? posterUrl;
  final String? seriesId;
  final String? episodeId;
  final String? seriesTitle;
  final int updatedMs;

  WatchEntry({
    required this.url, required this.title, required this.position,
    required this.duration, required this.updatedMs,
    this.posterUrl, this.seriesId, this.episodeId, this.seriesTitle,
  });

  double get progress => duration > 0 ? (position / duration).clamp(0.0, 1.0) : 0.0;
}
