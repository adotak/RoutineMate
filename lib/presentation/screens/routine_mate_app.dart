import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/theme/app_theme.dart';
import '../../domain/entities/routine_item.dart';
import '../../domain/repositories/api_practice_repository.dart';
import '../../domain/repositories/auth_repository.dart';
import '../../domain/repositories/routine_repository.dart';
import '../../domain/services/reminder_planner.dart';
import '../../domain/services/reminder_service.dart';
import '../widgets/bold_ui.dart';
import '../widgets/routine_widgets.dart';

class RoutineData {
  RoutineData({
    String? id,
    required this.title,
    required this.time,
    required this.repeatDays,
    required this.category,
    this.done = false,
    this.endTime,
    this.deadline,
    this.durationMinutes = 30,
    this.emoji = '🌿',
    this.remind = true,
  }) : id = id ?? _newId();

  /// Stable identifier, so completion ticks survive renames and duplicates.
  final String id;
  String title;
  String time;
  List<String> repeatDays;
  String category;
  bool done;
  String? endTime;
  DateTime? deadline;
  int durationMinutes;
  String emoji;

  /// Whether to notify the user at the start time and before the deadline.
  bool remind;

  static const weekdayNames = RoutineItem.weekdayNames;

  /// Whether this routine is scheduled on [date]'s weekday.
  bool occursOn(DateTime date) =>
      repeatDays.contains(weekdayNames[date.weekday - 1]);

  /// Start time as minutes after midnight, parsed from e.g. "06:11 PM".
  int get minutesOfDay => parseMinutes(time) ?? 24 * 60;

  /// Parses "6:11 PM", "06:11 PM" or "18:11" into minutes after midnight.
  static int? parseMinutes(String text) => RoutineItem.parseMinutes(text);

  static int _idCounter = 0;
  static String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_idCounter++}';

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'time': time,
    'repeatDays': repeatDays,
    'category': category,
    'endTime': endTime,
    'deadline': deadline?.toIso8601String(),
    'durationMinutes': durationMinutes,
    'emoji': emoji,
    'remind': remind,
  };

  factory RoutineData.fromJson(Map<String, dynamic> json) => RoutineData(
    id: json['id'] as String?,
    title: json['title'] as String? ?? 'Untitled routine',
    time: json['time'] as String? ?? '07:00 PM',
    repeatDays: List<String>.from(json['repeatDays'] as List? ?? const []),
    category: json['category'] as String? ?? 'Personal',
    endTime: json['endTime'] as String?,
    deadline: json['deadline'] == null
        ? null
        : DateTime.tryParse(json['deadline'] as String),
    durationMinutes: json['durationMinutes'] as int? ?? 30,
    emoji: json['emoji'] as String? ?? '🌿',
    remind: json['remind'] as bool? ?? true,
  );

  /// The cloud copy of this routine, owned by [userId].
  RoutineItem toItem(String userId) => RoutineItem(
    id: id,
    userId: userId,
    title: title,
    time: time,
    repeatDays: repeatDays,
    category: category,
    endTime: endTime,
    durationMinutes: durationMinutes,
    deadline: deadline,
    emoji: emoji,
    remind: remind,
  );

  factory RoutineData.fromItem(RoutineItem item) => RoutineData(
    id: item.id,
    title: item.title,
    time: item.time,
    repeatDays: List<String>.from(item.repeatDays),
    category: item.category,
    endTime: item.endTime,
    durationMinutes: item.durationMinutes,
    deadline: item.deadline,
    emoji: item.emoji,
    remind: item.remind,
  );
}

/// Local storage keys used by RoutineMate.
abstract final class _StorageKeys {
  static const routines = 'routinemate_routines';
  static const progressDate = 'sky_garden_date';
  static const completedIds = 'sky_garden_completed_ids';
  static const history = 'routinemate_daily_history';
  static const remindersAsked = 'routinemate_reminders_asked';
}

bool _isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Routines scheduled on [date], earliest start time first.
List<RoutineData> _routinesOn(List<RoutineData> routines, DateTime date) =>
    routines.where((routine) => routine.occursOn(date)).toList()
      ..sort((a, b) => a.minutesOfDay.compareTo(b.minutesOfDay));

String _dateKey(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

class RoutineMateApp extends StatefulWidget {
  const RoutineMateApp({
    super.key,
    this.apiRepository,
    this.authRepository,
    this.routineRepository,
    this.reminders,
    this.isDarkMode = false,
    this.onToggleTheme,
  });

  final ApiPracticeRepository? apiRepository;
  final AuthRepository? authRepository;
  final RoutineRepository? routineRepository;

  /// Null on devices where reminders aren't supported.
  final ReminderService? reminders;
  final bool isDarkMode;
  final Future<void> Function()? onToggleTheme;

  @override
  State<RoutineMateApp> createState() => _RoutineMateAppState();
}

class _RoutineMateAppState extends State<RoutineMateApp>
    with WidgetsBindingObserver {
  bool _signedIn = false;
  int _tab = 0;
  final List<RoutineData> _routines = [];
  bool _isLoadingRoutines = false;
  String? _routineError;
  DateTime _selectedDate = DateTime.now();
  Map<String, int> _history = {};
  String _currentDay = _dateKey(DateTime.now());
  Timer? _midnightTimer;

  /// The signed-in Firebase user whose routines live in Firestore. Null for
  /// the demo login, which keeps its routines on this phone only.
  String? get _cloudUserId => widget.routineRepository == null
      ? null
      : widget.authRepository?.currentUser?.uid;

  /// The storage key [key] for one account. Each real account gets its own, so
  /// people sharing a phone never see each other's routines or progress. The
  /// demo login ([userId] null) uses the plain key.
  static String _accountKey(String key, String? userId) =>
      userId == null ? key : '${key}_$userId';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _signedIn = widget.authRepository?.currentUser != null;
    if (_signedIn) {
      _openAccount();
    }
    _restoreDailyProgress();
    _scheduleMidnightReset();
  }

  @override
  void dispose() {
    _midnightTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Phones pause timers in the background, so also check when the app returns.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _rollOverIfNewDay();
  }

  void _scheduleMidnightReset() {
    _midnightTimer?.cancel();
    final now = DateTime.now();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1);
    _midnightTimer = Timer(
      nextMidnight.difference(now) + const Duration(seconds: 1),
      _rollOverIfNewDay,
    );
  }

  /// Starts a fresh day: every routine is unticked and the garden regrows.
  Future<void> _rollOverIfNewDay() async {
    final today = _dateKey(DateTime.now());
    if (today != _currentDay && mounted) {
      setState(() {
        _currentDay = today;
        _selectedDate = DateTime.now();
        for (final routine in _routines) {
          routine.done = false;
        }
      });
      await _restoreDailyProgress();
    }
    _scheduleMidnightReset();
  }

  Future<void> _restoreDailyProgress() async {
    final userId = _cloudUserId;
    final prefs = await SharedPreferences.getInstance();
    // The user may have signed out in the meantime.
    if (!mounted || _cloudUserId != userId) return;
    final dateKey = _dateKey(DateTime.now());
    final dateStorageKey = _accountKey(_StorageKeys.progressDate, userId);
    final completedKey = _accountKey(_StorageKeys.completedIds, userId);
    final history = _decodeHistory(
      prefs.getString(_accountKey(_StorageKeys.history, userId)),
    );
    setState(() => _history = history);

    if (prefs.getString(dateStorageKey) != dateKey) {
      // New day: every routine starts unticked again.
      await prefs.setString(dateStorageKey, dateKey);
      await prefs.remove(completedKey);
      return;
    }
    final completed = prefs.getStringList(completedKey) ?? [];
    setState(() {
      for (final routine in _routines) {
        routine.done = completed.contains(routine.id);
      }
    });
  }

  Future<void> _saveDailyProgress() async {
    // Read everything before the first await: signing out clears the routines
    // and changes the account, and this must still save the right ones.
    final userId = _cloudUserId;
    final dateKey = _dateKey(DateTime.now());
    final completed = [
      for (final routine in _routines)
        if (routine.done) routine.id,
    ];
    final todays = _routinesOn(_routines, DateTime.now());
    final done = todays.where((routine) => routine.done).length;
    final percent = todays.isEmpty ? 0 : done * 100 ~/ todays.length;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _accountKey(_StorageKeys.progressDate, userId),
      dateKey,
    );
    await prefs.setStringList(
      _accountKey(_StorageKeys.completedIds, userId),
      completed,
    );

    // Record today's completion % so the weekly chart shows real history.
    final historyKey = _accountKey(_StorageKeys.history, userId);
    final history = _decodeHistory(prefs.getString(historyKey))
      ..[dateKey] = percent;
    final keys = history.keys.toList()..sort();
    for (final old in keys.take(math.max(0, keys.length - 30))) {
      history.remove(old);
    }
    await prefs.setString(historyKey, jsonEncode(history));
    if (mounted && _signedIn && _cloudUserId == userId) {
      setState(() => _history = history);
    }
  }

  Map<String, int> _decodeHistory(String? raw) {
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>).map(
        (key, value) => MapEntry(key, (value as num).toInt()),
      );
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveRoutines() async {
    final key = _accountKey(_StorageKeys.routines, _cloudUserId);
    final json = jsonEncode(
      _routines.map((routine) => routine.toJson()).toList(),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, json);
  }

  /// Saves routines and today's progress, and updates the reminders, after any
  /// add, edit or delete. All start at once, so signing out between them can't
  /// mix up two accounts.
  Future<void> _persistAll() {
    _updateReminders();
    return Future.wait([_saveRoutines(), _saveDailyProgress()]);
  }

  /// Makes the phone's reminders match the routines on screen. Nothing waits
  /// for this: saving is done whether or not a reminder could be set.
  void _updateReminders() {
    final items = _routines.map((routine) => routine.toItem(''));
    widget.reminders?.setRoutineReminders(planReminders(items, DateTime.now()));
  }

  Future<void> _openAccount() async {
    await _loadRoutines();
    await _askForRemindersOnce();
  }

  /// Asks to show notifications the first time someone signs in. After that,
  /// the routine form says if they are off.
  Future<void> _askForRemindersOnce() async {
    final reminders = widget.reminders;
    if (reminders == null || !mounted || !_signedIn) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_StorageKeys.remindersAsked) ?? false) return;
    await prefs.setBool(_StorageKeys.remindersAsked, true);
    await reminders.requestPermission();
  }

  /// Routines saved on this phone, or null if there are none (or they are
  /// unreadable).
  Future<List<RoutineData>?> _readSavedRoutines(String? userId) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_accountKey(_StorageKeys.routines, userId));
    if (saved == null) return null;
    try {
      return (jsonDecode(saved) as List)
          .map((item) => RoutineData.fromJson(item as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return null;
    }
  }

  /// Loads [userId]'s routines from Firestore. If that fails, shows the error
  /// with a Retry button and falls back to the copy saved on this phone.
  Future<void> _loadCloudRoutines(String userId) async {
    List<RoutineData> routines;
    String? error;
    try {
      final items = await widget.routineRepository!.fetchRoutines(userId);
      routines = items.map(RoutineData.fromItem).toList();
    } on RoutineSyncException catch (e) {
      routines = await _readSavedRoutines(userId) ?? [];
      error = routines.isEmpty
          ? e.message
          : '${e.message} Showing the copy saved on this phone.';
    }
    // The user may have signed out while the request was running.
    if (!mounted || _cloudUserId != userId) return;
    setState(() {
      _routines
        ..clear()
        ..addAll(routines);
      _routineError = error;
      _isLoadingRoutines = false;
    });
    await _restoreDailyProgress();
    if (!mounted || _cloudUserId != userId) return;
    if (error == null) {
      await _persistAll();
    } else {
      _updateReminders();
    }
  }

  /// Saves to Firestore first and updates the screen only once the server has
  /// accepted it. Throws a [RoutineSyncException] if it fails.
  Future<void> _saveRoutine(RoutineData saved) async {
    final userId = _cloudUserId;
    if (userId != null) {
      await widget.routineRepository!.saveRoutine(saved.toItem(userId));
    }
    if (!mounted || _cloudUserId != userId) return;
    final index = _routines.indexWhere((routine) => routine.id == saved.id);
    setState(() {
      if (index < 0) {
        _routines.add(saved);
      } else {
        _routines[index] = saved;
      }
    });
    await _persistAll();
    if (!mounted) return;
    final action = index < 0 ? 'added' : 'updated';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          userId == null
              ? 'Routine $action successfully'
              : 'Routine $action and saved to the cloud',
        ),
      ),
    );
  }

  /// Removes the routine at once and puts it back if the server refuses.
  Future<void> _deleteRoutine(RoutineData routine) async {
    final index = _routines.indexOf(routine);
    if (index < 0) return;
    final userId = _cloudUserId;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _routines.removeAt(index));
    try {
      if (userId != null) {
        await widget.routineRepository!.deleteRoutine(
          userId: userId,
          routineId: routine.id,
        );
      }
    } on RoutineSyncException catch (e) {
      if (!mounted || _cloudUserId != userId) return;
      setState(
        () => _routines.insert(math.min(index, _routines.length), routine),
      );
      messenger.showSnackBar(
        SnackBar(content: Text('"${routine.title}" not deleted. ${e.message}')),
      );
      return;
    }
    if (!mounted || _cloudUserId != userId) return;
    await _persistAll();
    messenger.showSnackBar(const SnackBar(content: Text('Routine deleted')));
  }

  Future<void> _loadRoutines() async {
    setState(() {
      _isLoadingRoutines = true;
      _routineError = null;
    });

    // Show this account's own history while its routines load.
    final userId = _cloudUserId;
    await _restoreDailyProgress();
    if (!mounted || !_signedIn || _cloudUserId != userId) return;

    // 1. Signed-in users: their own routines from Firestore.
    if (userId != null) return _loadCloudRoutines(userId);

    // 2. Demo login: routines already saved on this device.
    final saved = await _readSavedRoutines(null);
    if (!mounted || !_signedIn || _cloudUserId != null) return;
    if (saved != null) {
      setState(() {
        _routines
          ..clear()
          ..addAll(saved);
        _isLoadingRoutines = false;
      });
      await _restoreDailyProgress();
      if (mounted && _signedIn && _cloudUserId == null) {
        _updateReminders();
      }
      return;
    }

    // 3. First demo launch: seed starter routines from the REST API.
    final repository = widget.apiRepository;
    if (repository == null) {
      if (mounted) setState(() => _isLoadingRoutines = false);
      return;
    }

    try {
      final todos = await repository.fetchTodos();
      if (!mounted || !_signedIn || _cloudUserId != null) return;
      setState(() {
        final taskCount = todos.length < 5 ? todos.length : 5;
        _routines
          ..clear()
          ..addAll(
            List.generate(taskCount, (index) {
              final templates = [
                (
                  'CS-314: Attend Mobile Development Lab',
                  '08:00 AM',
                  '09:30 AM',
                  'Study',
                  90,
                ),
                (
                  'Submit Semester Project Update',
                  '10:15 AM',
                  '11:15 AM',
                  'Study',
                  60,
                ),
                (
                  'Prepare Data Structures Lecture',
                  '02:00 PM',
                  '03:30 PM',
                  'Study',
                  90,
                ),
                ('Evening Walk', '05:30 PM', '06:15 PM', 'Health', 45),
                (
                  'Plan Tomorrow and Review Notes',
                  '09:30 PM',
                  '10:00 PM',
                  'Personal',
                  30,
                ),
              ];
              final template = templates[index];
              return RoutineData(
                title: template.$1,
                time: template.$2,
                endTime: template.$3,
                repeatDays: const [
                  'Mon',
                  'Tue',
                  'Wed',
                  'Thu',
                  'Fri',
                  'Sat',
                  'Sun',
                ],
                category: template.$4,
                durationMinutes: template.$5,
                deadline: index < 2
                    ? DateTime.now().add(Duration(days: index == 0 ? 0 : 2))
                    : null,
                done: todos[index].completed,
              );
            }),
          );
      });
      await _restoreDailyProgress();
      await _persistAll();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _routineError =
            'Could not load routines. Check your internet connection.';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingRoutines = false;
        });
      }
    }
  }

  void _openAdd([RoutineData? routine]) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AddEditRoutineScreen(
          routine: routine,
          onSave: _saveRoutine,
          onDelete: routine == null ? null : () => _deleteRoutine(routine),
          reminders: widget.reminders,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_signedIn) {
      return WelcomeScreen(
        authRepository: widget.authRepository,
        isDarkMode: widget.isDarkMode,
        onToggleTheme: widget.onToggleTheme,
        onSignIn: () async {
          setState(() => _signedIn = true);
          await _openAccount();
        },
      );
    }

    final screens = [
      TodayScreen(
        routines: _routines,
        isDarkMode: widget.isDarkMode,
        onToggleTheme: widget.onToggleTheme,
        selectedDate: _selectedDate,
        onSelectDate: (date) => setState(() => _selectedDate = date),
        isLoading: _isLoadingRoutines,
        errorMessage: _routineError,
        onRetry: _loadRoutines,
        onToggle: (routine) {
          setState(() => routine.done = !routine.done);
          _saveDailyProgress();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                routine.done
                    ? '${routine.title} marked complete'
                    : '${routine.title} moved back to remaining',
              ),
            ),
          );
        },
        onAdd: () => _openAdd(),
        onSignOut: () async {
          final messenger = ScaffoldMessenger.of(context);
          try {
            await widget.authRepository?.signOut();
          } catch (_) {
            messenger.showSnackBar(
              const SnackBar(content: Text('Sign out failed. Try again.')),
            );
            return;
          }
          if (!mounted) return;
          setState(() {
            _signedIn = false;
            _tab = 0;
            _routines.clear();
            _history = {};
            _routineError = null;
          });
          widget.reminders?.clear();
          messenger.showSnackBar(
            const SnackBar(content: Text('Signed out successfully')),
          );
        },
      ),
      AllRoutinesScreen(
        routines: _routines,
        onAdd: () => _openAdd(),
        onEdit: _openAdd,
        onDelete: _deleteRoutine,
      ),
      ScheduleScreen(
        routines: _routines,
        selectedDate: _selectedDate,
        onSelectDate: (date) => setState(() => _selectedDate = date),
      ),
      TimeScreen(routines: _routines, reminders: widget.reminders),
      ProgressScreen(routines: _routines, history: _history),
    ];

    return Scaffold(
      body: IndexedStack(index: _tab, children: screens),
      bottomNavigationBar: BoldNavBar(
        index: _tab,
        onChanged: (index) => setState(() => _tab = index),
        items: const [
          (Icons.wb_sunny_outlined, Icons.wb_sunny_rounded, 'Today'),
          (
            Icons.format_list_bulleted_rounded,
            Icons.format_list_bulleted_rounded,
            'Routines',
          ),
          (
            Icons.calendar_month_outlined,
            Icons.calendar_month_rounded,
            'Schedule',
          ),
          (Icons.timer_outlined, Icons.timer_rounded, 'Time'),
          (Icons.insights_outlined, Icons.insights_rounded, 'Progress'),
        ],
      ),
    );
  }
}

class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({
    super.key,
    required this.onSignIn,
    this.authRepository,
    this.isDarkMode = false,
    this.onToggleTheme,
  });

  final Future<void> Function() onSignIn;
  final AuthRepository? authRepository;
  final bool isDarkMode;
  final Future<void> Function()? onToggleTheme;

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  final _formKey = GlobalKey<FormState>();
  static const _demoEmail = 'demo@routinemate.app';
  static const _demoPassword = 'routine123';

  final _emailController = TextEditingController(text: _demoEmail);
  final _passwordController = TextEditingController(text: _demoPassword);
  bool _isSigningIn = false;
  bool _obscurePassword = true;
  String? _authError;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please complete the required fields')),
      );
      return;
    }

    setState(() {
      _isSigningIn = true;
      _authError = null;
    });

    try {
      final repository = widget.authRepository;
      final email = _emailController.text.trim();
      final password = _passwordController.text;
      final isSampleLogin = email == _demoEmail && password == _demoPassword;

      if (!isSampleLogin) {
        // Without Firebase, only the demo login may continue.
        if (repository == null) {
          throw Exception('Sign-in is unavailable right now. Try again later.');
        }
        await repository.signInWithEmailAndPassword(
          email: email,
          password: password,
        );
      }
      if (!mounted) return;
      await widget.onSignIn();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _authError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() {
          _isSigningIn = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = RM.of(context);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Stack(
        children: [
          const Positioned(
            top: -120,
            right: -70,
            child: _Blob(size: 210, color: AppTheme.sunflower),
          ),
          const Positioned(
            top: 560,
            left: -50,
            child: _Blob(size: 120, color: AppTheme.blush),
          ),
          const Positioned(
            top: 600,
            right: -30,
            child: _Blob(size: 70, color: AppTheme.mint),
          ),
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(22, 12, 22, 28),
                  children: [
                    Row(
                      children: [
                        const _SunMark(size: 44),
                        const SizedBox(width: 10),
                        Text(
                          'RoutineMate',
                          style: TextStyle(
                            fontFamily: AppTheme.display,
                            fontWeight: FontWeight.w800,
                            fontSize: 21,
                            color: c.text,
                          ),
                        ),
                        const Spacer(),
                        BoldIconButton(
                          icon: widget.isDarkMode
                              ? Icons.light_mode_rounded
                              : Icons.dark_mode_rounded,
                          tooltip: widget.isDarkMode
                              ? 'Use light mode'
                              : 'Use dark mode',
                          onPressed: widget.onToggleTheme,
                        ),
                      ],
                    ),
                    const SizedBox(height: 34),
                    Text(
                      'Plan better.\nStay consistent.',
                      style: text.headlineLarge?.copyWith(
                        fontSize: 44,
                        height: 1.0,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Routines, deadlines and focus time in one place, with a garden that grows every time you finish something.',
                      style: TextStyle(
                        fontSize: 16,
                        height: 1.4,
                        color: c.muted,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        Tag(
                          text: 'Sky Garden',
                          color: AppTheme.mint,
                          icon: Icons.local_florist_rounded,
                        ),
                        Tag(
                          text: 'Focus timer',
                          color: AppTheme.sunflower,
                          icon: Icons.timer_rounded,
                        ),
                        Tag(
                          text: 'Weekly progress',
                          color: AppTheme.lilac,
                          icon: Icons.insights_rounded,
                        ),
                      ],
                    ),
                    const SizedBox(height: 26),
                    BoldBox(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              'Welcome Back',
                              style: text.headlineMedium?.copyWith(
                                fontSize: 26,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Sign in to view and manage your routines',
                              style: TextStyle(
                                color: c.muted,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 18),
                            TextFormField(
                              key: const Key('emailField'),
                              controller: _emailController,
                              keyboardType: TextInputType.emailAddress,
                              textInputAction: TextInputAction.next,
                              autofillHints: const [AutofillHints.email],
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: c.text,
                              ),
                              validator: (value) {
                                final email = value?.trim() ?? '';
                                if (email.isEmpty) {
                                  return 'University email is required';
                                }
                                if (!email.contains('@') ||
                                    !email.contains('.')) {
                                  return 'Enter a valid email address';
                                }
                                return null;
                              },
                              decoration: const InputDecoration(
                                labelText: 'University Email',
                                prefixIcon: Icon(Icons.alternate_email_rounded),
                              ),
                            ),
                            const SizedBox(height: 14),
                            TextFormField(
                              key: const Key('passwordField'),
                              controller: _passwordController,
                              obscureText: _obscurePassword,
                              textInputAction: TextInputAction.done,
                              onFieldSubmitted: (_) => _submit(),
                              autofillHints: const [AutofillHints.password],
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: c.text,
                              ),
                              validator: (value) {
                                if (value == null || value.isEmpty) {
                                  return 'Password is required';
                                }
                                if (value.length < 6) {
                                  return 'Password must be at least 6 characters';
                                }
                                return null;
                              },
                              decoration: InputDecoration(
                                labelText: 'Password',
                                prefixIcon: const Icon(Icons.lock_rounded),
                                suffixIcon: IconButton(
                                  tooltip: _obscurePassword
                                      ? 'Show password'
                                      : 'Hide password',
                                  onPressed: () => setState(
                                    () => _obscurePassword = !_obscurePassword,
                                  ),
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_rounded
                                        : Icons.visibility_off_rounded,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 20),
                            BoldButton(
                              label: 'Sign In',
                              icon: Icons.arrow_forward_rounded,
                              loading: _isSigningIn,
                              onPressed: _submit,
                            ),
                            if (_authError != null) ...[
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFD6CF),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: AppTheme.ink,
                                    width: 2,
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Icon(
                                      Icons.error_rounded,
                                      color: AppTheme.ink,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _authError!,
                                        style: const TextStyle(
                                          color: AppTheme.ink,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 11,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.sunflower.withValues(
                                  alpha: 0.35,
                                ),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: c.line, width: 1.5),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.key_rounded,
                                    size: 18,
                                    color: c.text,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Demo: demo@routinemate.app · routine123',
                                      style: TextStyle(
                                        color: c.text,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Blob extends StatelessWidget {
  const _Blob({required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: RM.of(context).line, width: 2),
    ),
  );
}

/// The RoutineMate mark: a sun on a white tile.
class _SunMark extends StatelessWidget {
  const _SunMark({this.size = 44});
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(size * 0.3),
      border: Border.all(color: AppTheme.ink, width: 2),
      boxShadow: const [BoxShadow(color: AppTheme.ink, offset: Offset(0, 3))],
    ),
    child: Icon(
      Icons.wb_sunny_rounded,
      color: const Color(0xFFFFA51F),
      size: size * 0.62,
    ),
  );
}

class SkyGardenWidget extends StatefulWidget {
  const SkyGardenWidget({
    super.key,
    required this.routines,
    required this.previewHour,
    required this.onHourChanged,
  });

  final List<RoutineData> routines;
  final double previewHour;
  final ValueChanged<double> onHourChanged;

  @override
  State<SkyGardenWidget> createState() => _SkyGardenWidgetState();
}

class _SkyGardenWidgetState extends State<SkyGardenWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _reducedMotion = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduce != _reducedMotion) {
      _reducedMotion = reduce;
      if (_reducedMotion) {
        _controller.stop();
      } else if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else if (!_reducedMotion && !_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _period {
    if (widget.previewHour < 6) return 'Dawn';
    if (widget.previewHour < 12) return 'Morning';
    if (widget.previewHour < 17) return 'Afternoon';
    if (widget.previewHour < 20) return 'Evening';
    return 'Night';
  }

  @override
  Widget build(BuildContext context) {
    final c = RM.of(context);
    final done = widget.routines.where((routine) => routine.done).length;
    final fullBloom =
        widget.routines.isNotEmpty && done == widget.routines.length;

    return RepaintBoundary(
      child: BoldBox(
        padding: EdgeInsets.zero,
        radius: 24,
        clip: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 232,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (context, _) => CustomPaint(
                        painter: _SkyGardenPainter(
                          hour: widget.previewHour,
                          routines: widget.routines,
                          animation: _controller.value,
                          fullBloom: fullBloom,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 12,
                    right: 12,
                    top: 12,
                    child: Row(
                      children: [
                        Tag(
                          text: _period,
                          color: Colors.white,
                          icon: Icons.schedule_rounded,
                        ),
                        const Spacer(),
                        Tag(
                          text: fullBloom
                              ? 'Full bloom'
                              : '$done / ${widget.routines.length} grown',
                          color: AppTheme.sunflower,
                          icon: Icons.local_florist_rounded,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Container(height: 2, color: c.line),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Icon(Icons.wb_twilight_rounded, size: 18, color: c.text),
                  const SizedBox(width: 6),
                  Text(
                    _formatHour(widget.previewHour),
                    style: TextStyle(
                      fontFamily: AppTheme.display,
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Drag to preview the day',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
              child: Slider(
                value: widget.previewHour,
                min: 5,
                max: 23,
                divisions: 72,
                onChanged: widget.onHourChanged,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatHour(double hour) {
    final h = hour.floor();
    final minute = ((hour - h) * 60).round();
    final normalizedMinute = minute == 60 ? 0 : minute;
    final normalizedHour = minute == 60 ? h + 1 : h;
    final displayHour = normalizedHour % 12 == 0 ? 12 : normalizedHour % 12;
    return '$displayHour:${normalizedMinute.toString().padLeft(2, '0')} '
        '${normalizedHour >= 12 ? 'PM' : 'AM'}';
  }
}

/// Paints the Sky Garden as an outlined "sticker" illustration.
class _SkyGardenPainter extends CustomPainter {
  _SkyGardenPainter({
    required this.hour,
    required this.routines,
    required this.animation,
    required this.fullBloom,
  });

  final double hour;
  final List<RoutineData> routines;
  final double animation;
  final bool fullBloom;

  static const _ink = AppTheme.ink;
  static const _petals = [
    AppTheme.tomato,
    AppTheme.sunflower,
    AppTheme.cobalt,
    AppTheme.blush,
    AppTheme.lilac,
    AppTheme.mint,
  ];

  Paint _stroke([double w = 2.2]) => Paint()
    ..color = _ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;

  bool get _night => hour >= 20 || hour < 5;

  @override
  void paint(Canvas canvas, Size size) {
    final evening = hour >= 17 && hour < 20;
    final dawn = hour >= 5 && hour < 8;
    final colors = _night
        ? const [Color(0xFF1B1446), Color(0xFF4B2F8F)]
        : dawn
        ? const [Color(0xFFFF8F6B), Color(0xFFFFD98A)]
        : evening
        ? const [Color(0xFFFF5A36), Color(0xFFFFBE6B)]
        : const [Color(0xFF4FB8FF), Color(0xFFC8F0FF)];
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ).createShader(Offset.zero & size),
    );
    if (_night) _drawStars(canvas, size);
    _drawSunAndMoon(canvas, size);
    _drawClouds(canvas, size);
    _drawHills(canvas, size);
    _drawPond(canvas, size);
    _drawFlowers(canvas, size);
    if (_night || fullBloom) _drawFireflies(canvas, size);
  }

  void _drawSunAndMoon(Canvas canvas, Size size) {
    final progress = ((hour - 5) / 18).clamp(0.0, 1.0);
    final cx = 30 + (size.width - 60) * progress;
    final cy =
        size.height * 0.62 - math.sin(progress * math.pi) * size.height * 0.40;
    final center = Offset(cx, cy);
    if (_night) {
      canvas.drawCircle(center, 15, Paint()..color = const Color(0xFFFFF4E0));
      canvas.drawCircle(
        center + const Offset(6, -4),
        11,
        Paint()..color = const Color(0xFF2C2066),
      );
      canvas.drawCircle(center, 15, _stroke());
      return;
    }
    final spin = animation * math.pi * 2;
    for (var i = 0; i < 8; i++) {
      final a = spin / 4 + i * math.pi / 4;
      canvas.drawLine(
        center + Offset(math.cos(a), math.sin(a)) * 24,
        center + Offset(math.cos(a), math.sin(a)) * 31,
        _stroke(3),
      );
    }
    canvas.drawCircle(center, 18, Paint()..color = AppTheme.sunflower);
    canvas.drawCircle(center, 18, _stroke());
  }

  void _drawStars(Canvas canvas, Size size) {
    const spots = [
      [.08, 40.0],
      [.22, 22.0],
      [.40, 52.0],
      [.56, 26.0],
      [.70, 60.0],
      [.86, 30.0],
      [.93, 86.0],
      [.32, 90.0],
    ];
    for (var i = 0; i < spots.length; i++) {
      final p = Offset(size.width * spots[i][0], spots[i][1]);
      final s = 2.2 + 1.2 * math.sin(animation * math.pi * 2 + i);
      final star = Path()
        ..moveTo(p.dx, p.dy - s * 2)
        ..quadraticBezierTo(p.dx, p.dy, p.dx + s * 2, p.dy)
        ..quadraticBezierTo(p.dx, p.dy, p.dx, p.dy + s * 2)
        ..quadraticBezierTo(p.dx, p.dy, p.dx - s * 2, p.dy)
        ..quadraticBezierTo(p.dx, p.dy, p.dx, p.dy - s * 2);
      canvas.drawPath(star, Paint()..color = const Color(0xFFFFF4E0));
    }
  }

  void _drawClouds(Canvas canvas, Size size) {
    final fill = Paint()
      ..color = _night ? const Color(0xFF6E5AB8) : Colors.white;
    for (var i = 0; i < 2; i++) {
      final base =
          ((animation * (26 + i * 8) * 4 + i * size.width * .55) %
              (size.width + 140)) -
          70;
      final y = 54 + i * 34.0;
      final puffs = [
        Offset(base - 16, y),
        Offset(base + 4, y - 8),
        Offset(base + 22, y),
      ];
      const radii = [11.0, 15.0, 11.0];
      final body = RRect.fromRectAndRadius(
        Rect.fromLTWH(base - 26, y - 2, 60, 14),
        const Radius.circular(7),
      );
      for (var k = 0; k < 3; k++) {
        canvas.drawCircle(puffs[k], radii[k], _stroke(4.4));
      }
      canvas.drawRRect(body, _stroke(4.4));
      for (var k = 0; k < 3; k++) {
        canvas.drawCircle(puffs[k], radii[k], fill);
      }
      canvas.drawRRect(body, fill);
    }
  }

  void _drawHills(Canvas canvas, Size size) {
    final far = Path()
      ..moveTo(-4, size.height * .62)
      ..quadraticBezierTo(
        size.width * .22,
        size.height * .42,
        size.width * .44,
        size.height * .62,
      )
      ..quadraticBezierTo(
        size.width * .70,
        size.height * .40,
        size.width + 4,
        size.height * .60,
      )
      ..lineTo(size.width + 4, size.height + 4)
      ..lineTo(-4, size.height + 4)
      ..close();
    canvas.drawPath(
      far,
      Paint()
        ..color = _night ? const Color(0xFF2F6B4F) : const Color(0xFF7DD87F),
    );
    canvas.drawPath(far, _stroke());
    final near = Path()
      ..moveTo(-4, size.height * .72)
      ..quadraticBezierTo(
        size.width * .30,
        size.height * .56,
        size.width * .54,
        size.height * .72,
      )
      ..quadraticBezierTo(
        size.width * .78,
        size.height * .58,
        size.width + 4,
        size.height * .68,
      )
      ..lineTo(size.width + 4, size.height + 4)
      ..lineTo(-4, size.height + 4)
      ..close();
    canvas.drawPath(
      near,
      Paint()..color = _night ? const Color(0xFF145C3B) : AppTheme.leaf,
    );
    canvas.drawPath(near, _stroke());
  }

  void _drawPond(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      size.width * .18,
      size.height * .63,
      size.width * .64,
      size.height * .14,
    );
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(60));
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = _night ? const Color(0xFF3B4FA8) : const Color(0xFF4FB8FF),
    );
    canvas.drawRRect(rrect, _stroke());
    for (var i = 0; i < 3; i++) {
      final y = rect.top + 9 + i * 7.0;
      final wave = math.sin(animation * math.pi * 2 + i * .8) * 6;
      canvas.drawLine(
        Offset(rect.left + 34 + wave + i * 12, y),
        Offset(rect.right - 50 - wave + i * 6, y),
        Paint()
          ..color = Colors.white.withValues(alpha: .7)
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  void _drawFlowers(Canvas canvas, Size size) {
    if (routines.isEmpty) return;
    final count = routines.length;
    final spacing = size.width * .80 / (count + 1);
    for (var i = 0; i < count; i++) {
      final x = size.width * .10 + spacing * (i + 1);
      final baseY = size.height * .93;
      if (!routines[i].done) {
        canvas.drawLine(Offset(x, baseY), Offset(x, baseY - 10), _stroke(3));
        canvas.drawCircle(
          Offset(x, baseY - 13),
          5.5,
          Paint()..color = const Color(0xFF2BC47A),
        );
        canvas.drawCircle(Offset(x, baseY - 13), 5.5, _stroke(1.8));
        continue;
      }
      final sway = math.sin(animation * math.pi * 4 + i) * 2.2;
      final stemHeight = 52.0 + (i % 2) * 12;
      final top = Offset(x + sway, baseY - stemHeight);
      canvas.drawPath(
        Path()
          ..moveTo(x, baseY)
          ..quadraticBezierTo(x - 4, baseY - stemHeight * .5, top.dx, top.dy),
        _stroke(3.4),
      );
      _drawLeaf(canvas, Offset(x - 2, baseY - stemHeight * .42), -1);
      _drawLeaf(canvas, Offset(x + 1, baseY - stemHeight * .62), 1);
      _drawFlower(canvas, top, i);
    }
  }

  void _drawLeaf(Canvas canvas, Offset position, int direction) {
    canvas.save();
    canvas.translate(position.dx, position.dy);
    canvas.scale(direction.toDouble(), 1);
    final leaf = Path()
      ..moveTo(0, 0)
      ..quadraticBezierTo(10, -12, 20, -4)
      ..quadraticBezierTo(10, 6, 0, 0)
      ..close();
    canvas.drawPath(leaf, Paint()..color = const Color(0xFF2BC47A));
    canvas.drawPath(leaf, _stroke(1.6));
    canvas.restore();
  }

  void _drawFlower(Canvas canvas, Offset center, int index) {
    final color = _petals[index % _petals.length];
    final bloom = fullBloom
        ? 1.0 + math.sin(animation * math.pi * 6 + index) * 0.04
        : 1.0;
    for (var i = 0; i < 6; i++) {
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(i * math.pi / 3 + animation * 0.6);
      canvas.scale(bloom);
      final petal = Path()
        ..moveTo(0, 0)
        ..quadraticBezierTo(10, -14, 0, -24)
        ..quadraticBezierTo(-10, -14, 0, 0)
        ..close();
      canvas.drawPath(petal, Paint()..color = color);
      canvas.drawPath(petal, _stroke(1.8));
      canvas.restore();
    }
    canvas.drawCircle(
      center,
      6.5,
      Paint()
        ..color = color == AppTheme.sunflower
            ? AppTheme.tomato
            : AppTheme.sunflower,
    );
    canvas.drawCircle(center, 6.5, _stroke(1.8));
  }

  void _drawFireflies(Canvas canvas, Size size) {
    for (var i = 0; i < 9; i++) {
      final t = animation * math.pi * 2 + i * .9;
      final offset = Offset(
        size.width * (.10 + (i * .107) % .80) + math.sin(t) * 8,
        size.height * (.40 + (i % 3) * .08) + math.cos(t * .7) * 6,
      );
      canvas.drawCircle(
        offset,
        6,
        Paint()
          ..color = AppTheme.sunflower.withValues(alpha: .35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
      canvas.drawCircle(offset, 1.8, Paint()..color = const Color(0xFFFFF1B0));
    }
  }

  @override
  bool shouldRepaint(covariant _SkyGardenPainter oldDelegate) =>
      oldDelegate.hour != hour ||
      oldDelegate.routines != routines ||
      oldDelegate.animation != animation ||
      oldDelegate.fullBloom != fullBloom;
}

class TodayScreen extends StatefulWidget {
  const TodayScreen({
    super.key,
    required this.routines,
    this.isDarkMode = false,
    this.onToggleTheme,
    required this.selectedDate,
    required this.onSelectDate,
    required this.isLoading,
    required this.errorMessage,
    required this.onRetry,
    required this.onToggle,
    required this.onAdd,
    required this.onSignOut,
  });

  final List<RoutineData> routines;
  final bool isDarkMode;
  final Future<void> Function()? onToggleTheme;
  final DateTime selectedDate;
  final ValueChanged<DateTime> onSelectDate;
  final bool isLoading;
  final String? errorMessage;
  final Future<void> Function() onRetry;
  final ValueChanged<RoutineData> onToggle;
  final VoidCallback onAdd;
  final VoidCallback onSignOut;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  double _previewHour = 12;

  @override
  void initState() {
    super.initState();
    final now = TimeOfDay.now();
    // The slider covers 5 AM to 11 PM; keep late-night and early-morning
    // times inside that range so the slider never gets an invalid value.
    _previewHour = (now.hour + now.minute / 60).clamp(5.0, 23.0);
  }

  List<RoutineData> get routines => widget.routines;
  bool get isLoading => widget.isLoading;
  String? get errorMessage => widget.errorMessage;
  Future<void> Function() get onRetry => widget.onRetry;
  ValueChanged<RoutineData> get onToggle => widget.onToggle;
  VoidCallback get onAdd => widget.onAdd;
  VoidCallback get onSignOut => widget.onSignOut;
  DateTime get selectedDate => widget.selectedDate;
  ValueChanged<DateTime> get onSelectDate => widget.onSelectDate;
  bool get isDarkMode => widget.isDarkMode;
  Future<void> Function()? get onToggleTheme => widget.onToggleTheme;

  @override
  Widget build(BuildContext context) {
    final c = RM.of(context);
    final now = DateTime.now();
    final isToday = _isSameDay(selectedDate, now);
    final dayRoutines = _routinesOn(routines, selectedDate);
    final todayRoutines = _routinesOn(routines, now);
    final doneCount = todayRoutines.where((r) => r.done).length;
    final left = todayRoutines.length - doneCount;
    final greeting = now.hour < 12
        ? 'Good morning'
        : now.hour < 18
        ? 'Good afternoon'
        : 'Good evening';
    final fraction = todayRoutines.isEmpty
        ? 0.0
        : doneCount / todayRoutines.length;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
          children: [
            ScreenHeader(
              kicker:
                  '${_weekdaysLong[now.weekday - 1]}, ${_monthsShort[now.month - 1]} ${now.day}',
              title: greeting,
              actions: [
                BoldIconButton(
                  icon: isDarkMode
                      ? Icons.light_mode_rounded
                      : Icons.dark_mode_rounded,
                  tooltip: isDarkMode ? 'Use light mode' : 'Use dark mode',
                  onPressed: onToggleTheme,
                ),
                BoldIconButton(
                  icon: Icons.logout_rounded,
                  tooltip: 'Sign out',
                  onPressed: onSignOut,
                ),
              ],
            ),
            BoldBox(
              color: AppTheme.sunflower,
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          todayRoutines.isEmpty
                              ? 'Nothing planned today'
                              : left == 0
                              ? 'All done. Full bloom!'
                              : '$left left to grow today',
                          style: const TextStyle(
                            fontFamily: AppTheme.display,
                            fontWeight: FontWeight.w800,
                            fontSize: 19,
                            color: AppTheme.ink,
                          ),
                        ),
                        const SizedBox(height: 10),
                        _InkBar(fraction: fraction, color: AppTheme.tomato),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Column(
                    children: [
                      Text(
                        '$doneCount/${todayRoutines.length}',
                        style: const TextStyle(
                          fontFamily: AppTheme.display,
                          fontWeight: FontWeight.w800,
                          fontSize: 30,
                          color: AppTheme.ink,
                          height: 1,
                        ),
                      ),
                      const Text(
                        'DONE',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.5,
                          color: AppTheme.ink,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            WeekStrip(selectedDate: selectedDate, onSelect: onSelectDate),
            const SizedBox(height: 16),
            SkyGardenWidget(
              routines: todayRoutines,
              previewHour: _previewHour,
              onHourChanged: (hour) => setState(() => _previewHour = hour),
            ),
            const SizedBox(height: 20),
            if (isLoading)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: BoldBox(
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 3),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Loading routines from the backend...',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (errorMessage != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: BoldBox(
                  color: const Color(0xFFFFD6CF),
                  child: Row(
                    children: [
                      const Icon(Icons.wifi_off_rounded, color: AppTheme.ink),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          errorMessage!,
                          style: const TextStyle(
                            color: AppTheme.ink,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: onRetry,
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.ink,
                        ),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
            SectionTitle(
              isToday
                  ? "Today's routines"
                  : "${_weekdaysLong[selectedDate.weekday - 1]}'s routines",
              trailing: Tag(
                text: '${dayRoutines.length}',
                color: AppTheme.lilac,
              ),
            ),
            if (!isToday && dayRoutines.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'Viewing another day. Ticks can only be added for today.',
                  style: TextStyle(
                    color: c.muted,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (dayRoutines.isEmpty && !isLoading && errorMessage == null)
              BoldBox(
                padding: const EdgeInsets.symmetric(
                  vertical: 28,
                  horizontal: 16,
                ),
                child: Column(
                  children: [
                    const Text('🌱', style: TextStyle(fontSize: 38)),
                    const SizedBox(height: 8),
                    Text(
                      isToday
                          ? 'No routines scheduled for today'
                          : 'No routines scheduled for this day',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tap + to plant a new one.',
                      style: TextStyle(
                        color: c.muted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            for (final routine in dayRoutines)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _RoutineTile(
                  routine: routine,
                  isToday: isToday,
                  onToggle: () => onToggle(routine),
                ),
              ),
          ],
        ),
      ),
      floatingActionButton: Tooltip(
        message: 'Add routine',
        child: Semantics(
          button: true,
          label: 'Add routine',
          child: BoldBox(
            color: AppTheme.tomato,
            radius: 22,
            padding: EdgeInsets.zero,
            onTap: onAdd,
            child: const SizedBox(
              width: 60,
              height: 60,
              child: Icon(Icons.add_rounded, size: 34, color: AppTheme.ink),
            ),
          ),
        ),
      ),
    );
  }
}

const _weekdaysLong = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
const _monthsShort = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _shortDate(DateTime d) => '${d.day} ${_monthsShort[d.month - 1]}';

/// Progress bar with an ink outline.
class _InkBar extends StatelessWidget {
  const _InkBar({required this.fraction, required this.color});
  final double fraction;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 16,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: AppTheme.ink, width: 2),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(99),
        child: Align(
          alignment: Alignment.centerLeft,
          child: AnimatedFractionallySizedBox(
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOutCubic,
            widthFactor: fraction.clamp(0.0, 1.0),
            heightFactor: 1,
            child: Container(color: color),
          ),
        ),
      ),
    );
  }
}

/// One routine on the Today screen: tap anywhere to tick it.
class _RoutineTile extends StatelessWidget {
  const _RoutineTile({
    required this.routine,
    required this.isToday,
    required this.onToggle,
  });

  final RoutineData routine;
  final bool isToday;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final c = RM.of(context);
    final style = CategoryStyle.of(routine.category);
    final done = isToday && routine.done;
    return BoldBox(
      color: done ? c.soft : c.card,
      padding: const EdgeInsets.all(12),
      onTap: isToday ? onToggle : null,
      child: Row(
        children: [
          EmojiTile(emoji: routine.emoji, color: style.fill),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  routine.title,
                  style: TextStyle(
                    fontFamily: AppTheme.display,
                    fontWeight: FontWeight.w700,
                    fontSize: 17,
                    color: done ? c.muted : c.text,
                    decoration: done ? TextDecoration.lineThrough : null,
                    decorationColor: AppTheme.tomato,
                    decorationThickness: 2.5,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    Tag(
                      text: routine.endTime == null
                          ? routine.time
                          : '${routine.time} – ${routine.endTime}',
                      icon: Icons.schedule_rounded,
                    ),
                    CategoryChip(category: routine.category),
                    if (routine.deadline != null)
                      Tag(
                        text: 'Due ${_shortDate(routine.deadline!)}',
                        color: const Color(0xFFFFD6CF),
                        icon: Icons.flag_rounded,
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          CheckBubble(checked: done, onTap: isToday ? onToggle : null),
        ],
      ),
    );
  }
}

class ScheduleScreen extends StatelessWidget {
  const ScheduleScreen({
    super.key,
    required this.routines,
    required this.selectedDate,
    required this.onSelectDate,
  });

  final List<RoutineData> routines;
  final DateTime selectedDate;
  final ValueChanged<DateTime> onSelectDate;

  @override
  Widget build(BuildContext context) {
    final c = RM.of(context);
    final isToday = _isSameDay(selectedDate, DateTime.now());
    final dayRoutines = _routinesOn(routines, selectedDate);
    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
          children: [
            ScreenHeader(
              kicker: '${months[selectedDate.month - 1]} ${selectedDate.year}',
              title: 'Schedule',
            ),
            WeekStrip(selectedDate: selectedDate, onSelect: onSelectDate),
            const SizedBox(height: 20),
            SectionTitle(
              isToday
                  ? 'Today’s timeline'
                  : '${RoutineData.weekdayNames[selectedDate.weekday - 1]} ${selectedDate.day} timeline',
              trailing: Tag(
                text: '${dayRoutines.length} items',
                color: AppTheme.mint,
              ),
            ),
            if (dayRoutines.isEmpty)
              BoldBox(
                padding: const EdgeInsets.symmetric(
                  vertical: 26,
                  horizontal: 16,
                ),
                child: Column(
                  children: [
                    const Text('🗓️', style: TextStyle(fontSize: 34)),
                    const SizedBox(height: 8),
                    Text(
                      'Nothing scheduled for this day.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ],
                ),
              ),
            for (var i = 0; i < dayRoutines.length; i++)
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 66,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const SizedBox(height: 10),
                          Text(
                            dayRoutines[i].time.replaceAll(
                              RegExp(r'\s?[AP]M', caseSensitive: false),
                              '',
                            ),
                            style: TextStyle(
                              fontFamily: AppTheme.display,
                              fontWeight: FontWeight.w800,
                              fontSize: 17,
                              color: c.text,
                            ),
                          ),
                          Text(
                            dayRoutines[i].minutesOfDay < 12 * 60 ? 'AM' : 'PM',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1,
                              color: c.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 20,
                      child: Column(
                        children: [
                          const SizedBox(height: 12),
                          Container(
                            width: 18,
                            height: 18,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: CategoryStyle.of(dayRoutines[i].category)
                                  .accent,
                              border: Border.all(color: c.line, width: 2),
                            ),
                          ),
                          Expanded(
                            child: Container(
                              width: 3,
                              color: i == dayRoutines.length - 1
                                  ? Colors.transparent
                                  : c.line,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: BoldBox(
                          color: CategoryStyle.of(dayRoutines[i].category).fill,
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    dayRoutines[i].emoji,
                                    style: const TextStyle(fontSize: 18),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      dayRoutines[i].title,
                                      style: const TextStyle(
                                        fontFamily: AppTheme.display,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 16,
                                        color: AppTheme.ink,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  Tag(
                                    text: dayRoutines[i].endTime == null
                                        ? dayRoutines[i].time
                                        : '${dayRoutines[i].time} – ${dayRoutines[i].endTime}',
                                    color: Colors.white,
                                    icon: Icons.schedule_rounded,
                                  ),
                                  Tag(
                                    text: dayRoutines[i].category,
                                    color: Colors.white,
                                    icon: CategoryStyle.of(
                                      dayRoutines[i].category,
                                    ).icon,
                                  ),
                                  if (dayRoutines[i].deadline != null)
                                    Tag(
                                      text:
                                          'Due ${_shortDate(dayRoutines[i].deadline!)}',
                                      color: const Color(0xFFFFD6CF),
                                      icon: Icons.flag_rounded,
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class TimeScreen extends StatefulWidget {
  const TimeScreen({
    super.key,
    required this.routines,
    this.now = DateTime.now,
    this.reminders,
  });

  final List<RoutineData> routines;
  final ReminderService? reminders;

  /// The clock. Tests pass their own.
  final DateTime Function() now;

  @override
  State<TimeScreen> createState() => _TimeScreenState();
}

class _TimeScreenState extends State<TimeScreen> with WidgetsBindingObserver {
  static const _sessionSeconds = 25 * 60;

  Timer? _timer;
  int _remainingSeconds = _sessionSeconds;

  /// When the running session ends, or null if the timer isn't running.
  DateTime? _endsAt;
  RoutineData? _selectedTask;

  bool get _isRunning => _endsAt != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.routines.isNotEmpty) {
      _selectedTask = widget.routines.first;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_isRunning) widget.reminders?.cancelFocusEnd();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _updateRemaining();
  }

  /// Works out the time left from the clock. Counting ticks would fall behind,
  /// because phones pause timers while the app is in the background.
  void _updateRemaining() {
    final endsAt = _endsAt;
    if (endsAt == null || !mounted) return;
    final left = endsAt.difference(widget.now());
    if (left > Duration.zero) {
      setState(() => _remainingSeconds = (left.inMilliseconds / 1000).ceil());
      return;
    }
    _timer?.cancel();
    setState(() {
      _remainingSeconds = 0;
      _endsAt = null;
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Focus session complete')));
  }

  void _toggleTimer() {
    if (_isRunning) {
      _updateRemaining();
      _stopTimer();
      return;
    }
    setState(() {
      // Start after a finished session begins a new one.
      if (_remainingSeconds == 0) _remainingSeconds = _sessionSeconds;
      _endsAt = widget.now().add(Duration(seconds: _remainingSeconds));
    });
    widget.reminders?.setFocusEnd(_endsAt!);
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _updateRemaining(),
    );
  }

  void _resetTimer() {
    _stopTimer();
    setState(() => _remainingSeconds = _sessionSeconds);
  }

  void _stopTimer() {
    // If the session has just finished, its notification should stay.
    if (!_isRunning) return;
    _timer?.cancel();
    widget.reminders?.cancelFocusEnd();
    setState(() => _endsAt = null);
  }

  @override
  Widget build(BuildContext context) {
    final c = RM.of(context);
    final minutes = (_remainingSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (_remainingSeconds % 60).toString().padLeft(2, '0');
    // Due today still counts as upcoming; earlier dates do not.
    final now = widget.now();
    final today = DateTime(now.year, now.month, now.day);
    final deadlines =
        widget.routines
            .where((r) => r.deadline != null && !r.deadline!.isBefore(today))
            .toList()
          ..sort((a, b) => a.deadline!.compareTo(b.deadline!));

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
          children: [
            const ScreenHeader(kicker: 'Deep work', title: 'Focus Time'),
            BoldBox(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
              child: Column(
                children: [
                  DropdownButtonFormField<RoutineData>(
                    // Rebuild when routines change so a deleted routine is
                    // never left selected.
                    key: ValueKey(
                      Object.hashAll(widget.routines.map((r) => r.id)),
                    ),
                    initialValue: widget.routines.contains(_selectedTask)
                        ? _selectedTask
                        : (widget.routines.isEmpty
                              ? null
                              : widget.routines.first),
                    isExpanded: true,
                    borderRadius: BorderRadius.circular(16),
                    dropdownColor: c.card,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: c.text,
                      fontSize: 15,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Focus on',
                      prefixIcon: Icon(Icons.center_focus_strong_rounded),
                    ),
                    items: [
                      for (final routine in widget.routines)
                        DropdownMenuItem(
                          value: routine,
                          child: Text(
                            '${routine.emoji}  ${routine.title}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (routine) =>
                        setState(() => _selectedTask = routine),
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: 236,
                    height: 236,
                    child: CustomPaint(
                      painter: _FocusRingPainter(
                        progress: _remainingSeconds / _sessionSeconds,
                        track: c.soft,
                        line: c.line,
                      ),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '$minutes:$seconds',
                              style: TextStyle(
                                fontFamily: AppTheme.display,
                                fontWeight: FontWeight.w800,
                                fontSize: 56,
                                height: 1,
                                color: c.text,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                            Tag(
                              text: _isRunning ? 'FOCUSING' : '25 MINUTES',
                              color: _isRunning
                                  ? AppTheme.mint
                                  : AppTheme.sunflower,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: BoldButton(
                          label: _isRunning ? 'Pause' : 'Start',
                          icon: _isRunning
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          color: _isRunning
                              ? AppTheme.sunflower
                              : AppTheme.tomato,
                          onPressed: _toggleTimer,
                        ),
                      ),
                      const SizedBox(width: 12),
                      BoldIconButton(
                        icon: Icons.refresh_rounded,
                        tooltip: 'Reset timer',
                        onPressed: _resetTimer,
                        size: 58,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            const SectionTitle('Upcoming deadlines'),
            if (deadlines.isEmpty)
              BoldBox(
                child: Text(
                  'No deadlines coming up. Nice!',
                  style: TextStyle(fontWeight: FontWeight.w600, color: c.text),
                ),
              ),
            for (final routine in deadlines)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: BoldBox(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: AppTheme.sunflower,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppTheme.ink, width: 2),
                        ),
                        child: const Icon(
                          Icons.flag_rounded,
                          color: AppTheme.ink,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              routine.title,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Due ${routine.deadline!.day}/${routine.deadline!.month}/${routine.deadline!.year}',
                              style: TextStyle(
                                color: c.muted,
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Tag(
                        text: '${routine.durationMinutes} min',
                        color: AppTheme.lilac,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The focus timer ring: an outlined track with a thick tomato arc.
class _FocusRingPainter extends CustomPainter {
  _FocusRingPainter({
    required this.progress,
    required this.track,
    required this.line,
  });

  final double progress;
  final Color track;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final r = size.width / 2 - 14;
    const w = 20.0;
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = w,
    );
    final outline = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(center, r + w / 2, outline);
    canvas.drawCircle(center, r - w / 2, outline);
    final sweep = progress.clamp(0.0, 1.0) * math.pi * 2;
    if (sweep > 0) {
      final rect = Rect.fromCircle(center: center, radius: r);
      canvas.drawArc(
        rect,
        -math.pi / 2,
        sweep,
        false,
        Paint()
          ..color = AppTheme.tomato
          ..style = PaintingStyle.stroke
          ..strokeWidth = w - 2
          ..strokeCap = StrokeCap.round,
      );
      final end = -math.pi / 2 + sweep;
      final knob = center + Offset(math.cos(end), math.sin(end)) * r;
      canvas.drawCircle(knob, 13, Paint()..color = AppTheme.sunflower);
      canvas.drawCircle(knob, 13, outline..strokeWidth = 2.4);
    }
  }

  @override
  bool shouldRepaint(covariant _FocusRingPainter old) =>
      old.progress != progress || old.track != track || old.line != line;
}

class AllRoutinesScreen extends StatelessWidget {
  const AllRoutinesScreen({
    super.key,
    required this.routines,
    required this.onAdd,
    required this.onEdit,
    required this.onDelete,
  });

  final List<RoutineData> routines;
  final VoidCallback onAdd;
  final ValueChanged<RoutineData> onEdit;
  final ValueChanged<RoutineData> onDelete;

  @override
  Widget build(BuildContext context) {
    final c = RM.of(context);
    final header = ScreenHeader(
      kicker: '${routines.length} saved',
      title: 'All Routines',
      actions: [
        BoldButton(
          label: 'New',
          icon: Icons.add_rounded,
          color: AppTheme.sunflower,
          onPressed: onAdd,
          expand: false,
          height: 48,
        ),
      ],
    );
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: routines.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  children: [
                    header,
                    const Spacer(),
                    BoldBox(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        children: [
                          const Text('🪴', style: TextStyle(fontSize: 44)),
                          const SizedBox(height: 10),
                          Text(
                            'No saved routines yet',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Tap New to add your first routine.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: c.muted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 16),
                          BoldButton(
                            label: 'Add Routine',
                            icon: Icons.add_rounded,
                            onPressed: onAdd,
                          ),
                        ],
                      ),
                    ),
                    const Spacer(flex: 2),
                  ],
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
                children: [
                  header,
                  for (final routine in routines)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: BoldBox(
                        padding: const EdgeInsets.all(12),
                        onTap: () => onEdit(routine),
                        child: Row(
                          children: [
                            EmojiTile(
                              emoji: routine.emoji,
                              color: CategoryStyle.of(routine.category).fill,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    routine.title,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontSize: 17),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '${routine.time} · ${routine.repeatDays.length == 7 ? 'Every day' : routine.repeatDays.join(', ')}',
                                    style: TextStyle(
                                      color: c.muted,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  CategoryChip(category: routine.category),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            BoldIconButton(
                              icon: Icons.edit_rounded,
                              tooltip: 'Edit',
                              size: 40,
                              onPressed: () => onEdit(routine),
                            ),
                            const SizedBox(width: 8),
                            BoldIconButton(
                              icon: Icons.delete_rounded,
                              tooltip: 'Delete',
                              size: 40,
                              color: const Color(0xFFFFD6CF),
                              iconColor: AppTheme.ink,
                              onPressed: () async {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (dialogContext) => AlertDialog(
                                    title: const Text('Delete routine?'),
                                    content: Text(
                                      'Remove "${routine.title}" from your routines?',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(dialogContext, false),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.pop(dialogContext, true),
                                        style: FilledButton.styleFrom(
                                          backgroundColor: AppTheme.danger,
                                          foregroundColor: Colors.white,
                                        ),
                                        child: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true) {
                                  onDelete(routine);
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

class ProgressScreen extends StatelessWidget {
  const ProgressScreen({
    super.key,
    required this.routines,
    this.history = const {},
  });

  final List<RoutineData> routines;

  /// Completion % per day, keyed by `yyyy-MM-dd`.
  final Map<String, int> history;

  @override
  Widget build(BuildContext context) {
    final todays = _routinesOn(routines, DateTime.now());
    final done = todays.where((routine) => routine.done).length;
    final missed = todays.length - done;
    final percent = todays.isEmpty ? 0 : (done * 100 ~/ todays.length);
    // Last 7 days ending today, from saved history (today is always live).
    const dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final days = [
      for (var i = 6; i >= 0; i--) today.subtract(Duration(days: i)),
    ];
    final weekly = [
      for (final day in days)
        day == today ? percent : (history[_dateKey(day)] ?? 0),
    ];
    final labels = [
      for (final day in days)
        day == today ? 'Today' : dayNames[day.weekday - 1],
    ];
    final trackedDays = days
        .where((day) => day == today || history.containsKey(_dateKey(day)))
        .length;
    final weeklyAverage = trackedDays == 0
        ? 0
        : weekly.reduce((a, b) => a + b) ~/ trackedDays;

    final c = RM.of(context);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
          children: [
            const ScreenHeader(
              kicker: 'Completed vs. missed',
              title: 'Progress',
            ),
            Row(
              children: [
                Expanded(
                  child: _KpiCard(
                    value: '$done',
                    label: 'Completed today',
                    color: AppTheme.mint,
                    icon: Icons.check_circle_rounded,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _KpiCard(
                    value: '$missed',
                    label: 'Still to do',
                    color: const Color(0xFFFFC9BC),
                    icon: Icons.hourglass_bottom_rounded,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            BoldBox(
              color: AppTheme.sunflower,
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Today's consistency",
                          style: TextStyle(
                            fontFamily: AppTheme.display,
                            fontWeight: FontWeight.w800,
                            fontSize: 18,
                            color: AppTheme.ink,
                          ),
                        ),
                        const SizedBox(height: 10),
                        _InkBar(fraction: percent / 100, color: AppTheme.leaf),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Text(
                    '$percent%',
                    style: const TextStyle(
                      fontFamily: AppTheme.display,
                      fontWeight: FontWeight.w800,
                      fontSize: 40,
                      color: AppTheme.ink,
                      height: 1,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            BoldBox(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Last 7 days',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      Tag(text: 'Avg $weeklyAverage%', color: AppTheme.lilac),
                    ],
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    // Leaves room for a full bar's bounce as it grows.
                    height: 190,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (var i = 0; i < weekly.length; i++)
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Text(
                                  '${weekly[i]}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: c.muted,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 500),
                                  curve: Curves.easeOutBack,
                                  height: 120 * math.max(weekly[i], 4) / 100,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: i == weekly.length - 1
                                        ? AppTheme.tomato
                                        : AppTheme.cobalt,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: c.line, width: 2),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  labels[i],
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    color: i == weekly.length - 1
                                        ? c.text
                                        : c.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  const _KpiCard({
    required this.value,
    required this.label,
    required this.color,
    required this.icon,
  });

  final String value;
  final String label;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return BoldBox(
      color: color,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: AppTheme.ink, size: 26),
          const SizedBox(height: 10),
          Text(
            value,
            style: const TextStyle(
              fontFamily: AppTheme.display,
              fontWeight: FontWeight.w800,
              fontSize: 40,
              height: 1,
              color: AppTheme.ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppTheme.ink,
            ),
          ),
        ],
      ),
    );
  }
}

class AddEditRoutineScreen extends StatefulWidget {
  const AddEditRoutineScreen({
    super.key,
    this.routine,
    required this.onSave,
    this.onDelete,
    this.reminders,
  });

  final RoutineData? routine;

  /// Completes when the routine is stored, or throws [RoutineSyncException].
  final Future<void> Function(RoutineData routine) onSave;
  final VoidCallback? onDelete;
  final ReminderService? reminders;

  @override
  State<AddEditRoutineScreen> createState() => _AddEditRoutineScreenState();
}

class _AddEditRoutineScreenState extends State<AddEditRoutineScreen>
    with WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _time;
  late final TextEditingController _endTime;
  late List<String> _days;

  /// After a failed save, re-check fields as they change so old errors clear.
  bool _showErrorsLive = false;

  bool _isSaving = false;
  String? _saveError;
  final _saveErrorKey = GlobalKey();

  /// Fixed for the life of the form, so retrying a failed save can never
  /// create the routine twice.
  late final String _routineId;
  late String _category;
  late String _emoji;
  DateTime? _deadline;
  late bool _remind;
  bool _notificationsAllowed = true;

  static const _allDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _icons = ['🌿', '📚', '💻', '🏃', '💧', '📖', '🧘', '🌙'];

  Future<void> _pickTime(TextEditingController controller) async {
    final current = RoutineData.parseMinutes(controller.text);
    final picked = await showTimePicker(
      context: context,
      initialTime: current == null
          ? TimeOfDay.now()
          : TimeOfDay(hour: current ~/ 60, minute: current % 60),
    );
    if (picked != null && mounted) {
      setState(() => controller.text = picked.format(context));
    }
  }

  @override
  void initState() {
    super.initState();
    final routine = widget.routine;
    _routineId = routine?.id ?? RoutineData._newId();
    _title = TextEditingController(text: routine?.title ?? '');
    _time = TextEditingController(text: routine?.time ?? '');
    _endTime = TextEditingController(text: routine?.endTime ?? '');
    _days = List<String>.from(
      routine?.repeatDays ?? const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri'],
    );
    _category = routine?.category ?? 'Study';
    _emoji = routine?.emoji ?? '🌿';
    _deadline = routine?.deadline;
    _remind = routine?.remind ?? true;
    WidgetsBinding.instance.addObserver(this);
    _checkNotifications();
  }

  // The user may have just changed this in the phone's settings.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkNotifications();
  }

  Future<void> _checkNotifications() async {
    final allowed = await widget.reminders?.isAllowed() ?? true;
    if (mounted) setState(() => _notificationsAllowed = allowed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _title.dispose();
    _time.dispose();
    _endTime.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) {
      setState(() => _showErrorsLive = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please check the highlighted fields')),
      );
      return;
    }
    if (_days.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select at least one repeat day')),
      );
      return;
    }
    final endTime = _endTime.text.trim();
    final start = RoutineData.parseMinutes(_time.text);
    final end = RoutineData.parseMinutes(endTime);
    final routine = RoutineData(
      id: _routineId,
      title: _title.text.trim(),
      time: _time.text.trim().isEmpty ? '07:00 PM' : _time.text.trim(),
      endTime: endTime.isEmpty ? null : endTime,
      durationMinutes: start != null && end != null
          ? end - start
          : widget.routine?.durationMinutes ?? 30,
      repeatDays: _days,
      category: _category,
      done: widget.routine?.done ?? false,
      emoji: _emoji,
      deadline: _deadline,
      remind: _remind,
    );

    setState(() {
      _isSaving = true;
      _saveError = null;
    });
    try {
      await widget.onSave(routine);
      if (mounted) Navigator.of(context).pop();
    } on RoutineSyncException catch (e) {
      if (mounted) {
        setState(() => _saveError = e.message);
        _showSaveError();
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  /// The error sits at the bottom of a long form, so scroll until it and the
  /// Save button are fully on screen.
  void _showSaveError() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = _saveErrorKey.currentContext;
      if (box == null || !box.mounted) return;
      Scrollable.ensureVisible(
        box,
        alignment: 0.5,
        duration: const Duration(milliseconds: 250),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = RM.of(context);
    final isEdit = widget.routine != null;
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 10),
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    );
    return PopScope(
      canPop: !_isSaving,
      child: Scaffold(
        body: SafeArea(
          child: Form(
            key: _formKey,
            autovalidateMode: _showErrorsLive
                ? AutovalidateMode.always
                : AutovalidateMode.disabled,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 30),
              children: [
                Row(
                  children: [
                    BoldIconButton(
                      icon: Icons.arrow_back_rounded,
                      tooltip: 'Back',
                      onPressed: _isSaving
                          ? null
                          : () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isEdit ? 'EDIT' : 'NEW ROUTINE',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.6,
                              color: c.muted,
                            ),
                          ),
                          Text(
                            isEdit ? 'Edit Routine' : 'Add Routine',
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                label('What do you want to do?'),
                TextFormField(
                  key: const Key('routineTitleField'),
                  controller: _title,
                  textInputAction: TextInputAction.next,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: c.text,
                    fontSize: 16,
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Routine title is required';
                    }
                    return null;
                  },
                  decoration: const InputDecoration(
                    labelText: 'Routine Title',
                    hintText: 'e.g. Gym session',
                    prefixIcon: Icon(Icons.edit_rounded),
                  ),
                ),
                label('Pick an icon'),
                Wrap(
                  spacing: 8,
                  runSpacing: 10,
                  children: [
                    for (final icon in _icons)
                      BoldChoice(
                        selected: _emoji == icon,
                        selectedColor: AppTheme.sunflower,
                        padding: const EdgeInsets.all(9),
                        onTap: () => setState(() => _emoji = icon),
                        child: Text(icon, style: const TextStyle(fontSize: 22)),
                      ),
                  ],
                ),
                label('When?'),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        key: const Key('routineTimeField'),
                        controller: _time,
                        readOnly: true,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: c.text,
                        ),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return 'Pick a start time';
                          }
                          return null;
                        },
                        onTap: () => _pickTime(_time),
                        decoration: const InputDecoration(
                          labelText: 'Start',
                          prefixIcon: Icon(Icons.schedule_rounded),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextFormField(
                        key: const Key('routineEndTimeField'),
                        controller: _endTime,
                        readOnly: true,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: c.text,
                        ),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return null;
                          }
                          final start = RoutineData.parseMinutes(_time.text);
                          final end = RoutineData.parseMinutes(value);
                          if (start != null && end != null && end <= start) {
                            return 'Must be after start';
                          }
                          return null;
                        },
                        onTap: () => _pickTime(_endTime),
                        decoration: InputDecoration(
                          labelText: 'End (optional)',
                          prefixIcon: const Icon(Icons.timelapse_rounded),
                          suffixIcon: _endTime.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Clear end time',
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () =>
                                      setState(() => _endTime.clear()),
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
                label('Repeat on'),
                Row(
                  children: [
                    for (final day in _allDays)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2.5),
                          child: BoldChoice(
                            selected: _days.contains(day),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            radius: 12,
                            onTap: () => setState(() {
                              if (_days.contains(day)) {
                                _days.remove(day);
                              } else {
                                _days.add(day);
                              }
                            }),
                            child: Center(
                              child: Text(
                                day,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                label('Category'),
                Row(
                  children: [
                    for (final cat in const ['Study', 'Health', 'Personal'])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: BoldChoice(
                            selected: _category == cat,
                            selectedColor: CategoryStyle.of(cat).fill,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            onTap: () => setState(() => _category = cat),
                            child: Column(
                              children: [
                                Icon(
                                  CategoryStyle.of(cat).icon,
                                  size: 22,
                                  color: _category == cat
                                      ? AppTheme.ink
                                      : c.text,
                                ),
                                const SizedBox(height: 4),
                                Text(cat),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                label('Deadline'),
                BoldBox(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                  color: _deadline == null ? c.card : const Color(0xFFFFD6CF),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      firstDate: DateTime.now().subtract(
                        const Duration(days: 365),
                      ),
                      lastDate: DateTime.now().add(
                        const Duration(days: 365 * 2),
                      ),
                      initialDate: _deadline ?? DateTime.now(),
                    );
                    if (picked != null) setState(() => _deadline = picked);
                  },
                  child: Row(
                    children: [
                      Icon(
                        Icons.flag_rounded,
                        color: _deadline == null ? c.text : AppTheme.ink,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _deadline == null
                              ? 'Add a deadline (optional)'
                              : 'Due ${_deadline!.day}/${_deadline!.month}/${_deadline!.year}',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: _deadline == null ? c.text : AppTheme.ink,
                          ),
                        ),
                      ),
                      if (_deadline != null)
                        GestureDetector(
                          onTap: () => setState(() => _deadline = null),
                          child: const Tooltip(
                            message: 'Remove deadline',
                            child: Icon(
                              Icons.close_rounded,
                              color: AppTheme.ink,
                            ),
                          ),
                        )
                      else
                        Icon(Icons.chevron_right_rounded, color: c.text),
                    ],
                  ),
                ),
                if (widget.reminders != null) ...[
                  label('Reminder'),
                  _buildReminderBox(c),
                ],
                const SizedBox(height: 28),
                if (_saveError != null)
                  Padding(
                    key: _saveErrorKey,
                    padding: const EdgeInsets.only(bottom: 14),
                    child: BoldBox(
                      color: const Color(0xFFFFD6CF),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.cloud_off_rounded,
                            color: AppTheme.ink,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Not saved. $_saveError',
                              style: const TextStyle(
                                color: AppTheme.ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                BoldButton(
                  label: 'Save Routine',
                  icon: Icons.check_rounded,
                  loading: _isSaving,
                  onPressed: _save,
                ),
                if (widget.onDelete != null) ...[
                  const SizedBox(height: 12),
                  BoldButton(
                    label: 'Delete Routine',
                    icon: Icons.delete_rounded,
                    color: const Color(0xFFFFD6CF),
                    onPressed: _isSaving
                        ? null
                        : () {
                            widget.onDelete?.call();
                            if (Navigator.of(context).canPop()) {
                              Navigator.of(context).pop();
                            }
                          },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildReminderBox(RM c) {
    final showOff = _remind && !_notificationsAllowed;
    return BoldBox(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      onTap: () => setState(() => _remind = !_remind),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.notifications_rounded, color: c.text),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Remind me',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'At the start time, and at 9 AM the day before and the '
                      'day of a deadline',
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                key: const Key('remindSwitch'),
                value: _remind,
                onChanged: (on) => setState(() => _remind = on),
              ),
            ],
          ),
          if (showOff)
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Notifications are off for RoutineMate.',
                    style: TextStyle(
                      color: c.text,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => widget.reminders?.openSettings(),
                  child: const Text('Turn on'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
