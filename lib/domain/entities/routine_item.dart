/// Domain entity for a RoutineMate routine item (from Lab 10 plan).
class RoutineItem {
  const RoutineItem({
    required this.id,
    required this.userId,
    required this.title,
    required this.time,
    required this.repeatDays,
    required this.category,
    this.isActive = true,
    this.endTime,
    this.durationMinutes = 30,
    this.deadline,
    this.emoji = '🌿',
    this.remind = true,
  });

  final String id;
  final String userId;
  final String title;
  final String time;
  final List<String> repeatDays;
  final String category;
  final bool isActive;
  final String? endTime;
  final int durationMinutes;
  final DateTime? deadline;
  final String emoji;

  /// Whether to notify the user at the start time and before the deadline.
  final bool remind;

  static const weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  /// Parses "6:11 PM", "06:11 PM" or "18:11" into minutes after midnight.
  static int? parseMinutes(String text) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})\s*([AaPp][Mm])?$')
        .firstMatch(text.trim());
    if (match == null) return null;
    var hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    final period = match.group(3)?.toUpperCase();
    if (period == 'PM' && hour != 12) hour += 12;
    if (period == 'AM' && hour == 12) hour = 0;
    return hour * 60 + minute;
  }
}
