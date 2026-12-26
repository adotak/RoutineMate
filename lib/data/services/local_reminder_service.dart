import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../../domain/entities/reminder.dart';
import '../../domain/services/reminder_service.dart';

/// Android notifications, scheduled on the phone itself. They need no internet
/// and arrive even when the app is closed.
class LocalReminderService implements ReminderService {
  final _plugin = FlutterLocalNotificationsPlugin();

  static const _focusId = 0;

  static const _routineDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'routines',
      'Routines and deadlines',
      channelDescription: 'When a routine starts or a deadline is close',
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.reminder,
      // Clears itself after a day, so an unread "Deadline tomorrow" is gone
      // by the time "Deadline today" arrives.
      timeoutAfter: 24 * 60 * 60 * 1000,
    ),
  );
  static const _focusDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'focus',
      'Focus timer',
      channelDescription: 'When a focus session ends',
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.alarm,
    ),
  );

  Future<void>? _ready;
  Future<void> _queue = Future.value();

  AndroidFlutterLocalNotificationsPlugin get _android => _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >()!;

  @override
  Future<bool> isAllowed() => _run(
    false,
    () async => await _android.areNotificationsEnabled() ?? false,
  );

  @override
  Future<bool> requestPermission() => _run(
    false,
    () async => await _android.requestNotificationsPermission() ?? false,
  );

  @override
  Future<void> openSettings() =>
      _run(null, () => _plugin.openAppNotificationSettings());

  @override
  Future<void> setRoutineReminders(List<Reminder> reminders) =>
      _run(null, () async {
        final wanted = {for (final r in reminders) _idFor(r.key): r};
        for (final old in await _plugin.pendingNotificationRequests()) {
          if (old.id != _focusId && !wanted.containsKey(old.id)) {
            await _plugin.cancel(id: old.id);
          }
        }
        final mode = await _scheduleMode();
        for (final MapEntry(key: id, value: reminder) in wanted.entries) {
          await _plugin.zonedSchedule(
            id: id,
            title: reminder.title,
            body: reminder.body,
            scheduledDate: _local(reminder.at),
            notificationDetails: _routineDetails,
            androidScheduleMode: mode,
            matchDateTimeComponents: switch (reminder.repeat) {
              ReminderRepeat.never => null,
              ReminderRepeat.daily => DateTimeComponents.time,
              ReminderRepeat.weekly => DateTimeComponents.dayOfWeekAndTime,
            },
          );
        }
      });

  @override
  Future<void> setFocusEnd(DateTime at) => _run(
    null,
    () async => _plugin.zonedSchedule(
      id: _focusId,
      title: 'Focus session complete',
      body: 'Well done. Time for a break.',
      scheduledDate: _local(at),
      notificationDetails: _focusDetails,
      androidScheduleMode: await _scheduleMode(),
    ),
  );

  @override
  Future<void> cancelFocusEnd() =>
      _run(null, () => _plugin.cancel(id: _focusId));

  @override
  Future<void> clear() => _run(null, _plugin.cancelAll);

  Future<void> _setUp() async {
    tz.initializeTimeZones();
    try {
      final zone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(zone.identifier));
    } catch (e) {
      // UTC still gives the right moment, except across a clock change.
      debugPrint('Reminders: unknown time zone, using UTC. $e');
    }
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_notification'),
      ),
    );
  }

  /// Runs one call at a time, in order, so two quick changes can't leave a mix
  /// of old and new reminders. Problems are logged, never thrown.
  Future<T> _run<T>(T ifFailed, Future<T> Function() action) {
    final result = _queue.then((_) async {
      try {
        await (_ready ??= _setUp());
        return await action();
      } catch (e) {
        debugPrint('Reminders: $e');
        return ifFailed;
      }
    });
    _queue = result;
    return result;
  }

  /// On time to the minute if the phone allows it, otherwise a little late.
  Future<AndroidScheduleMode> _scheduleMode() async =>
      await _android.canScheduleExactNotifications() ?? false
      ? AndroidScheduleMode.exactAllowWhileIdle
      : AndroidScheduleMode.inexactAllowWhileIdle;

  /// The same moment in the phone's own time zone.
  tz.TZDateTime _local(DateTime at) => tz.TZDateTime.from(at, tz.local);

  /// A number for [key] that is the same every time the app runs, which Dart's
  /// own hashCode does not promise. Never [_focusId].
  static int _idFor(String key) {
    var hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return (hash & 0x3fffffff) + 1;
  }
}
