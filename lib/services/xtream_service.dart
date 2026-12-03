import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';

class XtreamService {
  final String base;
  final String user;
  final String pass;
  late final Dio _dio;

  XtreamService({required String base, required this.user, required this.pass})
      : base = base.endsWith('/c') ? base.substring(0, base.length - 2) : base {
    _dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 25),
      responseType: ResponseType.plain,
      validateStatus: (s) => s != null && s < 600,
      headers: {
        'User-Agent': 'Mozilla/5.0 (Linux; Android 12; SM-G991B) AppleWebKit/537.36',
      },
    ));
    // Bypass SSL : certains portails utilisent des certificats auto-signés
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () =>
          HttpClient()..badCertificateCallback = (_, __, ___) => true,
    );
  }

  String get _auth =>
      'username=${Uri.encodeComponent(user)}&password=${Uri.encodeComponent(pass)}';

  Future<dynamic> _get(String action, {String? extra}) async {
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
}
