import '../entities/reminder.dart';

/// Shows reminders as phone notifications. Nothing here throws, so a problem
/// with reminders can never stop a routine from being saved.
abstract class ReminderService {
  /// Whether the user lets the app show notifications.
  Future<bool> isAllowed();

  /// Asks the user for permission. Returns their answer.
  Future<bool> requestPermission();

  /// Opens the phone's notification settings for this app.
  Future<void> openSettings();

  /// Replaces every routine and deadline reminder with [reminders].
  Future<void> setRoutineReminders(List<Reminder> reminders);

  /// Shows a notification at [at], when the focus session ends.
  Future<void> setFocusEnd(DateTime at);

  Future<void> cancelFocusEnd();

  /// Cancels everything and clears notifications already showing.
  Future<void> clear();
}
