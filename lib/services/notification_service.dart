// ignore_for_file: avoid_print
import 'dart:io';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _initialized = false;
  static int _hitId = 100;

  // Notifications uniquement supportées sur Android/iOS
  static bool get _supported => Platform.isAndroid || Platform.isIOS;

  static Future<void> init() async {
    if (!_supported || _initialized) return;
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    await _plugin.initialize(const InitializationSettings(android: android));
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
    _initialized = true;
  }

  // ── Notification de scan en cours (persistante, mise à jour) ─
  static Future<void> updateScanProgress({
    required int tested,
    required int total,
    required int hits,
    required int cpm,
  }) async {
    if (!_supported) return;
    await _plugin.show(
      1,
      '🔍 Scan en cours — $hits hit${hits > 1 ? 's' : ''}',
      '$tested / $total testés  •  $cpm CPM',
      NotificationDetails(
        android: AndroidNotificationDetails(
          'scan_progress',
          'Progression du scan',
          channelDescription: 'Avancement du scan IPTV',
          importance: Importance.low,
          priority: Priority.low,
          ongoing: true,
          showProgress: true,
          maxProgress: total,
          progress: tested,
          onlyAlertOnce: true,
          icon: '@mipmap/ic_launcher',
        ),
      ),
    );
  }

  // ── Notification hit trouvé ───────────────────────────────────
  static Future<void> notifyHit({
    required String credential,
    required String server,
    required String type,
    required String expire,
  }) async {
    if (!_supported) return;
    final id = _hitId++;
    await _plugin.show(
      id,
      '✅ HIT ${type.toUpperCase()} trouvé !',
      '$credential\n$server',
      NotificationDetails(
        android: AndroidNotificationDetails(
          'hit_found',
          'Hits trouvés',
          channelDescription: 'Alertes de hits IPTV',
          importance: Importance.high,
          priority: Priority.high,
          icon: '@mipmap/ic_launcher',
          styleInformation: BigTextStyleInformation(
            '$credential\n📺 Expire : $expire',
            summaryText: server,
          ),
        ),
      ),
    );
  }

  // ── Notification scan terminé ─────────────────────────────────
  static Future<void> notifyScanDone({
    required int hits,
    required int tested,
    required String server,
  }) async {
    if (!_supported) return;
    await _plugin.cancel(1); // supprime la notif de progression
    await _plugin.show(
      2,
      hits > 0 ? '🎯 Scan terminé — $hits hit${hits > 1 ? 's' : ''} !' : '⏹ Scan terminé',
      '$tested comptes testés sur $server',
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'scan_done',
          'Scan terminé',
          channelDescription: 'Résultat final du scan',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          icon: '@mipmap/ic_launcher',
        ),
      ),
    );
  }

  static Future<void> cancelAll() async {
    if (!_supported) return;
    _plugin.cancelAll();
  }
}
