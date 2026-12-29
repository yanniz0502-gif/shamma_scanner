// ignore_for_file: avoid_print
import 'dart:io';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _initialized = false;
  static int _hitId = 100;

  // Toast Windows activé/désactivé (persisté dans DashboardScreen)
  static bool windowsToastEnabled = true;

  // Notifications mobiles
  static bool get _supported => Platform.isAndroid || Platform.isIOS;

  // ── Toast Windows via PowerShell ─────────────────────────────────────────
  static Future<void> _winToast(String title, String body) async {
    if (!Platform.isWindows || !windowsToastEnabled) return;
    final t = title.replaceAll(r'\', r'\\').replaceAll("'", "`'");
    final b = body.replaceAll(r'\', r'\\').replaceAll("'", "`'").replaceAll('\n', ' ');
    final script = '''
[void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType=WindowsRuntime]
\$xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
\$n = \$xml.GetElementsByTagName('text')
\$n.Item(0).AppendChild(\$xml.CreateTextNode('$t')) | Out-Null
\$n.Item(1).AppendChild(\$xml.CreateTextNode('$b')) | Out-Null
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Shamma Scanner').Show([Windows.UI.Notifications.ToastNotification]::new(\$xml))
''';
    try {
      await Process.run('powershell.exe',
          ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', script]);
    } catch (_) {}
  }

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
    // Windows : toast natif
    _winToast('✅ HIT ${type.toUpperCase()} trouvé !', '$credential  •  $server');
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
    _winToast(
      hits > 0 ? '🎯 Scan terminé — $hits hit${hits > 1 ? "s" : ""} !' : '⏹ Scan terminé',
      '$tested comptes testés  •  $server',
    );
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

  // ── Notification d'expiration groupée (v6.9.79) ───────────────
  // Un seul message par seuil (J-7 / J-1) et par jour. Le compteur
  // couvre tous les comptes stockés, tous portails confondus.
  static Future<void> notifyExpiring({
    required int count,
    required int daysLeft,
    String language = 'fr',
  }) async {
    final title = switch (language) {
      'en' => daysLeft == 1
          ? '⏰ $count hit${count > 1 ? "s" : ""} expire${count > 1 ? "" : "s"} tomorrow'
          : '⏰ $count hit${count > 1 ? "s" : ""} expire${count > 1 ? "" : "s"} within $daysLeft days',
      'es' => daysLeft == 1
          ? '⏰ $count hit${count > 1 ? "s" : ""} caduca${count > 1 ? "n" : ""} mañana'
          : '⏰ $count hit${count > 1 ? "s" : ""} caduca${count > 1 ? "n" : ""} en $daysLeft días',
      'de' => daysLeft == 1
          ? '⏰ $count Hit${count > 1 ? "s" : ""} läuft${count > 1 ? "en" : ""} morgen ab'
          : '⏰ $count Hit${count > 1 ? "s" : ""} läuft${count > 1 ? "en" : ""} in $daysLeft Tagen ab',
      _ => daysLeft == 1
          ? '⏰ $count hit${count > 1 ? "s" : ""} expire${count > 1 ? "nt" : ""} demain'
          : '⏰ $count hit${count > 1 ? "s" : ""} expire${count > 1 ? "nt" : ""} dans $daysLeft jours',
    };
    final body = switch (language) {
      'en' => 'Tap to open Shamma and check them.',
      'es' => 'Toca para abrir Shamma y revisarlos.',
      'de' => 'Tippe, um Shamma zu öffnen.',
      _ => 'Appuie pour ouvrir Shamma et les voir.',
    };
    _winToast(title, body);
    if (!_supported) return;
    final id = daysLeft == 1 ? 10 : 11;
    await _plugin.show(
      id, title, body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          'hit_expiring',
          'Expirations de hits',
          channelDescription: 'Alertes avant expiration des comptes IPTV',
          importance: daysLeft == 1 ? Importance.high : Importance.defaultImportance,
          priority: daysLeft == 1 ? Priority.high : Priority.defaultPriority,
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
