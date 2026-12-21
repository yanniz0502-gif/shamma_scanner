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
  final String scannerName;
  final String? initialType;          // 'mag' | 'xtream' | 'universal' | null
  final String? initialPortalEndpoint; // ex: '/portal.php' | null = AUTO
  final String? initialUaName;         // ex: 'MAG254' | null = AUTO

  const ServerTypeScreen({
    super.key,
    required this.server,
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    required this.scannerName,
    this.initialType,
    this.initialPortalEndpoint,
    this.initialUaName,
  });

  @override
  State<ServerTypeScreen> createState() => _ServerTypeScreenState();
}

class _ServerTypeScreenState extends State<ServerTypeScreen> {
  late String _serverType;
  // null = AUTO (essaie tous les chemins), sinon chemin forcé
  late String? _portalEndpoint;
  // null = AUTO (tous les UAs en rotation), sinon nom forcé ('MAG200', 'CF/Safari', ...)
  String? _forcedUaName;

  @override
  void initState() {
    super.initState();
    _serverType = widget.initialType ?? 'universal';
    _portalEndpoint = widget.initialPortalEndpoint;
    _forcedUaName = widget.initialUaName;
  }

  static const _portalPaths = [
    '/portal.php',
    '/c/portal.php',
    '/server/load.php',
    '/c/server/load.php',
    '/stalker_portal/server/load.php',
    '/stalker_u.php',
    '/ministra/portal.php',
    '/portalott.php',
    '/magLoad.php',
    '/portalmega.php',
    '/extraportal.php',
    '/magportal/portal.php',
    '/BoSSxxxx/portal.php',
    '/magaccess/portal.php',
    '/bs.mag.portal.php',
    '/maglove/portal.php',
    '/tek/server/load.php',
    '/emu/server/load.php',
    '/emu2/server/load.php',
    '/ghandi_portal/server/load.php',
    '/rmxportal/portal.php',
    '/powerfull/portal.php',
    '/nettvmag/portal.php',
    '/k/portal.php',
    '/p/portal.php',
    '/cp/server/load.php',
    '/Link_Ok/portal.php',
    '/bStream/portal.php',
    '/client/portal.php',
  ];

  bool get _showPortalSelector =>
      _serverType == 'mag' || _serverType == 'universal';

  @override
  Widget build(BuildContext context) {
    String t(String key) => Translations.t(widget.language, key);
    return Scaffold(      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        iconTheme: const IconThemeData(color: Colors.white70),
        title: Row(children: [
          Icon(Icons.dns_outlined, color: Theme.of(context).colorScheme.primary, size: 20),
          const SizedBox(width: 8),
          Text(t('server_type'),
              style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 16)),
        ]),
      ),
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
            Text('${t('server')}: ${widget.server}',
                style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 20),

            // ── Type de scan ──────────────────────────────────
            _SectionHeader('TYPE DE SCAN'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _TypeChip(label: '⚡ AUTO', value: 'universal', selected: _serverType, onTap: (v) => setState(() { _serverType = v; _portalEndpoint = null; })),
                _TypeChip(label: '🔗 Xtream', value: 'xtream', selected: _serverType, onTap: (v) => setState(() { _serverType = v; _portalEndpoint = null; })),
                _TypeChip(label: '📡 MAG/Stalker', value: 'mag', selected: _serverType, onTap: (v) => setState(() => _serverType = v)),
                _TypeChip(label: '📋 M3U', value: 'm3u', selected: _serverType, onTap: (v) => setState(() { _serverType = v; _portalEndpoint = null; })),
              ],
            ),

            // ── Sélecteur Portal Type (MAG/AUTO uniquement) ───
            if (_showPortalSelector) ...[
              const SizedBox(height: 20),
              _SectionHeader('TYPE DE PORTAIL'),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: Colors.black12,
                  border: Border.all(color: Colors.white12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  children: [
                    // Option AUTO en tête
                    _PortalTile(
                      path: null,
                      label: '⚡ AUTO — Teste tous les chemins',
                      selected: _portalEndpoint == null,
                      onTap: () => setState(() => _portalEndpoint = null),
                    ),
                    const Divider(height: 1, color: Colors.white12),
                    // Scroll sur les chemins spécifiques
                    SizedBox(
                      height: 280,
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: _portalPaths.length,
                        separatorBuilder: (_, __) => const Divider(height: 1, color: Colors.white12),
                        itemBuilder: (_, i) => _PortalTile(
                          path: _portalPaths[i],
                          label: _portalPaths[i],
                          selected: _portalEndpoint == _portalPaths[i],
                          onTap: () => setState(() => _portalEndpoint = _portalPaths[i]),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // ── SCAN SETTINGS ─────────────────────────────────
            const SizedBox(height: 20),
            _SectionHeader('⚙ SCAN SETTINGS'),
            const SizedBox(height: 10),

            // USER-AGENT
            const Text('USER-AGENT',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white70)),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _UaChip(label: 'AUTO', value: null, selected: _forcedUaName, onTap: (v) => setState(() => _forcedUaName = v)),
                  const SizedBox(width: 8),
                  for (final ua in const [
                    'MAG200', 'MAG250', 'MAG254', 'MAG256',
                    'MAG270', 'MAG322', 'MAG324', 'MAG349', 'MAG351',
                    'MAG250r200', 'MAG254r200',
                    'MAG250s', 'MAG254s', 'MAG322s',
                    'Tizen4', 'Tizen5', 'Tizen6',
                    'WebOS4', 'WebOS5',
                    'AndroidTV',
                    'CF/Safari', 'Chr.120', 'VLC', 'Formuler',
                  ]) ...[
                    _UaChip(label: ua, value: ua, selected: _forcedUaName, onTap: (v) => setState(() => _forcedUaName = v)),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),

            // Pseudo (nom du scanner, affiché en lecture seule)
            const SizedBox(height: 14),
            const Text('PSEUDO',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white70)),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFF111E2B),
                border: Border.all(color: Colors.white12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                widget.scannerName.isNotEmpty ? widget.scannerName : '—',
                style: const TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 15, letterSpacing: 0.5),
              ),
            ),

                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
          // Bouton toujours visible en bas
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: ElevatedButton.icon(
              onPressed: () {
                Navigator.push(context, MaterialPageRoute(
                  builder: (_) => ComboScreen(
                    server: widget.server,
                    serverType: _serverType,
                    language: widget.language,
                    aiManager: widget.aiManager,
                    telegram: widget.telegram,
                    proxyManager: widget.proxyManager,
                    scannerName: widget.scannerName,
                    portalEndpoint: _portalEndpoint,
                    forcedUaName: _forcedUaName,
                  ),
                ));
              },
              icon: const Icon(Icons.arrow_forward, size: 18),
              label: Text(t('next'),
                style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.6, fontSize: 15)),
              style: ElevatedButton.styleFrom(
                // Couleurs fixes pour rester lisible sur TOUS les thèmes
                // (Portugal vert/jaune cassait le bouton quasi invisible).
                foregroundColor: Colors.white,
                backgroundColor: Theme.of(context).colorScheme.primary,
                elevation: 3,
                padding: const EdgeInsets.all(16),
                minimumSize: const Size.fromHeight(52),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Widgets helpers ───────────────────────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  final String text;
  const _SectionHeader(this.text);

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.tealAccent, letterSpacing: 1.2),
      );
}

class _TypeChip extends StatelessWidget {
  final String label, value, selected;
  final void Function(String) onTap;
  const _TypeChip({required this.label, required this.value, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final active = value == selected;
    return GestureDetector(
      onTap: () => onTap(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: active ? Colors.tealAccent.withValues(alpha: 0.15) : Colors.transparent,
          border: Border.all(color: active ? Colors.tealAccent : Colors.white24),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(label,
            style: TextStyle(
              color: active ? Colors.tealAccent : Colors.white70,
              fontWeight: active ? FontWeight.bold : FontWeight.normal,
            )),
      ),
    );
  }
}

class _UaChip extends StatelessWidget {
  final String label;
  final String? value;    // null = AUTO
  final String? selected;
  final void Function(String?) onTap;
  const _UaChip({required this.label, required this.value, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final active = value == selected;
    return GestureDetector(
      onTap: () => onTap(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active ? Colors.amberAccent.withValues(alpha: 0.15) : Colors.transparent,
          border: Border.all(color: active ? Colors.amberAccent : Colors.white24),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(label,
            style: TextStyle(
              color: active ? Colors.amberAccent : Colors.white60,
              fontWeight: active ? FontWeight.bold : FontWeight.normal,
              fontSize: 12,
            )),
      ),
    );
  }
}

class _PortalTile extends StatelessWidget {
  final String? path;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _PortalTile({required this.path, required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: selected ? Colors.tealAccent : Colors.white38,
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: selected ? Colors.tealAccent : Colors.white70,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
