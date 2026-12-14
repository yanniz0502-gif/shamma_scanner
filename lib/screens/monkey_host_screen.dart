import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../services/server_info_service.dart';
import '../services/scanner_service.dart';
import '../services/translations.dart';

class MonkeyHostScreen extends StatefulWidget {
  final String serverUrl;
  final String language;
  final void Function(String url, String type) onUseScan;

  const MonkeyHostScreen({
    super.key,
    required this.serverUrl,
    required this.language,
    required this.onUseScan,
  });

  @override
  State<MonkeyHostScreen> createState() => _MonkeyHostScreenState();
}

class _MonkeyHostScreenState extends State<MonkeyHostScreen>
    with TickerProviderStateMixin {
  // ── État de l'analyse ────────────────────────────────────────────────────
  int _step = 0;           // 0 = pas commencé, 1/2/3 = étape en cours, 4 = done
  String _stepMsg = '';
  bool _failed = false;
  ServerInfo? _info;
  List<String> _redirects = [];

  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulse;
  late final AnimationController _radarCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
    _pulse = Tween<double>(begin: 0.4, end: 1.0).animate(_pulseCtrl);
    _radarCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 3))..repeat();
    _runProbe();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _radarCtrl.dispose();
    super.dispose();
  }

  // ── Pipeline 3 étapes ────────────────────────────────────────────────────
  Future<void> _runProbe() async {
    setState(() { _step = 1; _stepMsg = 'Extraction IP via API (ports directs)...'; });

    // Lancer l'analyse complète (inclut déjà redirects + VPN en parallèle)
    ServerInfo? info;
    try {
      // On lance les redirects MAINTENANT pour l'affichage step 2
      final redirectFuture = ServerInfoService.followRedirects(
          _normalizeUrl(widget.serverUrl));

      setState(() { _step = 2; _stepMsg = 'Suivi des redirects HTTP (CDN)...'; });
      final redirects = await redirectFuture.timeout(
          const Duration(seconds: 10), onTimeout: () => []);
      setState(() { _redirects = redirects; });

      setState(() { _step = 3; _stepMsg = 'Détection type + panel...'; });
      info = await ServerInfoService.analyze(widget.serverUrl)
          .timeout(const Duration(seconds: 20));

      setState(() {
        _info = info;
        _step = 4;
        _redirects = info!.redirectChain.isNotEmpty ? info.redirectChain : redirects;
        // Mémoriser le meilleur UA
        if (info.uaCompatibility.isNotEmpty) {
          final best = info.uaCompatibility.entries.firstWhere(
            (e) => e.value == 200 || e.value == 512,
            orElse: () => info!.uaCompatibility.entries.firstWhere(
              (e) => e.value == 401 || e.value == 403,
              orElse: () => const MapEntry('', 0),
            ),
          );
          if (best.key.isNotEmpty) {
            final host = Uri.tryParse(widget.serverUrl)?.host ?? '';
            if (host.isNotEmpty) ScannerService.saveBestUa(host, best.key);
          }
        }
      });
    } catch (_) {
      setState(() { _failed = true; _step = 4; });
    }
  }

  String _normalizeUrl(String raw) {
    var s = raw.trim();
    if (!s.startsWith('http')) s = 'http://$s';
    try {
      final u = Uri.parse(s);
      final port = u.hasPort && u.port != 80 && u.port != 443 ? ':${u.port}' : '';
      return '${u.scheme}://${u.host}$port';
    } catch (_) { return s; }
  }

  // ── Build ────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF06060f),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0a0a1a),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white70, size: 20),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Row(children: [
          Icon(Icons.radar, color: Colors.cyanAccent, size: 22),
          SizedBox(width: 10),
          Text('Panel Probe',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 17)),
        ]),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: Color(0xFF1a1a3a)),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          // URL analysée
          _urlBanner(),
          const SizedBox(height: 16),
          // Étapes
          _stepsPanel(),
          const SizedBox(height: 16),
          // Résultats (seulement si step=4)
          if (_step == 4) ...[
            if (_failed) _failedCard(),
            if (!_failed && _info != null) ...[
              _networkCard(),
              const SizedBox(height: 10),
              if (_redirects.isNotEmpty) _redirectCard(),
              if (_redirects.isNotEmpty) const SizedBox(height: 10),
              _detectionCard(),
              const SizedBox(height: 20),
              _ctaButtons(),
            ],
          ],
        ]),
      ),
    );
  }

  // ── Widgets ──────────────────────────────────────────────────────────────

  Widget _urlBanner() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: const Color(0xFF0d0d20),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: const Color(0xFF2a2a4a)),
    ),
    child: Row(children: [
      const Icon(Icons.link, color: Colors.cyanAccent, size: 16),
      const SizedBox(width: 8),
      Expanded(child: Text(widget.serverUrl,
          style: const TextStyle(color: Colors.cyanAccent, fontSize: 13),
          overflow: TextOverflow.ellipsis)),
    ]),
  );

  Widget _stepsPanel() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFF0e0e22),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: const Color(0xFF1e1e38)),
    ),
    child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      // Radar animé (visible pendant l'analyse)
      if (_step > 0 && _step < 4) ...[
        SizedBox(
          width: 76, height: 76,
          child: AnimatedBuilder(
            animation: _radarCtrl,
            builder: (_, __) => CustomPaint(
              painter: _RadarPainter(_radarCtrl.value, _step),
            ),
          ),
        ),
        const SizedBox(width: 12),
      ],
      Expanded(child: Column(children: [
        _stepRow(1, '[1/3] Extraction IP via API'),
        const SizedBox(height: 10),
        _stepRow(2, '[2/3] Suivi redirects HTTP (CDN)'),
        const SizedBox(height: 10),
        _stepRow(3, '[3/3] Détection type panel'),
      ])),
    ]),
  );

  Widget _stepRow(int n, String label) {
    final done   = _step > n;
    final active = _step == n;
    final pending = _step < n;

    Color iconColor;
    Widget icon;
    if (done) {
      iconColor = Colors.greenAccent;
      icon = const Icon(Icons.check_circle, color: Colors.greenAccent, size: 20);
    } else if (active) {
      iconColor = Colors.cyanAccent;
      icon = AnimatedBuilder(
        animation: _pulse,
        builder: (_, __) => Opacity(
          opacity: _pulse.value,
          child: const Icon(Icons.radio_button_checked, color: Colors.cyanAccent, size: 20),
        ),
      );
    } else {
      iconColor = Colors.white24;
      icon = const Icon(Icons.radio_button_unchecked, color: Colors.white24, size: 20);
    }

    return Row(children: [
      icon,
      const SizedBox(width: 10),
      Expanded(child: Text(label, style: TextStyle(
        color: done ? Colors.white70 : (active ? Colors.cyanAccent : Colors.white30),
        fontSize: 12,
        fontWeight: active ? FontWeight.bold : FontWeight.normal,
      ))),
      if (active)
        const SizedBox(width: 12, height: 12,
            child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.cyanAccent)),
    ]);
  }

  Widget _failedCard() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFF1a0a0a),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: Colors.redAccent.withValues(alpha: 0.5)),
    ),
    child: const Row(children: [
      Icon(Icons.error_outline, color: Colors.redAccent),
      SizedBox(width: 10),
      Expanded(child: Text('Serveur inaccessible ou timeout.',
          style: TextStyle(color: Colors.redAccent))),
    ]),
  );

  Widget _networkCard() {
    final info = _info!;
    final online = info.httpStatus > 0;
    final flag = ServerInfoService.flagEmoji(info.countryCode);
    return _card(
      header: 'RÉSEAU',
      headerColor: Colors.cyanAccent,
      child: Column(children: [
        _infoRow('Statut',
          _badge(online ? '● ONLINE' : '● OFFLINE',
              online ? Colors.greenAccent : Colors.redAccent)),
        _infoRow('IP', Text(info.ip, style: _valStyle)),
        _infoRow('Latence',
          Text('${info.latencyMs}ms', style: _valStyle)),
        _infoRow('Localisation',
          Text('$flag ${info.city}, ${info.country}', style: _valStyle)),
        _infoRow('ISP', Text(info.isp, style: _valStyle)),
        _infoRow('HTTP', _badge('${info.httpStatus}', _httpColor(info.httpStatus))),
        if (info.isVpn)
          _infoRow('VPN/Proxy', _badge('⚠ VPN détecté', Colors.orangeAccent)),
        if (info.isHosting)
          _infoRow('Hébergement', _badge('🏢 Datacenter', Colors.blueAccent)),
        if (info.openPorts.isNotEmpty)
          _infoRow('Ports ouverts',
              Text(info.openPorts.join(', '), style: _valStyle)),
      ]),
    );
  }

  Widget _redirectCard() => _card(
    header: 'REDIRECTIONS HTTP (CDN)',
    headerColor: Colors.amberAccent,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: _redirects.map((r) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          const Icon(Icons.arrow_forward, color: Colors.amberAccent, size: 13),
          const SizedBox(width: 6),
          Expanded(child: Text(r,
              style: const TextStyle(color: Colors.white70, fontSize: 11),
              overflow: TextOverflow.ellipsis)),
        ]),
      )).toList(),
    ),
  );

  Widget _detectionCard() {
    final info = _info!;
    final typeLabel = info.detectedType == 'mag'    ? '🔧 MAG / Stalker'
                    : info.detectedType == 'xtream' ? '📡 Xtream / API'
                    : '❓ Inconnu';
    final typeColor = info.detectedType == 'mag'    ? Colors.purpleAccent
                    : info.detectedType == 'xtream' ? Colors.cyanAccent
                    : Colors.white38;
    return _card(
      header: 'DÉTECTION',
      headerColor: Colors.greenAccent,
      child: Column(children: [
        _infoRow('Type serveur', _badge(typeLabel, typeColor)),
        if (info.panelSoftware.isNotEmpty)
          _infoRow('Panel', Text(info.panelSoftware, style: _valStyle)),
        if (info.detectedPortalPath.isNotEmpty)
          _infoRow('Portail', Text(info.detectedPortalPath,
              style: const TextStyle(color: Colors.cyanAccent, fontSize: 11,
                  fontFamily: 'monospace'))),
        if (info.portalVersion.isNotEmpty)
          _infoRow('Version', Text('v${info.portalVersion}', style: _valStyle)),
        if (info.xtreamVersion != null)
          _infoRow('API version', Text(info.xtreamVersion!, style: _valStyle)),
        if (info.activeCons != null)
          _infoRow('Connexions', Text('${info.activeCons} / ${info.maxCons}',
              style: _valStyle)),
      ]),
    );
  }

  Widget _ctaButtons() {
    final info = _info!;
    final canMag    = info.detectedType == 'mag'
        || info.detectedPortalPath.isNotEmpty;
    final canXtream = info.detectedType == 'xtream'
        || (info.panelSoftware.isNotEmpty && info.detectedType != 'mag');
    final suggested = info.suggestedScanType;

    return Column(children: [
      if (suggested != null)
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.green.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.4)),
          ),
          child: Row(children: [
            const Icon(Icons.auto_awesome, color: Colors.greenAccent, size: 15),
            const SizedBox(width: 8),
            Text('Configuration détectée : ${suggested == 'mag' ? 'MAG / Stalker' : 'Xtream'}',
                style: const TextStyle(color: Colors.greenAccent, fontSize: 12,
                    fontWeight: FontWeight.bold)),
          ]),
        ),
      Row(children: [
        if (canMag || suggested == 'mag') ...[
          Expanded(child: _ctaBtn(
            label: '→ Scanner MAG',
            icon: Icons.settings_input_antenna,
            color: Colors.purpleAccent,
            onTap: () {
              Navigator.pop(context);
              widget.onUseScan(widget.serverUrl, 'mag');
            },
          )),
          if (canXtream || suggested == 'xtream') const SizedBox(width: 10),
        ],
        if (canXtream || suggested == 'xtream')
          Expanded(child: _ctaBtn(
            label: '→ Scanner Xtream',
            icon: Icons.api,
            color: Colors.cyanAccent,
            onTap: () {
              Navigator.pop(context);
              widget.onUseScan(widget.serverUrl, 'xtream');
            },
          )),
        if (!canMag && !canXtream && suggested == null)
          Expanded(child: _ctaBtn(
            label: '→ Scanner AUTO',
            icon: Icons.auto_fix_high,
            color: Colors.amberAccent,
            onTap: () {
              Navigator.pop(context);
              widget.onUseScan(widget.serverUrl, 'auto');
            },
          )),
      ]),
    ]);
  }

  // ── Helpers visuels ──────────────────────────────────────────────────────

  Widget _card({required String header, required Color headerColor, required Widget child}) =>
    Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0e0e22),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF1e1e38)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(header, style: TextStyle(
            color: headerColor, fontSize: 11,
            fontWeight: FontWeight.bold, letterSpacing: 1.4)),
        const SizedBox(height: 10),
        child,
      ]),
    );

  Widget _infoRow(String label, Widget value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(children: [
      SizedBox(width: 100,
          child: Text(label, style: const TextStyle(color: Colors.white38, fontSize: 11))),
      Expanded(child: value),
    ]),
  );

  Widget _badge(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: color.withValues(alpha: 0.4)),
    ),
    child: Text(text, style: TextStyle(color: color, fontSize: 11,
        fontWeight: FontWeight.bold)),
  );

  Widget _ctaBtn({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 13),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(icon, color: color, size: 16),
        const SizedBox(width: 8),
        Text(label, style: TextStyle(color: color,
            fontWeight: FontWeight.bold, fontSize: 13)),
      ]),
    ),
  );

  TextStyle get _valStyle =>
      const TextStyle(color: Colors.white70, fontSize: 12);

  Color _httpColor(int code) {
    if (code == 0) return Colors.grey;
    if (code < 300) return Colors.greenAccent;
    if (code < 400) return Colors.amberAccent;
    if (code < 500) return Colors.orangeAccent;
    return Colors.redAccent;
  }
}

class _RadarPainter extends CustomPainter {
  final double t;
  final int step;
  _RadarPainter(this.t, this.step);

  static const _cyan = Color(0xFF00d4ff);
  static const _grid = Color(0xFF1a1a3a);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2 - 1;

    final gridPaint = Paint()..color = _grid..strokeWidth = 0.8..style = PaintingStyle.stroke;
    // Concentric rings
    canvas.drawCircle(c, r, gridPaint);
    canvas.drawCircle(c, r * 0.65, gridPaint);
    canvas.drawCircle(c, r * 0.33, gridPaint);
    // Cross hairs
    canvas.drawLine(Offset(c.dx, c.dy - r), Offset(c.dx, c.dy + r), gridPaint);
    canvas.drawLine(Offset(c.dx - r, c.dy), Offset(c.dx + r, c.dy), gridPaint);

    // Sweep sector
    final sweepStart = t * 2 * math.pi - 1.2;
    final sweepPath = Paint()
      ..shader = RadialGradient(colors: [
        _cyan.withValues(alpha: 0.5),
        _cyan.withValues(alpha: 0.0),
      ]).createShader(Rect.fromCircle(center: c, radius: r))
      ..style = PaintingStyle.fill;
    canvas.drawArc(Rect.fromCircle(center: c, radius: r), sweepStart, 1.2, true, sweepPath);

    // Sweep leading edge line
    final edgeX = c.dx + r * math.cos(sweepStart + 1.2);
    final edgeY = c.dy + r * math.sin(sweepStart + 1.2);
    canvas.drawLine(c, Offset(edgeX, edgeY),
        Paint()..color = _cyan.withValues(alpha: 0.8)..strokeWidth = 1.0);

    // Center dot
    canvas.drawCircle(c, 3, Paint()..color = _cyan);

    // Blips per step
    if (step >= 1) _drawBlip(canvas, c, r, 0.45, -0.35, const Color(0xFF39e070));
    if (step >= 2) _drawBlip(canvas, c, r, -0.5, 0.45, const Color(0xFFFFB340));
    if (step >= 3) _drawBlip(canvas, c, r, 0.25, 0.55, _cyan);
  }

  void _drawBlip(Canvas canvas, Offset c, double r, double dx, double dy, Color col) {
    final pos = Offset(c.dx + r * dx, c.dy + r * dy);
    canvas.drawCircle(pos, 2.5,
        Paint()..color = col.withValues(alpha: 0.9)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
    canvas.drawCircle(pos, 1.5, Paint()..color = col);
  }

  @override
  bool shouldRepaint(_RadarPainter old) => true;
}
