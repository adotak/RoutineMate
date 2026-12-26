import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:routinemate/presentation/screens/routine_mate_app.dart';

/// A clock the test moves by hand, separate from Flutter's own timers. Moving
/// it without pumping is what happens when the phone suspends the app.
class TestClock {
  DateTime time = DateTime(2026, 12, 25, 10);
  DateTime now() => time;
  void advance(Duration by) => time = time.add(by);
}

RoutineData due(String title, DateTime? deadline) => RoutineData(
  title: title,
  time: '08:00 AM',
  repeatDays: const ['Mon'],
  category: 'Study',
  deadline: deadline,
);

void main() {
  late TestClock clock;
  setUp(() => clock = TestClock());

  Future<void> pumpTime(
    WidgetTester tester, [
    List<RoutineData> routines = const [],
  ]) async {
    tester.view.physicalSize = const Size(1170, 4200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: TimeScreen(routines: routines, now: clock.now),
      ),
    );
  }

  /// Lets [seconds] pass normally, with the app open.
  Future<void> run(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      clock.advance(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }
  }

  /// Lets [time] pass while the phone has the app suspended.
  Future<void> suspend(WidgetTester tester, Duration time) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    clock.advance(time);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
  }

  group('Focus timer', () {
    testWidgets('counts down, pauses and continues', (tester) async {
      await pumpTime(tester);
      await tester.tap(find.text('Start'));
      await run(tester, 5);
      expect(find.text('24:55'), findsOneWidget);

      await tester.tap(find.text('Pause'));
      await run(tester, 30);
      expect(find.text('24:55'), findsOneWidget);

      await tester.tap(find.text('Start'));
      await run(tester, 5);
      expect(find.text('24:50'), findsOneWidget);
    });

    testWidgets('keeps time while the phone suspends the app', (tester) async {
      await pumpTime(tester);
      await tester.tap(find.text('Start'));
      await run(tester, 5);
      await suspend(tester, const Duration(minutes: 10));
      expect(find.text('14:55'), findsOneWidget);
    });

    testWidgets('finishes if the session ended while suspended', (
      tester,
    ) async {
      await pumpTime(tester);
      await tester.tap(find.text('Start'));
      await tester.pump();
      await suspend(tester, const Duration(hours: 1));
      expect(find.text('00:00'), findsOneWidget);
      expect(find.text('Focus session complete'), findsOneWidget);
      expect(find.text('Start'), findsOneWidget);
    });

    testWidgets('a paused timer does not move while suspended', (tester) async {
      await pumpTime(tester);
      await tester.tap(find.text('Start'));
      await run(tester, 5);
      await tester.tap(find.text('Pause'));
      await suspend(tester, const Duration(minutes: 10));
      expect(find.text('24:55'), findsOneWidget);
    });

    testWidgets('Start after a finished session begins a new one', (
      tester,
    ) async {
      await pumpTime(tester);
      await tester.tap(find.text('Start'));
      await run(tester, 25 * 60);
      expect(find.text('00:00'), findsOneWidget);

      await tester.tap(find.text('Start'));
      await run(tester, 3);
      expect(find.text('24:57'), findsOneWidget);
    });
  });

  testWidgets('Upcoming deadlines hides past ones and sorts by date', (
    tester,
  ) async {
    await pumpTime(tester, [
      due('Next month', DateTime(2027, 1, 20)),
      due('Yesterday', DateTime(2026, 12, 24)),
      due('Today', DateTime(2026, 12, 25)),
      due('No deadline', null),
      due('This week', DateTime(2026, 12, 28)),
    ]);

    final dates = tester
        .widgetList<Text>(find.textContaining(RegExp(r'^Due ')))
        .map((text) => text.data)
        .toList();
    expect(dates, ['Due 25/12/2026', 'Due 28/12/2026', 'Due 20/1/2027']);
  });

  testWidgets('Only past deadlines shows the empty message', (tester) async {
    await pumpTime(tester, [due('Old', DateTime(2020, 1, 1))]);
    expect(find.text('No deadlines coming up. Nice!'), findsOneWidget);
  });
}
