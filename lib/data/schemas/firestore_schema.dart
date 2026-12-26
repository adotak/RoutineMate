/// Firestore collection and field schema for RoutineMate (Lab 10 data plan).
abstract final class FirestoreSchema {
  // Collections
  static const String usersCollection = 'users';
  static const String routinesCollection = 'routines';
  static const String completionsCollection = 'completions';

  // users fields
  static const String userName = 'name';
  static const String userEmail = 'email';

  // routines fields
  static const String routineUserId = 'userId';
  static const String routineTitle = 'title';
  static const String routineTime = 'time';
  static const String routineRepeatDays = 'repeatDays';
  static const String routineCategory = 'category';
  static const String routineIsActive = 'isActive';
  static const String routineId = 'routineId';
  static const String routineEndTime = 'endTime';
  static const String routineDurationMinutes = 'durationMinutes';
  static const String routineDeadline = 'deadline';
  static const String routineEmoji = 'emoji';
  static const String routineRemind = 'remind';
  static const String routineUpdatedAt = 'updatedAt';

  /// Routine documents are keyed by owner and routine, so two users never
  /// share a document ID.
  static String routineDocId(String userId, String routineId) =>
      '${userId}_$routineId';

  // completions fields
  static const String completionRoutineId = 'routineId';
  static const String completionUserId = 'userId';
  static const String completionDate = 'date';
  static const String completionIsDone = 'isDone';
}
