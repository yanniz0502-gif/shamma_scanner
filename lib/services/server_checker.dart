import 'package:http/http.dart' as http;

class ServerChecker {
  static Future<Map<String, dynamic>> checkServer(String url) async {
    final startTime = DateTime.now();
    try {
      // On essaie de joindre le serveur (HEAD ou GET simple)
      final response = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 8));
      
      final duration = DateTime.now().difference(startTime).inMilliseconds;
      
      return {
        'success': true,
        'statusCode': response.statusCode,
        'timeMs': duration,
        'message': _getStatusMessage(response.statusCode),
        'finalUrl': response.request?.url.toString() ?? url,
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