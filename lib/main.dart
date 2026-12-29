import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'screens/home_menu_screen.dart';
import 'screens/splash_screen.dart';
import 'services/ai_manager.dart';
import 'services/telegram_notifier.dart';
import 'services/proxy_manager.dart';
import 'services/theme_provider.dart';
import 'services/scanner_service.dart';
import 'services/notification_service.dart';
import 'services/expiry_notifier.dart';

/// Clé SharedPreferences pour la langue persistée. Lue au démarrage et
/// réécrite depuis le sélecteur de langue du menu d'accueil.
const String kShammaLangKey = 'shamma_lang';

void main() async {
  // media_kit (libmpv/FFmpeg) : moteur type VLC pour lire le MPEG-TS live
  // des portails MAG dans le mini lecteur, la ou ExoPlayer calait.
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  // Langue persistée : v6.9.16 — on démarre directement sur le menu d'accueil
  // avec la langue mémorisée ; le sélecteur de drapeaux est dans l'AppBar
  // du menu. L'écran LanguageScreen n'est plus dans le flow de démarrage.
  final prefs = await SharedPreferences.getInstance();
  final lang = prefs.getString(kShammaLangKey) ?? 'fr';
  runApp(ShammaApp(initialLanguage: lang));
}

class ShammaApp extends StatefulWidget {
  final String initialLanguage;
  const ShammaApp({super.key, this.initialLanguage = 'fr'});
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
    // v6.9.79 — rappels d'expiration des hits (J-7 / J-1). Non bloquant,
    // 1 notif groupée par seuil et par jour (déduplication interne).
    () async {
      try {
        await NotificationService.init();
        await ExpiryNotifier.checkAndNotify(language: widget.initialLanguage);
      } catch (_) {}
    }();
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
            next: HomeMenuScreen(
              language: widget.initialLanguage,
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