// Écran de démarrage animé : le logo rond entre en rebondissant, un halo
// multicolore tourne et pulse, des ondes de lumière s'étendent, des étincelles
// orbitent, et des éclats jaillissent du centre vers les quatre coins de
// l'écran ; puis le titre apparaît ; fondu vers l'application.

import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

class SplashScreen extends StatefulWidget {
  final Widget next;
  const SplashScreen({super.key, required this.next});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 3000))..repeat();
  late final DateTime _t0 = DateTime.now();
  bool _done = false;
  String _version = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => _version = info.version);
    });
    Future.delayed(const Duration(milliseconds: 3200), () {
      if (mounted) setState(() => _done = true);
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 600),
      child: _done
          ? KeyedSubtree(key: const ValueKey('app'), child: widget.next)
          : Scaffold(
              key: const ValueKey('splash'),
              backgroundColor: const Color(0xFF0F0F0F),
              body: AnimatedBuilder(
                animation: _c,
                builder: (_, __) {
                  final el = DateTime.now().difference(_t0).inMilliseconds / 1000.0;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      CustomPaint(painter: _RadarRingsPainter(el)),
                      CustomPaint(painter: _BurstPainter(el)),
                      Center(child: _GlowLogo(t: _c.value, elapsed: el, version: _version)),
                    ],
                  );
                },
              ),
            ),
    );
  }
}

/// Cercles concentriques qui s'expandent depuis le centre avec fondu.
class _RadarRingsPainter extends CustomPainter {
  final double elapsed;
  _RadarRingsPainter(this.elapsed);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = size.shortestSide * 0.72;
    const period = 2.4;
    const numRings = 4;
    for (int i = 0; i < numRings; i++) {
      final phase = (elapsed / period + i / numRings) % 1.0;
      final r = phase * maxR;
      final opacity = (1.0 - phase) * 0.35;
      if (opacity <= 0) continue;
      canvas.drawCircle(
        center, r,
        Paint()
          ..color = const Color(0xFF00d4ff).withValues(alpha: opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }
  }

  @override
  bool shouldRepaint(_RadarRingsPainter old) => true;
}

/// Éclats lumineux qui jaillissent du logo vers les quatre coins de l'écran
/// (rafales répétées, avec traînée et fondu).
class _BurstPainter extends CustomPainter {
  final double elapsed;
  _BurstPainter(this.elapsed);

  static const _cols = [
    Color(0xFF00E5FF),
    Color(0xFF38BDF8),
    Color(0xFF8B5CF6),
    Color(0xFFFBBF24),
    Color(0xFFFFFFFF),
  ];

  @override
  void paint(Canvas canvas, Size s) {
    final c = Offset(s.width / 2, s.height / 2);
    final reach = math.sqrt(c.dx * c.dx + c.dy * c.dy) * 1.05; // jusqu'au coin
    const period = 1.5;
    final e = elapsed - 0.5;
    if (e < 0) return;
    for (var burst = 0; burst < 2; burst++) {
      final p = ((e / period) + burst * 0.5) % 1.0; // 0..1 par rafale
      final eased = Curves.easeOutCubic.transform(p);
      for (var corner = 0; corner < 4; corner++) {
        // Direction du coin (vers le coin réel de l'écran, pas à 45°).
        final sx = corner.isEven ? -1.0 : 1.0;
        final sy = corner < 2 ? -1.0 : 1.0;
        final base = math.atan2(sy * c.dy, sx * c.dx);
        for (var k = 0; k < 7; k++) {
          final spread = (k - 3) * 0.09 + (corner + k) % 2 * 0.02;
          final a = base + spread;
          final speed = 0.55 + 0.45 * ((k * 37 + corner * 11) % 10) / 10;
          final d = eased * reach * speed;
          final tail = 70 + 90 * speed;
          final dir = Offset(math.cos(a), math.sin(a));
          final head = c + dir * d;
          final back = c + dir * math.max(0, d - tail * (1 - p * 0.4));
          final alpha = (1 - p).clamp(0.0, 1.0);
          final col = _cols[(k + corner) % _cols.length];
          final glow = Paint()
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 7 * (1 - p * 0.6)
            ..color = col.withValues(alpha: 0.35 * alpha)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
          canvas.drawLine(back, head, glow);
          final core = Paint()
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 2.6 * (1 - p * 0.5)
            ..shader = LinearGradient(colors: [
              col.withValues(alpha: 0),
              col.withValues(alpha: 0.95 * alpha),
            ]).createShader(Rect.fromPoints(back, head));
          canvas.drawLine(back, head, core);
          canvas.drawCircle(head, 3.4 * (1 - p * 0.5), Paint()..color = Colors.white.withValues(alpha: alpha));
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BurstPainter old) => old.elapsed != elapsed;
}

class _FxPainter extends CustomPainter {
  final double t; // 0..1 en boucle
  final double size;
  _FxPainter(this.t, this.size);

  @override
  void paint(Canvas canvas, Size s) {
    final c = Offset(s.width / 2, s.height / 2);
    // Ondes de lumière qui s'étendent et s'estompent.
    for (var i = 0; i < 3; i++) {
      final p = (t * 1.5 + i / 3) % 1.0;
      final r = size * (0.5 + 0.55 * p);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3 * (1 - p) + 0.5
        ..color = Color.lerp(const Color(0xFF38BDF8), const Color(0xFF00E5FF), p)!.withValues(alpha: 0.55 * (1 - p));
      canvas.drawCircle(c, r, paint);
    }
    // Étincelles qui orbitent.
    for (var i = 0; i < 6; i++) {
      final a = t * 2 * math.pi * (i.isEven ? 1 : -1.3) + i * math.pi / 3;
      final r = size * (0.62 + 0.06 * math.sin(t * 4 * math.pi + i));
      final p = c + Offset(math.cos(a), math.sin(a)) * r;
      final glow = Paint()
        ..color = const Color(0xFF00E5FF).withValues(alpha: 0.9)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
      canvas.drawCircle(p, 3.2 + 1.6 * math.sin(t * 6 * math.pi + i).abs(), glow);
    }
  }

  @override
  bool shouldRepaint(covariant _FxPainter old) => old.t != t;
}

/// Logo rond + halo animé. [t] = phase 0..1 en boucle, [elapsed] = secondes
/// depuis l'ouverture (pour l'entrée en rebond et l'apparition du titre).
class _GlowLogo extends StatelessWidget {
  static const size = 230.0;

  final double t;
  final double elapsed;
  final String version;
  const _GlowLogo({required this.t, this.elapsed = 9, this.version = ''});

  @override
  Widget build(BuildContext context) {
    final intro = Curves.elasticOut.transform((elapsed / 1.0).clamp(0.0, 1.0));
    final pulse = 0.5 + 0.5 * math.sin(t * 4 * math.pi);
    final halo = size * (1.38 + 0.18 * pulse);
    final titleA = ((elapsed - 0.9) / 0.6).clamp(0.0, 1.0);
    return SizedBox(
      width: size * 2,
      height: size * 2.1,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(child: CustomPaint(painter: _FxPainter(t, size * 0.5))),
          // Le logo lui-même reste à taille/opacité fixes dès la toute
          // première frame Flutter (même taille que le logo natif du launch
          // screen, cf. android/.../launch_background.xml) : visuellement un
          // seul logo continu, pas un deuxième qui remplace le premier. Seuls
          // les effets autour (halo, anneau) font leur entrée progressive.
          Stack(
            alignment: Alignment.center,
            children: [
              Opacity(
                opacity: intro.clamp(0.0, 1.0),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
                      child: Container(
                        width: halo,
                        height: halo,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: SweepGradient(
                            transform: GradientRotation(t * 4 * math.pi),
                            colors: const [
                              Color(0xFF00E5FF),
                              Color(0xFF38BDF8),
                              Color(0xFF8B5CF6),
                              Color(0xFFFBBF24),
                              Color(0xFF00E5FF),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Container(
                      width: size + 10,
                      height: size + 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: SweepGradient(
                          transform: GradientRotation(-t * 6 * math.pi),
                          colors: const [
                            Color(0xFFFFFFFF),
                            Color(0x0000E5FF),
                            Color(0xFF9CE9FF),
                            Color(0x0000E5FF),
                            Color(0xFFFFFFFF),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ClipOval(
                child: Image.asset('assets/logo.png', width: size, height: size, fit: BoxFit.cover),
              ),
            ],
          ),
          Positioned(
            bottom: 6,
            child: Opacity(
              opacity: titleA,
              child: Transform.translate(
                offset: Offset(0, 12 * (1 - titleA)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(
                    'SHAMMA SCANNER',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: 6 + 6 * (1 - titleA), color: Colors.white.withValues(alpha: 0.92)),
                  ),
                  if (version.isNotEmpty)
                    Text(
                      'v$version',
                      style: TextStyle(fontSize: 11, letterSpacing: 2, color: Colors.white.withValues(alpha: 0.45)),
                    ),
                ]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
