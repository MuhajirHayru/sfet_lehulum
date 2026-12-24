# sfet_lehulum

Subscription-based (SaaS) **tailor shop management** app: customers, measurements,
orders, staff, reports and Ethiopian-calendar support — with a Firebase-backed
account system (phone + password login, multi-device access, 14-day free trial,
admin-managed plans) and a web admin dashboard.

UI: **English + Amharic (አማርኛ)**.

---

## How it works

| Layer | Where | What it does |
|---|---|---|
| Mobile app | `lib/` (Flutter) | Shop management, offline-first; Firebase Auth, multi-device Firestore sync and device-local biometric unlock |
| Firestore | `firestore.rules` | Per-account shop-data access; admins are authorized by a custom claim |
| Background sync | Android WorkManager + foreground retry | Retries queued Firestore sync when network connectivity is available |
| Admin dashboard | `dashboard/src` (Firebase Hosting) | Overview + charts, user management (block, require password change, delete, legacy device requests, access approve/revoke, trial extend, plan assign, payment status), plan CRUD, audit log |

Shop records are written to a private per-account SQLite database first and
synchronized incrementally to `users/{uid}/data/{table}/records/{recordId}`.
The Firebase UID scopes local databases, Firestore cursors, and pending writes.
Pending writes survive app restarts; Firestore transactions prevent stale
queued writes from replacing a newer cloud version. Account access and each
user's records are protected by Firestore Security Rules. Signing in on a new
device uses normal account authentication; biometric unlock must be enabled
separately on each device. Record IDs and relationships are preserved. Fabric
and design-photo metadata syncs, but the image files and local file paths
remain device-specific.

## Requirements

- Flutter SDK 3.12+ (Dart 3.12+) and Firebase CLI (`npm i -g firebase-tools`).
- A Firebase project on the **Spark** plan is sufficient for Firebase
  Authentication and Firestore. This app does not deploy or invoke Cloud
  Functions and does not require Blaze or another paid Google Cloud service.
- Java (e.g. Android Studio's bundled JBR) for Android builds

## 1. Firebase setup

```bash
firebase login
firebase use --add            # pick your project, alias it "default"
```

Register the Android/iOS apps in the Firebase console (Android package:
`com.muhajir.sfet_lehulum`, iOS bundle: `com.muhajir.sfet-lehulum`), then
generate the Flutter config:

```bash
dart pub global activate flutterfire_cli
flutterfire configure --project=<your-project-id>
# rewrites lib/firebase_options.dart with the real values
```

**Production switch:** the app talks to the real Firebase project unless it
is built with `--dart-define=USE_FIREBASE_EMULATORS=true` (see
`lib/main.dart`); there is no emulator flag in `lib/firebase_options.dart`.

Enable **Email/Password** sign-in (Authentication → Sign-in method) — the app
maps phone numbers to `<digits>@phone.sfetlehulum.app` auth identities.

## 2. Deploy Firestore rules

```bash
firebase deploy --only firestore:rules,firestore:indexes --project=<your-project-id>
```

The deployment includes Firestore rules/indexes and (optionally) Hosting. It
does not include Cloud Functions.

## 3. Create the first admin

The `functions/` folder is kept only as a local admin toolkit; it is never
deployed and is not part of the APK. Privileged operations that need the
Admin SDK run from these scripts with a local service-account key:

```bash
cd functions
npm ci   # installs firebase-admin for the local scripts
GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json \
  node scripts/setup-admin.mjs admin@example.com --password 'a-strong-password'
```

This sets the `admin` custom claim (the only way to get dashboard access) and
records it in the audit log. **Keep the password out of the repository.**

## 4. Run the mobile app

```bash
flutter pub get
flutter run                     # debug
flutter build apk --release --target-platform android-arm64  # <50 MB ARM64 APK
flutter build appbundle --release
```

Release signing: run `./tool/make-release-keystore.sh` once; it creates
`android/key.properties` + `android/app/sfet-release.jks` (both git-ignored).
Without it, release builds fall back to the debug key with a warning.

## Tests

```bash
flutter test
flutter analyze
```

Authentication, biometric unlock, Firestore rules/synchronization and
WorkManager behavior still require validation on physical Android devices
against the configured Firebase project. Do not treat unit tests or an APK
build as proof of those integration flows.

## Subscription model

- Every new account gets a **14-day trial** (server timestamps only)
- After the trial the app is locked with a "contact admin" screen
- The admin creates plans (name, duration, amount, active) in the dashboard,
  assigns one to a user, and marks payment **paid / pending / unpaid** — no
  in-app payments
- Admins can also approve access directly (unlimited or for N days), extend
  trials, block/unblock accounts, require a user-initiated password change, and approve device changes.

## Data stored on the phone

Shop records (customers, measurements, orders, payments) stay in a local
SQLite file in the public `SFET_LEHULUM` folder (Android) and survive
uninstalls. Only Firebase Auth and Firestore sync use the network. The `functions/`
folder contains legacy server-side source and local administrative tooling;
it is not referenced by Firebase deployment configuration or the mobile app.

## Repository hygiene

Never commit: `android/key.properties`, `*.jks`, `functions/.env`,
service-account JSONs, `google-services.json` / `GoogleService-Info.plist`,
or real `firebase_options.dart` values for a restricted key. `.gitignore`
covers all of these.

## Project layout

```
lib/            Flutter app (screens, services/account_provider.dart, core/)
functions/      Legacy Cloud Functions source (retired, not deployed) + local admin scripts
dashboard/src/  Admin dashboard (no build step)
firestore.rules Firestore security rules
firestore.indexes.json
firebase.json   Hosting + Firestore config (no Functions deployment)
tool/           Icon generator, keystore helper
```
