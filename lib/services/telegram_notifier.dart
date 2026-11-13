import 'package:http/http.dart' as http;

class TelegramNotifier {
  String? _token;
  String? _chatId;
  bool enabled = false;

  Future<bool> configure(String token, String chatId) async {
    _token = token.trim();
    _chatId = chatId.trim();
    if (_token!.isEmpty || _chatId!.isEmpty) return false;
    
    final ok = await _send('🎉 Shamma MacScanner V5 AI - Notifications activées!');
    enabled = ok;
    return ok;
  }

  Future<bool> _send(String text) async {
    if (_token == null || _chatId == null) return false;
    try {
      final url = Uri.parse('https://api.telegram.org/bot$_token/sendMessage');
      final response = await http.post(url, body: {
        'chat_id': _chatId,
        'text': text,
        'parse_mode': 'HTML',
      });
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<void> notifyHit(Map<String, dynamic> hit) async {
    if (!enabled) return;
    String msg = '🎯 <b>HIT DÉTECTÉ!</b>\n\n';
    msg += '📡 Type: <b>${hit['type'].toUpperCase()}</b>\n';
    
    if (hit['type'] == 'mag') {
      msg += '🔢 MAC: <code>${hit['mac']}</code>\n';
    } else {
      msg += '👤 User: <code>${hit['user']}</code>\n';
      msg += '🔑 Pass: <code>${hit['pass']}</code>\n';
    }
    msg += '📅 Expire: <b>${hit['exp']}</b>\n';
    msg += '🌐 Server: ${hit['host']}';
    
    await _send(msg);
  }
}