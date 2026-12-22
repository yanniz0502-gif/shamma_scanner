// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

typedef CheckedProxy = ({String proxy, int latency});

enum _ProxyScheme { http, socks4, socks5 }

/// Vérifie en parallèle si chaque proxy fonctionne (HTTP, SOCKS4 ou SOCKS5).
/// Seuls les proxies qui répondent dans le délai imparti sont conservés.
class ProxyChecker {
  // 3 cibles testées en parallèle par proxy (façon OvAin) — un proxy est
  // « vivant » dès qu'UNE seule des 3 répond avec un code acceptable.
  // Multiplie ~3× le nombre d'actifs récupérés.
  static const List<String> _testUrls = [
    'http://api.ipify.org',
    'http://www.gstatic.com/generate_204',
    'http://ip-api.com/json/?fields=status',
  ];
  static const _testHost = 'www.gstatic.com';
  static const _testPort = 80;
  // Timeout 4 s (ex 8 s) : 2× plus rapide, comme OvAin
  static const _timeout = Duration(seconds: 4);

  // Codes HTTP qui PROUVENT qu'un proxy fonctionne (FP_VALID_STATUS d'OvAin).
  // Un 403/404/500 renvoyé par la cible = le proxy a transmis la requête, donc
  // il est utilisable. On ne garde que les codes d'erreur réseau/proxy (0, 407
  // sans auth) comme vrais échecs.
  static const Set<int> _validStatus = {
    200, 400, 401, 403, 404, 405, 407, 409, 500, 501, 502, 503
  };

  bool _cancelled = false;

  void cancel() => _cancelled = true;

  /// Teste les proxies en parallèle. `stopAfter > 0` arrête le check dès qu'on
  /// a atteint ce nombre d'actifs (gain gros quand on n'a besoin que de 200
  /// actifs sur 3000 téléchargés).
  Future<List<CheckedProxy>> checkAll(
    List<String> proxies, {
    int concurrency = 200,
    int stopAfter = 0,
    void Function(int done, int total, int active)? onProgress,
  }) async {
    _cancelled = false;
    final results = <CheckedProxy>[];
    int done = 0;

    for (int i = 0; i < proxies.length; i += concurrency) {
      if (_cancelled) break;
      if (stopAfter > 0 && results.length >= stopAfter) break;
      final chunk = proxies.skip(i).take(concurrency).toList();
      final chunkResults = await Future.wait(chunk.map(_checkOne));
      for (final r in chunkResults) {
        done++;
        if (r != null) results.add(r);
      }
      onProgress?.call(done, proxies.length, results.length);
    }

    results.sort((a, b) => a.latency.compareTo(b.latency));
    return results;
  }

  /// Comme checkAll, mais après le check "vivant" habituel, teste aussi le
  /// proxy CONTRE le portail cible IPTV (via curl) et garde uniquement ceux
  /// qui retournent un code HTTP "scannable" (200/301/302/401/403/404/512).
  ///
  /// Rejette ceux qui retournent 0/429/502/503/520/522/524 → ils sont soit
  /// bloqués par le WAF du portail, soit déjà en rate-limit : inutile de les
  /// mettre dans le pool, chaque MAC testée brûle un slot pour rien.
  ///
  /// Beaucoup plus lent (2 x round-trip par proxy) mais le pool final est
  /// vraiment utilisable : sur 500 proxies gratuits téléchargés, en garder
  /// 30-50 qui passent réellement le portail > 500 qui rebondissent en WAF.
  Future<List<CheckedProxy>> checkAllAgainstTarget(
    List<String> proxies,
    String targetUrl, {
    int concurrency = 40,
    void Function(int done, int total, int active)? onProgress,
  }) async {
    _cancelled = false;
    final results = <CheckedProxy>[];
    int done = 0;

    for (int i = 0; i < proxies.length; i += concurrency) {
      if (_cancelled) break;
      final chunk = proxies.skip(i).take(concurrency).toList();
      final chunkResults = await Future.wait(chunk.map((p) => _checkOneAgainstTarget(p, targetUrl)));
      for (final r in chunkResults) {
        done++;
        if (r != null) results.add(r);
      }
      onProgress?.call(done, proxies.length, results.length);
    }

    results.sort((a, b) => a.latency.compareTo(b.latency));
    return results;
  }

  Future<CheckedProxy?> _checkOneAgainstTarget(String raw, String targetUrl) async {
    final parsed = _parse(raw);
    if (parsed == null) return null;

    // Phase 1 : check "vivant" classique (gstatic/socks handshake)
    final sw = Stopwatch()..start();
    try {
      if (parsed.scheme == _ProxyScheme.socks4) {
        await _checkSocks4(parsed).timeout(_timeout);
      } else if (parsed.scheme == _ProxyScheme.socks5) {
        await _checkSocks5(parsed).timeout(_timeout);
      } else {
        await _checkHttp(parsed).timeout(_timeout);
      }
    } catch (_) { return null; }

    // Phase 2 : test contre le portail cible via curl externe
    final flag = switch (parsed.scheme) {
      _ProxyScheme.socks5 => '--socks5-hostname',
      _ProxyScheme.socks4 => '--socks4',
      _ => '-x',
    };
    final auth = (parsed.user != null && parsed.pass != null) ? '${parsed.user}:${parsed.pass}@' : '';
    final proxyAddr = '$auth${parsed.host}:${parsed.port}';
    final nullDev = Platform.isWindows ? 'NUL' : '/dev/null';
    try {
      final result = await Process.run('curl', [
        '-s', '-o', nullDev,
        '-w', '%{http_code}',
        '--max-time', '8',
        flag, proxyAddr,
        '-H', 'User-Agent: Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG254 stbapp ver: 4 rev: 1412 Mobile Safari/533.3',
        targetUrl,
      ]).timeout(const Duration(seconds: 12));
      final code = int.tryParse(result.stdout.toString().trim()) ?? 0;
      // Codes "scannable" : portail répond normalement → proxy utilisable
      const good = {200, 301, 302, 401, 403, 404, 512};
      if (!good.contains(code)) return null;
    } catch (_) { return null; }

    sw.stop();
    return (proxy: raw, latency: sw.elapsedMilliseconds);
  }

  Future<CheckedProxy?> _checkOne(String raw) async {
    final parsed = _parse(raw);
    if (parsed == null) return null;
    final sw = Stopwatch()..start();
    try {
      if (parsed.scheme == _ProxyScheme.socks4) {
        await _checkSocks4(parsed).timeout(_timeout);
      } else if (parsed.scheme == _ProxyScheme.socks5) {
        await _checkSocks5(parsed).timeout(_timeout);
      } else {
        await _checkHttp(parsed).timeout(_timeout);
      }
      sw.stop();
      return (proxy: raw, latency: sw.elapsedMilliseconds);
    } catch (_) {
      return null;
    }
  }

  // ── HTTP via HttpClient.findProxy ─────────────────────────────────────────
  // Teste 3 cibles en parallèle (façon OvAin) : si l'UNE répond avec un code
  // de _validStatus (200, 4xx, 5xx acceptables), le proxy est utilisable.
  // Un 403/404 renvoyé = le proxy a transmis la requête, donc il fonctionne.
  Future<void> _checkHttp(_ParsedProxy p) async {
    final client = HttpClient();
    try {
      client.connectionTimeout = _timeout;
      client.badCertificateCallback = (_, __, ___) => true;
      client.findProxy = (_) => 'PROXY ${p.host}:${p.port}';
      if (p.user != null && p.pass != null) {
        client.addProxyCredentials(
          p.host, p.port, '',
          HttpClientBasicCredentials(p.user!, p.pass!),
        );
      }
      Future<bool> probe(String url) async {
        try {
          final req = await client.getUrl(Uri.parse(url)).timeout(_timeout);
          final resp = await req.close().timeout(_timeout);
          await resp.drain<void>().timeout(_timeout);
          return _validStatus.contains(resp.statusCode);
        } catch (_) {
          return false;
        }
      }
      final results = await Future.wait(_testUrls.map(probe));
      if (!results.any((ok) => ok)) {
        throw Exception('No probe passed');
      }
    } finally {
      try { client.close(force: true); } catch (_) {}
    }
  }

  // ── SOCKS4 handshake (no auth) ────────────────────────────────────────────
  Future<void> _checkSocks4(_ParsedProxy p) async {
    final sock = await Socket.connect(p.host, p.port, timeout: _timeout);
    try {
      // Résoudre la cible
      final addrs = await InternetAddress.lookup(_testHost);
      final ip = addrs.first.rawAddress; // 4 bytes IPv4

      // CONNECT request : VN=4, CD=1, dstport, dstip, userid\0
      final req = Uint8List(9);
      req[0] = 4; req[1] = 1;
      req[2] = (_testPort >> 8) & 0xff;
      req[3] = _testPort & 0xff;
      req.setRange(4, 8, ip);
      req[8] = 0; // userid null-terminated
      sock.add(req);

      final reply = await sock.take(1).expand((b) => b).take(8).toList()
          .timeout(_timeout);
      if (reply.length < 8 || reply[1] != 0x5a) {
        throw Exception('SOCKS4 refused: ${reply.length >= 2 ? reply[1] : "?"}');
      }
    } finally {
      try { sock.destroy(); } catch (_) {}
    }
  }

  // ── SOCKS5 handshake (avec ou sans auth USER/PASS) ────────────────────────
  Future<void> _checkSocks5(_ParsedProxy p) async {
    final sock = await Socket.connect(p.host, p.port, timeout: _timeout);
    try {
      final stream = sock.asBroadcastStream();

      Future<Uint8List> recv(int n) async {
        final buf = <int>[];
        await for (final chunk in stream) {
          buf.addAll(chunk);
          if (buf.length >= n) break;
        }
        return Uint8List.fromList(buf.take(n).toList());
      }

      final hasAuth = p.user != null && p.pass != null;

      // Phase 1 : greeting
      sock.add(Uint8List.fromList([
        5, 1, hasAuth ? 2 : 0, // VER=5, NMETHODS=1, METHOD=no-auth(0)|user/pass(2)
      ]));
      final greet = await recv(2).timeout(_timeout);
      if (greet[0] != 5) throw Exception('Bad SOCKS5 version');
      if (greet[1] == 0xff) throw Exception('No acceptable SOCKS5 method');

      // Phase 2 : auth si demandé
      if (greet[1] == 2) {
        if (!hasAuth) throw Exception('SOCKS5 auth required but no credentials');
        final uBytes = p.user!.codeUnits;
        final pBytes = p.pass!.codeUnits;
        final authReq = <int>[1, uBytes.length, ...uBytes, pBytes.length, ...pBytes];
        sock.add(Uint8List.fromList(authReq));
        final authResp = await recv(2).timeout(_timeout);
        if (authResp[1] != 0) throw Exception('SOCKS5 auth failed');
      }

      // Phase 3 : CONNECT vers la cible
      final hostBytes = _testHost.codeUnits;
      final connectReq = <int>[
        5, 1, 0,          // VER, CMD=CONNECT, RSV
        3, hostBytes.length, ...hostBytes,  // ATYP=domain, len, domain
        (_testPort >> 8) & 0xff, _testPort & 0xff,
      ];
      sock.add(Uint8List.fromList(connectReq));
      final connectResp = await recv(10).timeout(_timeout);
      if (connectResp.length < 2 || connectResp[1] != 0) {
        throw Exception('SOCKS5 connect refused: ${connectResp.length >= 2 ? connectResp[1] : "?"}');
      }
    } finally {
      try { sock.destroy(); } catch (_) {}
    }
  }

  static _ParsedProxy? _parse(String raw) {
    var p = raw.trim();

    // Détecter le schéma AVANT de le retirer
    _ProxyScheme scheme = _ProxyScheme.http;
    if (p.startsWith('socks5://')) {
      scheme = _ProxyScheme.socks5;
      p = p.substring(9);
    } else if (p.startsWith('socks4://')) {
      scheme = _ProxyScheme.socks4;
      p = p.substring(9);
    } else {
      p = p.replaceFirst(RegExp(r'^https?://'), '');
    }

    if (p.isEmpty) return null;

    String? user, pass;
    String hostPort;

    if (p.contains('@')) {
      final at = p.lastIndexOf('@');
      hostPort = p.substring(at + 1);
      final creds = p.substring(0, at).split(':');
      if (creds.length >= 2) {
        user = creds[0];
        pass = creds.sublist(1).join(':');
      }
    } else {
      final parts = p.split(':');
      if (parts.length == 4) {
        hostPort = '${parts[0]}:${parts[1]}';
        user = parts[2];
        pass = parts[3];
      } else {
        hostPort = p;
      }
    }

    final hp = hostPort.split(':');
    if (hp.length < 2) return null;
    final port = int.tryParse(hp.last);
    if (port == null || port <= 0 || port > 65535) return null;
    final host = hp.sublist(0, hp.length - 1).join(':');
    if (host.isEmpty) return null;

    return _ParsedProxy(scheme: scheme, host: host, port: port, user: user, pass: pass);
  }
}

class _ParsedProxy {
  final _ProxyScheme scheme;
  final String host;
  final int port;
  final String? user;
  final String? pass;
  const _ParsedProxy({required this.scheme, required this.host, required this.port, this.user, this.pass});
}
