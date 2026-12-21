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

/// Retourne le répertoire racine des "mini-hits" : fichiers allégés sans
/// creds (MAC/user/pass/M3U), ne gardant que les métadonnées (pays, expiry,
/// quantités Live/VOD/Séries, latence…) pour partage sûr ou suivi rapide.
/// Rangé sous le dossier Shamma Scanner (Mini-hits/) pour tout garder au même
/// endroit que les full hits.
Future<String> getMinisBaseDir() async {
  final hitsRoot = await getHitsBaseDir();
  return '$hitsRoot/Mini-hits';
}
