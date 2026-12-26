import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:routinemate/data/models/routine_item_model.dart';
import 'package:routinemate/domain/entities/reminder.dart';
import 'package:routinemate/domain/entities/routine_item.dart';
import 'package:routinemate/domain/services/reminder_planner.dart';
import 'package:routinemate/domain/services/reminder_service.dart';
import 'package:routinemate/presentation/screens/routine_mate_app.dart';

import 'firestore_routine_test.dart'
    show FlakyRepository, pumpSignedIn, routine, settle, tapSave;

/// Remembers what the app asked for instead of showing notifications.
class FakeReminders implements ReminderService {
  bool allowed = true;
  int timesAsked = 0;
  int timesSettingsOpened = 0;
  List<Reminder> routines = [];
  DateTime? focusEnd;
  int timesCleared = 0;

  @override
  Future<bool> isAllowed() async => allowed;

  @override
  Future<bool> requestPermission() async {
    timesAsked++;
    return allowed;
  }

  @override
  Future<void> openSettings() async => timesSettingsOpened++;

  @override
  Future<void> setRoutineReminders(List<Reminder> reminders) async =>
      routines = reminders;

  @override
  Future<void> setFocusEnd(DateTime at) async => focusEnd = at;

  @override
  Future<void> cancelFocusEnd() async => focusEnd = null;

  @override
  Future<void> clear() async {
    timesCleared++;
    routines = [];
    focusEnd = null;
  }
}

const _everyDay = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

RoutineItem item({
  String id = 'r1',
  String time = '08:00 AM',
  List<String> days = const ['Mon'],
  String? endTime,
  DateTime? deadline,
  bool remind = true,
}) => RoutineItem(
  id: id,
  userId: 'u1',
  title: 'Read',
  time: time,
  repeatDays: days,
  category: 'Study',
  endTime: endTime,
  deadline: deadline,
  emoji: '📖',
  remind: remind,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Reminder rules', () {
    // A Wednesday.
    final now = DateTime(2026, 12, 23, 10);

    test('weekday routines get one weekly reminder per day', () {
      final plan = planReminders([
        item(time: '06:30 PM', days: const ['Mon', 'Wed', 'Fri']),
      ], now);
      expect(plan.map((r) => r.at), [
        DateTime(2026, 12, 28, 18, 30),
        DateTime(2026, 12, 23, 18, 30),
        DateTime(2026, 12, 25, 18, 30),
      ]);
      expect(plan.map((r) => r.repeat).toSet(), {ReminderRepeat.weekly});
      expect(plan.map((r) => r.key).toSet().length, 3);
    });

    test('a start time that has passed today moves to next week', () {
      final plan = planReminders([
        item(time: '09:59 AM', days: const ['Wed']),
      ], now);
      expect(plan.single.at, DateTime(2026, 12, 30, 9, 59));
    });

    test('every-day routines get a single daily reminder', () {
      final later = planReminders([
        item(time: '10:01 AM', days: _everyDay),
      ], now).single;
      expect(later.repeat, ReminderRepeat.daily);
      expect(later.at, DateTime(2026, 12, 23, 10, 1));

      final passed = planReminders([
        item(time: '08:00 AM', days: _everyDay),
      ], now).single;
      expect(passed.at, DateTime(2026, 12, 24, 8));
    });

    test('says what is starting, and when it ends', () {
      final plan = planReminders([
        item(id: 'a'),
        item(id: 'b', endTime: '09:00 AM'),
      ], now);
      expect(plan.first.title, '📖 Read');
      expect(plan.first.body, "It's time to start.");
      expect(plan.last.body, "It's time to start. Ends at 09:00 AM.");
    });

    test('deadlines are announced at 9 AM the day before and on the day', () {
      final plan = planReminders([
        item(days: const [], deadline: DateTime(2026, 12, 31)),
      ], now);
      expect(plan.map((r) => (r.at, r.body)), [
        (DateTime(2026, 12, 30, 9), 'Deadline tomorrow'),
        (DateTime(2026, 12, 31, 9), 'Deadline today'),
      ]);
      expect(plan.map((r) => r.repeat).toSet(), {ReminderRepeat.never});
    });

    test('deadline reminders whose time has passed are left out', () {
      List<String> bodies(DateTime deadline) => planReminders([
        item(days: const [], deadline: deadline),
      ], now).map((r) => r.body).toList();
      expect(bodies(DateTime(2026, 12, 24)), ['Deadline today']);
      expect(bodies(DateTime(2026, 12, 23)), isEmpty);
      expect(bodies(DateTime(2020)), isEmpty);
    });

    test('routines with reminders off, or an unreadable time, get none', () {
      expect(
        planReminders([
          item(remind: false, deadline: DateTime(2026, 12, 31)),
          item(id: 'r2', time: 'soon'),
        ], now),
        isEmpty,
      );
    });
  });

  group('The reminder setting', () {
    test('is saved on the phone and in Firestore', () {
      final off = RoutineData(
        title: 'Gym',
        time: '06:00 AM',
        repeatDays: const ['Mon'],
        category: 'Health',
        remind: false,
      );
      expect(RoutineData.fromJson(off.toJson()).remind, isFalse);
      final stored = RoutineItemModel.fromEntity(off.toItem('u1')).toMap();
      final loaded = RoutineItemModel.fromMap('u1_x', stored);
      expect(RoutineData.fromItem(loaded).remind, isFalse);
    });

    test('is on for routines saved before reminders existed', () {
      expect(RoutineData.fromJson({'title': 'Old'}).remind, isTrue);
      expect(RoutineItemModel.fromMap('x', {'title': 'Old'}).remind, isTrue);
    });
  });

  group('The app', () {
    late FakeReminders reminders;
    late FlakyRepository repo;

    setUp(() {
      reminders = FakeReminders();
      repo = FlakyRepository()..stored['r1'] = routine('r1', 'u1', 'Read');
    });

    Future<void> openEdit(WidgetTester tester) async {
      await tester.tap(find.text('Routines'));
      await settle(tester);
      await tester.tap(find.byTooltip('Edit').first);
      await settle(tester);
    }

    /// Scrolls the form until [target] can be tapped.
    Future<void> scrollTo(WidgetTester tester, Finder target) async {
      await tester.scrollUntilVisible(
        target,
        200,
        scrollable: find
            .descendant(
              of: find.byType(AddEditRoutineScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await settle(tester);
      await tester.ensureVisible(target);
      await settle(tester);
    }

    testWidgets('sets reminders after sign-in and asks once', (tester) async {
      await pumpSignedIn(tester, repo, reminders: reminders);
      expect(reminders.routines.single.title, contains('Read'));
      expect(reminders.timesAsked, 1);

      // Opening the app again must not ask again.
      await tester.pumpWidget(const SizedBox());
      await pumpSignedIn(tester, repo, reminders: reminders);
      expect(reminders.timesAsked, 1);
    });

    testWidgets('sets reminders from the saved copy when offline', (
      tester,
    ) async {
      await pumpSignedIn(tester, repo, reminders: reminders);
      await tester.pumpWidget(const SizedBox());
      repo.offline = true;
      final afterRestart = FakeReminders();
      await pumpSignedIn(tester, repo, reminders: afterRestart);
      expect(afterRestart.routines.single.title, contains('Read'));
    });

    testWidgets('editing a routine updates its reminder', (tester) async {
      await pumpSignedIn(tester, repo, reminders: reminders);
      await openEdit(tester);
      await tester.enterText(
        find.byKey(const Key('routineTitleField')),
        'Read more',
      );
      await scrollTo(tester, find.text('Save Routine'));
      await tapSave(tester);
      await settle(tester);
      expect(reminders.routines.single.title, contains('Read more'));
    });

    testWidgets('switching Remind me off removes the reminder', (tester) async {
      await pumpSignedIn(tester, repo, reminders: reminders);
      await openEdit(tester);
      await scrollTo(tester, find.byKey(const Key('remindSwitch')));
      await tester.tap(find.byKey(const Key('remindSwitch')));
      await settle(tester);
      await scrollTo(tester, find.text('Save Routine'));
      await tapSave(tester);
      await settle(tester);
      expect(repo.stored['r1']!.remind, isFalse);
      expect(reminders.routines, isEmpty);
    });

    testWidgets('a failed save leaves the old reminder', (tester) async {
      await pumpSignedIn(tester, repo, reminders: reminders);
      await openEdit(tester);
      repo.offline = true;
      await tester.enterText(
        find.byKey(const Key('routineTitleField')),
        'Not stored',
      );
      await scrollTo(tester, find.text('Save Routine'));
      await tapSave(tester);
      await settle(tester);
      expect(reminders.routines.single.title, isNot(contains('Not stored')));
    });

    testWidgets('deleting a routine removes its reminder', (tester) async {
      await pumpSignedIn(tester, repo, reminders: reminders);
      await tester.tap(find.text('Routines'));
      await settle(tester);
      await tester.tap(find.byTooltip('Delete').first);
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settle(tester);
      expect(reminders.routines, isEmpty);
    });

    testWidgets('signing out clears every reminder', (tester) async {
      await pumpSignedIn(tester, repo, reminders: reminders);
      await tester.tap(find.byTooltip('Sign out'));
      await settle(tester);
      expect(reminders.timesCleared, 1);
      expect(reminders.routines, isEmpty);
    });

    testWidgets('the form says when notifications are off', (tester) async {
      reminders.allowed = false;
      await pumpSignedIn(tester, repo, reminders: reminders);
      await openEdit(tester);
      final message = find.text('Notifications are off for RoutineMate.');
      await scrollTo(tester, find.text('Turn on'));
      expect(message, findsOneWidget);
      await tester.tap(find.text('Turn on'));
      expect(reminders.timesSettingsOpened, 1);

      // The user allows them in the phone's settings and comes back.
      reminders.allowed = true;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(tester);
      expect(message, findsNothing);
    });

    testWidgets('without reminders on this device, hides the switch', (
      tester,
    ) async {
      await pumpSignedIn(tester, repo);
      await openEdit(tester);
      await scrollTo(tester, find.text('Save Routine'));
      expect(find.byKey(const Key('remindSwitch')), findsNothing);
    });
  });

  group('Focus timer alert', () {
    late FakeReminders reminders;
    late DateTime time;

    Future<void> pumpTime(WidgetTester tester) async {
      reminders = FakeReminders();
      time = DateTime(2026, 12, 23, 10);
      tester.view.physicalSize = const Size(1170, 4200);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: TimeScreen(
            routines: const [],
            now: () => time,
            reminders: reminders,
          ),
        ),
      );
    }

    testWidgets('is set on Start, and moves when paused and continued', (
      tester,
    ) async {
      await pumpTime(tester);
      await tester.tap(find.text('Start'));
      await tester.pump();
      expect(reminders.focusEnd, DateTime(2026, 12, 23, 10, 25));

      time = DateTime(2026, 12, 23, 10, 5);
      await tester.tap(find.text('Pause'));
      await tester.pump();
      expect(reminders.focusEnd, isNull);

      time = DateTime(2026, 12, 23, 11);
      await tester.tap(find.text('Start'));
      await tester.pump();
      expect(reminders.focusEnd, DateTime(2026, 12, 23, 11, 20));

      await tester.tap(find.byTooltip('Reset timer'));
      await tester.pump();
      expect(reminders.focusEnd, isNull);
    });

    testWidgets('stays when the session finishes, so it can be seen', (
      tester,
    ) async {
      await pumpTime(tester);
      await tester.tap(find.text('Start'));
      await tester.pump();
      time = DateTime(2026, 12, 23, 10, 25);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Focus session complete'), findsOneWidget);
      expect(reminders.focusEnd, DateTime(2026, 12, 23, 10, 25));
    });
  });
}
