import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';

// Pool d'UAs Xtream/IPTV — identique à celui de ScannerService.
const _xtreamUas = [
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/119.0.0.0 Safari/537.36",
  "TiviMate/4.7.0 (Linux;Android 11; AndroidTV) ExoPlayerLib/2.17.1",
  "TiviMate/4.6.0 (Linux;Android 10; Shield) ExoPlayerLib/2.16.1",
  "IPTVSmartersPlayer/3.1.5 (Linux;Android 9)",
  "XCIPTV/4.0.0 (Linux;Android 11)",
  "Duplex IPTV/7.5.5 (Linux;Android 10)",
  "Kodi/20.2 (Windows; Windows 10; Desktop; rv:99.0) gecko/20100101 Firefox/99.0 Kodi/20.2",
  "VLC/3.0.21 LibVLC/3.0.21",
  "OTT Navigator/1.7.1.6 (Linux;Android 12) VLC/3.0.18",
  "ExoPlayerLib/2.18.5",
  "okhttp/4.11.0",
];

String _randomXtreamUa() => _xtreamUas[DateTime.now().microsecond % _xtreamUas.length];

class XtreamService {
  final String base;
  final String user;
  final String pass;
  late final Dio _dio;

  XtreamService({
    required String base,
    required this.user,
    required this.pass,
    Map<String, String>? proxy,
  }) : base = base.endsWith('/c') ? base.substring(0, base.length - 2) : base {
    _dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 25),
      responseType: ResponseType.plain,
      validateStatus: (s) => s != null && s < 600,
      headers: {
        'User-Agent': _randomXtreamUa(),
      },
    ));
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient()..badCertificateCallback = (_, __, ___) => true;
        if (proxy != null && proxy.containsKey('http')) {
          final raw = proxy['http']!;
          final pp = _parseProxy(raw);
          if (pp != null) {
            client.findProxy = (_) => 'PROXY ${pp['host']}:${pp['port']}';
            if (pp['user'] != null && pp['pass'] != null) {
              client.addProxyCredentials(
                pp['host']!, int.parse(pp['port']!), '',
                HttpClientBasicCredentials(pp['user']!, pp['pass']!),
              );
            }
          }
        }
        return client;
      },
    );
  }

  static Map<String, String>? _parseProxy(String raw) {
    var p = raw.trim().replaceFirst(RegExp(r'^https?://'), '');
    if (p.isEmpty) return null;
    String? user, pass, hostPort;
    if (p.contains('@')) {
      final at = p.split('@');
      final cred = at[0].split(':');
      if (cred.length >= 2) { user = cred[0]; pass = cred.sublist(1).join(':'); }
      hostPort = at.sublist(1).join('@');
    } else {
      final parts = p.split(':');
      if (parts.length >= 4) {
        hostPort = '${parts[0]}:${parts[1]}';
        user = parts[2]; pass = parts.sublist(3).join(':');
      } else {
        hostPort = p;
      }
    }
    final hp = hostPort.split(':');
    if (hp.length < 2) return null;
    return {'host': hp[0], 'port': hp[1], if (user != null) 'user': user, if (pass != null) 'pass': pass};
  }

  String get _auth =>
      'username=${Uri.encodeComponent(user)}&password=${Uri.encodeComponent(pass)}';

  Future<dynamic> _get(String action, {String? extra}) async {
    // Rotate UA per request to avoid fingerprinting
    _dio.options.headers['User-Agent'] = _randomXtreamUa();
    final url =
        '$base/player_api.php?$_auth&action=$action${extra != null ? '&$extra' : ''}';
    try {
      final r = await _dio.get(url);
      if (r.statusCode == 200) return jsonDecode(r.data.toString());
      // ignore: avoid_print
      print('[XtreamService] $action → HTTP ${r.statusCode}');
    } catch (e) {
      // ignore: avoid_print
      print('[XtreamService] $action → exception: $e');
    }
    return null;
  }

  // ── LIVE ──────────────────────────────────────────────────────────────────
  Future<List<Map>> getLiveCategories() async {
    final d = await _get('get_live_categories');
    return d is List ? List<Map>.from(d) : [];
  }

  Future<List<Map>> getLiveStreams({String? categoryId}) async {
    final d = await _get('get_live_streams',
        extra: categoryId != null ? 'category_id=$categoryId' : null);
    return d is List ? List<Map>.from(d) : [];
  }

  Future<List<Map>> getShortEpg(dynamic streamId, {int limit = 5}) async {
    final d = await _get('get_short_epg',
        extra: 'stream_id=$streamId&limit=$limit');
    if (d is Map) {
      final listings = d['epg_listings'];
      if (listings is List) return List<Map>.from(listings);
    }
    return [];
  }

  /// v6.9.52 — EPG complet d'une chaîne (toute la journée voire 2-3 jours),
  /// pour alimenter le Guide TV en grille. Le serveur renvoie typiquement
  /// l'EPG sur ~48 h selon sa config XMLTV.
  Future<List<Map>> getSimpleDataTable(dynamic streamId) async {
    final d = await _get('get_simple_data_table', extra: 'stream_id=$streamId');
    if (d is Map) {
      final listings = d['epg_listings'];
      if (listings is List) return List<Map>.from(listings);
    }
    return [];
  }

  // ── VOD ───────────────────────────────────────────────────────────────────
  Future<List<Map>> getVodCategories() async {
    final d = await _get('get_vod_categories');
    return d is List ? List<Map>.from(d) : [];
  }

  Future<List<Map>> getVodStreams({String? categoryId}) async {
    final d = await _get('get_vod_streams',
        extra: categoryId != null ? 'category_id=$categoryId' : null);
    return d is List ? List<Map>.from(d) : [];
  }

  Future<Map?> getVodInfo(dynamic vodId) async {
    final d = await _get('get_vod_info', extra: 'vod_id=$vodId');
    return d is Map ? d : null;
  }

  // ── SÉRIES ────────────────────────────────────────────────────────────────
  Future<List<Map>> getSeriesCategories() async {
    final d = await _get('get_series_categories');
    return d is List ? List<Map>.from(d) : [];
  }

  Future<List<Map>> getSeries({String? categoryId}) async {
    final d = await _get('get_series',
        extra: categoryId != null ? 'category_id=$categoryId' : null);
    return d is List ? List<Map>.from(d) : [];
  }

  Future<Map?> getSeriesInfo(dynamic seriesId) async {
    final d = await _get('get_series_info', extra: 'series_id=$seriesId');
    return d is Map ? d : null;
  }

  // ── URLs de flux ──────────────────────────────────────────────────────────
  String liveUrl(dynamic id) => '$base/live/$user/$pass/$id.ts';
  String vodUrl(dynamic id, String ext) => '$base/movie/$user/$pass/$id.$ext';
  String seriesUrl(dynamic id, String ext) => '$base/series/$user/$pass/$id.$ext';

  /// Catchup / Replay Xtream.
  /// Format officiel : /streaming/timeshift.php?username=X&password=Y
  ///                   &stream=STREAMID&start=YYYY-MM-DD:HH-mm&duration=NN
  /// Format alternatif (plus compatible) : /timeshift/USER/PASS/DURATION/START/STREAMID.ts
  /// On privilégie le format alternatif, mieux supporté par ExoPlayer/mpv.
  String timeshiftUrl(dynamic streamId, DateTime start, int durationMinutes) {
    final s = '${start.year.toString().padLeft(4, '0')}-'
              '${start.month.toString().padLeft(2, '0')}-'
              '${start.day.toString().padLeft(2, '0')}:'
              '${start.hour.toString().padLeft(2, '0')}-'
              '${start.minute.toString().padLeft(2, '0')}';
    return '$base/timeshift/$user/$pass/$durationMinutes/$s/$streamId.ts';
  }
}
