import 'dart:convert';
import 'package:http/http.dart' as http;

class AIManager {
  String? _apiKey;
  bool isActive = false;
  int predictionsMade = 0;
  int correctPredictions = 0;

  Future<void> init(String? apiKey) async {
    _apiKey = apiKey;
    if (_apiKey != null && _apiKey!.isNotEmpty) {
      isActive = await _testConnection();
    }
  }

  Future<bool> _testConnection() async {
    try {
      final response = await http.post(
        Uri.parse('https://openrouter.ai/api/v1/chat/completions'),
        headers: {
          'Authorization': 'Bearer $_apiKey',
          'Content-Type': 'application/json',
          'HTTP-Referer': 'https://github.com/',
          'X-Title': 'Shamma Scanner V5',
        },
        body: jsonEncode({
          'model': 'deepseek/deepseek-chat',
          'messages': [{'role': 'user', 'content': 'ping'}],
          'max_tokens': 5,
        }),
      );
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // Demander un conseil de bypass à l'IA en cas d'erreur (403, 429...)
  Future<String?> getBypassAdvice(String server, String error) async {
    if (!isActive) return null;
    try {
      final response = await http.post(
        Uri.parse('https://openrouter.ai/api/v1/chat/completions'),
        headers: {
          'Authorization': 'Bearer $_apiKey',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'model': 'deepseek/deepseek-chat',
          'messages': [
            {
              'role': 'user',
              'content': 'Expert IPTV. Panel: $server. Erreur: $error. Donne UN conseil technique court (max 70 caractères) pour contourner cette erreur.'
            }
          ],
          'max_tokens': 100,
          'temperature': 0.3,
        }),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        String advice = data['choices'][0]['message']['content'].trim();
        if (advice.length > 80) advice = '${advice.substring(0, 77)}...';
        return advice;
      }
    } catch (_) {}
    return null;
  }

  double predictSuccess(String combo) {
    predictionsMade++;
    // Prédiction locale basique (DeepSeek pourrait analyser plus finement, mais ça évite de faire 60 000 requêtes API)
    if (combo.contains('admin') || combo.length > 20) return 0.8;
    return 0.2;
  }

  void recordResult(bool wasCorrect) {
    if (wasCorrect) correctPredictions++;
  }
}