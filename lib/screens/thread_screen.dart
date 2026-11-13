import 'package:flutter/material.dart';
import 'dashboard_screen.dart';
import '../services/translations.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';

class ThreadScreen extends StatefulWidget {
  final String server;
  final String serverType;
  final List<String> combos;
  final ProxyManager proxyManager;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final bool useProxies;
  final String scannerName; // <-- NOUVEAU

  const ThreadScreen({
    super.key, 
    required this.server, 
    required this.serverType, 
    required this.combos, 
    required this.proxyManager, 
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.useProxies,
    required this.scannerName,
  });
  
  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  int _threads = 10;
  late bool _telegramEnabled;
  final _tgTokenCtrl = TextEditingController();
  final _tgChatCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _telegramEnabled = widget.telegram.enabled;
  }

  @override
  void dispose() {
    _tgTokenCtrl.dispose();
    _tgChatCtrl.dispose();
    super.dispose();
  }

  Future<void> _showTelegramDialog() async {
    String t(String key) => Translations.t(widget.language, key);
    await showDialog(
      context: context,
      builder: (dialogContext) {
        bool localEnabled = _telegramEnabled;
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return AlertDialog(
              title: Text(t('telegram_optional')),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(t('telegram_optional')),
                    value: localEnabled,
                    onChanged: (v) => setDialogState(() => localEnabled = v),
                  ),
                  if (localEnabled) ...[
                    TextField(
                      controller: _tgTokenCtrl,
                      decoration: InputDecoration(labelText: t('bot_token'), border: const OutlineInputBorder()),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _tgChatCtrl,
                      decoration: InputDecoration(labelText: t('chat_id'), border: const OutlineInputBorder()),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(t('skip')),
                ),
                ElevatedButton(
                  onPressed: () async {
                    if (!localEnabled) {
                      widget.telegram.enabled = false;
                      if (mounted) setState(() => _telegramEnabled = false);
                      Navigator.pop(dialogContext);
                      return;
                    }
                    final ok = await widget.telegram.configure(_tgTokenCtrl.text, _tgChatCtrl.text);
                    if (mounted) setState(() => _telegramEnabled = ok);
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(ok ? t('telegram_configured') : t('telegram_failed'))),
                      );
                    }
                  },
                  child: Text(t('next')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    String t(String key) => Translations.t(widget.language, key);
    return Scaffold(
      appBar: AppBar(title: Text(t('thread_title'))),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t('thread_count'), style: const TextStyle(fontSize: 18)),
            const SizedBox(height: 10),
            Text('$_threads ${t('threads')}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Colors.cyan)),
            Slider(
              value: _threads.toDouble(),
              min: 1, max: 50, divisions: 49,
              onChanged: (v) => setState(() => _threads = v.round()),
            ),
            
            const SizedBox(height: 20),
            Text(
              widget.useProxies ? '🌐 Mode : Avec Proxies' : '📡 Mode : Sans Proxy (Direct)',
              style: TextStyle(color: widget.useProxies ? Colors.blue : Colors.green, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),
            InkWell(
              onTap: _showTelegramDialog,
              child: Row(
                children: [
                  Text(
                    _telegramEnabled ? '📨 Mode : Telegram Activé' : '🔕 Mode : Telegram Désactivé',
                    style: TextStyle(color: _telegramEnabled ? Colors.cyan : Colors.grey, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.edit, size: 16, color: _telegramEnabled ? Colors.cyan : Colors.grey),
                ],
              ),
            ),

            const Spacer(),
            ElevatedButton(
              onPressed: () {
                Navigator.push(context, MaterialPageRoute(
                  builder: (_) => DashboardScreen(
                    server: widget.server, 
                    serverType: widget.serverType, 
                    combos: widget.combos, 
                    proxyManager: widget.proxyManager, 
                    threads: _threads, 
                    language: widget.language,
                    aiManager: widget.aiManager,
                    telegram: widget.telegram,
                    useProxies: widget.useProxies,
                    scannerName: widget.scannerName, // <-- PROPAGATION
                  )
                ));
              },
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.all(16)),
              child: Text(t('start_scan')),
            ),
          ],
        ),
      ),
    );
  }
}