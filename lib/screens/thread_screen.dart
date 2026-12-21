import 'package:flutter/material.dart';
import 'dashboard_screen.dart';
import 'settings_screen.dart';
import '../widgets/info_row.dart';
import '../services/translations.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/scanner_service.dart';

class ThreadScreen extends StatefulWidget {
  final String server;
  final String serverType;
  final List<String> combos;
  final ProxyManager proxyManager;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final bool useProxies;
  final String scannerName;
  final String? comboFileName;
  final String? portalEndpoint;
  final String? forcedUaName;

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
    this.comboFileName,
    this.portalEndpoint,
    this.forcedUaName,
  });

  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  String t(String key) => Translations.t(widget.language, key);

  int _threads = 10;
  int _timeout = 12;
  int _retries = 1;
  bool _stealth = false;
  int _stealthMin = 300;
  int _stealthMax = 1500;
  bool _boost = false;
  bool _smart = false;
  late bool _telegramEnabled;
  final _tgTokenCtrl = TextEditingController();
  final _tgChatCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _telegramEnabled = widget.telegram.enabled;
    _loadSavedDefaults();
  }

  Future<void> _loadSavedDefaults() async {
    final s = await ShammaSettings.load();
    if (!mounted) return;
    setState(() {
      _threads    = s[ShammaSettings.kThreads];
      _timeout    = s[ShammaSettings.kTimeout];
      _retries    = s[ShammaSettings.kRetries];
      _stealth    = s[ShammaSettings.kStealth];
      _stealthMin = s[ShammaSettings.kStealthMin];
      _stealthMax = s[ShammaSettings.kStealthMax];
    });
  }

  @override
  void dispose() {
    _tgTokenCtrl.dispose();
    _tgChatCtrl.dispose();
    super.dispose();
  }

  Future<void> _showTelegramDialog() async {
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
    final combos = widget.combos;
    final preview = combos.take(5).toList();
    final typeColor = widget.serverType == 'xtream'
        ? Colors.deepPurple
        : widget.serverType == 'mag'
            ? Colors.blue
            : Colors.teal;

    // Estimation durée (très approximative : 1 combo ≈ 300ms/thread)
    final estSec = combos.isEmpty || _threads == 0
        ? 0
        : (combos.length * 0.3 / _threads).ceil();
    final estStr = estSec < 60
        ? '~${estSec}s'
        : estSec < 3600
            ? '~${estSec ~/ 60}m ${estSec % 60}s'
            : '~${estSec ~/ 3600}h ${(estSec % 3600) ~/ 60}m';

    return Scaffold(      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        iconTheme: const IconThemeData(color: Colors.white70),
        title: Row(children: [
          const Icon(Icons.tune, color: Colors.greenAccent, size: 20),
          const SizedBox(width: 8),
          Text(t('thread_title'),
              style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 16)),
        ]),
      ),
      body: LayoutBuilder(builder: (ctx, c) {
        final inner = SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [

            // ── Panneau résumé Combos ─────────────────────────
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.deepPurple.withValues(alpha: 0.06),
                border: Border.all(color: Colors.deepPurple.withValues(alpha: 0.5)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    const Icon(Icons.list_alt, color: Colors.deepPurpleAccent, size: 16),
                    const SizedBox(width: 8),
                    Text(t('th_combos_summary'), style: const TextStyle(color: Colors.deepPurpleAccent, fontWeight: FontWeight.bold, fontSize: 13)),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: typeColor,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(widget.serverType.toUpperCase(),
                          style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold)),
                    ),
                  ]),
                  const SizedBox(height: 10),

                  // Total + estimation
                  Row(children: [
                    _statBox('Combos', '${combos.length}', Colors.deepPurpleAccent),
                    SizedBox(width: 8),
                    _statBox('Durée estimée', estStr, Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 8),
                    _statBox('Threads', '$_threads', Colors.orangeAccent),
                  ]),
                  const SizedBox(height: 10),

                  // Serveur
                  _infoRow(Icons.dns_outlined, 'Portail', widget.server, Colors.yellow),
                  _infoRow(Icons.person_outline, 'Scanner', widget.scannerName, Colors.white70),
                  if (widget.comboFileName != null)
                    _infoRow(Icons.insert_drive_file_outlined, 'Fichier', widget.comboFileName!, Colors.amberAccent),
                  _infoRow(
                    widget.useProxies ? Icons.vpn_lock : Icons.wifi,
                    'Mode',
                    widget.useProxies ? 'Via Proxy  (${widget.proxyManager.total} dispo)' : 'Direct (sans proxy)',
                    widget.useProxies ? Colors.blueAccent : Colors.greenAccent,
                  ),
                  _infoRow(
                    _telegramEnabled ? Icons.notifications_active : Icons.notifications_off,
                    'Telegram',
                    _telegramEnabled ? 'Activé ✓' : 'Désactivé',
                    _telegramEnabled ? Theme.of(context).colorScheme.primary : Colors.grey,
                  ),

                  // Aperçu des 5 premiers combos
                  if (preview.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    const Divider(color: Colors.white12, height: 1),
                    const SizedBox(height: 8),
                    Row(children: [
                      const Icon(Icons.preview, size: 13, color: Colors.grey),
                      const SizedBox(width: 6),
                      Text('Aperçu des ${preview.length} premiers combos :',
                          style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
                    ]),
                    const SizedBox(height: 4),
                    ...preview.asMap().entries.map((e) {
                      final idx = e.key + 1;
                      final combo = e.value;
                      final display = combo.length > 42 ? '${combo.substring(0, 42)}…' : combo;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1.5),
                        child: Row(children: [
                          Container(
                            width: 20, height: 16,
                            decoration: BoxDecoration(
                              color: Colors.deepPurple.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Center(
                              child: Text('$idx',
                                  style: const TextStyle(color: Colors.deepPurpleAccent, fontSize: 9)),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            display,
                            style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 11, color: Colors.white60),
                          ),
                        ]),
                      );
                    }),
                    if (combos.length > 5)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          '  … et ${combos.length - 5} autres combos',
                          style: TextStyle(fontSize: 10, color: Colors.grey.shade600),
                        ),
                      ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 20),

            // ── Slider threads ────────────────────────────────
            Text(t('thread_count'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Row(children: [
              Text('$_threads ${t('threads')}',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.primary)),
              const Spacer(),
              Text(estStr, style: const TextStyle(color: Colors.orangeAccent, fontSize: 13)),
            ]),
            Slider(
              value: _threads.toDouble(),
              min: 1, max: 50, divisions: 49,
              activeColor: Theme.of(context).colorScheme.primary,
              onChanged: (v) => setState(() => _threads = v.round()),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _threadPreset(1, '🐢 Lent'),
                _threadPreset(10, '⚡ Normal'),
                _threadPreset(25, '🔥 Rapide'),
                _threadPreset(50, '🚀 Max'),
              ],
            ),

            const SizedBox(height: 16),

            // ── Timeout réseau ────────────────────────────────
            Row(children: [
              const Icon(Icons.timer_outlined, color: Colors.orangeAccent, size: 14),
              const SizedBox(width: 6),
              Text(t('th_timeout'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const Spacer(),
              Text('${_timeout}s', style: const TextStyle(color: Colors.orangeAccent, fontWeight: FontWeight.bold, fontSize: 15)),
            ]),
            Slider(
              value: _timeout.toDouble(),
              min: 8, max: 30, divisions: 11,
              activeColor: Colors.orangeAccent,
              inactiveColor: Colors.white12,
              onChanged: (v) => setState(() => _timeout = v.round()),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [8, 12, 20, 30].map((n) => GestureDetector(
                onTap: () => setState(() => _timeout = n),
                child: Text('${n}s', style: TextStyle(fontSize: 10, color: _timeout == n ? Colors.orangeAccent : Colors.white38)),
              )).toList(),
            ),

            const SizedBox(height: 14),

            // ── Retries par combo ─────────────────────────────
            Row(children: [
              const Icon(Icons.replay_outlined, color: Colors.purpleAccent, size: 14),
              const SizedBox(width: 6),
              Text(t('th_retries'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const Spacer(),
              Text('×$_retries', style: const TextStyle(color: Colors.purpleAccent, fontWeight: FontWeight.bold, fontSize: 15)),
            ]),
            Slider(
              value: _retries.toDouble(),
              min: 1, max: 3, divisions: 2,
              activeColor: Colors.purpleAccent,
              inactiveColor: Colors.white12,
              onChanged: (v) => setState(() => _retries = v.round()),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _retryLabel(1, '1 × (défaut)'),
                _retryLabel(2, '2 × (lent)'),
                _retryLabel(3, '3 × (très lent)'),
              ],
            ),

            const SizedBox(height: 14),

            // ── Stealth Mode ──────────────────────────────────
            GestureDetector(
              onTap: () => setState(() => _stealth = !_stealth),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: _stealth
                      ? Colors.green.withValues(alpha: 0.08)
                      : Colors.grey.withValues(alpha: 0.06),
                  border: Border.all(
                    color: _stealth
                        ? Colors.greenAccent.withValues(alpha: 0.5)
                        : Colors.grey.withValues(alpha: 0.2),
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(children: [
                  Icon(
                    _stealth ? Icons.visibility_off : Icons.visibility_off_outlined,
                    color: _stealth ? Colors.greenAccent : Colors.grey,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '🕵️ Stealth Mode${_stealth ? '  ON' : ''}',
                        style: TextStyle(
                          color: _stealth ? Colors.greenAccent : Colors.grey,
                          fontWeight: _stealth ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                      Text(
                        'Délai aléatoire entre requêtes — moins détectable',
                        style: const TextStyle(color: Colors.white38, fontSize: 10),
                      ),
                    ],
                  ),
                  const Spacer(),
                  Switch(
                    value: _stealth,
                    onChanged: (v) => setState(() => _stealth = v),
                    activeColor: Colors.greenAccent,
                  ),
                ]),
              ),
            ),

            if (_stealth) ...[
              const SizedBox(height: 10),
              Row(children: [
                const Icon(Icons.timer_outlined, color: Colors.greenAccent, size: 13),
                const SizedBox(width: 6),
                const Text('Délai min', style: TextStyle(fontSize: 12, color: Colors.white70)),
                const Spacer(),
                Text('${_stealthMin}ms', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
              ]),
              Slider(
                value: _stealthMin.toDouble(),
                min: 100, max: 2000, divisions: 19,
                activeColor: Colors.greenAccent,
                inactiveColor: Colors.white12,
                onChanged: (v) => setState(() {
                  _stealthMin = v.round();
                  if (_stealthMin >= _stealthMax) _stealthMax = _stealthMin + 500;
                }),
              ),
              Row(children: [
                const Icon(Icons.timer, color: Colors.greenAccent, size: 13),
                const SizedBox(width: 6),
                const Text('Délai max (jitter)', style: TextStyle(fontSize: 12, color: Colors.white70)),
                const Spacer(),
                Text('${_stealthMax}ms', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
              ]),
              Slider(
                value: _stealthMax.toDouble(),
                min: 500, max: 5000, divisions: 18,
                activeColor: Colors.greenAccent,
                inactiveColor: Colors.white12,
                onChanged: (v) => setState(() {
                  _stealthMax = v.round();
                  if (_stealthMax <= _stealthMin) _stealthMin = (_stealthMax - 300).clamp(100, 4500);
                }),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.2)),
                ),
                child: Text(
                  '⏱ Délai aléatoire entre ${_stealthMin}ms et ${_stealthMax}ms par requête\n'
                  '→ Vitesse estimée : ~${(_stealthMin + _stealthMax) ~/ 2 ~/ 10} CPM max (au lieu de ${_threads * 200})',
                  style: const TextStyle(color: Colors.white54, fontSize: 10),
                ),
              ),
              const SizedBox(height: 6),
            ],

            const SizedBox(height: 20),

            // ── Mode telegram ─────────────────────────────────
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _showTelegramDialog,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: _telegramEnabled
                      ? Colors.cyan.withValues(alpha: 0.08)
                      : Colors.grey.withValues(alpha: 0.06),
                  border: Border.all(
                    color: _telegramEnabled
                        ? Colors.cyan.withValues(alpha: 0.4)
                        : Colors.grey.withValues(alpha: 0.2),
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(children: [
                  Icon(_telegramEnabled ? Icons.notifications_active : Icons.notifications_off,
                      color: _telegramEnabled ? Theme.of(context).colorScheme.primary : Colors.grey, size: 18),
                  const SizedBox(width: 10),
                  Text(
                    _telegramEnabled ? 'Telegram Activé — appuyer pour modifier' : 'Configurer Telegram (optionnel)',
                    style: TextStyle(color: _telegramEnabled ? Theme.of(context).colorScheme.primary : Colors.grey),
                  ),
                  Spacer(),
                  Icon(Icons.edit, size: 15, color: _telegramEnabled ? Theme.of(context).colorScheme.primary : Colors.grey),
                ]),
              ),
            ),

            const SizedBox(height: 24),

            // ── Boost Mode ───────────────────────────────────
            GestureDetector(
              onTap: () => setState(() {
                _boost = !_boost;
                if (_boost) {
                  _threads = 50;
                  _timeout = 8;
                  _retries = 1;
                  _stealth = false;
                }
              }),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: _boost
                      ? Colors.orange.withValues(alpha: 0.1)
                      : Colors.grey.withValues(alpha: 0.06),
                  border: Border.all(
                    color: _boost
                        ? Colors.orangeAccent.withValues(alpha: 0.6)
                        : Colors.grey.withValues(alpha: 0.2),
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(children: [
                  Icon(Icons.bolt, color: _boost ? Colors.orangeAccent : Colors.grey, size: 18),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '⚡ Boost Mode${_boost ? '  ON' : ''}',
                        style: TextStyle(
                          color: _boost ? Colors.orangeAccent : Colors.grey,
                          fontWeight: _boost ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                      const Text(
                        '50 threads · timeout 8s · sans stealth',
                        style: TextStyle(color: Colors.white38, fontSize: 10),
                      ),
                    ],
                  ),
                  const Spacer(),
                  Switch(
                    value: _boost,
                    onChanged: (v) => setState(() {
                      _boost = v;
                      if (v) { _threads = 50; _timeout = 8; _retries = 1; _stealth = false; }
                    }),
                    activeColor: Colors.orangeAccent,
                  ),
                ]),
              ),
            ),

            const SizedBox(height: 10),

            // ── Smart Scan ────────────────────────────────────
            GestureDetector(
              onTap: () => setState(() => _smart = !_smart),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: _smart
                      ? Colors.blue.withValues(alpha: 0.08)
                      : Colors.grey.withValues(alpha: 0.06),
                  border: Border.all(
                    color: _smart
                        ? Colors.blueAccent.withValues(alpha: 0.5)
                        : Colors.grey.withValues(alpha: 0.2),
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(children: [
                  Icon(Icons.psychology, color: _smart ? Colors.blueAccent : Colors.grey, size: 18),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '🧠 Smart Scan${_smart ? '  ON' : ''}',
                        style: TextStyle(
                          color: _smart ? Colors.blueAccent : Colors.grey,
                          fontWeight: _smart ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                      const Text(
                        'Calibre les threads selon la latence du serveur',
                        style: TextStyle(color: Colors.white38, fontSize: 10),
                      ),
                    ],
                  ),
                  const Spacer(),
                  Switch(
                    value: _smart,
                    onChanged: (v) => setState(() => _smart = v),
                    activeColor: Colors.blueAccent,
                  ),
                ]),
              ),
            ),

            const SizedBox(height: 20),

            // ── Boutons démarrer ──────────────────────────────
            Row(children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _launchNormal,
                  icon: const Icon(Icons.play_arrow),
                  label: Text(t('start_scan')),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.all(16),
                    backgroundColor: _boost
                        ? const Color(0xFF7A3A00)
                        : _smart
                            ? const Color(0xFF003A7A)
                            : Colors.green[700],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _launchExtreme,
                  icon: const Icon(Icons.bolt, color: Colors.yellowAccent),
                  label: Text(t('th_extreme_btn'), style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1.1)),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.all(16),
                    backgroundColor: const Color(0xFF8B0000),
                    foregroundColor: Colors.yellowAccent,
                  ),
                ),
              ),
            ]),
          ],
        ),
      );
      if (c.maxWidth < 600) return inner;
      return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: inner));
    }),
    );
  }

  Future<void> _launchNormal() async {
    int threads = _threads;

    if (_smart && mounted) {
      int? calibrated;
      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          ScannerService.calibrateOptimalThreads(widget.server).then((n) {
            calibrated = n;
            if (ctx.mounted) Navigator.pop(ctx);
          });
          return AlertDialog(
            backgroundColor: const Color(0xFF0D1A2A),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(color: Colors.blueAccent),
              const SizedBox(height: 14),
              const Text('🧠 Smart Scan', style: TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(t('th_analyzing_latency'), style: const TextStyle(color: Colors.white54, fontSize: 12)),
            ]),
          );
        },
      );
      if (calibrated != null) {
        threads = calibrated!;
        if (mounted) setState(() => _threads = threads);
      }
    }

    if (!mounted) return;
    ScannerService.networkTimeoutSec = _timeout;
    ScannerService.macRetryCount = _retries;
    ScannerService.stealthMode = _stealth;
    ScannerService.stealthDelayMinMs = _stealthMin;
    ScannerService.stealthDelayMaxMs = _stealthMax;
    ScannerService.boostMode = _boost;
    ScannerService.smartScanEnabled = _smart;
    ScannerService.smartScanOptimalThreads = threads;
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => DashboardScreen(
        server: widget.server,
        serverType: widget.serverType,
        combos: widget.combos,
        proxyManager: widget.proxyManager,
        threads: threads,
        language: widget.language,
        aiManager: widget.aiManager,
        telegram: widget.telegram,
        useProxies: widget.useProxies,
        scannerName: widget.scannerName,
        comboFileName: widget.comboFileName,
        portalEndpoint: widget.portalEndpoint,
        forcedUaName: widget.forcedUaName,
      ),
    ));
  }

  Future<void> _launchExtreme() async {
    int xThreads = 100;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: const Color(0xFF0D1A2A),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Row(children: [
            const Icon(Icons.bolt, color: Colors.yellowAccent, size: 20),
            const SizedBox(width: 8),
            Text(t('th_extreme_mode'), style: const TextStyle(color: Colors.yellowAccent, fontSize: 16, fontWeight: FontWeight.bold)),
          ]),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('th_extreme_desc'), style: const TextStyle(color: Colors.white54, fontSize: 11)),
            const SizedBox(height: 20),
            Row(children: [
              const Icon(Icons.tune, size: 14, color: Colors.orangeAccent),
              const SizedBox(width: 6),
              Text(t('th_threads_count'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
              const Spacer(),
              Text('$xThreads', style: const TextStyle(color: Colors.orangeAccent, fontWeight: FontWeight.bold, fontSize: 16, fontFamily: 'monospace')),
            ]),
            Slider(
              value: xThreads.toDouble(),
              min: 25, max: 500, divisions: 19,
              activeColor: Colors.orangeAccent,
              inactiveColor: const Color(0xFF1A2E42),
              onChanged: (v) => setLocal(() => xThreads = v.round()),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [25, 50, 100, 200, 500].map((n) => GestureDetector(
                onTap: () => setLocal(() => xThreads = n),
                child: Text('$n', style: TextStyle(fontSize: 10, color: xThreads == n ? Colors.orangeAccent : Colors.white38)),
              )).toList(),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('cancel'), style: const TextStyle(color: Colors.white38))),
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.bolt, size: 16, color: Colors.yellowAccent),
              label: Text(t('launch'), style: const TextStyle(color: Colors.yellowAccent, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF8B0000)),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    ScannerService.networkTimeoutSec = 3;
    ScannerService.macRetryCount = 1;
    ScannerService.stealthMode = false;
    ScannerService.boostMode = false;
    ScannerService.smartScanEnabled = false;
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => DashboardScreen(
        server: widget.server,
        serverType: widget.serverType,
        combos: widget.combos,
        proxyManager: widget.proxyManager,
        threads: xThreads,
        language: widget.language,
        aiManager: widget.aiManager,
        telegram: widget.telegram,
        useProxies: false,
        scannerName: widget.scannerName,
        comboFileName: widget.comboFileName,
        isExtreme: true,
        portalEndpoint: widget.portalEndpoint,
        forcedUaName: widget.forcedUaName,
      ),
    ));
  }

  Widget _retryLabel(int n, String label) {
    final sel = _retries == n;
    return GestureDetector(
      onTap: () => setState(() => _retries = n),
      child: Text(label, style: TextStyle(fontSize: 10, color: sel ? Colors.purpleAccent : Colors.white38, fontWeight: sel ? FontWeight.bold : FontWeight.normal)),
    );
  }

  Widget _threadPreset(int n, String label) {
    final selected = _threads == n;
    return GestureDetector(
      onTap: () => setState(() => _threads = n),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.15) : Colors.transparent,
          border: Border.all(
            color: selected ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.7) : Colors.grey.withValues(alpha: 0.2),
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(label,
            style: TextStyle(
              fontSize: 11,
              color: selected ? Theme.of(context).colorScheme.primary : Colors.grey,
              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
            )),
      ),
    );
  }

  Widget _statBox(String label, String value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          border: Border.all(color: color.withValues(alpha: 0.3)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color)),
            Text(label, style: const TextStyle(fontSize: 9, color: Colors.grey)),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value, Color valueColor) =>
      infoRow(icon, label, value, valueColor, labelWidth: 60);
}
