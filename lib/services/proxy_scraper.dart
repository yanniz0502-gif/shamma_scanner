import 'package:http/http.dart' as http;

class ProxyScraper {
  static const List<String> _sources = [
    'https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/http.txt',
    'https://raw.githubusercontent.com/clarketm/proxy-list/master/proxy-list-raw.txt',
    'https://raw.githubusercontent.com/monosans/proxy-list/main/proxies/http.txt',
    'https://raw.githubusercontent.com/roosterkid/openproxylist/main/HTTPS_RAW.txt',
    'https://raw.githubusercontent.com/ShiftyTR/Proxy-List/master/http.txt',
    'https://raw.githubusercontent.com/mmpx12/proxy-list/master/http.txt',
    'https://raw.githubusercontent.com/rdavydov/proxy-list/main/proxies/http.txt',
    'https://raw.githubusercontent.com/prxchk/proxy-list/main/http.txt',
    'https://api.proxyscrape.com/v2/?request=getproxies&protocol=http&timeout=5000&country=all&ssl=all&anonymity=all',
    'https://www.proxy-list.download/api/v1/get?type=http',
  ];

  static Future<List<String>> scrapeProxies() async {
    Set<String> allProxies = {};
    final regex = RegExp(r'^\d{1,3}(\.\d{1,3}){3}:\d{1,5}$');

    // On lance toutes les requêtes en parallèle
    final futures = _sources.map((url) => _fetchSource(url));
    final results = await Future.wait(futures);

    for (var list in results) {
      for (var line in list) {
        final clean = line.trim();
        // On garde uniquement les lignes qui ressemblent à IP:PORT
        if (regex.hasMatch(clean)) {
          allProxies.add(clean);
        }
      }
    }

    return allProxies.toList();
  }

  static Future<List<String>> _fetchSource(String url) async {
    try {
      final response = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        return response.body.split('\n');
      }
    } catch (_) {}
    return [];
  }
}