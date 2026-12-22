// ignore_for_file: avoid_print
import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// Logger verbeux : capture toutes les requêtes HTTP sortantes du scan et les
/// réponses reçues, pour inspection manuelle (debug handshake / token / cookies).
///
/// Utilisation :
///   await DebugLogger.start(portal: 'http://...', mode: 'precheck-pure');
///   // ... scan tourne, _getWithCurl appelle DebugLogger.log(...)
///   await DebugLogger.stop();
///
/// Le fichier se trouve dans :
///   Android : /storage/emulated/0/Hits/Shamma Scanner/debug/<portail>_<ts>.log
///   Windows : Documents/Shamma Scanner/debug/<portail>_<ts>.log
class DebugLogger {
  static bool enabled = false;
  static String? _filePath;
  static IOSink? _sink;
  static int _requestCount = 0;
  static int _skippedCount = 0; // requêtes au-delà de la limite
  static int _emptyCount = 0;   // requêtes loggées avec body vide / no_response
  static const int _maxRequests = 50; // limite pour éviter fichiers énormes
  // Chaîne de Future pour sérialiser les écritures (évite les races quand
  // plusieurs workers de scan loggent en parallèle sur le même sink).
  static Future<void> _writeChain = Future.value();

  /// Démarre une session de debug : crée le fichier et active le flag.
  static Future<String?> start({required String portal, String mode = 'scan'}) async {
    await stop(); // ferme une éventuelle session précédente
    try {
      final baseDir = Platform.isAndroid
          ? '/storage/emulated/0/Hits/Shamma Scanner/debug'
          : '${(await getApplicationDocumentsDirectory()).path}${Platform.pathSeparator}Shamma Scanner${Platform.pathSeparator}debug';
      await Directory(baseDir).create(recursive: true);
      final portalSafe = portal
          .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
          .replaceAll(RegExp(r'_+'), '_');
      final ts = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      _filePath = '$baseDir${Platform.pathSeparator}${portalSafe}_${mode}_$ts.log';
      final file = File(_filePath!);
      _sink = file.openWrite(mode: FileMode.append);
      _requestCount = 0;
      _skippedCount = 0;
      _emptyCount = 0;
      _writeChain = Future.value();
      enabled = true;
      _sink!.writeln('===============================================');
      _sink!.writeln('SHAMMA DEBUG LOG');
      _sink!.writeln('Portail : $portal');
      _sink!.writeln('Mode    : $mode');
      _sink!.writeln('Début   : ${DateTime.now()}');
      _sink!.writeln('Limite  : $_maxRequests requêtes (puis logging stoppe)');
      _sink!.writeln('===============================================');
      await _sink!.flush();
      return _filePath;
    } catch (e) {
      print('[DebugLogger] start failed: $e');
      enabled = false;
      return null;
    }
  }

  /// Log une requête complète (appelé depuis _getWithCurl).
  /// Sérialise les écritures pour éviter la corruption quand plusieurs workers
  /// de scan loggent en parallèle sur le même IOSink.
  static void log({
    required String url,
    required Map<String, String> headers,
    String? proxy,
    int? statusCode,
    String? responseBody,
    int? latencyMs,
  }) {
    if (!enabled || _sink == null) return;
    // Comptage des requêtes vides/sans réponse pour les reporter à la fin
    final isEmpty = (responseBody == null || responseBody.isEmpty) && statusCode == null;
    if (isEmpty) _emptyCount++;
    // Au-delà de la limite : juste compter, ne pas logger (fichier reste lisible)
    if (_requestCount >= _maxRequests) {
      _skippedCount++;
      if (_skippedCount == 1) {
        _enqueueWrite((s) => s.writeln('\n... limite de $_maxRequests requêtes atteinte — les suivantes sont comptées mais pas loggées ...\n'));
      }
      return;
    }
    _requestCount++;
    final idx = _requestCount;
    final now = DateTime.now().toIso8601String();
    // Sérialise l'écriture sur la chaîne de Futures (pas de race condition)
    _enqueueWrite((s) {
      s.writeln('\n--- Requête #$idx [$now] ---');
      s.writeln('URL      : $url');
      if (proxy != null && proxy.isNotEmpty) s.writeln('Proxy    : $proxy');
      s.writeln('Headers envoyés :');
      for (final e in headers.entries) {
        s.writeln('  ${e.key}: ${e.value}');
      }
      s.writeln('→ Réponse : code=${statusCode ?? "(no_response)"}${latencyMs != null ? "  (${latencyMs}ms)" : ""}');
      if (responseBody != null && responseBody.isNotEmpty) {
        final preview = responseBody.length > 1500
            ? '${responseBody.substring(0, 1500)}\n... [tronqué, total ${responseBody.length} chars]'
            : responseBody;
        s.writeln('Body reçu :');
        s.writeln(preview);
      } else {
        s.writeln('Body reçu : (vide)');
      }
    });
  }

  /// Enfile une tâche d'écriture dans la chaîne sérialisée avec flush à chaque
  /// opération. Garantit la cohérence du fichier même en concurrence.
  static void _enqueueWrite(void Function(IOSink) task) {
    _writeChain = _writeChain.then((_) async {
      final s = _sink;
      if (s == null) return;
      try {
        task(s);
        await s.flush();
      } catch (_) {}
    });
  }

  /// Arrête la session de debug et ferme le fichier.
  static Future<String?> stop() async {
    final path = _filePath;
    enabled = false;
    try {
      // Attendre que toutes les écritures en file soient terminées
      await _writeChain;
      final totalAttempts = _requestCount + _skippedCount;
      if (_sink != null) {
        _sink!.writeln('\n===============================================');
        _sink!.writeln('Fin         : ${DateTime.now()}');
        _sink!.writeln('Loggées     : $_requestCount requêtes détaillées');
        if (_skippedCount > 0) _sink!.writeln('Non-loggées : $_skippedCount (au-delà de la limite $_maxRequests)');
        if (_emptyCount > 0) _sink!.writeln('Vides       : $_emptyCount (no_response / body vide)');
        _sink!.writeln('Total       : $totalAttempts tentatives');
        _sink!.writeln('===============================================');
        await _sink!.flush();
        await _sink!.close();
      }
    } catch (_) {}
    _sink = null;
    _filePath = null;
    _requestCount = 0;
    _skippedCount = 0;
    _emptyCount = 0;
    _writeChain = Future.value();
    return path;
  }

  static String? get currentFilePath => _filePath;
}
