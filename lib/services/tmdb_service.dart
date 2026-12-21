import 'dart:convert';
import 'package:http/http.dart' as http;

class TmdbDetails {
  final String title;
  final String overview;
  final String year;
  final double rating;
  final String? posterUrl;
  final String? posterLargeUrl;

  const TmdbDetails({
    required this.title,
    required this.overview,
    required this.year,
    required this.rating,
    this.posterUrl,
    this.posterLargeUrl,
  });
}

class TmdbCast {
  final String name;
  final String character;
  final String? photoUrl;
  const TmdbCast({required this.name, required this.character, this.photoUrl});
}

class TmdbFullDetails {
  final String title;
  final String overview;
  final String year;
  final double rating;
  final String? posterUrl;
  final String? posterLargeUrl;
  final String? backdropUrl;
  final List<String> genres;
  final int? runtime;
  final List<TmdbCast> cast;
  final String? director;

  const TmdbFullDetails({
    required this.title,
    required this.overview,
    required this.year,
    required this.rating,
    this.posterUrl,
    this.posterLargeUrl,
    this.backdropUrl,
    this.genres = const <String>[],
    this.runtime,
    this.cast = const <TmdbCast>[],
    this.director,
  });
}

class TmdbService {
  static const _key = '7bec149ed948cdaba44ed6c9595317f6';
  static const _base = 'https://api.themoviedb.org/3';
  static const _imgBase = 'https://image.tmdb.org/t/p/w185';
  static const _imgLarge = 'https://image.tmdb.org/t/p/w342';
  static const _imgProfile = 'https://image.tmdb.org/t/p/w185';
  static const _imgBackdrop = 'https://image.tmdb.org/t/p/w780';

  static final Map<String, String?> _posterCache = {};
  static final Map<String, TmdbDetails?> _detailCache = {};
  static final Map<String, TmdbFullDetails?> _fullCache = {};

  /// Miniature d'affiche (w185) — pour les listes.
  static Future<String?> posterUrl(String rawTitle, {bool isSeries = false}) async {
    final title = _clean(rawTitle);
    if (title.isEmpty) return null;
    final key = '${isSeries ? 'tv' : 'mv'}:$title';
    if (_posterCache.containsKey(key)) return _posterCache[key];

    final details = await getDetails(rawTitle, isSeries: isSeries);
    return _posterCache[key] = details?.posterUrl;
  }

  /// Fiche complète : synopsis, année, note, affiche grande et petite.
  static Future<TmdbDetails?> getDetails(String rawTitle, {bool isSeries = false}) async {
    final title = _clean(rawTitle);
    if (title.isEmpty) return null;
    final key = '${isSeries ? 'tv' : 'mv'}:$title';
    if (_detailCache.containsKey(key)) return _detailCache[key];

    final type = isSeries ? 'tv' : 'movie';
    final uri = Uri.parse(
        '$_base/search/$type?api_key=$_key&query=${Uri.encodeComponent(title)}&language=fr-FR&page=1');
    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final results = (jsonDecode(resp.body)['results'] as List?) ?? [];
        if (results.isNotEmpty) {
          final r = results.first as Map<String, dynamic>;
          final poster = r['poster_path'] as String?;
          final rawDate = (r['release_date'] ?? r['first_air_date'] ?? '') as String;
          final year = rawDate.length >= 4 ? rawDate.substring(0, 4) : '';
          final vote = (r['vote_average'] as num?)?.toDouble() ?? 0.0;
          final d = TmdbDetails(
            title: (r['title'] ?? r['name'] ?? rawTitle) as String,
            overview: (r['overview'] as String?) ?? '',
            year: year,
            rating: vote,
            posterUrl: poster != null ? '$_imgBase$poster' : null,
            posterLargeUrl: poster != null ? '$_imgLarge$poster' : null,
          );
          return _detailCache[key] = d;
        }
      }
    } catch (_) {}
    return _detailCache[key] = null;
  }

  static Future<TmdbFullDetails?> getFullDetails(String rawTitle, {bool isSeries = false}) async {
    final title = _clean(rawTitle);
    if (title.isEmpty) return null;
    final key = '${isSeries ? 'tv' : 'mv'}:full:$title';
    if (_fullCache.containsKey(key)) return _fullCache[key];
    final type = isSeries ? 'tv' : 'movie';
    final searchUri = Uri.parse(
        '$_base/search/$type?api_key=$_key&query=${Uri.encodeComponent(title)}&language=fr-FR&page=1');
    try {
      final searchResp = await http.get(searchUri).timeout(const Duration(seconds: 6));
      if (searchResp.statusCode != 200) return _fullCache[key] = null;
      final results = (jsonDecode(searchResp.body)['results'] as List?) ?? [];
      if (results.isEmpty) return _fullCache[key] = null;
      final first = results.first as Map<String, dynamic>;
      final tmdbId = first['id'];
      final detailUri = Uri.parse(
          '$_base/$type/$tmdbId?api_key=$_key&language=fr-FR&append_to_response=credits');
      final detailResp = await http.get(detailUri).timeout(const Duration(seconds: 8));
      if (detailResp.statusCode != 200) return _fullCache[key] = null;
      final d = jsonDecode(detailResp.body) as Map<String, dynamic>;
      final poster = d['poster_path'] as String?;
      final backdrop = d['backdrop_path'] as String?;
      final rawDate = (d['release_date'] ?? d['first_air_date'] ?? '') as String;
      final year = rawDate.length >= 4 ? rawDate.substring(0, 4) : '';
      final vote = (d['vote_average'] as num?)?.toDouble() ?? 0.0;
      int? runtime;
      final rtRaw = d['runtime'];
      if (rtRaw is int) {
        runtime = rtRaw;
      } else {
        final rtList = d['episode_run_time'];
        if (rtList is List && rtList.isNotEmpty) runtime = rtList.first as int?;
      }
      final genres = ((d['genres'] as List?) ?? [])
          .map((g) => (g as Map)['name']?.toString() ?? '')
          .where((g) => g.isNotEmpty)
          .toList();
      final credits = d['credits'] as Map<String, dynamic>?;
      final castList = ((credits?['cast'] as List?) ?? [])
          .take(10)
          .map((c) {
            final m = c as Map<String, dynamic>;
            final profile = m['profile_path'] as String?;
            return TmdbCast(
              name: m['name']?.toString() ?? '',
              character: m['character']?.toString() ?? '',
              photoUrl: profile != null ? '$_imgProfile$profile' : null,
            );
          })
          .where((c) => c.name.isNotEmpty)
          .toList();
      String? director;
      for (final m in ((credits?['crew'] as List?) ?? [])) {
        if ((m as Map)['job'] == 'Director') {
          director = m['name']?.toString();
          break;
        }
      }
      return _fullCache[key] = TmdbFullDetails(
        title: (d['title'] ?? d['name'] ?? rawTitle) as String,
        overview: (d['overview'] as String?) ?? '',
        year: year,
        rating: vote,
        posterUrl: poster != null ? '$_imgBase$poster' : null,
        posterLargeUrl: poster != null ? '$_imgLarge$poster' : null,
        backdropUrl: backdrop != null ? '$_imgBackdrop$backdrop' : null,
        genres: genres,
        cast: castList,
        director: director,
        runtime: runtime,
      );
    } catch (_) {
      return _fullCache[key] = null;
    }
  }

  static void clearCache() {
    _posterCache.clear();
    _detailCache.clear();
    _fullCache.clear();
  }

  static String _clean(String t) => t
      .replaceAll(RegExp(r'\(?\d{4}\)?'), '')
      .replaceAll(
          RegExp(
              r'\b(1080p?|720p?|4K|HDR|HEVC|BluRay|WEB[-.]?DL|FRENCH|VOSTFR|'
              r'VF|VO|MULTI|H\.?264|H\.?265|x264|x265|AAC|DTS|AC3|'
              r'WEBRIP|BDRIP|DVDRIP|CAM)\b',
              caseSensitive: false),
          '')
      .replaceAll(RegExp(r'[._\[\]{}|]'), ' ')
      .replaceAll(RegExp(r'\s{2,}'), ' ')
      .trim();
}
