# RoutineMate

RoutineMate is a mobile and web routine-tracking application for students. It combines daily planning, scheduling, deadlines, focus timers, progress tracking, Firebase authentication, REST API practice, local progress persistence, and a cinematic Sky Garden.

## Features

- Demo login, plus Firebase Email/Password accounts
- Daily, weekly, and category-based routine organization
- Scheduled start times and optional deadlines
- Calendar and timeline views
- 25-minute focus timer
- Android reminders when a routine starts, before deadlines, and when a focus session ends
- Animated Sky Garden that changes with the time of day
- Flowers for completed routines and full-bloom celebration
- Light and dark themes with saved preference
- Automatic routine tick reset each new day
- Loading, success, retry, validation, and error states
- REST API integration using JSONPlaceholder
- Routines saved to Firestore for signed-in accounts, with a copy on the phone for offline use

## Demo Login

- Email: `demo@routinemate.app`
- Password: `routine123`

The demo login is intended for class demonstration. Real accounts continue through Firebase Email/Password Authentication.

## Run

```powershell
cd RoutineMate
flutter pub get
flutter run
```

For Chrome:

```powershell
flutter run -d chrome
```

## Test

```powershell
flutter analyze
flutter test
```

## Main Project Areas

- `lib/presentation/screens/routine_mate_app.dart` - main UI, Sky Garden, schedule, timer and navigation
- `lib/core/theme/app_theme.dart` - light and dark themes
- `lib/data/datasources/` - Firebase Auth and REST API connections
- `lib/data/repositories/` - repository implementations
- `lib/domain/` - entities and repository contracts
- `lib/data/schemas/firestore_schema.dart` - Firestore structure
- `test/widget_test.dart` - widget and model tests

## Documentation

Lab submission notes and the Sky Garden concept are stored in `docs/`.
