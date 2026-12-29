// v6.9.70 — Comptage précis des chaînes/VOD/séries d'un hit, à la demande
// (bouton « Compter précisément » dans la fiche d'info). Ces compteurs sont
// différents des "live/vod/series" stockés dans le hit, qui comptent en réalité
// le nombre de catégories/bouquets (ce que le portail renvoie en premier
// appel). Ici on demande au portail le vrai nombre d'items.
//
// Xtream : player_api.php?action=get_live_streams/get_vod_streams/get_series
// → chaque endpoint renvoie un array JSON ; on compte la taille.
//
// MAG/Stalker : get_ordered_list?p=1&genre=*&type=itv/vod/series
// → la réponse contient un champ total_items (ou total/count/max_page_items)
// qu'on parse directement, sans paginer l'ensemble.
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

class MediaCounts {
  final int live, vod, series;
  final String? error;
  const MediaCounts({this.live = 0, this.vod = 0, this.series = 0, this.error});
}

class MediaCounterService {
  static const _defaultMagUa =
      'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 4 rev: 1612 Mobile Safari/533.3';

  static Future<MediaCounts> countExact(Map<String, dynamic> hit) async {
    try {
      final isMag = hit['type'] == 'mag';
      // v6.9.81 — await nécessaire : sans lui, le return sort du try avant que
      // le Future soit résolu, donc les exceptions de _countMag/_countXtream
      // ne tombent pas dans le catch et remontent brutes à l'appelant.
      if (isMag) return await _countMag(hit);
      return await _countXtream(hit);
    } catch (e) {
      return MediaCounts(error: e.toString());
    }
  }

  static int _parseTotal(String? body) {
    if (body == null || body.isEmpty) return 0;
    try {
      final d = jsonDecode(body);
      final js = d is Map ? (d['js'] is Map ? d['js'] : d) : null;
      if (js is Map) {
        for (final k in ['total_items', 'total', 'count', 'total_count', 'max_page_items']) {
          final v = js[k];
          if (v != null) {
            final n = int.tryParse(v.toString());
            if (n != null && n > 0) return n;
          }
        }
        final data = js['data'];
        if (data is List && data.isNotEmpty) return data.length;
      }
    } catch (_) {}
    return 0;
  }

  static Future<MediaCounts> _countMag(Map<String, dynamic> hit) async {
    final host = (hit['host'] ?? '').toString();
    final mac = (hit['mac'] ?? '').toString();
    final token = (hit['token'] ?? '').toString();
    if (host.isEmpty) return const MediaCounts(error: 'host manquant');
    final headers = <String, String>{
      'User-Agent': _defaultMagUa,
      'Accept': '*/*',
      'X-User-Agent': 'Model: MAG250; Link: WiFi',
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      if (mac.isNotEmpty) 'Cookie': 'mac=${Uri.encodeComponent(mac)}; stb_lang=en; timezone=Europe/Paris',
    };
    Future<int> fetch(String type) async {
      // genre=* + sortby=added (series/vod) / number (itv) ; p=1 suffit : le
      // portail renvoie total_items dans l'enveloppe pagination.
      final sort = type == 'itv' ? 'number' : 'added';
      final extra = type == 'itv' ? '&fav=0&hd=0' : '';
      final url =
          '$host?type=$type&action=get_ordered_list&genre=*$extra&sortby=$sort&p=1&JsHttpRequest=1-xml';
      try {
        final r = await http
            .get(Uri.parse(url), headers: headers)
            .timeout(const Duration(seconds: 15));
        if (r.statusCode != 200) return 0;
        return _parseTotal(r.body);
      } on TimeoutException {
        return 0;
      } catch (_) {
        return 0;
      }
    }

    final r = await Future.wait([fetch('itv'), fetch('vod'), fetch('series')]);
    return MediaCounts(live: r[0], vod: r[1], series: r[2]);
  }

  static Future<MediaCounts> _countXtream(Map<String, dynamic> hit) async {
    final host = (hit['host'] ?? '').toString();
    final user = (hit['user'] ?? '').toString();
    final pass = (hit['pass'] ?? '').toString();
    if (host.isEmpty || user.isEmpty) return const MediaCounts(error: 'infos Xtream incomplètes');
    final base = host.endsWith('/') ? host.substring(0, host.length - 1) : host;
    final headers = {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      'Accept': 'application/json, */*',
    };
    Future<int> fetch(String action) async {
      final url =
          '$base/player_api.php?username=${Uri.encodeComponent(user)}&password=${Uri.encodeComponent(pass)}&action=$action';
      try {
        final r = await http
            .get(Uri.parse(url), headers: headers)
            .timeout(const Duration(seconds: 25));
        if (r.statusCode != 200 || r.body.isEmpty) return 0;
        try {
          final d = jsonDecode(r.body);
          if (d is List) return d.length;
        } catch (_) {}
        return 0;
      } on TimeoutException {
        return 0;
      } catch (_) {
        return 0;
      }
    }

    final r = await Future.wait([
      fetch('get_live_streams'),
      fetch('get_vod_streams'),
      fetch('get_series'),
    ]);
    return MediaCounts(live: r[0], vod: r[1], series: r[2]);
  }
}
