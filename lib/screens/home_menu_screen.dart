// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../main.dart' show kShammaLangKey;
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/translations.dart';
import 'source_screen.dart';
import 'server_type_screen.dart';
import 'multi_scan_setup_screen.dart';
import 'precheck_screen.dart';
import 'mac_generator_screen.dart';
import 'extractor_screen.dart';
import 'url_checker_screen.dart';
import 'monkey_host_screen.dart';
import 'proxy_screen.dart';
import 'library_screen.dart';
import 'settings_screen.dart';
import 'urlscan_screen.dart';
import '../services/account_library_service.dart';

/// Menu d'accueil façon scannerv5 : 12 tuiles cliquables qui exposent tous
/// les outils déjà présents dans Shamma. Affiché juste après l'écran des
/// langues pour que l'utilisateur voie d'un coup d'œil tout ce que l'app sait
/// faire, au lieu de devoir naviguer en cascade.
class HomeMenuScreen extends StatelessWidget {
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;

  const HomeMenuScreen({
    super.key,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
  });

  String t(String k) => Translations.t(language, k);

  /// Ouvre SourceScreen en pré-sélectionnant le type de serveur selon la
  /// tuile cliquée : « Scanner MAC » (stalker) ou « Scan login:pass » (xtream).
  /// Sans type, l'écran laisse l'utilisateur choisir comme avant.
  void _openSource(BuildContext ctx, {String? initialType}) {
    Navigator.push(ctx, MaterialPageRoute(builder: (_) => SourceScreen(
      language: language, aiManager: aiManager,
      telegram: telegram, proxyManager: proxyManager,
      initialType: initialType,
    )));
  }

  void _open(BuildContext ctx, Widget Function() build) {
    Navigator.push(ctx, MaterialPageRoute(builder: (_) => build()));
  }

  /// Lance Panelhost sur une URL donnée. Quand l'utilisateur appuie sur
  /// « Lancer scan » dans Panelhost, on enchaîne DIRECTEMENT sur le vrai flux
  /// Shamma (ServerTypeScreen → combo → threads → dashboard), avec l'URL
  /// et le type (MAG/Xtream) déjà pré-remplis — comme le fait URL Scan pour
  /// que l'utilisateur n'ait pas à retaper l'URL.
  void _launchPanelhost(BuildContext ctx, String url) {
    _open(ctx, () => MonkeyHostScreen(
      serverUrl: url, language: language,
      onUseScan: (u, type) {
        // MonkeyHostScreen pop déjà avant d'appeler onUseScan ; on push le
        // flux de scan complet avec l'URL + le type détecté.
        final preType = (type == 'auto' || type.isEmpty) ? null : type;
        Navigator.push(ctx, MaterialPageRoute(builder: (_) => ServerTypeScreen(
          server: u, language: language,
          aiManager: aiManager, telegram: telegram, proxyManager: proxyManager,
          scannerName: 'Panelhost',
          initialType: preType,
        )));
      },
    ));
  }

  /// Change la langue du menu : persiste dans SharedPreferences, puis
  /// re-pousse ce même menu avec la nouvelle langue (pushReplacement) pour
  /// que tous les textes se mettent à jour instantanément sans redémarrer.
  Future<void> _changeLanguage(BuildContext ctx, String code) async {
    if (code == language) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kShammaLangKey, code);
    if (!ctx.mounted) return;
    Navigator.pushReplacement(ctx, MaterialPageRoute(builder: (_) =>
      HomeMenuScreen(
        language: code,
        aiManager: aiManager, telegram: telegram, proxyManager: proxyManager,
      ),
    ));
  }

  /// Choix préalable Panelhost : saisie manuelle OU sélection depuis URL Scan.
  /// Les deux chemins finissent par lancer MonkeyHostScreen sur l'URL retenue.
  Future<void> _openPanelhostChoice(BuildContext ctx) async {
    final choice = await showDialog<String>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        backgroundColor: const Color(0xFF0d0d1f),
        title: const Row(children: [
          Icon(Icons.travel_explore, color: Color(0xFFFFB86B), size: 20),
          SizedBox(width: 8),
          Text('Panelhost', style: TextStyle(color: Colors.white, fontSize: 16)),
        ]),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t('panelhost_source'),
                style: const TextStyle(color: Colors.white70, fontSize: 13)),
            const SizedBox(height: 14),
            _ChoiceRow(
              icon: Icons.edit, color: const Color(0xFFFFB86B),
              label: t('panelhost_manual'),
              hint: t('panelhost_manual_hint'),
              onTap: () => Navigator.pop(dctx, 'manual'),
            ),
            const SizedBox(height: 8),
            _ChoiceRow(
              icon: Icons.travel_explore, color: const Color(0xFF00E5FF),
              label: t('panelhost_urlscan'),
              hint: t('panelhost_urlscan_hint'),
              onTap: () => Navigator.pop(dctx, 'urlscan'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: Text(t('cancel'), style: const TextStyle(color: Colors.white54)),
          ),
        ],
      ),
    );
    if (!ctx.mounted) return;
    if (choice == 'manual') {
      await _openPanelhostManual(ctx);
    } else if (choice == 'urlscan') {
      _open(ctx, () => UrlScanScreen(
        language: language, aiManager: aiManager,
        telegram: telegram, proxyManager: proxyManager,
        onPick: (url) {
          // Le picker pop UrlScanScreen pour nous, puis on lance Panelhost.
          // Le timing : on laisse pop finir avant de push.
          Future.microtask(() {
            if (ctx.mounted) _launchPanelhost(ctx, url);
          });
        },
      ));
    }
  }

  /// Saisie manuelle d'URL (ex-dialog d'avant). Enchaîne vers Panelhost.
  Future<void> _openPanelhostManual(BuildContext ctx) async {
    final ctrl = TextEditingController();
    final url = await showDialog<String>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        backgroundColor: const Color(0xFF0d0d1f),
        title: const Row(children: [
          Icon(Icons.travel_explore, color: Color(0xFFFFB86B), size: 20),
          SizedBox(width: 8),
          Text('Panelhost', style: TextStyle(color: Colors.white, fontSize: 16)),
        ]),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t('panelhost_url_label'),
                style: const TextStyle(color: Colors.white70, fontSize: 13)),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl, autofocus: true,
              style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 13),
              decoration: InputDecoration(
                hintText: 'http://portail.com:8080/c/',
                hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.3), fontSize: 12),
                filled: true, fillColor: Colors.white.withValues(alpha: 0.05),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: const BorderSide(color: Color(0xFFFFB86B)),
                ),
              ),
              onSubmitted: (v) => Navigator.pop(dctx, v.trim()),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: Text(t('cancel'), style: const TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, ctrl.text.trim()),
            child: Text(t('analyze'), style: const TextStyle(color: Color(0xFFFFB86B), fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (url == null || url.isEmpty) return;
    if (!ctx.mounted) return;
    _launchPanelhost(ctx, url);
  }

  @override
  Widget build(BuildContext context) {
    final tiles = <_MenuTile>[
      _MenuTile(
        icon: Icons.radar, color: const Color(0xFF00E5FF), featured: true,
        title: t('menu_scanner_mac'), subtitle: t('menu_scanner_mac_sub'),
        onTap: () => _openSource(context, initialType: 'stalker'),
      ),
      _MenuTile(
        icon: Icons.vpn_key, color: const Color(0xFFB8A6FF),
        title: t('menu_scan_login'), subtitle: t('menu_scan_login_sub'),
        onTap: () => _openSource(context, initialType: 'xtream'),
      ),
      _MenuTile(
        icon: Icons.grid_view, color: const Color(0xFFFFB86B),
        title: t('menu_multi'), subtitle: t('menu_multi_sub'),
        onTap: () => _open(context, () => MultiScanSetupScreen(
          language: language, aiManager: aiManager, telegram: telegram,
          proxyManager: proxyManager, scannerName: 'Shamma',
        )),
      ),
      _MenuTile(
        icon: Icons.bolt, color: const Color(0xFF7DFFB2),
        title: t('menu_precheck'), subtitle: t('menu_precheck_sub'),
        onTap: () => _open(context, () => PrecheckScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.casino, color: const Color(0xFFFF9EC6),
        title: t('menu_macgen'), subtitle: t('menu_macgen_sub'),
        onTap: () => _open(context, () => MacGeneratorScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.filter_alt, color: const Color(0xFFB8A6FF),
        title: t('menu_extractor'), subtitle: t('menu_extractor_sub'),
        onTap: () => _open(context, () => ExtractorScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.verified_user, color: const Color(0xFF7DFFB2),
        title: t('menu_validate'), subtitle: t('menu_validate_sub'),
        onTap: () => _open(context, () => UrlCheckerScreen(
          language: language, aiManager: aiManager,
          telegram: telegram, proxyManager: proxyManager,
        )),
      ),
      _MenuTile(
        icon: Icons.travel_explore, color: const Color(0xFFFFB86B),
        title: 'Panelhost', subtitle: t('menu_panelhost_sub'),
        onTap: () => _openPanelhostChoice(context),
      ),
      _MenuTile(
        icon: Icons.dns, color: const Color(0xFF00E5FF),
        title: t('menu_proxy'), subtitle: t('menu_proxy_sub'),
        onTap: () => _open(context, () => ProxyScreen(
          server: '', serverType: 'mag', combos: const [],
          language: language, aiManager: aiManager,
          telegram: telegram, proxyManager: proxyManager,
          scannerName: 'Shamma',
          standalone: true,
        )),
      ),
      // Tuile unique Bibliothèque : ouvre LibraryScreen qui gère à la fois
      // les hits sauvegardés ET le lancement du lecteur EPG via PlayerScreen
      // (qui a besoin d'un hit en argument). L'ancienne tuile « Lecteur Live »
      // pointait vers le même écran — doublon retiré v6.9.18.
      _MenuTile(
        icon: Icons.favorite, color: const Color(0xFFFF9EC6),
        title: t('menu_library'), subtitle: t('menu_library_sub'),
        onTap: () => _open(context, () => LibraryScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.telegram, color: const Color(0xFF00E5FF),
        title: t('menu_telegram'), subtitle: t('menu_telegram_sub'),
        onTap: () => _openTelegramConfig(context),
      ),
      // Tuile Réglages (v6.9.20) — ajoutée pour arriver à 12 tuiles et avoir
      // des rangées complètes sur 2/3/4/6 colonnes. L'icône ⚙️ en AppBar reste
      // (accès rapide), les deux pointent au même SettingsScreen.
      _MenuTile(
        icon: Icons.settings, color: const Color(0xFFCCD6E0),
        title: t('menu_settings'), subtitle: t('menu_settings_sub'),
        onTap: () => _open(context, () => SettingsScreen(language: language)),
      ),
    ];

    // v6.9.29 — Le fond du menu principal suit le thème sélectionné : on lit
    // la couleur du Scaffold et de l'AppBar depuis le thème actif plutôt que
    // de les figer en dur (sinon changer le thème ne faisait rien visible ici).
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: theme.colorScheme.surface,
        iconTheme: const IconThemeData(color: Colors.white70),
        elevation: 0,
        title: Row(children: [
          // Monogramme PRL — signature de l'auteur, en lieu et place du radar
          // générique. Gradient cyan nuit → ambre cuivre, typographie mono.
          const _PrlLogo(),
          const SizedBox(width: 10),
          const Text('SHAMMA',
              style: TextStyle(color: Color(0xFF00E5FF), fontWeight: FontWeight.bold,
                  fontSize: 16, letterSpacing: 2, fontFamily: 'monospace')),
          const SizedBox(width: 4),
          Text('//SCANNER',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.45),
                  fontSize: 10, letterSpacing: 1.5, fontFamily: 'monospace',
                  fontWeight: FontWeight.w500)),
          const Spacer(),
          // Sélecteur de langue : drapeau du courant, popup des 4 choix,
          // persistance SharedPreferences puis pushReplacement du menu
          // avec la nouvelle langue — remplace l'ancien écran LanguageScreen.
          _LangFlagPicker(
            current: language,
            onPick: (code) => _changeLanguage(context, code),
          ),
          // Icône ⚙️ retirée de l'AppBar (v6.9.21) : les Réglages ont leur
          // propre tuile dans la grille — plus de doublon.
        ]),
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Color(0xFF050A14), Color(0xFF0A0F1E)],
          ),
        ),
        child: SafeArea(
          child: Column(children: [
            const SizedBox(height: 14),
            Text(t('menu_main'),
                style: const TextStyle(color: Color(0xFF00E5FF),
                    fontSize: 10, letterSpacing: 3, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(t('menu_question'),
                style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w500)),
            const SizedBox(height: 10),
            // Bandeau signature PRL : stats en direct (hits sauvegardés,
            // favoris serveurs, proxys en pool) pour que l'utilisateur voie
            // ses chiffres de chasse dès l'ouverture de l'app.
            _PrlStatsBar(
              language: language, aiManager: aiManager,
              telegram: telegram, proxyManager: proxyManager,
            ),
            const SizedBox(height: 14),
            Expanded(
              child: LayoutBuilder(builder: (ctx, c) {
                // Grille responsive — breakpoints séparés par plateforme.
                // v6.9.22 : sur Android/iOS on détecte tablette vs téléphone
                // via shortestSide ≥ 600 (critère Flutter standard), au lieu
                // de deviner selon la largeur courante qui dépend de
                // l'orientation. Sur une tablette on garantit au minimum
                // 3 colonnes même en portrait — avant, une tablette tenue
                // debout tombait sous 720 px et retombait à 2 cols comme un
                // téléphone.
                final w = c.maxWidth;
                final shortSide = MediaQuery.sizeOf(ctx).shortestSide;
                final platform = Theme.of(ctx).platform;
                final bool isTouch = platform == TargetPlatform.android
                                  || platform == TargetPlatform.iOS;
                final bool isTablet = isTouch && shortSide >= 600;
                final int cols;
                final double ratio;
                if (isTablet) {
                  if (w >= 1100)       { cols = 5; ratio = 1.15; }  // tablette XL paysage
                  else if (w >= 840)   { cols = 4; ratio = 1.20; }  // tablette 10" paysage
                  else                 { cols = 3; ratio = 1.20; }  // tablette portrait
                } else if (isTouch) {
                  // Téléphone (vrai) — shortestSide < 600.
                  if (w >= 600)        { cols = 3; ratio = 1.25; }  // téléphone paysage
                  else                 { cols = 2; ratio = 1.30; }  // téléphone portrait
                } else {
                  // Desktop (Windows, macOS, Linux) — inchangé.
                  if (w >= 1100)       { cols = 6; ratio = 1.15; }
                  else if (w >= 850)   { cols = 5; ratio = 1.20; }
                  else if (w >= 650)   { cols = 4; ratio = 1.25; }
                  else if (w >= 480)   { cols = 3; ratio = 1.30; }
                  else                 { cols = 2; ratio = 1.35; }
                }
                // v6.9.37 — Design COCKPIT HERO (signature PRL).
                // La 1ère tuile (Scanner MAC) devient HERO : grande, à gauche,
                // avec stats live hits/favoris. Les 2 suivantes (Scan login,
                // Multi) deviennent mini et s'empilent verticalement à droite.
                // Le reste des tuiles descend en grille normale en dessous.
                // Sur phone portrait (cols=2), on ne fait pas de cockpit car
                // la hero serait trop grande ; on garde la grille classique.
                if (cols >= 3 && tiles.length >= 3) {
                  final hero = tiles[0];
                  final mini1 = tiles[1];
                  final mini2 = tiles[2];
                  final rest = tiles.sublist(3);
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    children: [
                      // Cockpit : hero 2 rangs + 2 mini empilés
                      IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Expanded(flex: 16, child: _HeroCockpitTile(tile: hero)),
                        const SizedBox(width: 8),
                        Expanded(flex: 10, child: Column(children: [
                          Expanded(child: mini1),
                          const SizedBox(height: 8),
                          Expanded(child: mini2),
                        ])),
                      ])),
                      const SizedBox(height: 8),
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: rest.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          mainAxisSpacing: 8, crossAxisSpacing: 8,
                          childAspectRatio: ratio,
                        ),
                        itemBuilder: (_, i) => rest[i],
                      ),
                    ],
                  );
                }
                return GridView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  itemCount: tiles.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 8, crossAxisSpacing: 8,
                    childAspectRatio: ratio,
                  ),
                  itemBuilder: (_, i) => tiles[i],
                );
              }),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.06))),
              ),
              // Footer signé « by PRL » — identité de l'auteur, en italique
              // ambre cuivre sur la droite de la version.
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('v6.9.60',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.35), fontSize: 10, fontFamily: 'monospace')),
                  Text(' · ',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.15), fontSize: 10)),
                  const Text('by ',
                      style: TextStyle(color: Color(0xFFCD7F32), fontSize: 10, fontStyle: FontStyle.italic)),
                  const Text('PRL',
                      style: TextStyle(color: Color(0xFFCD7F32), fontSize: 10,
                          fontWeight: FontWeight.bold, letterSpacing: 2, fontFamily: 'monospace')),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Dialog de configuration Telegram (token + chat_id) accessible depuis la
/// tuile « Telegram / IA » du menu d'accueil. Réutilise les mêmes clés
/// (telegram_optional / bot_token / chat_id / test_telegram / telegram_hint /
/// telegram_configured / telegram_failed) que le bouton Telegram du Dashboard.
extension _HomeMenuTelegram on HomeMenuScreen {
  Future<void> _openTelegramConfig(BuildContext ctx) async {
    final tokenCtrl = TextEditingController(text: telegram.token);
    final chatCtrl = TextEditingController(text: telegram.chatId);
    bool enabled = telegram.enabled;
    await showDialog(
      context: ctx,
      builder: (dctx) => StatefulBuilder(builder: (dctx, setLocal) => AlertDialog(
        backgroundColor: const Color(0xFF0d0d1f),
        title: Row(children: [
          const Icon(Icons.telegram, color: Color(0xFF00E5FF), size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(Translations.t(language, 'telegram_optional'),
              style: const TextStyle(color: Colors.white, fontSize: 16))),
        ]),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(Translations.t(language, 'telegram_optional'),
                    style: const TextStyle(color: Colors.white, fontSize: 13)),
                value: enabled,
                activeThumbColor: const Color(0xFF00E5FF),
                onChanged: (v) => setLocal(() => enabled = v),
              ),
              if (enabled) ...[
                TextField(
                  controller: tokenCtrl,
                  style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 12),
                  decoration: InputDecoration(
                    labelText: Translations.t(language, 'bot_token'),
                    labelStyle: const TextStyle(color: Colors.white60),
                    border: const OutlineInputBorder(),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: chatCtrl,
                  style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 12),
                  decoration: InputDecoration(
                    labelText: Translations.t(language, 'chat_id'),
                    labelStyle: const TextStyle(color: Colors.white60),
                    border: const OutlineInputBorder(),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(Translations.t(language, 'telegram_hint'),
                    style: const TextStyle(fontSize: 11, color: Colors.orange)),
                TextButton.icon(
                  icon: const Icon(Icons.send, size: 16, color: Color(0xFF00E5FF)),
                  label: Text(Translations.t(language, 'test_telegram'),
                      style: const TextStyle(color: Color(0xFF00E5FF))),
                  onPressed: () async {
                    await telegram.configure(tokenCtrl.text, chatCtrl.text);
                    final err = await telegram.test();
                    if (dctx.mounted) {
                      ScaffoldMessenger.of(dctx).showSnackBar(SnackBar(
                        backgroundColor: err == null ? Colors.green[800] : Colors.red[900],
                        duration: const Duration(seconds: 6),
                        content: Text(err ?? Translations.t(language, 'telegram_configured')),
                      ));
                    }
                  },
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: Text(Translations.t(language, 'skip'),
                style: const TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF00E5FF)),
            onPressed: () async {
              if (!enabled) {
                telegram.enabled = false;
                if (dctx.mounted) Navigator.pop(dctx);
                return;
              }
              final ok = await telegram.configure(tokenCtrl.text, chatCtrl.text);
              if (dctx.mounted) {
                Navigator.pop(dctx);
                ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                  backgroundColor: ok ? Colors.green[800] : Colors.red[900],
                  duration: const Duration(seconds: 6),
                  content: Text(ok
                      ? Translations.t(language, 'telegram_configured')
                      : (telegram.lastError ?? Translations.t(language, 'telegram_failed'))),
                ));
              }
            },
            child: Text(Translations.t(language, 'next'),
                style: const TextStyle(color: Color(0xFF003338), fontWeight: FontWeight.bold)),
          ),
        ],
      )),
    );
  }
}

/// Monogramme PRL — signature visuelle de l'auteur. Carré arrondi avec
/// gradient cyan nuit → ambre cuivre et les lettres « PRL » en mono-serif
/// serrées. Remplace l'icône radar générique partout où elle apparaissait.
class _PrlLogo extends StatelessWidget {
  const _PrlLogo();
  double get size => 30;
  @override
  Widget build(BuildContext context) {
    return Container(
      width: size, height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.22),
        gradient: const LinearGradient(
          begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [Color(0xFF0a1628), Color(0xFF00d4ff), Color(0xFFCD7F32)],
          stops: [0.0, 0.55, 1.0],
        ),
        boxShadow: const [BoxShadow(color: Color(0x6600E5FF), blurRadius: 10, spreadRadius: -2)],
      ),
      alignment: Alignment.center,
      child: Text('PRL',
          style: TextStyle(
            color: Colors.white,
            fontSize: size * 0.32,
            fontWeight: FontWeight.w900,
            fontFamily: 'monospace',
            letterSpacing: -0.5,
            height: 1,
            shadows: const [Shadow(color: Colors.black54, blurRadius: 2)],
          )),
    );
  }
}

/// Bandeau statistiques signé PRL, affiché juste sous le sous-titre du menu.
/// Trois stats live : hits sauvegardés (AccountLibraryService), favoris
/// serveurs (SharedPreferences shamma_favorites_v2), proxys dans le pool.
/// Se recharge à chaque ouverture du menu.
class _PrlStatsBar extends StatefulWidget {
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;
  const _PrlStatsBar({
    required this.language, required this.aiManager,
    required this.telegram, required this.proxyManager,
  });
  @override
  State<_PrlStatsBar> createState() => _PrlStatsBarState();
}

class _PrlStatsBarState extends State<_PrlStatsBar> {
  String t(String k) => Translations.t(widget.language, k);
  int _hits = 0;
  int _favs = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }
  Future<void> _load() async {
    try {
      final hits = (await AccountLibraryService.list()).length;
      final prefs = await SharedPreferences.getInstance();
      final favRaw = prefs.getString('shamma_favorites_v2') ?? '[]';
      int favCount = 0;
      try {
        final decoded = jsonDecode(favRaw);
        if (decoded is List) favCount = decoded.length;
      } catch (_) {}
      if (mounted) setState(() { _hits = hits; _favs = favCount; });
    } catch (_) {}
  }

  // ── Actions des rondelles (v6.9.30) ────────────────────────────────────────
  // Clic court : raccourci vers l'écran concerné (et on recharge au retour pour
  // que les compteurs reflètent d'éventuelles suppressions). Clic long : propose
  // de vider la source avec confirmation.

  Future<void> _goTo(Widget Function() build) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => build()));
    if (mounted) _load();
  }

  Future<bool> _confirm(String title, String body, String danger) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: const Color(0xFF0d0d1f),
        title: Text(title, style: const TextStyle(color: Colors.white, fontSize: 15)),
        content: Text(body, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false),
              child: Text(t('cancel'), style: const TextStyle(color: Colors.white54))),
          TextButton(onPressed: () => Navigator.pop(dctx, true),
              child: Text(danger, style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold))),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _clearHits() async {
    if (!await _confirm('Vider la bibliothèque',
        'Supprimer les $_hits comptes IPTV sauvegardés ? Les proxys et favoris ne sont pas touchés.',
        'Tout vider')) return;
    await AccountLibraryService.clearAll();
    if (mounted) {
      _load();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('✓ Bibliothèque vidée'), duration: Duration(seconds: 2)));
    }
  }

  Future<void> _clearFavs() async {
    if (!await _confirm('Vider les favoris',
        'Supprimer les $_favs serveurs favoris ? Les comptes de la bibliothèque ne sont pas touchés.',
        'Tout vider')) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('shamma_favorites_v2');
    if (mounted) {
      _load();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('✓ Favoris vidés'), duration: Duration(seconds: 2)));
    }
  }

  Future<void> _clearProxies() async {
    final n = widget.proxyManager.total;
    if (n == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('hm_pool_empty')), duration: const Duration(seconds: 2)));
      return;
    }
    if (!await _confirm('Vider le pool de proxys',
        'Retirer les $n proxys de la session courante ? (Ils seront à recharger via Gestion proxys.)',
        'Tout vider')) return;
    widget.proxyManager.clear();
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('✓ Pool de proxys vidé'), duration: Duration(seconds: 2)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFF00E5FF).withValues(alpha: 0.06),
            const Color(0xFFCD7F32).withValues(alpha: 0.06),
          ],
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(children: [
        _StatChip(
          icon: Icons.gps_fixed, label: '$_hits', hint: 'hits',
          color: const Color(0xFF7DFFB2),
          onTap: () => _goTo(() => LibraryScreen(language: widget.language)),
          onLongPress: _clearHits,
          tooltip: 'Bibliothèque — clic : ouvrir · appui long : vider',
        ),
        const SizedBox(width: 10),
        _StatChip(
          icon: Icons.star, label: '$_favs', hint: 'favoris',
          color: const Color(0xFFFFB86B),
          onTap: () => _goTo(() => SourceScreen(
            language: widget.language, aiManager: widget.aiManager,
            telegram: widget.telegram, proxyManager: widget.proxyManager,
          )),
          onLongPress: _clearFavs,
          tooltip: 'Serveurs favoris — clic : ouvrir · appui long : vider',
        ),
        const SizedBox(width: 10),
        _StatChip(
          icon: Icons.dns, label: '${widget.proxyManager.total}', hint: 'proxys',
          color: const Color(0xFFB8A6FF),
          onTap: () => _goTo(() => ProxyScreen(
            server: '', serverType: 'mag', combos: const [],
            language: widget.language, aiManager: widget.aiManager,
            telegram: widget.telegram, proxyManager: widget.proxyManager,
            scannerName: 'Shamma',
            standalone: true,
          )),
          onLongPress: _clearProxies,
          tooltip: 'Pool de proxys — clic : ouvrir · appui long : vider',
        ),
        const Spacer(),
        const Text('by ',
            style: TextStyle(color: Color(0xFFCD7F32), fontSize: 10, fontStyle: FontStyle.italic)),
        const Text('PRL',
            style: TextStyle(color: Color(0xFFCD7F32), fontSize: 11,
                fontWeight: FontWeight.bold, letterSpacing: 2, fontFamily: 'monospace')),
      ]),
    );
  }
}

/// Chip compact des stats (icône couleur + nombre + hint), cliquable et
/// « long-pressable » depuis v6.9.30 — raccourci et reset en un geste.
class _StatChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final String hint;
  final Color color;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? tooltip;
  const _StatChip({
    required this.icon, required this.label, required this.hint, required this.color,
    this.onTap, this.onLongPress, this.tooltip,
  });
  @override
  Widget build(BuildContext context) {
    final row = Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, color: color, size: 13),
      const SizedBox(width: 4),
      Text(label, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12, fontFamily: 'monospace')),
      const SizedBox(width: 3),
      Text(hint, style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 10)),
    ]);
    final inner = InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: row,
      ),
    );
    if (tooltip != null) {
      return Tooltip(message: tooltip!, child: inner);
    }
    return inner;
  }
}

/// Bouton drapeau dans l'AppBar : affiche le drapeau de la langue courante
/// et ouvre un menu popup des 4 langues disponibles (FR/EN/ES/DE). Remplace
/// l'ancien écran LanguageScreen de démarrage (v6.9.16).
class _LangFlagPicker extends StatelessWidget {
  final String current;
  final ValueChanged<String> onPick;
  const _LangFlagPicker({required this.current, required this.onPick});

  static const _langs = [
    (code: 'fr', flag: '🇫🇷', label: 'Français'),
    (code: 'en', flag: '🇬🇧', label: 'English'),
    (code: 'es', flag: '🇪🇸', label: 'Español'),
    (code: 'de', flag: '🇩🇪', label: 'Deutsch'),
  ];

  String _flagOf(String code) =>
      _langs.firstWhere((l) => l.code == code, orElse: () => _langs.first).flag;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'Langue · Language',
      position: PopupMenuPosition.under,
      color: const Color(0xFF0d0d1f),
      onSelected: onPick,
      itemBuilder: (ctx) => [
        for (final l in _langs)
          PopupMenuItem<String>(
            value: l.code,
            child: Row(children: [
              Text(l.flag, style: const TextStyle(fontSize: 18)),
              const SizedBox(width: 10),
              Text(l.label,
                  style: TextStyle(
                    color: l.code == current ? const Color(0xFF00E5FF) : Colors.white70,
                    fontWeight: l.code == current ? FontWeight.bold : FontWeight.normal,
                  )),
              if (l.code == current) ...[
                const Spacer(),
                const Icon(Icons.check, color: Color(0xFF00E5FF), size: 16),
              ],
            ]),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(_flagOf(current), style: const TextStyle(fontSize: 20)),
      ),
    );
  }
}

/// Ligne de choix utilisée dans le dialog Panelhost (saisie manuelle / URL Scan).
class _ChoiceRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String hint;
  final VoidCallback onTap;
  const _ChoiceRow({
    required this.icon, required this.color,
    required this.label, required this.hint, required this.onTap,
  });
  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.35), width: 0.6),
          ),
          child: Row(children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label,
                      style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(hint,
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 11)),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: color.withValues(alpha: 0.7), size: 18),
          ]),
        ),
      ),
    );
  }
}

class _MenuTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool featured;

  const _MenuTile({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.featured = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = featured ? color.withValues(alpha: 0.08) : Colors.white.withValues(alpha: 0.04);
    final border = featured ? color.withValues(alpha: 0.5) : Colors.white.withValues(alpha: 0.08);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        splashColor: color.withValues(alpha: 0.2),
        highlightColor: color.withValues(alpha: 0.1),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: border, width: featured ? 1 : 0.5),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Icon(icon, color: color, size: 22),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Titre dans la couleur d'accent de la tuile pour casser
                  // le monochrome et donner un vrai jeu de couleurs.
                  Text(title,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.2)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 10)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tuile HERO du menu — design COCKPIT (v6.9.37).
/// Reprend les champs de _MenuTile (icon, color, title, subtitle, onTap) mais
/// en version grosse : icône 40 px, titre 14 px, sous-titre 11 px, bandeau de
/// stats live au pied (hits sauvegardés + favoris serveurs) pour affirmer la
/// signature tableau de bord PRL. StatefulWidget car on charge les stats dans
/// initState et on les met à jour quand l'écran revient en avant-plan.
class _HeroCockpitTile extends StatefulWidget {
  final _MenuTile tile;
  const _HeroCockpitTile({required this.tile});
  @override
  State<_HeroCockpitTile> createState() => _HeroCockpitTileState();
}

class _HeroCockpitTileState extends State<_HeroCockpitTile> {
  int _hits = 0;
  int _favs = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }
  Future<void> _load() async {
    try {
      final hits = (await AccountLibraryService.list()).length;
      final prefs = await SharedPreferences.getInstance();
      final favRaw = prefs.getString('shamma_favorites_v2') ?? '[]';
      int favCount = 0;
      try {
        final decoded = jsonDecode(favRaw);
        if (decoded is List) favCount = decoded.length;
      } catch (_) {}
      if (mounted) setState(() { _hits = hits; _favs = favCount; });
    } catch (_) {}
  }
  @override
  Widget build(BuildContext context) {
    final t = widget.tile;
    final color = t.color;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: t.onTap,
        borderRadius: BorderRadius.circular(12),
        splashColor: color.withValues(alpha: 0.2),
        highlightColor: color.withValues(alpha: 0.1),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.55), width: 1.5),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Icon(t.icon, color: color, size: 40),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(t.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: color, fontSize: 14,
                          fontWeight: FontWeight.w600, letterSpacing: 0.3)),
                  const SizedBox(height: 3),
                  Text(t.subtitle,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 11)),
                  const SizedBox(height: 8),
                  // Bandeau stats live : signature cockpit
                  Row(children: [
                    Icon(Icons.play_arrow, size: 11, color: const Color(0xFF7DFFB2)),
                    const SizedBox(width: 2),
                    Text('$_hits hits',
                        style: const TextStyle(color: Color(0xFF7DFFB2),
                            fontSize: 10, fontFamily: 'monospace',
                            fontWeight: FontWeight.bold)),
                    const SizedBox(width: 6),
                    Text('·',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.3), fontSize: 10)),
                    const SizedBox(width: 6),
                    Icon(Icons.star, size: 10, color: const Color(0xFFFFB86B)),
                    const SizedBox(width: 2),
                    Text('$_favs fav',
                        style: const TextStyle(color: Color(0xFFFFB86B),
                            fontSize: 10, fontFamily: 'monospace',
                            fontWeight: FontWeight.bold)),
                  ]),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
