import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// Retourne le répertoire racine où sauvegarder les hits.
/// Android  → /storage/emulated/0/Hits/Shamma Scanner
/// Windows/autres → Documents/Shamma Scanner/Hits
Future<String> getHitsBaseDir() async {
  if (Platform.isAndroid) {
    return '/storage/emulated/0/Hits/Shamma Scanner';
  }
  final docs = await getApplicationDocumentsDirectory();
  return '${docs.path}/Shamma Scanner/Hits';
}
