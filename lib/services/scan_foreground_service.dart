// ignore_for_file: avoid_print
import 'dart:io' show Platform;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Handler du service foreground. Le but n'est PAS d'exécuter le scan dans un
/// isolate séparé (Shamma a toute sa logique dans le main isolate), mais
/// d'empêcher Android de tuer l'app en background / Doze Mode.
///
/// Tant que ce service tourne avec sa notification persistante, Android traite
/// l'app comme "foreground" et ne suspend ni les sockets ni les timers Dart.
@pragma('vm:entry-point')
void scanTaskCallback() {
  FlutterForegroundTask.setTaskHandler(_ScanTaskHandler());
}

class _ScanTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    // Service démarré — rien de spécial à faire, le main isolate continue
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Appelé périodiquement selon eventAction. Rien à faire ici.
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    // Service arrêté
  }
}

/// Façade statique pour démarrer/arrêter le service depuis les écrans de scan.
class ScanForegroundService {
  static bool _initialized = false;

  /// Initialise la config du service. À appeler une seule fois.
  static Future<void> init() async {
    if (_initialized || !Platform.isAndroid) return;
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'shamma_scan_channel',
        channelName: 'Shamma Scan',
        channelDescription:
            'Garde le scan actif quand l\'écran est éteint',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        showWhen: false,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
    _initialized = true;
  }

  /// Démarre le service avec une notification persistante.
  /// À appeler au début du scan.
  static Future<void> start({
    String title = 'Scan en cours',
    String body = 'Shamma Scanner continue en arrière-plan',
  }) async {
    if (!Platform.isAndroid) return;
    await init();

    // Demander la permission notifications (Android 13+)
    final notifPerm = await FlutterForegroundTask.checkNotificationPermission();
    if (notifPerm != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }

    // Demander exemption batterie
    if (!await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    }

    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: body,
      );
      return;
    }

    await FlutterForegroundTask.startService(
      serviceId: 2026,
      notificationTitle: title,
      notificationText: body,
      callback: scanTaskCallback,
    );
  }

  /// Met à jour la notification (ex: progression du scan).
  static Future<void> update({
    required String title,
    required String body,
  }) async {
    if (!Platform.isAndroid) return;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: body,
      );
    }
  }

  /// Arrête le service. À appeler à la fin du scan.
  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  }
}
