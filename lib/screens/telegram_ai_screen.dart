import 'package:flutter/material.dart';
import 'thread_screen.dart';
import '../services/translations.dart';
import '../services/telegram_notifier.dart';
import '../services/ai_manager.dart';
import '../services/proxy_manager.dart';

class TelegramAiScreen extends StatefulWidget {
  final String server;
  final String serverType;
  final List<String> combos;
  final List<String> proxies;
  final String language;
  final String scannerName;

  const TelegramAiScreen({
    super.key,
    required this.server,
    required this.serverType,
    required this.combos,
    required this.proxies,
    required this.language,
    required this.scannerName,
  });

  @override
  State<TelegramAiScreen> createState() => _TelegramAiScreenState();
}

class _TelegramAiScreenState extends State<TelegramAiScreen> {
  final _tgTokenCtrl = TextEditingController();
  final _tgChatCtrl = TextEditingController();
  final _deepseekCtrl = TextEditingController();
  bool _loading = false;

  Future<void> _continue() async {
    setState(() => _loading = true);
    final telegram = TelegramNotifier();
    final aiManager = AIManager();

    if (_tgTokenCtrl.text.trim().isNotEmpty && _tgChatCtrl.text.trim().isNotEmpty) {
      final ok = await telegram.configure(_tgTokenCtrl.text, _tgChatCtrl.text);
      if (mounted) {
        String t(String key) => Translations.t(widget.language, key);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ok ? t('telegram_configured') : t('telegram_failed'))),
        );
      }
    }
    await aiManager.init(_deepseekCtrl.text.trim().isEmpty ? null : _deepseekCtrl.text.trim());

    final proxyManager = ProxyManager();
    proxyManager.loadFromLines(widget.proxies);

    if (!mounted) return;
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => ThreadScreen(
        server: widget.server,
        serverType: widget.serverType,
        combos: widget.combos,
        proxyManager: proxyManager,
        useProxies: proxyManager.enabled,
        scannerName: widget.scannerName,
        language: widget.language,
        telegram: telegram,
        aiManager: aiManager,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    String t(String key) => Translations.t(widget.language, key);
    return Scaffold(
      backgroundColor: const Color(0xFF0A0A1A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0d0d1f),
        iconTheme: const IconThemeData(color: Colors.white70),
        title: Row(children: [
          const Icon(Icons.send_outlined, color: Colors.blueAccent, size: 20),
          const SizedBox(width: 8),
          Text(t('telegram_ai_title'),
              style: const TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold, fontSize: 16)),
        ]),
      ),
      body: LayoutBuilder(builder: (ctx, c) {
        final inner = Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t('telegram_optional'), style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            TextField(controller: _tgTokenCtrl, decoration: InputDecoration(labelText: t('bot_token'), border: const OutlineInputBorder())),
            const SizedBox(height: 8),
            TextField(controller: _tgChatCtrl, decoration: InputDecoration(labelText: t('chat_id'), border: const OutlineInputBorder())),
            const SizedBox(height: 24),
            Text(t('deepseek_optional'), style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            TextField(controller: _deepseekCtrl, decoration: InputDecoration(labelText: t('api_key'), border: const OutlineInputBorder())),
            const Spacer(),
            ElevatedButton(
              onPressed: _loading ? null : _continue,
              child: _loading
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(t('next')),
            ),
          ],
        ),
      );
      if (c.maxWidth < 600) return inner;
      return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 720, minHeight: c.maxHeight, maxHeight: c.maxHeight),
        child: inner));
    }),
    );
  }
}
