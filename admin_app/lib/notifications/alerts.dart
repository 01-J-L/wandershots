import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:workmanager/workmanager.dart';

import '../api/api_client.dart';

/// Phone alerts for new bookings and upcoming sessions.
///
/// Everything comes from your own website (GET /api/admin/notifications/feed):
/// no Firebase or other push service. While the app is open it checks every
/// minute; when it is closed Android runs a background check about every
/// 15 minutes (the shortest interval Android allows). Session reminders are
/// scheduled on the phone, so they fire on time even with no connection.
class Alerts {
  Alerts._();

  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _initialized = false;
  static Timer? _foregroundTimer;

  static const _taskName = 'booking-alerts';
  static const _lastIdKey = 'alerts_last_booking_id';
  static const bookingsPrefKey = 'alerts_new_bookings';
  static const remindersPrefKey = 'alerts_reminders';

  /// Reminder notification ids start here so they never clash with booking ids.
  static const _reminderBase = 1000000;

  /// Wait 0 ms, then vibrate for 2 seconds.
  static final _vibrate2s = Int64List.fromList([0, 2000]);

  /// Max importance + high priority = heads-up popup at the top of the screen.
  /// (Android fixes a channel's sound/vibration when it is first created, so a
  /// change to these settings needs a new channel id.)
  static NotificationDetails _details(String channelId, String channelName, String description) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: description,
          importance: Importance.max,
          priority: Priority.high,
          enableVibration: true,
          vibrationPattern: _vibrate2s,
          playSound: true,
          category: AndroidNotificationCategory.reminder,
          visibility: NotificationVisibility.public,
          ticker: channelName,
        ),
        iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true, presentBanner: true),
      );

  static NotificationDetails get _bookingDetails =>
      _details('new_bookings_v1', 'New bookings', 'A client booked a session on the website');

  static NotificationDetails get _reminderDetails =>
      _details('session_reminders_v1', 'Session reminders', 'Upcoming confirmed sessions');

  static void Function(int bookingId)? _onTap;

  /// Sets up the plugin. Safe to call more than once and from the background task.
  static Future<void> init({void Function(int bookingId)? onTap}) async {
    if (onTap != null) _onTap = onTap;
    if (_initialized) return;
    tzdata.initializeTimeZones();
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
            requestAlertPermission: false, requestSoundPermission: false, requestBadgePermission: false),
      ),
      onDidReceiveNotificationResponse: (r) {
        final id = int.tryParse(r.payload ?? '');
        if (id != null) _onTap?.call(id);
      },
    );
    _initialized = true;
  }

  /// If the app was opened by tapping an alert, the booking id it was about.
  static Future<int?> launchedFromBooking() async {
    final d = await _plugin.getNotificationAppLaunchDetails();
    if (d?.didNotificationLaunchApp != true) return null;
    return int.tryParse(d?.notificationResponse?.payload ?? '');
  }

  static AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// Asks for the notification permission (Android 13+ / iOS). Exact-alarm
  /// access comes from USE_EXACT_ALARM in the manifest, so there is no second
  /// prompt; if a phone still refuses it, reminders fall back to inexact timing.
  static Future<bool> requestPermissions() async {
    var ok = true;
    if (defaultTargetPlatform == TargetPlatform.android) {
      ok = await _android?.requestNotificationsPermission() ?? true;
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      ok = await _plugin
              .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
              ?.requestPermissions(alert: true, sound: true, badge: true) ??
          true;
    }
    return ok;
  }

  /// Called after login: ask permission, check now, then keep checking.
  static Future<void> start() async {
    await init();
    await requestPermissions();
    unawaited(sync());
    _foregroundTimer?.cancel();
    _foregroundTimer = Timer.periodic(const Duration(minutes: 1), (_) => sync());
    try {
      await Workmanager().initialize(alertsBackgroundTask);
      await Workmanager().registerPeriodicTask(
        _taskName,
        _taskName,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } catch (e) {
      debugPrint('Background alerts unavailable: $e');
    }
  }

  /// Called on logout: stop checking and remove scheduled reminders.
  static Future<void> stop() async {
    _foregroundTimer?.cancel();
    _foregroundTimer = null;
    try {
      await Workmanager().cancelByUniqueName(_taskName);
    } catch (_) {}
    if (_initialized) await _plugin.cancelAll();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_lastIdKey);
  }

  static bool _syncing = false;

  /// Asks the website what's new and shows/schedules alerts. Returns how many
  /// new-booking alerts were shown. Works in the background isolate too: it
  /// reads the server URL and token straight from storage.
  static Future<int> sync() async {
    if (_syncing) return 0;
    _syncing = true;
    try {
      await init();
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final token = await const FlutterSecureStorage().read(key: ApiClient.tokenKey);
      if (token == null) return 0;
      final base = (prefs.getString(ApiClient.baseUrlKey) ?? ApiClient.defaultBaseUrl)
          .replaceAll(RegExp(r'/+$'), '');
      final lastId = prefs.getInt(_lastIdKey);
      final uri = Uri.parse('$base/api/admin/notifications/feed')
          .replace(queryParameters: lastId == null ? null : {'after_id': '$lastId'});
      final res = await http.get(uri, headers: {'Authorization': 'Bearer $token', 'Accept': 'application/json'})
          .timeout(const Duration(seconds: 25));
      if (res.statusCode != 200) return 0;
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;

      var shown = 0;
      if (prefs.getBool(bookingsPrefKey) ?? true) {
        final fresh = List<Map<String, dynamic>>.from(data['new_bookings'] ?? const []);
        for (final b in fresh) {
          await _plugin.show(
            id: (b['id'] as int) % _reminderBase,
            title: 'New booking: ${b['customer_name'] ?? 'Client'}',
            body: [b['service_type'], b['package_selected'], _when(b['date'], b['time'])]
                .where((s) => s != null && '$s'.isNotEmpty)
                .join(' · '),
            notificationDetails: _bookingDetails,
            payload: '${b['id']}',
          );
          shown++;
        }
      }
      final latest = data['latest_id'];
      if (latest is int) await prefs.setInt(_lastIdKey, latest);

      await _scheduleReminders(
          List<Map<String, dynamic>>.from(data['upcoming'] ?? const []), prefs.getBool(remindersPrefKey) ?? true);
      return shown;
    } catch (e) {
      debugPrint('Alert check failed: $e');
      return 0;
    } finally {
      _syncing = false;
    }
  }

  /// Replaces all scheduled reminders with fresh ones: 1 day and 1 hour before
  /// each confirmed (scheduled) session in the next week.
  static Future<void> _scheduleReminders(List<Map<String, dynamic>> upcoming, bool enabled) async {
    for (final p in await _plugin.pendingNotificationRequests()) {
      if (p.id >= _reminderBase) await _plugin.cancel(id: p.id);
    }
    if (!enabled) return;
    final exact = defaultTargetPlatform != TargetPlatform.android ||
        (await _android?.canScheduleExactNotifications() ?? false);
    final now = DateTime.now();
    for (final u in upcoming) {
      final start = DateTime.tryParse('${u['start']}');
      final id = u['id'];
      if (start == null || id is! int) continue;
      final offsets = {1: const Duration(days: 1), 2: const Duration(hours: 1)};
      for (final e in offsets.entries) {
        final at = start.subtract(e.value);
        if (!at.isAfter(now.add(const Duration(seconds: 30)))) continue;
        await _plugin.zonedSchedule(
          id: _reminderBase + id * 2 + e.key,
          title: e.key == 1 ? 'Session tomorrow: ${u['customer_name'] ?? ''}' : 'Session in 1 hour: ${u['customer_name'] ?? ''}',
          body: [u['service_type'], _clock(start), u['location']]
              .where((s) => s != null && '$s'.isNotEmpty)
              .join(' · '),
          scheduledDate: tz.TZDateTime.from(at, tz.UTC),
          notificationDetails: _reminderDetails,
          androidScheduleMode:
              exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
          payload: '$id',
        );
      }
    }
  }

  /// Shows a sample alert so you can feel the vibration and see the popup.
  static Future<void> showTest() async {
    await init();
    await requestPermissions();
    await _plugin.show(
      id: _reminderBase - 1,
      title: 'Test alert',
      body: 'This is how new bookings and reminders will look.',
      notificationDetails: _bookingDetails,
    );
  }

  static String _when(Object? date, Object? time) => [date, time].where((s) => s != null && '$s'.isNotEmpty).join(' ');

  static String _clock(DateTime d) {
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  }
}

/// Runs in a background isolate when Android wakes the app (about every 15 min).
@pragma('vm:entry-point')
void alertsBackgroundTask() {
  Workmanager().executeTask((task, input) async {
    WidgetsFlutterBinding.ensureInitialized();
    await Alerts.sync();
    return true;
  });
}
