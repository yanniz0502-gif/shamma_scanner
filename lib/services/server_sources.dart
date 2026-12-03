// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html;

class ServerSources {
  // ==========================================
  // 1. URLSCAN.IO (Recherche de portails IPTV)
  // ==========================================

  // Signatures connues des portails Stalker/MAG/Xtream dans urlscan
  static const _queries = [
    'filename:"usbdisk.js"',
    'filename:"portal.php" page.url:*/c/*',
    'page.url:*/stalker_portal/c/*',
    'page.url:*/get.php?username=* AND page.url:*/get.php?password=*',
  ];

  static const _blocklist = [
    'google.', 'facebook.', 'youtube.', 'github.', 'cloudflare.',
    'amazonaws.', 'microsoft.', 'apple.', 'twitter.', 'instagram.',
  ];

  static String? _extractPortalBase(String rawUrl) {
    try {
      final uri = Uri.parse(rawUrl.trim());
      if (!uri.hasScheme || uri.host.isEmpty) return null;
      final host = uri.host.toLowerCase();
      if (_blocklist.any((b) => host.contains(b))) return null;
      final port = uri.hasPort ? ':${uri.port}' : '';
      return '${uri.scheme}://${uri.host}$port';
    } catch (_) {
      return null;
    }
  }

  static Future<List<String>> getUrlsFromUrlscan() async {
    final Set<String> seen = {};
    final List<String> portals = [];

    for (final query in _queries) {
      try {
        final endpoint = Uri.parse(
          'https://urlscan.io/api/v1/search/?q=${Uri.encodeComponent(query)}&size=100',
        );
        final response = await http.get(endpoint, headers: {'Accept': 'application/json'}).timeout(const Duration(seconds: 15));
        if (response.statusCode != 200) continue;

        final data = jsonDecode(response.body) as Map<String, dynamic>;
        for (final r in (data['results'] as List? ?? [])) {
          for (final src in [
            r['task']?['url'],
            r['page']?['url'],
          ]) {
            if (src == null) continue;
            final base = _extractPortalBase(src.toString());
            if (base != null && seen.add(base)) portals.add(base);
          }
        }
      } catch (e) {
        print('urlscan [$query]: $e');
      }
    }

    portals.sort();
    return portals;
  }

  // ==========================================
  // 2. PASTE (Extraction d'URLs depuis un lien paste : rentry, pastebin, dpaste, ...)
  // ==========================================

  /// Transforme un lien paste en sa version "brute" (texte) quand c'est
  /// possible : plus fiable que de parser le HTML, et evite les pages
  /// generiques quand un paste a ete supprime.
  static String _toRawPasteUrl(String url) {
    var u = url.trim();
    if (u.isEmpty) return u;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    final low = u.toLowerCase();

    // gist.github.com/user/ID -> gist.githubusercontent.com/user/ID/raw
    // (source la plus robuste : raw permanent, quasi jamais down ni censure)
    if (low.contains('gist.github.com/')) {
      if (low.contains('/raw')) return u;
      final path = u.replaceAll(RegExp(r'/+$'), '').split('gist.github.com/').last;
      if (path.isNotEmpty) return 'https://gist.githubusercontent.com/$path/raw';
    }
    // Lien deja en gist raw : on le laisse tel quel.
    if (low.contains('gist.githubusercontent.com/')) {
      return u;
    }

    // rentry.co/XXXX -> rentry.co/XXXX/raw
    if (low.contains('rentry.co/') && !low.endsWith('/raw')) {
      return '${u.replaceAll(RegExp(r'/+$'), '')}/raw';
    }
    // pastebin.com/XXXX -> pastebin.com/raw/XXXX
    if (low.contains('pastebin.com/') && !low.contains('/raw/')) {
      final id = u.split('/').last;
      if (id.isNotEmpty) return 'https://pastebin.com/raw/$id';
    }
    // dpaste.org/XXXX -> dpaste.org/XXXX/raw
    if (low.contains('dpaste.org/') && !low.endsWith('/raw')) {
      return '${u.replaceAll(RegExp(r'/+$'), '')}/raw';
    }
    return u;
  }

  /// Recupere les URLs contenues dans un paste quelconque.
  /// [pasteUrl] : le lien colle par l'utilisateur (rentry, pastebin, ...).
  static Future<List<String>> extractUrlsFromPaste(String pasteUrl) async {
    final targetUrl = _toRawPasteUrl(pasteUrl);
    if (targetUrl.isEmpty) return [];

    try {
      final response = await http.get(Uri.parse(targetUrl), headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.124 Safari/537.36'
      });

      if (response.statusCode != 200) {
        print('Paste injoignable (HTTP ${response.statusCode}) : $targetUrl');
        return [];
      }

      final body = response.body;
      final Set<String> urls = {};

      // Si on a recu du HTML, on extrait d'abord les liens cliquables.
      String bodyText = body;
      if (body.contains('<html') || body.contains('<!DOCTYPE')) {
        final document = html.parse(body);
        bodyText = document.body?.text ?? body;

        // Page generique rentry (paste supprime) : titre "What", canonical /what
        final canonical = document.querySelector('link[rel="canonical"]')?.attributes['href'] ?? '';
        if (canonical.toLowerCase().endsWith('/what')) {
          print('Paste supprime ou expire : $pasteUrl');
          return [];
        }

        final links = document.querySelectorAll('a[href]');
        for (var link in links) {
          final href = link.attributes['href'];
          if (href != null && href.startsWith('http')) urls.add(href);
        }
      }

      if (bodyText.trim().length < 20) return urls.toList();

      // Extraction des URLs en texte brut (raw ou texte du HTML).
      final textRegex = RegExp(r'https?://[^\s"<>]+');
      for (final match in textRegex.allMatches(bodyText)) {
        var cleanUrl = match.group(0)!;
        while (cleanUrl.isNotEmpty &&
            (cleanUrl.endsWith('.') || cleanUrl.endsWith(',') ||
             cleanUrl.endsWith(')') || cleanUrl.endsWith(']'))) {
          cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
        }
        urls.add(cleanUrl);
      }

      return urls.toList();
    } catch (e) {
      print('Erreur paste: $e');
    }
    return [];
  }

}