import '../entities/reminder.dart';
import '../entities/routine_item.dart';

/// Deadline reminders arrive at this hour.
const _deadlineHour = 9;

/// Every reminder [routines] need, starting from [now].
List<Reminder> planReminders(Iterable<RoutineItem> routines, DateTime now) => [
  for (final routine in routines)
    if (routine.remind) ...[
      ..._startReminders(routine, now),
      ..._deadlineReminders(routine, now),
    ],
];

/// One reminder that repeats daily, or one per weekday that repeats weekly.
Iterable<Reminder> _startReminders(RoutineItem routine, DateTime now) sync* {
  final minutes = RoutineItem.parseMinutes(routine.time);
  if (minutes == null) return;

  final weekdays = {
    for (final day in routine.repeatDays)
      if (RoutineItem.weekdayNames.contains(day))
        RoutineItem.weekdayNames.indexOf(day) + 1,
  };
  final everyDay = weekdays.length == 7;
  final endTime = routine.endTime;
  for (final int? weekday in everyDay ? const <int?>[null] : weekdays) {
    yield Reminder(
      key: '${routine.id}|start|${weekday ?? 'daily'}',
      title: '${routine.emoji} ${routine.title}',
      body: endTime == null
          ? "It's time to start."
          : "It's time to start. Ends at $endTime.",
      at: _next(now, minutes, weekday),
      repeat: everyDay ? ReminderRepeat.daily : ReminderRepeat.weekly,
    );
  }
}

/// The day before and on the day, leaving out any that have already passed.
Iterable<Reminder> _deadlineReminders(RoutineItem routine, DateTime now) sync* {
  final deadline = routine.deadline;
  if (deadline == null) return;
  for (final (daysBefore, body) in const [
    (1, 'Deadline tomorrow'),
    (0, 'Deadline today'),
  ]) {
    final at = DateTime(
      deadline.year,
      deadline.month,
      deadline.day - daysBefore,
      _deadlineHour,
    );
    if (!at.isAfter(now)) continue;
    yield Reminder(
      key: '${routine.id}|deadline|$daysBefore',
      title: '${routine.emoji} ${routine.title}',
      body: body,
      at: at,
    );
  }
}

/// The first time after [now] that is [minutes] after midnight, on [weekday]
/// if given.
DateTime _next(DateTime now, int minutes, int? weekday) {
  var day = 0;
  while (true) {
    final at = DateTime(now.year, now.month, now.day + day++, 0, minutes);
    if (at.isAfter(now) && (weekday == null || at.weekday == weekday)) {
      return at;
    }
  }
}
