import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/theme/app_theme.dart';
import 'data/datasources/firebase_auth_datasource.dart';
import 'data/datasources/firestore_routine_datasource.dart';
import 'data/datasources/jsonplaceholder_datasource.dart';
import 'data/repositories/api_practice_repository_impl.dart';
import 'data/repositories/firebase_auth_repository_impl.dart';
import 'data/repositories/firestore_routine_repository_impl.dart';
import 'data/services/local_reminder_service.dart';
import 'domain/repositories/api_practice_repository.dart';
import 'domain/repositories/auth_repository.dart';
import 'domain/repositories/routine_repository.dart';
import 'domain/services/reminder_service.dart';
import 'firebase_options.dart';
import 'presentation/screens/routine_mate_app.dart';

/// Build with --dart-define=USE_FIREBASE_EMULATOR=true to use the Firebase
/// Emulator Suite on this computer instead of the live project.
const useFirebaseEmulator = bool.fromEnvironment('USE_FIREBASE_EMULATOR');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  bool firebaseReady = false;
  String? firebaseError;
  AuthRepository? authRepository;
  RoutineRepository? routineRepository;

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    if (useFirebaseEmulator) {
      // Must happen before the first Auth or Firestore call.
      await FirebaseAuth.instance.useAuthEmulator('localhost', 9299);
      FirebaseFirestore.instance.useFirestoreEmulator('localhost', 8181);
    }
    firebaseReady = true;
    authRepository = FirebaseAuthRepositoryImpl(
      dataSource: FirebaseAuthDataSource(),
    );
    routineRepository = FirestoreRoutineRepositoryImpl(
      dataSource: FirestoreRoutineDataSource(),
    );
  } catch (e) {
    firebaseError = e.toString();
  }

  final apiRepository = ApiPracticeRepositoryImpl(
    dataSource: JsonPlaceholderDataSource(),
  );

  runApp(
    RoutineMateRoot(
      apiRepository: apiRepository,
      firebaseReady: firebaseReady,
      authRepository: authRepository,
      routineRepository: routineRepository,
      // Reminders are only built and tested for Android.
      reminders: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? LocalReminderService()
          : null,
      firebaseError: firebaseError,
    ),
  );
}

class RoutineMateRoot extends StatefulWidget {
  const RoutineMateRoot({
    super.key,
    this.apiRepository,
    this.firebaseReady = false,
    this.authRepository,
    this.routineRepository,
    this.reminders,
    this.firebaseError,
  });

  final ApiPracticeRepository? apiRepository;
  final bool firebaseReady;
  final AuthRepository? authRepository;
  final RoutineRepository? routineRepository;
  final ReminderService? reminders;
  final String? firebaseError;

  @override
  State<RoutineMateRoot> createState() => _RoutineMateRootState();
}

class _RoutineMateRootState extends State<RoutineMateRoot>
    with WidgetsBindingObserver {
  ThemeMode _themeMode = ThemeMode.system;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restoreTheme();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Keep the toggle icon right when the phone switches light/dark itself.
  @override
  void didChangePlatformBrightness() {
    if (_themeMode == ThemeMode.system) setState(() {});
  }

  Future<void> _restoreTheme() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('routinemate_theme');
    if (!mounted || saved == null) return;
    setState(() {
      _themeMode = saved == 'dark' ? ThemeMode.dark : ThemeMode.light;
    });
  }

  /// True when the app is actually showing dark colours, including when it
  /// follows a phone that is set to dark mode.
  bool get _isDark {
    if (_themeMode == ThemeMode.system) {
      return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark;
    }
    return _themeMode == ThemeMode.dark;
  }

  Future<void> _toggleTheme() async {
    final next = _isDark ? ThemeMode.light : ThemeMode.dark;
    setState(() => _themeMode = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'routinemate_theme',
      next == ThemeMode.dark ? 'dark' : 'light',
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'RoutineMate',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: _themeMode,
      home: RoutineMateApp(
        apiRepository: widget.apiRepository,
        authRepository: widget.authRepository,
        routineRepository: widget.routineRepository,
        reminders: widget.reminders,
        isDarkMode: _isDark,
        onToggleTheme: _toggleTheme,
      ),
    );
  }
}
