import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:routinemate/data/datasources/firestore_routine_datasource.dart';
import 'package:routinemate/data/models/routine_item_model.dart';
import 'package:routinemate/data/repositories/firestore_routine_repository_impl.dart';
import 'package:routinemate/domain/entities/auth_user.dart';
import 'package:routinemate/domain/entities/routine_item.dart';
import 'package:routinemate/domain/repositories/auth_repository.dart';
import 'package:routinemate/domain/repositories/routine_repository.dart';
import 'package:routinemate/domain/services/reminder_service.dart';
import 'package:routinemate/main.dart';
import 'package:routinemate/presentation/screens/routine_mate_app.dart';
import 'package:routinemate/presentation/widgets/bold_ui.dart';

const _everyDay = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

RoutineItemModel routine(String id, String userId, String title) =>
    RoutineItemModel(
      id: id,
      userId: userId,
      title: title,
      time: '08:00 AM',
      repeatDays: _everyDay,
      category: 'Study',
    );

/// Signed in as [uid] from the start, like a restored Firebase session. With no
/// [uid], signing in uses the email as the uid.
class FakeAuth implements AuthRepository {
  FakeAuth(this.uid);
  String? uid;

  @override
  AuthUser? get currentUser =>
      uid == null ? null : AuthUser(uid: uid!, email: 'student@test.dev');

  @override
  Future<AuthUser> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    uid ??= email;
    return currentUser!;
  }

  @override
  Future<void> signOut() async => uid = null;
}

/// Fails every call while [offline] is true. [gate], if set, holds saves open.
class FlakyRepository implements RoutineRepository {
  final Map<String, RoutineItem> stored = {};
  bool offline = false;
  int saveCalls = 0;
  Completer<void>? gate;

  void _check() {
    if (offline) {
      throw const RoutineSyncException('Could not reach the server.');
    }
  }

  @override
  Future<List<RoutineItem>> fetchRoutines(String userId) async {
    _check();
    return stored.values.where((item) => item.userId == userId).toList();
  }

  @override
  Future<void> saveRoutine(RoutineItem routine) async {
    saveCalls++;
    await gate?.future;
    _check();
    stored[routine.id] = routine;
  }

  @override
  Future<void> deleteRoutine({
    required String userId,
    required String routineId,
  }) async {
    _check();
    stored.remove(routineId);
  }
}

Future<void> pumpSignedIn(
  WidgetTester tester,
  RoutineRepository repo, {
  ReminderService? reminders,
}) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    RoutineMateRoot(
      authRepository: FakeAuth('u1'),
      routineRepository: repo,
      reminders: reminders,
    ),
  );
  await settle(tester);
}

/// The garden animates forever, so pumpAndSettle() would never return.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> fillAndSave(WidgetTester tester, String title) async {
  await tester.tap(find.byTooltip('Add routine'));
  await settle(tester);
  await tester.enterText(find.byKey(const Key('routineTitleField')), title);
  await tester.tap(find.byKey(const Key('routineTimeField')));
  await settle(tester);
  await tester.tap(find.text('OK'));
  await settle(tester);
  await tapSave(tester);
}

Future<void> tapSave(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.text('Save Routine'),
    300,
    scrollable: find
        .descendant(
          of: find.byType(AddEditRoutineScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.tap(find.text('Save Routine'));
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Firestore data source', () {
    late FakeFirebaseFirestore firestore;
    late FirestoreRoutineRepositoryImpl repository;

    setUp(() {
      firestore = FakeFirebaseFirestore();
      repository = FirestoreRoutineRepositoryImpl(
        dataSource: FirestoreRoutineDataSource(firestore: firestore),
      );
    });

    test('saves a routine and reads it back', () async {
      final deadline = DateTime(2026, 12, 25);
      await repository.saveRoutine(
        RoutineItem(
          id: 'r1',
          userId: 'u1',
          title: 'Gym',
          time: '06:00 AM',
          endTime: '07:00 AM',
          durationMinutes: 60,
          repeatDays: const ['Mon', 'Thu'],
          category: 'Health',
          deadline: deadline,
          emoji: '🏃',
        ),
      );

      final doc = await firestore.collection('routines').doc('u1_r1').get();
      expect(doc.data()!['userId'], 'u1');
      expect(doc.data()!['updatedAt'], isA<Timestamp>());

      final loaded = (await repository.fetchRoutines('u1')).single;
      expect(loaded.id, 'r1');
      expect(loaded.title, 'Gym');
      expect(loaded.endTime, '07:00 AM');
      expect(loaded.repeatDays, ['Mon', 'Thu']);
      expect(loaded.deadline, deadline);
      expect(loaded.emoji, '🏃');
    });

    test('only returns the signed-in user\'s routines', () async {
      await repository.saveRoutine(routine('r1', 'u1', 'Mine'));
      await repository.saveRoutine(routine('r1', 'u2', 'Theirs'));

      final titles = (await repository.fetchRoutines('u1')).map((r) => r.title);
      expect(titles, ['Mine']);
    });

    test('deletes a routine', () async {
      await repository.saveRoutine(routine('r1', 'u1', 'Gym'));
      await repository.deleteRoutine(userId: 'u1', routineId: 'r1');
      expect(await repository.fetchRoutines('u1'), isEmpty);
    });
  });

  group('Cloud routines in the app', () {
    testWidgets('are shown after sign-in', (tester) async {
      final repo = FlakyRepository()
        ..stored['r1'] = routine('r1', 'u1', 'Cloud routine');
      await pumpSignedIn(tester, repo);
      expect(find.text('Cloud routine'), findsWidgets);
    });

    testWidgets('load error shows a message, and Retry recovers', (
      tester,
    ) async {
      final repo = FlakyRepository()
        ..offline = true
        ..stored['r1'] = routine('r1', 'u1', 'Cloud routine');
      await pumpSignedIn(tester, repo);
      expect(find.text('Could not reach the server.'), findsOneWidget);
      expect(find.text('Cloud routine'), findsNothing);

      repo.offline = false;
      await tester.ensureVisible(find.text('Retry'));
      await tester.pump();
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(find.text('Could not reach the server.'), findsNothing);
      expect(find.text('Cloud routine'), findsWidgets);
    });

    testWidgets('Save shows progress and ignores repeated taps', (
      tester,
    ) async {
      final repo = FlakyRepository()..gate = Completer<void>();
      await pumpSignedIn(tester, repo);
      await fillAndSave(tester, 'Read 20 pages');

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Save Routine'), findsNothing);
      await tester.tap(
        find.byType(CircularProgressIndicator),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(repo.saveCalls, 1);

      repo.gate!.complete();
      await settle(tester);
      expect(repo.stored.values.single.title, 'Read 20 pages');
      expect(repo.stored.values.single.userId, 'u1');
      expect(find.text('Routine added and saved to the cloud'), findsOneWidget);
    });

    testWidgets('failed save keeps the form, and retrying saves once', (
      tester,
    ) async {
      final repo = FlakyRepository();
      await pumpSignedIn(tester, repo);
      repo.offline = true;
      await fillAndSave(tester, 'Read 20 pages');
      await settle(tester);

      expect(
        find.text('Not saved. Could not reach the server.'),
        findsOneWidget,
      );
      expect(repo.stored, isEmpty);
      // The message must be on screen, not below the fold of the form.
      final box = tester.getRect(
        find.text('Not saved. Could not reach the server.'),
      );
      expect(box.bottom, lessThan(2532 / 3));

      repo.offline = false;
      await tapSave(tester);
      await settle(tester);
      expect(repo.stored.length, 1);
      expect(find.text('Routine added and saved to the cloud'), findsOneWidget);
    });

    testWidgets('failed delete puts the routine back', (tester) async {
      final repo = FlakyRepository()
        ..stored['r1'] = routine('r1', 'u1', 'Cloud routine');
      await pumpSignedIn(tester, repo);
      await tester.tap(find.text('Routines'));
      await settle(tester);
      repo.offline = true;
      await tester.tap(find.byTooltip('Delete').first);
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settle(tester);

      expect(
        find.text('"Cloud routine" not deleted. Could not reach the server.'),
        findsOneWidget,
      );
      expect(find.text('Cloud routine'), findsWidgets);
    });
  });

  testWidgets('accounts on one phone keep their own ticks and history', (
    tester,
  ) async {
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final demoRoutine = RoutineData(
      id: 'demo-1',
      title: 'Demo routine',
      time: '08:00 AM',
      repeatDays: _everyDay,
      category: 'Study',
    );
    SharedPreferences.setMockInitialValues({
      'routinemate_routines': jsonEncode([demoRoutine.toJson()]),
      'routinemate_daily_history': jsonEncode({
        yesterday.toIso8601String().substring(0, 10): 91,
      }),
    });
    final repo = FlakyRepository()
      ..stored['a1'] = routine('a1', 'ali@test.dev', 'Ali one')
      ..stored['a2'] = routine('a2', 'ali@test.dev', 'Ali two');

    Future<void> signIn({String? email}) async {
      if (email != null) {
        await tester.enterText(find.byKey(const Key('emailField')), email);
        await tester.enterText(
          find.byKey(const Key('passwordField')),
          'test-only',
        );
      }
      await tester.ensureVisible(find.text('Sign In'));
      await tester.tap(find.text('Sign In'));
      await settle(tester);
    }

    Future<void> openTab(String name) async {
      await tester.tap(
        find.descendant(of: find.byType(BoldNavBar), matching: find.text(name)),
      );
      await settle(tester);
    }

    Future<void> tick(String title) async {
      await tester.ensureVisible(find.text(title));
      await settle(tester);
      await tester.tap(find.text(title));
      await settle(tester);
    }

    Future<void> signOut() async {
      await openTab('Today');
      // Ticking scrolled the page down; the button is at the top.
      await tester.drag(find.byType(ListView).first, const Offset(0, 2000));
      await settle(tester);
      await tester.tap(find.byTooltip('Sign out'));
      await settle(tester);
      // Wait for the "Signed out" message, which covers the Sign In button.
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
    }

    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RoutineMateRoot(authRepository: FakeAuth(null), routineRepository: repo),
    );
    await settle(tester);

    // The demo user has history and ticks their only routine.
    await signIn();
    await tick('Demo routine');
    await openTab('Progress');
    expect(find.text('91'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    await signOut();

    // Ali sees none of that, and ticks one of two routines.
    await signIn(email: 'ali@test.dev');
    await openTab('Progress');
    expect(find.text('91'), findsNothing);
    expect(find.text('0%'), findsOneWidget);
    await openTab('Today');
    await tick('Ali one');
    await openTab('Progress');
    expect(find.text('50%'), findsOneWidget);
    await signOut();

    // The demo user's progress is untouched.
    await signIn();
    await openTab('Progress');
    expect(find.text('91'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    await signOut();

    // And so is Ali's.
    await signIn(email: 'ali@test.dev');
    await openTab('Progress');
    expect(find.text('91'), findsNothing);
    expect(find.text('50%'), findsOneWidget);
  });
}
