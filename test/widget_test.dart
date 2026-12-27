import 'package:flutter/widgets.dart';

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:routinemate/data/models/routine_completion_model.dart';
import 'package:routinemate/data/models/routine_item_model.dart';
import 'package:routinemate/data/schemas/firestore_schema.dart';
import 'package:routinemate/main.dart';
import 'package:routinemate/presentation/screens/routine_mate_app.dart';

/// Pumps the app on a phone-sized screen (390 x 844), like a real device.
Future<void> pumpPhone(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const RoutineMateRoot());
}

Future<void> tapSignIn(WidgetTester tester) async {
  await tester.ensureVisible(find.text('Sign In'));
  await tester.tap(find.text('Sign In'));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('RoutineData keeps its id and fields through JSON', () {
    final routine = RoutineData(
      title: 'Gym',
      time: '06:00 AM',
      endTime: '07:00 AM',
      repeatDays: const ['Mon', 'Thu'],
      category: 'Health',
      durationMinutes: 60,
      deadline: DateTime(2026, 12, 25),
    );

    final decoded = RoutineData.fromJson(
      jsonDecode(jsonEncode(routine.toJson())) as Map<String, dynamic>,
    );

    expect(decoded.id, routine.id);
    expect(decoded.title, 'Gym');
    expect(decoded.endTime, '07:00 AM');
    expect(decoded.repeatDays, ['Mon', 'Thu']);
    expect(decoded.durationMinutes, 60);
    expect(decoded.deadline, DateTime(2026, 12, 25));
  });

  test('RoutineData.occursOn matches only its repeat days', () {
    final routine = RoutineData(
      title: 'Gym',
      time: '06:00 AM',
      repeatDays: const ['Mon', 'Wed'],
      category: 'Health',
    );

    expect(routine.occursOn(DateTime(2026, 12, 21)), isTrue); // Monday
    expect(routine.occursOn(DateTime(2026, 12, 22)), isFalse); // Tuesday
    expect(routine.occursOn(DateTime(2026, 12, 23)), isTrue); // Wednesday
  });

  test('RoutineData.minutesOfDay parses 12-hour times for sorting', () {
    RoutineData at(String time) => RoutineData(
      title: 't',
      time: time,
      repeatDays: const ['Mon'],
      category: 'Study',
    );

    expect(at('12:05 AM').minutesOfDay, 5);
    expect(at('08:00 AM').minutesOfDay, 480);
    expect(at('12:30 PM').minutesOfDay, 750);
    expect(at('6:11 PM').minutesOfDay, 1091);
  });

  testWidgets('Saved routines are restored after sign in', (tester) async {
    final saved = RoutineData(
      title: 'Read 10 pages',
      time: '09:00 PM',
      repeatDays: const ['Mon'],
      category: 'Personal',
    );
    SharedPreferences.setMockInitialValues({
      'routinemate_routines': jsonEncode([saved.toJson()]),
    });

    await pumpPhone(tester);
    await tapSignIn(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Routines'));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Read 10 pages'), findsWidgets);
  });

  testWidgets('RoutineMate welcome screen renders', (tester) async {
    await pumpPhone(tester);

    expect(find.text('RoutineMate'), findsOneWidget);
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
  });

  testWidgets('Sign in opens navigable Today screen', (tester) async {
    await pumpPhone(tester);

    await tester.enterText(
      find.byKey(const Key('emailField')),
      'student@uetpeshawar.edu.pk',
    );
    await tester.enterText(
      find.byKey(const Key('passwordField')),
      'student123',
    );
    await tapSignIn(tester);
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Today'), findsWidgets);
    expect(find.text('Routines'), findsOneWidget);
    expect(find.text('Progress'), findsOneWidget);
  });

  testWidgets('Empty sign-in fields show validation feedback', (tester) async {
    await pumpPhone(tester);

    await tester.enterText(find.byKey(const Key('emailField')), '');
    await tester.enterText(find.byKey(const Key('passwordField')), '');
    await tapSignIn(tester);
    await tester.pump();

    expect(find.text('University email is required'), findsOneWidget);
    expect(find.text('Password is required'), findsOneWidget);
  });

  test('RoutineItemModel round-trips with FirestoreSchema', () {
    const item = RoutineItemModel(
      id: 'r1',
      userId: 'u1',
      title: 'CS-314 Lecture',
      time: '08:30 AM',
      repeatDays: ['Mon', 'Wed'],
      category: 'Study',
    );

    final map = item.toMap();
    expect(map[FirestoreSchema.routineTitle], 'CS-314 Lecture');

    final decoded = RoutineItemModel.fromMap('r1', map);
    expect(decoded.userId, 'u1');
    expect(decoded.repeatDays, ['Mon', 'Wed']);
    expect(decoded.isActive, true);
  });

  test('RoutineCompletionModel round-trips with FirestoreSchema', () {
    const record = RoutineCompletionModel(
      id: 'c1',
      routineId: 'r1',
      userId: 'u1',
      date: '2026-12-01',
      isDone: true,
    );

    final map = record.toMap();
    expect(map[FirestoreSchema.completionIsDone], true);

    final decoded = RoutineCompletionModel.fromMap('c1', map);
    expect(decoded.routineId, 'r1');
    expect(decoded.date, '2026-12-01');
  });

  testWidgets('without Firebase, only the demo login is accepted', (
    tester,
  ) async {
    await pumpPhone(tester);
    await tester.enterText(
      find.byKey(const Key('emailField')),
      'someone@example.com',
    );
    await tapSignIn(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining('Sign-in is unavailable'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
  });
}
