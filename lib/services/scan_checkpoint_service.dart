// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Checkpoint d'un scan en cours, pour le reprendre si l'app crashe ou quitte.
///
/// On n'enregistre PAS la liste complète des combos (peut faire 1M+ lignes) :
/// seulement un hash qui identifie la liste + l'index courant. Au démarrage,
/// si le hash du nouveau scan correspond, on propose la reprise à partir de
/// l'index sauvé.
class ScanCheckpointService {
  static const _storageKey = 'scan_checkpoint_v1';

  static Future<void> save({
    required String server,
    required String serverType,
    required int totalCombos,
    required String firstCombo,
    required String lastCombo,
    required int nextIndex,
    required int hits,
    required int tested,
    required int startedMs,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final entry = {
        'server': server,
        'serverType': serverType,
        'total': totalCombos,
        'first': firstCombo,
        'last': lastCombo,
        'nextIndex': nextIndex,
        'hits': hits,
        'tested': tested,
        'startedMs': startedMs,
        'savedMs': DateTime.now().millisecondsSinceEpoch,
      };
      await prefs.setString(_storageKey, jsonEncode(entry));
    } catch (e) {
      print('[CHECKPOINT] save err: $e');
    }
  }

  /// Récupère le checkpoint si présent ET s'il correspond au scan en cours
  /// (même server + même hash de liste). Retourne null sinon.
  static Future<ScanCheckpoint?> loadMatching({
    required String server,
    required String serverType,
    required int totalCombos,
    required String firstCombo,
    required String lastCombo,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.isEmpty) return null;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      if (j['server'] != server) return null;
      if (j['serverType'] != serverType) return null;
      if (j['total'] != totalCombos) return null;
      if (j['first'] != firstCombo) return null;
      if (j['last'] != lastCombo) return null;
      final nextIndex = j['nextIndex'] as int? ?? 0;
      if (nextIndex <= 0 || nextIndex >= totalCombos) return null;
      return ScanCheckpoint(
        server: server, serverType: serverType,
        total: totalCombos,
        nextIndex: nextIndex,
        hits: j['hits'] as int? ?? 0,
        tested: j['tested'] as int? ?? 0,
        startedMs: j['startedMs'] as int? ?? 0,
        savedMs: j['savedMs'] as int? ?? 0,
      );
    } catch (e) {
      print('[CHECKPOINT] load err: $e');
      return null;
    }
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
  }
}

class ScanCheckpoint {
  final String server;
  final String serverType;
  final int total;
  final int nextIndex;
  final int hits;
  final int tested;
  final int startedMs;
  final int savedMs;

  ScanCheckpoint({
    required this.server, required this.serverType,
    required this.total, required this.nextIndex,
    required this.hits, required this.tested,
    required this.startedMs, required this.savedMs,
  });

  double get progress => total == 0 ? 0 : nextIndex / total;
}
