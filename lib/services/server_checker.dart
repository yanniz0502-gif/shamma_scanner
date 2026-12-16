import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';

class ServerChecker {
  static Future<Map<String, dynamic>> checkServer(String url) async {
    final startTime = DateTime.now();
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
      validateStatus: (_) => true,
      followRedirects: true,
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      },
    ));
    // Bypass SSL : portails IPTV utilisent souvent des certificats auto-signés
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient()..badCertificateCallback = (_, __, ___) => true,
    );
    try {
      final response = await dio.get(url);
      final duration = DateTime.now().difference(startTime).inMilliseconds;
      return {
        'success': true,
        'statusCode': response.statusCode ?? 0,
        'timeMs': duration,
        'message': _getStatusMessage(response.statusCode ?? 0),
        'finalUrl': response.realUri.toString(),
      };
    } catch (e) {
      final duration = DateTime.now().difference(startTime).inMilliseconds;
      return {
        'success': false,
        'statusCode': 0,
        'timeMs': duration,
        'message': 'Connexion impossible (Timeout ou URL invalide)',
        'error': e.toString(),
        'finalUrl': url,
      };
    }
  }

  static String _getStatusMessage(int code) {
    if (code == 200) return '✅ Serveur actif (OK)';
    if (code == 401) return '⚠️ Serveur actif (Authentification requise)';
    if (code == 403) return '🚫 Serveur actif (Accès refusé)';
    if (code >= 500) return '💥 Erreur serveur ($code)';
    return '❔ Statut inconnu ($code)';
  }
}
