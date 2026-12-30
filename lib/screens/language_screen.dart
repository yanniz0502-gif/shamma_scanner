import 'package:flutter/material.dart';
import 'home_menu_screen.dart';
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

  static const _languages = [
    _LangEntry(
      code: 'fr', label: 'Français', native: 'France · Belgique · Suisse',
      flag: '🇫🇷', accent: Color(0xFF00B4D8), iconBg: Color(0xFF001B2E),
      badge: 'FR',
    ),
    _LangEntry(
      code: 'en', label: 'English', native: 'United Kingdom · USA',
      flag: '🇬🇧', accent: Color(0xFF4FC3F7), iconBg: Color(0xFF001929),
      badge: 'EN',
    ),
    _LangEntry(
      code: 'es', label: 'Español', native: 'España · Latinoamérica',
      flag: '🇪🇸', accent: Color(0xFFFFB300), iconBg: Color(0xFF1A1300),
      badge: 'ES',
    ),
    _LangEntry(
      code: 'de', label: 'Deutsch', native: 'Deutschland · Österreich',
      flag: '🇩🇪', accent: Color(0xFF66BB6A), iconBg: Color(0xFF001A00),
      badge: 'DE',
    ),
    _LangEntry(
      code: 'pt', label: 'Português', native: 'Portugal · Brasil',
      flag: '🇵🇹', accent: Color(0xFFEF5350), iconBg: Color(0xFF1A0000),
      badge: 'PT',
    ),
    _LangEntry(
      code: 'it', label: 'Italiano', native: 'Italia · Svizzera',
      flag: '🇮🇹', accent: Color(0xFF9CCC65), iconBg: Color(0xFF0D1A00),
      badge: 'IT',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF080D12),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            children: [
              const SizedBox(height: 48),

              // ── Branding ─────────────────────────────────────────────────
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 44, height: 44,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF00B4D8), Color(0xFF0096C7)],
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.radar, color: Colors.white, size: 24),
                  ),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'SHAMMA//SCANNER',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.2,
                          fontFamily: 'monospace',
                        ),
                      ),
                      const SizedBox(height: 2),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF00B4D8).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: const Color(0xFF00B4D8).withValues(alpha: 0.4),
                            width: 0.6,
                          ),
                        ),
                        child: const Text(
                          'IPTV PORTAL SCANNER',
                          style: TextStyle(
                            color: Color(0xFF00B4D8),
                            fontSize: 10,
                            letterSpacing: 0.8,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),

              const SizedBox(height: 40),

              // ── Section label ────────────────────────────────────────────
              Row(
                children: [
                  Container(width: 2, height: 14, color: const Color(0xFF00B4D8)),
                  const SizedBox(width: 8),
                  const Text(
                    'SELECT LANGUAGE // INIT',
                    style: TextStyle(
                      color: Color(0xFF00B4D8),
                      fontSize: 11,
                      letterSpacing: 1.2,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // ── Language cards ───────────────────────────────────────────
              Expanded(
                child: ListView.separated(
                  itemCount: _languages.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (ctx, i) => _LangCard(
                    entry: _languages[i],
                    onTap: () => Navigator.push(ctx, MaterialPageRoute(
                      builder: (_) => HomeMenuScreen(
                        language: _languages[i].code,
                        aiManager: aiManager,
                        telegram: telegram,
                        proxyManager: proxyManager,
                      ),
                    )),
                  ),
                ),
              ),

              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }
}

class _LangEntry {
  final String code, label, native, flag, badge;
  final Color accent, iconBg;
  const _LangEntry({
    required this.code, required this.label, required this.native,
    required this.flag, required this.accent, required this.iconBg,
    required this.badge,
  });
}

class _LangCard extends StatelessWidget {
  final _LangEntry entry;
  final VoidCallback onTap;
  const _LangCard({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 72,
        decoration: BoxDecoration(
          color: const Color(0xFF0d1a2a),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.06),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            // Accent bar
            Container(
              width: 4,
              height: 72,
              decoration: BoxDecoration(
                color: entry.accent,
                borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(12),
                ),
              ),
            ),
            const SizedBox(width: 14),
            // Flag circle
            Container(
              width: 42, height: 42,
              decoration: BoxDecoration(
                color: entry.iconBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Center(
                child: Text(entry.flag, style: const TextStyle(fontSize: 22)),
              ),
            ),
            const SizedBox(width: 14),
            // Text
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.label,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      letterSpacing: 0.6,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    entry.native,
                    style: const TextStyle(
                      color: Colors.white38,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            // Badge
            Container(
              margin: const EdgeInsets.only(right: 14),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: entry.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: entry.accent.withValues(alpha: 0.4),
                  width: 0.8,
                ),
              ),
              child: Text(
                entry.badge,
                style: TextStyle(
                  color: entry.accent,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
            ),
            // Arrow
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Icon(
                Icons.chevron_right,
                color: entry.accent.withValues(alpha: 0.6),
                size: 18,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
