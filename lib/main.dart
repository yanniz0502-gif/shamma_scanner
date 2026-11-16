import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'screens/language_screen.dart';
import 'screens/splash_screen.dart';
import 'services/ai_manager.dart';
import 'services/telegram_notifier.dart';
import 'services/proxy_manager.dart';

void main() {
  // media_kit (libmpv/FFmpeg) : moteur type VLC pour lire le MPEG-TS live
  // des portails MAG dans le mini lecteur, la ou ExoPlayer calait.
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const ShammaApp());
}

class ShammaApp extends StatefulWidget {
  const ShammaApp({super.key});
  @override
  State<ShammaApp> createState() => _ShammaAppState();
}

class _ShammaAppState extends State<ShammaApp> {
  final AIManager aiManager = AIManager();
  final TelegramNotifier telegram = TelegramNotifier();
  final ProxyManager proxyManager = ProxyManager();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Shamma MacScanner V5',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF00E5FF),
        scaffoldBackgroundColor: const Color(0xFF0F0F0F),
      ),
      home: SplashScreen(
        next: LanguageScreen(
          aiManager: aiManager,
          telegram: telegram,
          proxyManager: proxyManager,
        ),
      ),
    );
  }
}