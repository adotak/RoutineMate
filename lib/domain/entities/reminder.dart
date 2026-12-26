enum ReminderRepeat { never, daily, weekly }

/// A notification to show at [at], and again after that if [repeat] says so.
class Reminder {
  const Reminder({
    required this.key,
    required this.title,
    required this.body,
    required this.at,
    this.repeat = ReminderRepeat.never,
  });

  /// Stays the same when a routine is edited, so the new reminder replaces the
  /// old one.
  final String key;
  final String title;
  final String body;
  final DateTime at;
  final ReminderRepeat repeat;
}
