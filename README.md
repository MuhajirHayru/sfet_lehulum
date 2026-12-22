# sfet_lehulum

Subscription-based (SaaS) **tailor shop management** app: customers, measurements,
orders, staff, reports and Ethiopian-calendar support — with a Firebase-backed
account system (phone + password login, device binding, 14-day free trial,
admin-managed plans) and a web admin dashboard.

UI: **English + Amharic (አማርኛ)**.

---

## How it works

| Layer | Where | What it does |
|---|---|---|
| Mobile app | `lib/` (Flutter) | Shop management, offline-first. Login/sign-up, device binding, biometric unlock, trial/subscription status |
| Cloud Functions | `functions/` (TypeScript, Node 22) | `registerAccount` (device lock + trial), `getAccessGrant` (single enforcement point, returns an Ed25519-signed grant), `updateMyProfile`, and the admin API (23 callables) |
| Firestore | `firestore.rules` | Users read only their own profile and can only edit name/address; devices, payments, audit log are function-only; admins manage via custom claim |
| Admin dashboard | `dashboard/src` (Firebase Hosting) | Overview + charts, user management (block, password reset, delete, device approve, access approve/revoke, trial extend, plan assign, payment status), plan CRUD, audit log |
| Signing | `functions/.env` + `lib/core/grant_key.dart` | Ed25519 keypair: private half signs access grants (never committed), public half compiled into the app to verify offline grants |

**Nothing security-relevant is decided on the device.** Trial, expiry,
blocking, device lock and access grants are computed server-side from server
timestamps; the offline fallback verifies a signed, short-lived grant.

## Requirements

- Flutter SDK 3.12+ (Dart 3.12+), Node.js **22**, Firebase CLI (`npm i -g firebase-tools`)
- A Firebase project on the **Blaze** plan (Cloud Functions v2 require it)
- Java (e.g. Android Studio's bundled JBR) for the Firestore emulator and Android builds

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

**Production switch:** in `lib/firebase_options.dart` set
`useFirebaseEmulators = false` (or build with
`--dart-define=USE_FIREBASE_EMULATORS=false`).

Enable **Email/Password** sign-in (Authentication → Sign-in method) — the app
maps phone numbers to `<digits>@phone.sfetlehulum.app` auth identities.

### App Check

Console → App Check → register the Android app (Play Integrity) and iOS app
(App Attest). Web App Check is not enforced for admin callables; mobile
callables (`registerAccount`, `getAccessGrant`, `updateMyProfile`) have
`enforceAppCheck: true`.

### Grant signing keys

```bash
cd functions
npm install
npm run grant-key:generate   # writes functions/.env (secret) + lib/core/grant_key.dart (public)
```

Deploy the functions **after** generating keys so they can sign grants.

## 2. Deploy

```bash
firebase deploy --only firestore:rules,firestore:indexes
firebase deploy --only functions
firebase deploy --only hosting
```

## 3. Create the first admin

```bash
cd functions
GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json \
  node scripts/setup-admin.mjs admin@example.com --password 'a-strong-password'
```

This sets the `admin` custom claim (the only way to get dashboard access) and
records it in the audit log. **Keep the password out of the repository.**

## 4. Run the mobile app

```bash
flutter pub get
flutter run                     # debug
flutter build apk --release     # installable APK
flutter build appbundle --release
```

Release signing: run `./tool/make-release-keystore.sh` once; it creates
`android/key.properties` + `android/app/sfet-release.jks` (both git-ignored).
Without it, release builds fall back to the debug key with a warning.

## 5. Local development with emulators

```bash
cd functions && npm run serve   # auth + firestore + functions + hosting
# in another shell, seed demo data:
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 \
  node scripts/seed-emulator.mjs
```

- Dashboard: http://127.0.0.1:5000 (admin: `admin@demo.local` / `demo-admin-pass`)
- Emulator UI: http://127.0.0.1:4000
- The Flutter app connects to the emulators automatically in debug builds

## Tests

```bash
cd functions
npm test                 # 37 unit tests (access policy, validation, grants, guards)
npm run test:integration # 46 emulator tests (functions + security rules)
cd ..
flutter test             # 40 tests (phone parity, grant verification, widgets)
flutter analyze
```

The phone-normalization rules are mirrored between
`functions/src/validation.ts` and `lib/core/phone.dart` and both are tested —
keep them in sync.

## Subscription model

- Every new account gets a **14-day trial** (server timestamps only)
- After the trial the app is locked with a "contact admin" screen
- The admin creates plans (name, duration, amount, active) in the dashboard,
  assigns one to a user, and marks payment **paid / pending / unpaid** — no
  in-app payments
- Admins can also approve access directly (unlimited or for N days), extend
  trials, block/unblock accounts, reset passwords, and approve device changes

## Data stored on the phone

Shop records (customers, measurements, orders, payments) stay in a local
SQLite file in the public `SFET_LEHULUM` folder (Android) and survive
uninstalls. Only account status uses the network.

## Repository hygiene

Never commit: `android/key.properties`, `*.jks`, `functions/.env`,
service-account JSONs, `google-services.json` / `GoogleService-Info.plist`,
or real `firebase_options.dart` values for a restricted key. `.gitignore`
covers all of these.

## Project layout

```
lib/            Flutter app (screens, services/account_provider.dart, core/)
functions/      Cloud Functions (src/, test/, scripts/)
dashboard/src/  Admin dashboard (no build step)
firestore.rules Firestore security rules
firestore.indexes.json
firebase.json   Hosting + Functions + emulator config
tool/           Icon generator, keystore helper
```
