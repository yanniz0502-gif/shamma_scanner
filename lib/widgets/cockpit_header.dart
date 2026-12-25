import 'package:flutter/material.dart';

/// Bandeau d'en-tête COCKPIT — signature visuelle PRL partagée par tous les
/// écrans de l'app depuis v6.9.38.
///
/// Rend un bloc plat avec :
///  • monogramme PRL doré 32×32 à gauche ;
///  • titre mono-space « /// NOM DE L'ÉCRAN » dans la couleur d'accent fournie ;
///  • chip d'état optionnel à droite (vert « ⬤ prêt » par défaut).
///
/// Chaque écran passe sa propre [accent] (celle de sa tuile du menu d'accueil)
/// pour garder la cohérence Menu → Écran.
class CockpitHeader extends StatelessWidget {
  final String title;
  final Color accent;
  final String statusLabel;
  final Color statusColor;
  final EdgeInsetsGeometry margin;

  const CockpitHeader({
    super.key,
    required this.title,
    required this.accent,
    this.statusLabel = 'prêt',
    this.statusColor = const Color(0xFF7DFFB2),
    this.margin = const EdgeInsets.only(bottom: 16),
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: margin,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF0A0F1E),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.35), width: 1),
      ),
      child: Row(children: [
        Container(
          width: 32, height: 32,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            color: const Color(0xFFCD7F32),
          ),
          alignment: Alignment.center,
          child: const Text('PRL',
              style: TextStyle(color: Color(0xFF0A0F1E),
                  fontFamily: 'monospace', fontWeight: FontWeight.bold,
                  fontSize: 11, letterSpacing: 0.5)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text('/// ${title.toUpperCase()}',
              style: TextStyle(color: accent,
                  fontFamily: 'monospace', fontWeight: FontWeight.w600,
                  fontSize: 13, letterSpacing: 1.5),
              overflow: TextOverflow.ellipsis, maxLines: 1),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: statusColor.withValues(alpha: 0.4), width: 0.8),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 5, height: 5,
                decoration: BoxDecoration(shape: BoxShape.circle, color: statusColor)),
            const SizedBox(width: 4),
            Text(statusLabel,
                style: TextStyle(color: statusColor,
                    fontFamily: 'monospace', fontSize: 9,
                    fontWeight: FontWeight.bold, letterSpacing: 0.8)),
          ]),
        ),
      ]),
    );
  }
}
