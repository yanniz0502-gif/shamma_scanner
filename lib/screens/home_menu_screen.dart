// ignore_for_file: avoid_print
import 'package:flutter/material.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/translations.dart';
import 'source_screen.dart';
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

  void _openSource(BuildContext ctx) {
    Navigator.push(ctx, MaterialPageRoute(builder: (_) => SourceScreen(
      language: language, aiManager: aiManager,
      telegram: telegram, proxyManager: proxyManager,
    )));
  }

  void _open(BuildContext ctx, Widget Function() build) {
    Navigator.push(ctx, MaterialPageRoute(builder: (_) => build()));
  }

  /// Lance Panelhost sur une URL donnée.
  void _launchPanelhost(BuildContext ctx, String url) {
    _open(ctx, () => MonkeyHostScreen(
      serverUrl: url, language: language,
      onUseScan: (u, type) { Navigator.pop(ctx); _openSource(ctx); },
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
            const Text("D'où vient l'URL du portail à analyser ?",
                style: TextStyle(color: Colors.white70, fontSize: 13)),
            const SizedBox(height: 14),
            _ChoiceRow(
              icon: Icons.edit, color: const Color(0xFFFFB86B),
              label: 'Saisir manuellement',
              hint: 'Tape ou colle une URL',
              onTap: () => Navigator.pop(dctx, 'manual'),
            ),
            const SizedBox(height: 8),
            _ChoiceRow(
              icon: Icons.travel_explore, color: const Color(0xFF00E5FF),
              label: 'Choisir depuis URL Scan',
              hint: 'Résultats des 7 sources',
              onTap: () => Navigator.pop(dctx, 'urlscan'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('Annuler', style: TextStyle(color: Colors.white54)),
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
            const Text('URL du portail à analyser :',
                style: TextStyle(color: Colors.white70, fontSize: 13)),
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
            child: const Text('Annuler', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, ctrl.text.trim()),
            child: const Text('Analyser', style: TextStyle(color: Color(0xFFFFB86B), fontWeight: FontWeight.bold)),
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
        title: 'Scanner MAC', subtitle: 'MAG Stalker · Xtream',
        onTap: () => _openSource(context),
      ),
      _MenuTile(
        icon: Icons.vpn_key, color: const Color(0xFFB8A6FF),
        title: 'Scan login:pass', subtitle: 'Combos Xtream',
        onTap: () => _openSource(context),
      ),
      _MenuTile(
        icon: Icons.grid_view, color: const Color(0xFFFFB86B),
        title: 'Multi-serveurs', subtitle: 'Scan en parallèle',
        onTap: () => _open(context, () => MultiScanSetupScreen(
          language: language, aiManager: aiManager, telegram: telegram,
          proxyManager: proxyManager, scannerName: 'Shamma',
        )),
      ),
      _MenuTile(
        icon: Icons.bolt, color: const Color(0xFF7DFFB2),
        title: 'Precheck rapide', subtitle: 'Teste un portail',
        onTap: () => _open(context, () => PrecheckScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.casino, color: const Color(0xFFFF9EC6),
        title: 'Générateur MAC', subtitle: 'Préfixes Infomir',
        onTap: () => _open(context, () => MacGeneratorScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.filter_alt, color: const Color(0xFFB8A6FF),
        title: 'Extracteur', subtitle: 'MAC depuis fichiers',
        onTap: () => _open(context, () => ExtractorScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.verified_user, color: const Color(0xFF7DFFB2),
        title: 'Valider les URL', subtitle: 'Re-test de hits',
        onTap: () => _open(context, () => UrlCheckerScreen(
          language: language, aiManager: aiManager,
          telegram: telegram, proxyManager: proxyManager,
        )),
      ),
      _MenuTile(
        icon: Icons.travel_explore, color: const Color(0xFFFFB86B),
        title: 'Panelhost', subtitle: 'Analyser une URL',
        onTap: () => _openPanelhostChoice(context),
      ),
      _MenuTile(
        icon: Icons.dns, color: const Color(0xFF00E5FF),
        title: 'Gestion proxys', subtitle: 'Pool & scores',
        onTap: () => _open(context, () => ProxyScreen(
          server: '', serverType: 'mag', combos: const [],
          language: language, aiManager: aiManager,
          telegram: telegram, proxyManager: proxyManager,
          scannerName: 'Shamma',
        )),
      ),
      _MenuTile(
        icon: Icons.favorite, color: const Color(0xFFFF9EC6),
        title: 'Bibliothèque', subtitle: 'Hits sauvegardés',
        onTap: () => _open(context, () => LibraryScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.play_arrow, color: const Color(0xFF7DFFB2),
        title: 'Lecteur Live', subtitle: 'EPG · enregistrement',
        onTap: () => _open(context, () => LibraryScreen(language: language)),
      ),
      _MenuTile(
        icon: Icons.telegram, color: const Color(0xFF00E5FF),
        title: 'Telegram / IA', subtitle: 'Notifs auto',
        onTap: () => _open(context, () => SettingsScreen(language: language)),
      ),
    ];

    return Scaffold(
      backgroundColor: const Color(0xFF0A0F1E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF050A14),
        iconTheme: const IconThemeData(color: Colors.white70),
        elevation: 0,
        title: Row(children: [
          const Icon(Icons.radar, color: Color(0xFF00E5FF), size: 22),
          const SizedBox(width: 8),
          const Text('Shamma Scanner',
              style: TextStyle(color: Color(0xFF00E5FF), fontWeight: FontWeight.bold, fontSize: 16)),
          const Spacer(),
          Text(language.toUpperCase(),
              style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 11)),
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(Icons.settings, color: Colors.white70, size: 20),
            tooltip: 'Réglages',
            onPressed: () => _open(context, () => SettingsScreen(language: language)),
          ),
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
            Text('MENU PRINCIPAL',
                style: TextStyle(color: Colors.white.withValues(alpha: 0.45),
                    fontSize: 10, letterSpacing: 2)),
            const SizedBox(height: 4),
            const Text('Que veux-tu faire ?',
                style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w500)),
            const SizedBox(height: 14),
            Expanded(
              child: LayoutBuilder(builder: (ctx, c) {
                // Grille responsive : on vise à montrer les 12 tuiles sans
                // avoir à scroller sur un PC. Sur une fenêtre large (≥1100 px)
                // 6 colonnes × 2 rangées suffisent. Sur mobile on garde 2 cols.
                final w = c.maxWidth;
                final int cols;
                final double ratio;
                if (w >= 1100)      { cols = 6; ratio = 1.15; }
                else if (w >= 850)  { cols = 5; ratio = 1.20; }
                else if (w >= 650)  { cols = 4; ratio = 1.25; }
                else if (w >= 480)  { cols = 3; ratio = 1.30; }
                else                { cols = 2; ratio = 1.35; }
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
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('v6.9.8',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 10)),
                  Text('${proxyManager.total} proxys chargés',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 10)),
                ],
              ),
            ),
          ]),
        ),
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
                  Text(title,
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 10)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
