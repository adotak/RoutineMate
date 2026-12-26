import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/entities/routine_item.dart';
import '../schemas/firestore_schema.dart';

class RoutineItemModel extends RoutineItem {
  const RoutineItemModel({
    required super.id,
    required super.userId,
    required super.title,
    required super.time,
    required super.repeatDays,
    required super.category,
    super.isActive,
    super.endTime,
    super.durationMinutes,
    super.deadline,
    super.emoji,
    super.remind,
  });

  factory RoutineItemModel.fromEntity(RoutineItem item) => RoutineItemModel(
    id: item.id,
    userId: item.userId,
    title: item.title,
    time: item.time,
    repeatDays: item.repeatDays,
    category: item.category,
    isActive: item.isActive,
    endTime: item.endTime,
    durationMinutes: item.durationMinutes,
    deadline: item.deadline,
    emoji: item.emoji,
    remind: item.remind,
  );

  /// [id] is the document ID; the routine's own ID is stored in the document.
  factory RoutineItemModel.fromMap(String id, Map<String, dynamic> map) {
    final deadline = map[FirestoreSchema.routineDeadline];
    return RoutineItemModel(
      id: map[FirestoreSchema.routineId] as String? ?? id,
      userId: map[FirestoreSchema.routineUserId] as String? ?? '',
      title: map[FirestoreSchema.routineTitle] as String? ?? '',
      time: map[FirestoreSchema.routineTime] as String? ?? '',
      repeatDays: List<String>.from(
        map[FirestoreSchema.routineRepeatDays] as List? ?? const [],
      ),
      category: map[FirestoreSchema.routineCategory] as String? ?? 'Study',
      isActive: map[FirestoreSchema.routineIsActive] as bool? ?? true,
      endTime: map[FirestoreSchema.routineEndTime] as String?,
      durationMinutes:
          (map[FirestoreSchema.routineDurationMinutes] as num?)?.toInt() ?? 30,
      deadline: switch (deadline) {
        Timestamp t => t.toDate(),
        String s => DateTime.tryParse(s),
        _ => null,
      },
      emoji: map[FirestoreSchema.routineEmoji] as String? ?? '🌿',
      remind: map[FirestoreSchema.routineRemind] as bool? ?? true,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      FirestoreSchema.routineId: id,
      FirestoreSchema.routineUserId: userId,
      FirestoreSchema.routineTitle: title,
      FirestoreSchema.routineTime: time,
      FirestoreSchema.routineRepeatDays: repeatDays,
      FirestoreSchema.routineCategory: category,
      FirestoreSchema.routineIsActive: isActive,
      FirestoreSchema.routineEndTime: endTime,
      FirestoreSchema.routineDurationMinutes: durationMinutes,
      FirestoreSchema.routineDeadline: deadline == null
          ? null
          : Timestamp.fromDate(deadline!),
      FirestoreSchema.routineEmoji: emoji,
      FirestoreSchema.routineRemind: remind,
    };
  }
}
