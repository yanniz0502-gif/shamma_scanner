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
  static const int _maxRequests = 50; // limite pour éviter fichiers énormes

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
  static void log({
    required String url,
    required Map<String, String> headers,
    String? proxy,
    int? statusCode,
    String? responseBody,
    int? latencyMs,
  }) {
    if (!enabled || _sink == null) return;
    if (_requestCount >= _maxRequests) {
      if (_requestCount == _maxRequests) {
        _sink!.writeln('\n... limite de $_maxRequests requêtes atteinte, logging stoppé ...\n');
        _requestCount++;
      }
      return;
    }
    _requestCount++;
    try {
      _sink!.writeln('\n--- Requête #$_requestCount [${DateTime.now().toIso8601String()}] ---');
      _sink!.writeln('URL      : $url');
      if (proxy != null && proxy.isNotEmpty) _sink!.writeln('Proxy    : $proxy');
      _sink!.writeln('Headers envoyés :');
      for (final e in headers.entries) {
        _sink!.writeln('  ${e.key}: ${e.value}');
      }
      _sink!.writeln('→ Réponse : code=${statusCode ?? "(no_response)"}${latencyMs != null ? "  (${latencyMs}ms)" : ""}');
      if (responseBody != null && responseBody.isNotEmpty) {
        final preview = responseBody.length > 1500 ? '${responseBody.substring(0, 1500)}\n... [tronqué, total ${responseBody.length} chars]' : responseBody;
        _sink!.writeln('Body reçu :');
        _sink!.writeln(preview);
      } else {
        _sink!.writeln('Body reçu : (vide)');
      }
      _sink!.flush();
    } catch (_) {}
  }

  /// Arrête la session de debug et ferme le fichier.
  static Future<String?> stop() async {
    final path = _filePath;
    enabled = false;
    try {
      if (_sink != null) {
        _sink!.writeln('\n===============================================');
        _sink!.writeln('Fin : ${DateTime.now()}');
        _sink!.writeln('Total : $_requestCount requêtes loggées');
        _sink!.writeln('===============================================');
        await _sink!.flush();
        await _sink!.close();
      }
    } catch (_) {}
    _sink = null;
    _filePath = null;
    _requestCount = 0;
    return path;
  }

  static String? get currentFilePath => _filePath;
}
