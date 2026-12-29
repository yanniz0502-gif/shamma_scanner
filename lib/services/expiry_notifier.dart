// ignore_for_file: avoid_print
import 'package:shared_preferences/shared_preferences.dart';
import 'notification_service.dart';

/// v6.9.79 — Rappels d'expiration des hits.
///
/// Parcourt toutes les clés `hits_<host>` stockées en SharedPreferences,
/// parse le champ exp (8e segment, séparateur 0x1F), repère les hits qui
/// expirent dans 7 jours ou 1 jour, et émet UNE notification groupée par
/// seuil et par jour (déduplication via les clés `exp_notif_j7_<yyyy-MM-dd>`
/// et `exp_notif_j1_<yyyy-MM-dd>` pour ne pas spammer).
class ExpiryNotifier {
  static const _monthNames = <String, int>{
    'january': 1, 'february': 2, 'march': 3, 'april': 4, 'may': 5, 'june': 6,
    'july': 7, 'august': 8, 'september': 9, 'october': 10, 'november': 11, 'december': 12,
  };

  static const _kEnabled = 'expiry_notif_enabled';

  static Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kEnabled) ?? true;
  }

  static Future<void> setEnabled(bool v) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kEnabled, v);
  }

  static DateTime? _parseExpiry(String? raw) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    final low = s.toLowerCase();
    if (low.contains('unlimited') || low.contains('illimit')) return null;
    if (low == 'inconnu' || low == 'inconnue' || low == 'n/a' || low == '?') return null;
    final ts = int.tryParse(s.split('(').first.trim());
    if (ts != null && ts > 946684800) return DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    final iso = DateTime.tryParse(s);
    if (iso != null) return iso;
    final dm = RegExp(r'(\d{1,4})[/\-](\d{1,2})[/\-](\d{1,4})').firstMatch(s);
    if (dm != null) {
      final a = int.parse(dm.group(1)!), b = int.parse(dm.group(2)!), c = int.parse(dm.group(3)!);
      try { return a > 31 ? DateTime(a, b, c) : DateTime(c, b, a); } catch (_) {}
    }
    final em = RegExp(r'([a-zéû]+)\s+(\d{1,2}),?\s+(\d{4})').firstMatch(low);
    if (em != null) {
      final mo = _monthNames[em.group(1)];
      if (mo != null) {
        try { return DateTime(int.parse(em.group(3)!), mo, int.parse(em.group(2)!)); } catch (_) {}
      }
    }
    return null;
  }

  static int? _daysLeft(String? raw) {
    final dt = _parseExpiry(raw);
    if (dt == null) return null;
    return dt.difference(DateTime.now()).inDays;
  }

  /// Lit les hits, compte ceux qui expirent dans 7 ou 1 jour, et pousse les
  /// deux notifications groupées (si pas déjà envoyées aujourd'hui).
  static Future<void> checkAndNotify({String language = 'fr'}) async {
    if (!await isEnabled()) return;
    final prefs = await SharedPreferences.getInstance();

    var countJ7 = 0;
    var countJ1 = 0;
    for (final key in prefs.getKeys()) {
      if (!key.startsWith('hits_')) continue;
      final lines = prefs.getStringList(key) ?? const [];
      for (final s in lines) {
        final parts = s.split('\x1F');
        if (parts.length < 8) continue;
        final exp = parts[7];
        final d = _daysLeft(exp);
        if (d == null) continue;
        if (d == 1) countJ1++;
        else if (d > 1 && d <= 7) countJ7++;
      }
    }

    final today = DateTime.now().toIso8601String().substring(0, 10);

    if (countJ1 > 0 && prefs.getString('exp_notif_j1_last') != today) {
      await NotificationService.notifyExpiring(
        count: countJ1,
        daysLeft: 1,
        language: language,
      );
      await prefs.setString('exp_notif_j1_last', today);
    }
    if (countJ7 > 0 && prefs.getString('exp_notif_j7_last') != today) {
      await NotificationService.notifyExpiring(
        count: countJ7,
        daysLeft: 7,
        language: language,
      );
      await prefs.setString('exp_notif_j7_last', today);
    }
  }
}
