import 'package:flutter/material.dart';
import 'combo_screen.dart';
import '../services/translations.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';

class ServerTypeScreen extends StatefulWidget {
  final String server;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;
  final String scannerName; // <-- NOUVEAU

  const ServerTypeScreen({
    super.key, 
    required this.server, 
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    required this.scannerName,
  });
  
  @override
  State<ServerTypeScreen> createState() => _ServerTypeScreenState();
}

class _ServerTypeScreenState extends State<ServerTypeScreen> {
  String _serverType = 'universal';

  @override
  Widget build(BuildContext context) {
    String t(String key) => Translations.t(widget.language, key);
    return Scaffold(
      appBar: AppBar(title: Text(t('server_type'))),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${t('server')}: ${widget.server}', style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 20),
            RadioGroup<String>(
              groupValue: _serverType,
              onChanged: (v) => setState(() => _serverType = v!),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RadioListTile(
                    value: 'auto',
                    title: Text(t('auto_detect')),
                  ),
                  RadioListTile(
                    value: 'xtream',
                    title: const Text('Xtream Codes'),
                  ),
                  RadioListTile(
                    value: 'm3u',
                    title: const Text('M3U Direct'),
                  ),
                  RadioListTile(
                    value: 'mag',
                    title: const Text('MAG / Stalker'),
                  ),
                ],
              ),
            ),
            const Spacer(),
            ElevatedButton(
              onPressed: () {
                Navigator.push(context, MaterialPageRoute(
                  builder: (_) => ComboScreen(
                    server: widget.server, 
                    serverType: _serverType, 
                    language: widget.language,
                    aiManager: widget.aiManager,
                    telegram: widget.telegram,
                    proxyManager: widget.proxyManager,
                    scannerName: widget.scannerName, // <-- PROPAGATION
                  )
                ));
              },
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.all(16)),
              child: Text(t('next')),
            ),
          ],
        ),
      ),
    );
  }
}