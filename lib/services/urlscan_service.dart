import 'dart:convert';
import 'package:http/http.dart' as http;

class UrlScanResult {
  final String url;
  final String baseServer; // scheme://host:port
  final String domain;
  final String status;     // code HTTP au moment du scan
  final String source;     // nom de la source
  final String? ip;
  final String? country;
  final DateTime? scannedAt;
  final bool hasSlashC;    // contient /c/ dans le chemin
  // Infos enrichies
  final int? port;
  final String? asnName;        // hébergeur (OVH, Hetzner…)
  final String? serverSoftware; // nginx, apache, …
  final int? dataLength;        // taille réponse en octets
  final String? reportUrl;      // lien rapport complet urlscan.io
  final String? tlsIssuer;      // émetteur du certificat SSL

  const UrlScanResult({
    required this.url,
    required this.baseServer,
    required this.domain,
    required this.status,
    required this.source,
    this.ip,
    this.country,
    this.scannedAt,
    required this.hasSlashC,
    this.port,
    this.asnName,
    this.serverSoftware,
    this.dataLength,
    this.reportUrl,
    this.tlsIssuer,
  });
}

class UrlScanService {
  static const searches = [
    {'url': 'https://urlscan.io/api/v1/search/?q=filename:portal.php&size=100',           'name': 'Portal.php'},
    {'url': 'https://urlscan.io/api/v1/search/?q=filename:"/c/portal.php"&size=100',      'name': '/c/Portal.php'},
    {'url': 'https://urlscan.io/api/v1/search/?q=filename:"server/load.php"&size=100',    'name': 'server/load.php'},
    {'url': 'https://urlscan.io/api/v1/search/?q=filename:"/Stalker_portal/server/load.php"&size=100', 'name': 'Stalker_portal'},
    {'url': 'https://urlscan.io/api/v1/search/?q=hash:df4a5acbc3cf53adcba519160ebca020ed119028c679363769ae792a36e647ac&size=100', 'name': 'Hidden portal.php'},
    {'url': 'https://urlscan.io/api/v1/search/?q=filename:JsHttpRequest.js&size=100',     'name': 'Secret Fetch'},
    {'url': 'https://urlscan.io/api/v1/search/?q=hash:db350797cbda902ab47fb91960b77934108100ff40c22755f2c6a7432b4b36a6&size=100', 'name': 'Other portal.php'},
  ];

  /// Lance les recherches en parallèle (toutes si [selectedNames] est vide) et renvoie les résultats dédupliqués.
  static Future<List<UrlScanResult>> fetchAll({
    List<String>? selectedNames,
    void Function(String sourceName, int found)? onSourceDone,
    void Function(String error)? onError,
  }) async {
    final active = (selectedNames == null || selectedNames.isEmpty)
        ? searches
        : searches.where((s) => selectedNames.contains(s['name'])).toList();
    final futures = active.map((s) => _fetchOne(s['url']!, s['name']!, onError: onError));
    final lists = await Future.wait(futures);

    // Dédoublonnage par baseServer
    final seen = <String>{};
    final results = <UrlScanResult>[];
    for (final list in lists) {
      for (final r in list) {
        if (seen.add(r.baseServer)) {
          results.add(r);
        }
      }
      onSourceDone?.call(list.isNotEmpty ? list.first.source : '?', list.length);
    }

    // Tri : /c/ > 512 (Stalker) > 200 > 404 > reste
    int _priority(String s) {
      if (s == '512') return 0;
      if (s == '200') return 1;
      if (s == '404') return 2;
      final c = int.tryParse(s) ?? 999;
      if (c > 0 && c < 400) return 3;
      return 4;
    }
    results.sort((a, b) {
      if (a.hasSlashC != b.hasSlashC) return a.hasSlashC ? -1 : 1;
      final pa = _priority(a.status), pb = _priority(b.status);
      if (pa != pb) return pa.compareTo(pb);
      return a.domain.compareTo(b.domain);
    });

    return results;
  }

  static Future<List<UrlScanResult>> _fetchOne(
    String apiUrl, String sourceName, {void Function(String)? onError}) async {
    try {
      final resp = await http
          .get(Uri.parse(apiUrl), headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) {
        onError?.call('$sourceName → HTTP ${resp.statusCode}');
        return [];
      }
      final data = jsonDecode(resp.body);
      final rawResults = data['results'];
      if (rawResults is! List) return [];

      final out = <UrlScanResult>[];
      for (final item in rawResults) {
        final page = item['page'];
        if (page == null) continue;
        final rawUrl = page['url']?.toString() ?? '';
        if (rawUrl.isEmpty) continue;

        final uri = Uri.tryParse(rawUrl);
        if (uri == null) continue;

        final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
        final portStr = uri.hasPort ? ':${uri.port}' : '';
        final base = '${uri.scheme}://${uri.host}$portStr';

        DateTime? scannedAt;
        try {
          final ts = item['task']?['time']?.toString();
          if (ts != null) scannedAt = DateTime.tryParse(ts);
        } catch (_) {}

        // ASN / hébergeur
        String? asnName;
        try {
          final asnData = item['meta']?['processors']?['asn']?['data'];
          if (asnData is List && asnData.isNotEmpty) {
            asnName = asnData[0]['name']?.toString();
          }
          asnName ??= page['asnname']?.toString();
        } catch (_) {}

        // Serveur web
        final serverSoft = page['server']?.toString();

        // Taille
        int? dataLen;
        try {
          final dl = item['stats']?['dataLength'];
          if (dl is int) dataLen = dl;
          else if (dl is String) dataLen = int.tryParse(dl);
        } catch (_) {}

        // Lien rapport
        final taskUuid = item['task']?['uuid']?.toString() ?? item['_id']?.toString();
        final reportUrl = taskUuid != null ? 'https://urlscan.io/result/$taskUuid/' : null;

        // TLS issuer
        String? tlsIssuer;
        try {
          final tls = item['meta']?['processors']?['tls']?['data'];
          if (tls is List && tls.isNotEmpty) {
            tlsIssuer = tls[0]['issuer']?.toString();
          }
        } catch (_) {}

        out.add(UrlScanResult(
          url: rawUrl,
          baseServer: base,
          domain: page['domain']?.toString() ?? uri.host,
          status: page['status']?.toString() ?? '?',
          source: sourceName,
          ip: page['ip']?.toString(),
          country: page['country']?.toString(),
          scannedAt: scannedAt,
          hasSlashC: rawUrl.contains('/c/'),
          port: port,
          asnName: asnName,
          serverSoftware: serverSoft,
          dataLength: dataLen,
          reportUrl: reportUrl,
          tlsIssuer: tlsIssuer,
        ));
      }
      return out;
    } catch (e) {
      onError?.call('$sourceName : $e');
      return [];
    }
  }
}
