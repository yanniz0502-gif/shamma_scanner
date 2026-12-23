import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'screens/language_screen.dart';
import 'screens/splash_screen.dart';
import 'services/ai_manager.dart';
import 'services/telegram_notifier.dart';
import 'services/proxy_manager.dart';
import 'services/theme_provider.dart';
import 'services/scanner_service.dart';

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
  void initState() {
    super.initState();
    ThemeProvider.instance.load();
    // Recharge le meilleur UA mémorisé par serveur : sans cet appel, l'UA
    // détecté/validé était bien sauvé dans les préférences mais jamais relu
    // au redémarrage → l'utilisateur devait le re-sélectionner à la main.
    ScannerService.loadBestUaPrefs();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ThemeProvider.instance,
      builder: (context, _) {
        final tp = ThemeProvider.instance;
        return MaterialApp(
          title: 'Shamma MacScanner V5',
          debugShowCheckedModeBanner: false,
          theme: tp.themeData,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(tp.fontScale),
            ),
            child: child!,
          ),
          home: SplashScreen(
            next: LanguageScreen(
              aiManager: aiManager,
              telegram: telegram,
              proxyManager: proxyManager,
            ),
          ),
        );
      },
    );
  }
}