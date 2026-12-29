import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/scanner_service.dart';
import '../services/translations.dart';
import '../services/theme_provider.dart';
import '../widgets/cockpit_header.dart';
import 'learning_screen.dart';
import 'library_screen.dart';
import 'recordings_screen.dart';

// ── Clés SharedPreferences ────────────────────────────────────────────────────
class ShammaSettings {
  static const kThreads    = 'shamma_default_threads';
  static const kTimeout    = 'shamma_timeout_sec';
  static const kRetries    = 'shamma_retry_count';
  static const kName       = 'shamma_scanner_name';
  static const kStealth    = 'shamma_stealth_mode';
  static const kStealthMin = 'shamma_stealth_min_ms';
  static const kStealthMax = 'shamma_stealth_max_ms';
  static const kAntiBan    = 'shamma_anti_ban';
  static const kProxyProto = 'shamma_proxy_protocol';
  static const kExtreme    = 'shamma_extreme_mode';
  static const kIpVersion  = 'shamma_force_ip_version'; // 'auto' | 'v4' | 'v6'
  static const kInterMac   = 'shamma_inter_mac_delay_ms'; // pause fixe entre MAC
  static const kThermal    = 'shamma_thermal_cap';         // cap anti-surchauffe

  static Future<Map<String, dynamic>> load() async {
    final p = await SharedPreferences.getInstance();
    return {
      kThreads:    p.getInt(kThreads)    ?? 10,
      kTimeout:    p.getInt(kTimeout)    ?? 12,
      kRetries:    p.getInt(kRetries)    ?? 1,
      kName:       p.getString(kName)    ?? 'Papy Gogo',
      kStealth:    p.getBool(kStealth)   ?? false,
      kStealthMin: p.getInt(kStealthMin) ?? 300,
      kStealthMax: p.getInt(kStealthMax) ?? 1500,
      kAntiBan:    p.getBool(kAntiBan)   ?? true,
      kProxyProto: p.getString(kProxyProto) ?? 'auto',
      kExtreme:    p.getBool(kExtreme)   ?? false,
      kIpVersion:  p.getString(kIpVersion) ?? 'auto',
      kInterMac:   p.getInt(kInterMac)   ?? 0,
      kThermal:    p.getBool(kThermal)   ?? true,
    };
  }

  static Future<void> save(Map<String, dynamic> s) async {
    final p = await SharedPreferences.getInstance();
    await p.setInt(kThreads,       s[kThreads]);
    await p.setInt(kTimeout,       s[kTimeout]);
    await p.setInt(kRetries,       s[kRetries]);
    await p.setString(kName,       s[kName]);
    await p.setBool(kStealth,      s[kStealth]);
    await p.setInt(kStealthMin,    s[kStealthMin]);
    await p.setInt(kStealthMax,    s[kStealthMax]);
    await p.setBool(kAntiBan,      s[kAntiBan]);
    await p.setString(kProxyProto, s[kProxyProto]);
    if (s.containsKey(kExtreme)) await p.setBool(kExtreme, s[kExtreme]);
    if (s.containsKey(kIpVersion)) await p.setString(kIpVersion, s[kIpVersion]);
    if (s.containsKey(kInterMac)) await p.setInt(kInterMac, s[kInterMac]);
    if (s.containsKey(kThermal)) await p.setBool(kThermal, s[kThermal]);
  }

  // Applique les valeurs aux statics ScannerService
  static void apply(Map<String, dynamic> s) {
    ScannerService.networkTimeoutSec  = s[kTimeout];
    ScannerService.macRetryCount      = s[kRetries];
    ScannerService.stealthMode        = s[kStealth];
    ScannerService.stealthDelayMinMs  = s[kStealthMin];
    ScannerService.stealthDelayMaxMs  = s[kStealthMax];
    ScannerService.antiBanEnabled     = s[kAntiBan];
    // Note : forceIpVersion est une instance var (chaque ScannerService),
    // elle est appliquée au moment de l'instanciation via _applyIpVersion().
    ScannerService.globalForceIpVersion =
        (s[kIpVersion] == 'v4') ? 4 :
        (s[kIpVersion] == 'v6') ? 6 : null;
    if (s.containsKey(kInterMac)) ScannerService.interMacDelayMs = s[kInterMac];
    if (s.containsKey(kThermal)) ScannerService.thermalCapEnabled = s[kThermal];
  }
}

// ── SettingsScreen ────────────────────────────────────────────────────────────
class SettingsScreen extends StatefulWidget {
  final String language;
  const SettingsScreen({super.key, required this.language});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String t(String key) => Translations.t(widget.language, key);

  bool _loaded = false;

  int    _threads    = 10;
  int    _timeout    = 12;
  int    _retries    = 1;
  String _name       = 'Papy Gogo';
  bool   _stealth    = false;
  int    _stealthMin = 300;
  int    _stealthMax = 1500;
  bool   _antiBan    = true;
  String _proxyProto = 'auto';
  String _ipVersion  = 'auto'; // 'auto' | 'v4' | 'v6'
  int    _interMac   = 0;      // pause fixe entre MAC (ms)
  bool   _thermal    = true;   // cap thermique anti-surchauffe
  String _appVersion = '';

  final _nameCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadSettings();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => _appVersion = info.version);
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final s = await ShammaSettings.load();
    if (!mounted) return;
    setState(() {
      _threads    = s[ShammaSettings.kThreads];
      _timeout    = s[ShammaSettings.kTimeout];
      _retries    = s[ShammaSettings.kRetries];
      _name       = s[ShammaSettings.kName];
      _stealth    = s[ShammaSettings.kStealth];
      _stealthMin = s[ShammaSettings.kStealthMin];
      _stealthMax = s[ShammaSettings.kStealthMax];
      _antiBan    = s[ShammaSettings.kAntiBan];
      _proxyProto = s[ShammaSettings.kProxyProto];
      _ipVersion  = s[ShammaSettings.kIpVersion];
      _interMac   = s[ShammaSettings.kInterMac];
      _thermal    = s[ShammaSettings.kThermal];
      _nameCtrl.text = _name;
      _loaded = true;
    });
  }

  Future<void> _save() async {
    _name = _nameCtrl.text.trim().isEmpty ? 'Papy Gogo' : _nameCtrl.text.trim();
    final s = {
      ShammaSettings.kThreads:    _threads,
      ShammaSettings.kTimeout:    _timeout,
      ShammaSettings.kRetries:    _retries,
      ShammaSettings.kName:       _name,
      ShammaSettings.kStealth:    _stealth,
      ShammaSettings.kStealthMin: _stealthMin,
      ShammaSettings.kStealthMax: _stealthMax,
      ShammaSettings.kAntiBan:    _antiBan,
      ShammaSettings.kProxyProto: _proxyProto,
      ShammaSettings.kIpVersion:  _ipVersion,
      ShammaSettings.kInterMac:   _interMac,
      ShammaSettings.kThermal:    _thermal,
    };
    await ShammaSettings.save(s);
    ShammaSettings.apply(s);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(t('st_saved')),
        backgroundColor: Color(0xFF1a2a1a),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _reset() async {
    final p = await SharedPreferences.getInstance();
    for (final k in [
      ShammaSettings.kThreads, ShammaSettings.kTimeout, ShammaSettings.kRetries,
      ShammaSettings.kName, ShammaSettings.kStealth, ShammaSettings.kStealthMin,
      ShammaSettings.kStealthMax, ShammaSettings.kAntiBan, ShammaSettings.kProxyProto,
    ]) { await p.remove(k); }
    if (!mounted) return;
    setState(() {
      _threads = 10; _timeout = 12; _retries = 1; _name = 'Papy Gogo';
      _stealth = false; _stealthMin = 300; _stealthMax = 1500;
      _antiBan = true; _proxyProto = 'auto'; _ipVersion = 'auto';
      _interMac = 0; _thermal = true;
      _nameCtrl.text = _name;
    });
    ShammaSettings.apply({
      ShammaSettings.kTimeout: 12, ShammaSettings.kRetries: 1,
      ShammaSettings.kStealth: false, ShammaSettings.kStealthMin: 300,
      ShammaSettings.kStealthMax: 1500, ShammaSettings.kAntiBan: true,
      ShammaSettings.kIpVersion: 'auto',
      ShammaSettings.kInterMac: 0, ShammaSettings.kThermal: true,
    });
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return Scaffold(
        body: Center(child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary)),
      );
    }

    return Scaffold(      appBar: AppBar(        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white70, size: 20),
          onPressed: () => Navigator.pop(context),
        ),
        title: Row(children: [
          Icon(Icons.settings, color: Theme.of(context).colorScheme.primary, size: 20),
          const SizedBox(width: 10),
          Text(t('settings_title'), style: const TextStyle(
            color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18,
            letterSpacing: 0.5,
          )),
        ]),
        actions: [
          TextButton(
            onPressed: _reset,
            child: Text(t('settings_reset'), style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
          ),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: Color(0xFF1a1a3a)),
        ),
      ),
      body: LayoutBuilder(builder: (ctx, c) {
        final inner = ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: [
          // Header COCKPIT (v6.9.44)
          CockpitHeader(title: t('settings_title'), accent: const Color(0xFFCCD6E0)),
          _section('APPARENCE', Theme.of(context).colorScheme.primary),
          const SizedBox(height: 8),
          _card(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Container(
                  width: 32, height: 32,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.palette_outlined, color: Theme.of(context).colorScheme.primary, size: 17),
                ),
                const SizedBox(width: 12),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t('set_theme'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
                  Text(t('set_theme_sub'), style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ]),
              ]),
              const SizedBox(height: 10),
              AnimatedBuilder(
                animation: ThemeProvider.instance,
                builder: (context, _) {
                  final tp = ThemeProvider.instance;
                  return Wrap(
                    spacing: 8, runSpacing: 8,
                    children: List.generate(ThemeProvider.themes.length, (i) {
                      final theme = ThemeProvider.themes[i];
                      final selected = tp.themeId == i;
                      return GestureDetector(
                        onTap: () => tp.setTheme(i),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: selected ? theme.seed.withValues(alpha: 0.15) : const Color(0xFF0a0a1e),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: selected ? theme.seed : const Color(0xFF2a2a50),
                              width: selected ? 1.5 : 1.0,
                            ),
                          ),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(theme.emoji, style: const TextStyle(fontSize: 14)),
                            const SizedBox(width: 6),
                            Text(theme.name, style: TextStyle(
                              color: selected ? theme.seed : Colors.white60,
                              fontSize: 12,
                              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                            )),
                          ]),
                        ),
                      );
                    }),
                  );
                },
              ),
            ],
          )),
          // v6.9.82 — Palette perso (visible quand « Mon thème » est actif)
          AnimatedBuilder(
            animation: ThemeProvider.instance,
            builder: (context, _) {
              if (!ThemeProvider.instance.isCustomActive) return const SizedBox.shrink();
              return Column(children: [
                const SizedBox(height: 8),
                _buildCustomPaletteCard(context),
              ]);
            },
          ),
          const SizedBox(height: 8),
          _card(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Container(
                  width: 32, height: 32,
                  decoration: BoxDecoration(
                    color: Colors.purpleAccent.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.text_fields, color: Colors.purpleAccent, size: 17),
                ),
                const SizedBox(width: 12),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t('set_text_size'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
                  Text(t('set_text_size_sub'), style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ]),
              ]),
              const SizedBox(height: 10),
              AnimatedBuilder(
                animation: ThemeProvider.instance,
                builder: (context, _) {
                  final tp = ThemeProvider.instance;
                  return Row(
                    children: List.generate(ThemeProvider.fontScales.length, (i) {
                      final selected = tp.fontScaleIndex == i;
                      return Expanded(
                        child: GestureDetector(
                          onTap: () => tp.setFontScaleIndex(i),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            margin: EdgeInsets.only(right: i < ThemeProvider.fontScales.length - 1 ? 6 : 0),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: selected ? Colors.purpleAccent.withValues(alpha: 0.15) : const Color(0xFF0a0a1e),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: selected ? Colors.purpleAccent : const Color(0xFF2a2a50),
                                width: selected ? 1.5 : 1.0,
                              ),
                            ),
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              Text(
                                i == 0 ? 'A' : i == 1 ? 'A' : i == 2 ? 'A' : 'A',
                                style: TextStyle(
                                  color: selected ? Colors.purpleAccent : Colors.white60,
                                  fontSize: 10.0 + i * 2,
                                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(ThemeProvider.fontScaleLabels[i], style: TextStyle(
                                color: selected ? Colors.purpleAccent : Colors.white38,
                                fontSize: 9,
                              )),
                            ]),
                          ),
                        ),
                      );
                    }),
                  );
                },
              ),
            ],
          )),
          const SizedBox(height: 20),
          _section('SCANNER DEFAULTS', Colors.amberAccent),
          const SizedBox(height: 8),
          _settingRow(
            icon: Icons.tune,
            iconColor: Theme.of(context).colorScheme.primary,
            title: 'Default Threads',
            subtitle: 'Number of concurrent threads',
            trailing: _cycleBadge('$_threads', onTap: () => setState(() {
              _threads = _threads >= 50 ? 5 : (_threads < 10 ? 10 : (_threads < 20 ? 20 : (_threads < 30 ? 30 : (_threads < 50 ? 50 : 5))));
            })),
          ),
          const SizedBox(height: 8),
          _settingRow(
            icon: Icons.timer_outlined,
            iconColor: Colors.orangeAccent,
            title: 'Connection Timeout',
            subtitle: 'Timeout in seconds',
            trailing: _cycleBadge('${_timeout}s', onTap: () => setState(() {
              const steps = [8, 10, 12, 15, 20, 25, 30];
              final i = steps.indexOf(_timeout);
              _timeout = steps[(i + 1) % steps.length];
            })),
          ),
          const SizedBox(height: 8),
          _settingRow(
            icon: Icons.replay,
            iconColor: Colors.purpleAccent,
            title: 'Mac Retries',
            subtitle: 'Retry on timeout',
            trailing: _cycleBadge(_retries == 1 ? t('st_retry_1') : _retries == 2 ? t('st_retry_2') : t('st_retry_3'),
              onTap: () => setState(() => _retries = _retries >= 3 ? 1 : _retries + 1)),
          ),
          const SizedBox(height: 8),
          _settingRow(
            icon: Icons.hourglass_bottom,
            iconColor: Colors.amberAccent,
            title: 'Inter-MAC delay',
            subtitle: 'Fixed pause between each MAC',
            trailing: _cycleBadge(_interMac == 0 ? 'Off' : '${(_interMac / 1000).toStringAsFixed(_interMac % 1000 == 0 ? 0 : 1)}s',
              onTap: () => setState(() {
                const steps = [0, 500, 1000, 2000, 3000, 5000];
                final i = steps.indexOf(_interMac);
                _interMac = steps[(i + 1) % steps.length];
              })),
          ),
          const SizedBox(height: 8),
          _settingRow(
            icon: Icons.thermostat,
            iconColor: Colors.redAccent,
            title: 'Thermal cap',
            subtitle: 'Slow down if device overheats',
            trailing: _cycleBadge(_thermal ? 'On' : 'Off',
              onTap: () => setState(() => _thermal = !_thermal)),
          ),
          const SizedBox(height: 8),
          _settingRow(
            icon: Icons.person_outline,
            iconColor: Colors.tealAccent,
            title: 'Default Pseudo',
            subtitle: 'Your scanner name',
            trailing: null,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 0),
            child: _card(
              child: TextField(
                controller: _nameCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: InputDecoration(
                  hintText: t('settings_name_hint'),
                  hintStyle: const TextStyle(color: Colors.white38),
                  filled: true,
                  fillColor: Theme.of(context).colorScheme.surfaceContainer,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: Theme.of(context).colorScheme.outline),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: Theme.of(context).colorScheme.outline),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: Theme.of(context).colorScheme.primary),
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  prefixIcon: const Icon(Icons.badge_outlined, color: Colors.tealAccent, size: 18),
                ),
                onChanged: (v) => _name = v,
              ),
            ),
          ),

          const SizedBox(height: 20),
          _section('SECURITY', Colors.greenAccent),
          const SizedBox(height: 8),

          // Stealth Mode
          GestureDetector(
            onTap: () => setState(() => _stealth = !_stealth),
            child: _card(
              color: _stealth ? const Color(0xFF0a1a0a) : null,
              border: _stealth ? Colors.greenAccent.withValues(alpha: 0.5) : null,
              child: Row(children: [
                Icon(Icons.visibility_off,
                  color: _stealth ? Colors.greenAccent : Colors.white38, size: 20),
                const SizedBox(width: 12),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t('stealth_mode'), style: TextStyle(
                      color: _stealth ? Colors.greenAccent : Colors.white,
                      fontWeight: FontWeight.w600,
                    )),
                    Text(t('stealth_mode_sub'),
                      style: const TextStyle(color: Colors.white38, fontSize: 11)),
                  ],
                )),
                _badgeText(_stealth ? 'Active' : 'Off',
                  color: _stealth ? Colors.greenAccent : Colors.white30),
              ]),
            ),
          ),
          if (_stealth) ...[
            const SizedBox(height: 6),
            _card(child: Column(children: [
              _sliderRow(
                label: t('st_delay_min'),
                value: _stealthMin.toDouble(),
                min: 100, max: 2000, divisions: 19,
                display: '${_stealthMin}ms',
                color: Colors.greenAccent,
                onChanged: (v) => setState(() {
                  _stealthMin = v.round();
                  if (_stealthMin >= _stealthMax) _stealthMax = _stealthMin + 300;
                }),
              ),
              const Divider(color: Color(0xFF1a2a1a), height: 1),
              _sliderRow(
                label: t('st_delay_max'),
                value: _stealthMax.toDouble(),
                min: 500, max: 5000, divisions: 18,
                display: '${_stealthMax}ms',
                color: Colors.greenAccent,
                onChanged: (v) => setState(() {
                  _stealthMax = v.round();
                  if (_stealthMax <= _stealthMin) _stealthMin = (_stealthMax - 300).clamp(100, 4500);
                }),
              ),
            ])),
          ],
          const SizedBox(height: 8),

          // Anti-Ban
          GestureDetector(
            onTap: () => setState(() => _antiBan = !_antiBan),
            child: _card(
              color: _antiBan ? Color(0xFF0a0e1a) : null,
              border: _antiBan ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.3) : null,
              child: Row(children: [
                Icon(Icons.shield_outlined,
                  color: _antiBan ? Theme.of(context).colorScheme.primary : Colors.white38, size: 20),
                const SizedBox(width: 12),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t('anti_ban'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                    Text(t('anti_ban_sub'),
                      style: const TextStyle(color: Colors.white38, fontSize: 11)),
                  ],
                )),
                Switch(
                  value: _antiBan,
                  onChanged: (v) => setState(() => _antiBan = v),
                  activeColor: Theme.of(context).colorScheme.primary,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ]),
            ),
          ),
          const SizedBox(height: 8),

          // Proxy Protocol
          _settingRow(
            icon: Icons.language,
            iconColor: Colors.blueAccent,
            title: 'Proxy Protocol',
            subtitle: 'Default proxy type',
            trailing: GestureDetector(
              onTap: () {
                const opts = ['auto', 'http', 'socks4', 'socks5'];
                final i = opts.indexOf(_proxyProto);
                setState(() => _proxyProto = opts[(i + 1) % opts.length]);
              },
              child: _badgeText(
                _proxyProto == 'auto' ? 'Auto Detect' : _proxyProto.toUpperCase(),
                color: Colors.blueAccent,
              ),
            ),
          ),
          const SizedBox(height: 8),

          // ── IP Version (IPv4 / IPv6 / Auto) ─────────────────────────────
          _settingRow(
            icon: Icons.network_cell,
            iconColor: Colors.purpleAccent,
            title: t('set_ip_version'),
            subtitle: _ipVersion == 'v4' ? 'IPv4 forcé (contourne WAF IPv6)'
                    : _ipVersion == 'v6' ? 'IPv6 forcé'
                    : 'Auto (laisse l\'OS choisir)',
            trailing: GestureDetector(
              onTap: () {
                const opts = ['auto', 'v4', 'v6'];
                final i = opts.indexOf(_ipVersion);
                setState(() => _ipVersion = opts[(i + 1) % opts.length]);
              },
              child: _badgeText(
                _ipVersion == 'v4' ? '🌐 IPv4'
                  : _ipVersion == 'v6' ? '🌐 IPv6'
                  : 'AUTO',
                color: _ipVersion == 'v4' ? Colors.greenAccent
                     : _ipVersion == 'v6' ? Colors.orangeAccent
                     : Colors.purpleAccent,
              ),
            ),
          ),

          const SizedBox(height: 20),
          _section('MA BIBLIOTHÈQUE', Colors.amber),
          const SizedBox(height: 8),
          _card(child: InkWell(
            onTap: () => Navigator.push(context, MaterialPageRoute(
              builder: (_) => LibraryScreen(language: widget.language))),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Row(children: [
                Container(
                  width: 32, height: 32,
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.library_books, color: Colors.amber, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t('set_my_accounts'),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
                  Text(t('set_my_accounts_sub'),
                      style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ])),
                const Icon(Icons.chevron_right, color: Colors.white38, size: 20),
              ]),
            ),
          )),

          const SizedBox(height: 12),
          _card(child: InkWell(
            onTap: () => Navigator.push(context, MaterialPageRoute(
              builder: (_) => RecordingsScreen(language: widget.language))),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Row(children: [
                Container(
                  width: 32, height: 32,
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.videocam, color: Colors.redAccent, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t('set_my_recordings'),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
                  Text(t('set_my_recordings_sub'),
                      style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ])),
                const Icon(Icons.chevron_right, color: Colors.white38, size: 20),
              ]),
            ),
          )),

          const SizedBox(height: 20),
          _section('INTELLIGENCE', Colors.cyanAccent),
          const SizedBox(height: 8),
          _card(child: InkWell(
            onTap: () => Navigator.push(context, MaterialPageRoute(
              builder: (_) => const LearningScreen())),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Row(children: [
                Container(
                  width: 32, height: 32,
                  decoration: BoxDecoration(
                    color: Colors.cyanAccent.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.psychology, color: Colors.cyanAccent, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t('set_learning_base'),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
                  Text(t('set_learning_base_sub'),
                      style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ])),
                const Icon(Icons.chevron_right, color: Colors.white38, size: 20),
              ]),
            ),
          )),

          const SizedBox(height: 20),
          _section('ABOUT', Colors.purpleAccent),
          const SizedBox(height: 8),
          _card(child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(children: [
                Text('⚡ SHAMMA SCANNER',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                    letterSpacing: 2,
                  ),
                ),
                const SizedBox(height: 4),
                Text('v$_appVersion',
                  style: const TextStyle(color: Colors.white54, fontSize: 13)),
                const SizedBox(height: 2),
                Text('by PRL • MAG / Xtream / M3U',
                  style: TextStyle(color: Colors.white38, fontSize: 10)),
              ]),
            ),
          )),

          const SizedBox(height: 28),
          // Bouton Sauvegarder
          GestureDetector(
            onTap: _save,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF0066cc), Color(0xFF00aaff)],
                ),
                borderRadius: BorderRadius.circular(10),
                boxShadow: [BoxShadow(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                  blurRadius: 12, offset: const Offset(0, 4),
                )],
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.save_outlined, color: Colors.white, size: 18),
                  const SizedBox(width: 10),
                  Text(t('st_save_btn'), style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold,
                    fontSize: 15, letterSpacing: 0.8,
                  )),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
      );
      if (c.maxWidth < 600) return inner;
      return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: inner));
    }),
    );
  }

  // v6.9.82 — Palette pour chaque rôle de « Mon thème ».
  // Chaque pastille applique la couleur au slot visé et met à jour l'UI
  // instantanément via ThemeProvider.notifyListeners.
  static const List<Color> _paletteNeutral = [
    Color(0xFF00E5FF), Color(0xFF38BDF8), Color(0xFF818CF8), Color(0xFFA78BFA),
    Color(0xFFEC4899), Color(0xFFF472B6), Color(0xFFFB923C), Color(0xFFFACC15),
    Color(0xFF4ADE80), Color(0xFF2DD4BF), Color(0xFFF87171), Color(0xFFFFFFFF),
  ];
  static const List<Color> _paletteResult = [
    Color(0xFF7DFFB2), Color(0xFF4ADE80), Color(0xFF34D399), Color(0xFF86EFAC),
    Color(0xFFB4FF9F), Color(0xFFD4FF4A), Color(0xFF2ECC71), Color(0xFF00B860),
    Color(0xFF00E5FF), Color(0xFF38BDF8), Color(0xFFBEF264), Color(0xFFCCFBF1),
  ];
  static const List<Color> _paletteWarn = [
    Color(0xFFFFB86B), Color(0xFFFB923C), Color(0xFFF59E0B), Color(0xFFFACC15),
    Color(0xFFFFCC00), Color(0xFFFF9F1C), Color(0xFFFCA5A5), Color(0xFF7DD3FC),
    Color(0xFFF472B6), Color(0xFFFFD166), Color(0xFFFFEE58), Color(0xFFFF8A65),
  ];
  static const List<Color> _paletteBad = [
    Color(0xFFFF5F5F), Color(0xFFEF4444), Color(0xFFDC2626), Color(0xFFD32F2F),
    Color(0xFFE63946), Color(0xFFFF4D6D), Color(0xFFFB7185), Color(0xFFE11D48),
    Color(0xFFD52B1E), Color(0xFFFF6B6B), Color(0xFFCF6679), Color(0xFFB91C1C),
  ];

  Widget _buildCustomPaletteCard(BuildContext context) {
    return _card(child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Container(
            width: 32, height: 32,
            decoration: BoxDecoration(
              color: ThemeProvider.instance.customPrimary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.brush_outlined,
                color: ThemeProvider.instance.customPrimary, size: 17),
          ),
          const SizedBox(width: 12),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('set_custom_palette'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
            Text(t('set_custom_palette_sub'), style: const TextStyle(color: Colors.white38, fontSize: 10)),
          ]),
        ]),
        const SizedBox(height: 12),
        _slotRow(t('set_slot_primary'), 'primary',
            ThemeProvider.instance.customPrimary, _paletteNeutral),
        const SizedBox(height: 8),
        _slotRow(t('set_slot_result'), 'result',
            ThemeProvider.instance.customResult, _paletteResult),
        const SizedBox(height: 8),
        _slotRow(t('set_slot_warn'), 'warn',
            ThemeProvider.instance.customWarn, _paletteWarn),
        const SizedBox(height: 8),
        _slotRow(t('set_slot_bad'), 'bad',
            ThemeProvider.instance.customBad, _paletteBad),
      ],
    ));
  }

  Widget _slotRow(String label, String slot, Color current, List<Color> palette) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(color: Colors.white54, fontSize: 10, letterSpacing: 1.1, fontWeight: FontWeight.w500)),
      const SizedBox(height: 4),
      Wrap(spacing: 6, runSpacing: 6, children: palette.map((c) {
        final selected = c.toARGB32() == current.toARGB32();
        return GestureDetector(
          onTap: () => ThemeProvider.instance.setCustomColor(slot: slot, c: c),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 26, height: 26,
            decoration: BoxDecoration(
              color: c,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: selected ? Colors.white : Colors.white.withValues(alpha: 0.15),
                width: selected ? 2 : 1,
              ),
              boxShadow: selected ? [BoxShadow(color: c.withValues(alpha: 0.5), blurRadius: 8)] : null,
            ),
            child: selected ? const Icon(Icons.check, color: Colors.black, size: 14) : null,
          ),
        );
      }).toList()),
    ]);
  }

  // ── Helpers visuels ───────────────────────────────────────────────────────

  Widget _section(String label, Color color) => Padding(
    padding: const EdgeInsets.only(left: 2, bottom: 2),
    child: Text(label, style: TextStyle(
      color: color, fontWeight: FontWeight.bold,
      fontSize: 12, letterSpacing: 1.6,
    )),
  );

  Widget _card({Widget? child, Color? color, Color? border}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: color ?? const Color(0xFF0e0e22),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: border ?? const Color(0xFF1e1e38)),
    ),
    child: child,
  );

  Widget _settingRow({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required Widget? trailing,
  }) => _card(child: Row(children: [
    Container(
      width: 32, height: 32,
      decoration: BoxDecoration(
        color: iconColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(icon, color: iconColor, size: 17),
    ),
    const SizedBox(width: 12),
    Expanded(child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
        Text(subtitle, style: const TextStyle(color: Colors.white38, fontSize: 10)),
      ],
    )),
    if (trailing != null) trailing,
  ]));

  Widget _cycleBadge(String label, {required VoidCallback onTap}) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0a0a1e),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Theme.of(context).colorScheme.outline),
      ),
      child: Text(label, style: TextStyle(
        color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 12,
      )),
    ),
  );

  Widget _badgeText(String label, {required Color color}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: const Color(0xFF0a0a1e),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: color.withValues(alpha: 0.4)),
    ),
    child: Text(label, style: TextStyle(
      color: color, fontWeight: FontWeight.bold, fontSize: 12,
    )),
  );

  Widget _sliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String display,
    required Color color,
    required ValueChanged<double> onChanged,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Column(children: [
      Row(children: [
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        const Spacer(),
        Text(display, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12)),
      ]),
      SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 2,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
        ),
        child: Slider(
          value: value, min: min, max: max, divisions: divisions,
          activeColor: color, inactiveColor: Colors.white10,
          onChanged: onChanged,
        ),
      ),
    ]),
  );
}
