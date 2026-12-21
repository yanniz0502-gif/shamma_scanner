import 'dart:io';

/// Wrapper pour curl-impersonate (fork lexiforest/curl-impersonate).
/// Cherche `third_party/curl-impersonate.exe` à côté du binaire Shamma,
/// sinon dans le dossier source (dev). Null si introuvable.
class CurlImpersonate {
  static String? _resolvedDir;
  static bool _resolved = false;

  static String? pathFor(String preset) {
    _resolve();
    if (_resolvedDir == null || !Platform.isWindows) return null;
    final bat = '$_resolvedDir${Platform.pathSeparator}curl_$preset.bat';
    return File(bat).existsSync() ? bat : null;
  }

  static String? get chrome124Path => pathFor('chrome124');
  static bool get isAvailable { _resolve(); return _resolvedDir != null; }

  static void _resolve() {
    if (_resolved) return;
    _resolved = true;
    if (!Platform.isWindows) return;
    final candidates = [
      '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}third_party',
      '${Directory.current.path}${Platform.pathSeparator}third_party',
    ];
    for (final d in candidates) {
      if (File('$d${Platform.pathSeparator}curl-impersonate.exe').existsSync()) {
        _resolvedDir = d; return;
      }
    }
  }
}