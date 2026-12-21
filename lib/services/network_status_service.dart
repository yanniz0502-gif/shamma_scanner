// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';

/// État de la connexion réseau de l'appareil (IP publique, pays, ISP).
/// Permet d'afficher un voyant "VPN ON/OFF" + conseiller l'utilisateur
/// quand son IP risque d'être bloquée par les portails scannés.
class NetworkStatus {
  final String ip;
  final String country;        // "France"
  final String countryCode;    // "FR"
  final String city;
  final String isp;            // "Luxembourg Online", "NordVPN", etc.
  final String asn;
  final bool isVpn;            // ISP est un provider VPN connu
  final bool isProxy;          // ip-api.com dit "proxy: true"
  final bool isHosting;        // ip-api.com dit "hosting: true" (datacenter)
  final DateTime fetchedAt;

  const NetworkStatus({
    required this.ip,
    required this.country,
    required this.countryCode,
    required this.city,
    required this.isp,
    required this.asn,
    required this.isVpn,
    required this.isProxy,
    required this.isHosting,
    required this.fetchedAt,
  });

  /// true si l'IP est probablement derrière un VPN/proxy/datacenter
  bool get isProtected => isVpn || isProxy || isHosting;

  /// Drapeau emoji du pays (à partir du code ISO)
  String get flag {
    if (countryCode.length != 2) return '🌍';
    final cc = countryCode.toUpperCase();
    return String.fromCharCodes([
      0x1F1E6 + (cc.codeUnitAt(0) - 0x41),
      0x1F1E6 + (cc.codeUnitAt(1) - 0x41),
    ]);
  }

  /// Résumé compact pour badge UI : "🇫🇷 FR · ProtonVPN"
  String get badge => '$flag $countryCode · ${isp.length > 18 ? isp.substring(0, 18) : isp}';
}

class NetworkStatusService {
  static NetworkStatus? _cached;
  static DateTime? _lastFetch;
  static const Duration _ttl = Duration(minutes: 2);

  /// Liste de providers VPN courants (matching ISP case-insensitive)
  static final _vpnIsps = [
    'nordvpn', 'protonvpn', 'surfshark', 'expressvpn', 'cyberghost',
    'mullvad', 'pia', 'private internet', 'ivpn', 'tunnelbear',
    'windscribe', 'perfect privacy', 'airvpn', 'vpn.ac', 'hotspot shield',
    'hide.me', 'pure vpn', 'strongvpn', 'torguard', 'vyprvpn',
    'icloud private relay', 'cloudflare warp', 'warp',
    // Opérateurs couramment vu derrière VPN iOS/Android
    'm247', 'datacamp', 'leaseweb', 'ovh', 'hetzner', 'contabo',
    'digitalocean', 'linode', 'vultr', 'cloudflare',
  ];

  /// Récupère l'état réseau (cache 2min pour éviter le spam de l'API).
  /// Si [force] = true, force le refresh même si le cache est encore valide.
  static Future<NetworkStatus?> fetch({bool force = false}) async {
    if (!force && _cached != null && _lastFetch != null &&
        DateTime.now().difference(_lastFetch!) < _ttl) {
      return _cached;
    }
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
      ));
      // ip-api.com : gratuit, 45 req/min, retourne country/isp/proxy/hosting
      final r = await dio.get('http://ip-api.com/json/?fields=status,country,countryCode,city,isp,as,query,proxy,hosting');
      if (r.statusCode != 200) return null;
      final data = r.data is String ? jsonDecode(r.data as String) : r.data as Map;
      if ((data['status'] ?? '').toString() != 'success') return null;

      final isp = (data['isp'] ?? '').toString();
      final isVpnByIsp = _vpnIsps.any((v) => isp.toLowerCase().contains(v));

      _cached = NetworkStatus(
        ip: (data['query'] ?? '').toString(),
        country: (data['country'] ?? '').toString(),
        countryCode: (data['countryCode'] ?? '').toString(),
        city: (data['city'] ?? '').toString(),
        isp: isp,
        asn: (data['as'] ?? '').toString(),
        isVpn: isVpnByIsp,
        isProxy: data['proxy'] == true,
        isHosting: data['hosting'] == true,
        fetchedAt: DateTime.now(),
      );
      _lastFetch = DateTime.now();
      print('[NET] IP=${_cached!.ip} ${_cached!.countryCode} isp=$isp '
            'vpn=${_cached!.isVpn} proxy=${_cached!.isProxy} hosting=${_cached!.isHosting}');
      return _cached;
    } catch (e) {
      print('[NET] fetch error: $e');
      return null;
    }
  }

  static NetworkStatus? get cached => _cached;
  static void clearCache() { _cached = null; _lastFetch = null; }
}
