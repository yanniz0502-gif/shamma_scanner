// ignore_for_file: avoid_print
import 'scanner_service.dart';

/// Benchmark des UAs sur un serveur avant le scan principal.
/// Pour chaque UA candidat, teste quelques MACs et compte combien
/// aboutissent à un handshake 200 (token récupéré). Le gagnant est
/// passé en `forcedUaName` au scan principal.
///
/// Avantage : évite de scanner 50k MACs avec un UA que ce portail
/// bloque silencieusement (403/BAN sans aucun hit).
class UaBenchmarkService {
  /// Liste des UAs candidats (noms courts cohérents avec scanner_service).
  /// On teste les plus communs en premier.
  static const uaNames = ['MAG254', 'MAG250', 'MAG322', 'MAG270', 'Chr.120', 'VLC'];

  /// Lance le benchmark. Retourne le nom du meilleur UA (ou null si tous
  /// sont équivalents / tous bloqués → le scan utilisera l'ordre par défaut).
  /// Teste chaque UA sur [sampleSize] MACs aléatoires du pool fourni.
  static Future<UaBenchmarkResult> benchmark({
    required ScannerService scanner,
    required String server,
    required String serverType,
    required List<String> sampleMacs,
    int sampleSize = 3,
  }) async {
    if (serverType != 'mag' || sampleMacs.isEmpty) {
      return UaBenchmarkResult(bestUa: null, scores: const {});
    }
    final sample = sampleMacs.take(sampleSize).toList();
    if (sample.isEmpty) return UaBenchmarkResult(bestUa: null, scores: const {});

    final scores = <String, int>{};
    for (final ua in uaNames) {
      int ok = 0;
      // Tests parallèles pour ce UA
      final futures = sample.map((mac) async {
        try {
          final res = await scanner
              .checkAccount(server, mac, serverType, null, forcedUaName: ua)
              .timeout(const Duration(seconds: 8),
                  onTimeout: () => <String, dynamic>{'valid': false, 'responseCode': 'T/O'});
          final code = (res['responseCode'] ?? '').toString();
          // On récompense le handshake qui aboutit à un token (200)
          // ou un account_info (même négatif) : prouve que le UA est accepté
          if (code.startsWith('200') || code == 'INVALID' || code == 'EMPTY' ||
              res['valid'] == true || (res['reason']?.toString().contains('fantôme') ?? false)) {
            return 1;
          }
          return 0;
        } catch (_) {
          return 0;
        }
      }).toList();
      final results = await Future.wait(futures);
      ok = results.fold<int>(0, (a, b) => a + b);
      scores[ua] = ok;
      print('[UA-BENCH] $ua → $ok/${sample.length}');
      // Early exit : si un UA passe 100 %, pas la peine de tester les autres
      if (ok == sample.length) {
        return UaBenchmarkResult(bestUa: ua, scores: scores);
      }
    }

    // Choisir le meilleur (strictement meilleur que les autres)
    String? best;
    int bestScore = 0;
    scores.forEach((ua, s) {
      if (s > bestScore) { best = ua; bestScore = s; }
    });
    // Si le meilleur a 0 ou égalité au top → ne pas forcer, laisser le scan
    // explorer tous les UAs (cas portail totalement bloqué)
    final ties = scores.values.where((s) => s == bestScore).length;
    if (bestScore == 0 || ties > 1) {
      return UaBenchmarkResult(bestUa: null, scores: scores);
    }
    return UaBenchmarkResult(bestUa: best, scores: scores);
  }
}

class UaBenchmarkResult {
  final String? bestUa;
  final Map<String, int> scores;
  UaBenchmarkResult({required this.bestUa, required this.scores});
  bool get hasWinner => bestUa != null;
}
