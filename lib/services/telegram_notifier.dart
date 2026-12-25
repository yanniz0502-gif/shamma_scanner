import 'dart:async';
import 'package:http/http.dart' as http;

class TelegramNotifier {
  String? _token;
  String? _chatId;
  bool enabled = false;

  /// Getters publics pour pré-remplir un dialog de configuration (menu d'accueil).
  String get token => _token ?? '';
  String get chatId => _chatId ?? '';

  // ── Paramètres configurables ─────────────────────────────────────────────
  /// Template du message — variables : {{type}}, {{user}}, {{pass}}, {{mac}},
  /// {{live}}, {{vod}}, {{series}}, {{exp}}, {{host}}
  String messageTemplate =
      '🎯 <b>HIT DÉTECTÉ!</b>\n\n'
      '📡 Type: <b>{{type}}</b>\n'
      '👤 User: <code>{{user}}</code>\n'
      '🔑 Pass: <code>{{pass}}</code>\n'
      '📺 Live: {{live}} | 🎬 VOD: {{vod}} | 📼 Séries: {{series}}\n'
      '📅 Expire: <b>{{exp}}</b>\n'
      '🌐 Server: {{host}}';

  /// Envoyer seulement si l'abonnement a au moins N chaînes live (0 = tout)
  int minLiveChannels = 0;

  /// Regrouper les envois par intervalle (secondes). 0 = envoi immédiat
  int batchIntervalSeconds = 0;

  // ── Batch interne ─────────────────────────────────────────────────────────
  final List<String> _batchBuffer = [];
  Timer? _batchTimer;

  /// Dernier message d'erreur lisible (null si tout va bien).
  String? lastError;

  Future<bool> configure(String token, String chatId) async {
    _token = token.trim();
    _chatId = chatId.trim();
    lastError = null;

    if (_token!.isEmpty || _chatId!.isEmpty) {
      lastError = 'Token ou Chat ID vide.';
      enabled = false;
      return false;
    }

    final ok = await _send('🎉 Shamma Scanner - Notifications activées!');
    enabled = ok;
    return ok;
  }

  /// Test manuel : renvoie le message d'erreur, ou null si succès.
  Future<String?> test() async {
    final ok = await _send('✅ Test Telegram - Shamma Scanner');
    return ok ? null : lastError;
  }

  Future<bool> _send(String text) async {
    if (_token == null || _chatId == null || _token!.isEmpty || _chatId!.isEmpty) {
      lastError = 'Non configuré (token/chat id manquant).';
      return false;
    }
    try {
      final url = Uri.parse('https://api.telegram.org/bot$_token/sendMessage');
      final response = await http.post(url, body: {
        'chat_id': _chatId,
        'text': text.length > 4096 ? '${text.substring(0, 4090)}...' : text,
        'parse_mode': 'HTML',
      }).timeout(const Duration(seconds: 25));

      if (response.statusCode == 200) {
        lastError = null;
        return true;
      }
      lastError = 'HTTP ${response.statusCode} : ${response.body}';
      return false;
    } catch (e) {
      lastError = 'Erreur réseau : $e';
      return false;
    }
  }

  Future<void> notifyHit(Map<String, dynamic> hit) async {
    if (!enabled) return;

    // ── Filtre min chaînes live ──────────────────────────────────────────
    if (minLiveChannels > 0) {
      final live = int.tryParse(hit['live']?.toString() ?? '0') ?? 0;
      if (live < minLiveChannels) return;
    }

    final msg = _buildMessage(hit);

    // ── Envoi immédiat ou par lots ──────────────────────────────────────
    if (batchIntervalSeconds > 0) {
      _batchBuffer.add(msg);
      _batchTimer ??= Timer.periodic(
        Duration(seconds: batchIntervalSeconds),
        (_) => _flushBatch(),
      );
    } else {
      await _send(msg);
    }
  }

  Future<void> _flushBatch() async {
    if (_batchBuffer.isEmpty) return;
    final msgs = List<String>.from(_batchBuffer);
    _batchBuffer.clear();
    if (msgs.length == 1) {
      await _send(msgs.first);
    } else {
      final header = '📦 <b>Lot de ${msgs.length} hits</b>\n\n';
      final body = msgs.join('\n───────────────\n');
      await _send('$header$body');
    }
  }

  String _buildMessage(Map<String, dynamic> hit) {
    final isMag = hit['type'] == 'mag';
    return messageTemplate
        .replaceAll('{{type}}', (hit['type'] ?? 'xtream').toString().toUpperCase())
        .replaceAll('{{user}}', isMag ? (hit['mac'] ?? '') : (hit['user'] ?? ''))
        .replaceAll('{{pass}}', isMag ? (hit['token'] ?? '') : (hit['pass'] ?? ''))
        .replaceAll('{{mac}}', hit['mac']?.toString() ?? '')
        .replaceAll('{{live}}', hit['live']?.toString() ?? '0')
        .replaceAll('{{vod}}', hit['vod']?.toString() ?? '0')
        .replaceAll('{{series}}', hit['series']?.toString() ?? '0')
        .replaceAll('{{exp}}', hit['exp']?.toString() ?? '?')
        .replaceAll('{{host}}', hit['host']?.toString() ?? '');
  }

  void dispose() {
    _batchTimer?.cancel();
    _batchTimer = null;
  }
}
