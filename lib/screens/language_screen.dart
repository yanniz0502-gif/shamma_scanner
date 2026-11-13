import 'package:flutter/material.dart';
import 'source_screen.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';

class LanguageScreen extends StatelessWidget {
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;

  const LanguageScreen({
    super.key, 
    required this.aiManager, 
    required this.telegram,
    required this.proxyManager,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text('🌍 Language Selection', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 40),
            _buildLangButton(context, '🇪🇸 Español', 'es'),
            _buildLangButton(context, '🇬🇧 English', 'en'),
            _buildLangButton(context, '🇫🇷 Français', 'fr'),
            _buildLangButton(context, '🇩🇪 Deutsch', 'de'),
          ],
        ),
      ),
    );
  }

  Widget _buildLangButton(BuildContext context, String label, String code) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: ElevatedButton(
        style: ElevatedButton.styleFrom(minimumSize: const Size(250, 50)),
        onPressed: () {
          Navigator.push(context, MaterialPageRoute(
            builder: (_) => SourceScreen(
              language: code,
              aiManager: aiManager,
              telegram: telegram,
              proxyManager: proxyManager,
            )
          ));
        },
        child: Text(label, style: const TextStyle(fontSize: 18)),
      ),
    );
  }
}