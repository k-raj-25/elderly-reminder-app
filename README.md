# Dawai Reminder

Medicine reminders for elderly parents, Android first. The parent's phone rings a
loud full-screen alarm with the pill photo and one big "Taken" button, and speaks
the medicine name in Hindi or English. The child sets everything up from their own
phone, gets a push when a dose is missed, and gets a 9 PM daily summary.

## What's here

| Path | What |
|---|---|
| `lib/main.dart` | Startup, anonymous sign-in, "which phone is this?" screen |
| `lib/child.dart` | Child: pairing code, medicines (photo, times), today + 7-day view, push |
| `lib/parent.dart` | Parent: join with code, today list, alarm scheduling, ring screen, voice |
| `lib/setup.dart` | Parent phone setup: permissions, per-brand battery steps, test alarm |
| `lib/logic.dart` | Pure dose/slot logic (unit tested in `test/`) |
| `functions/` | Cloud Functions: missed-dose check every 5 min, 9 PM IST summary |
| `firestore.rules` | Security rules (tested in `test_backend/`) |

## One-time setup (about 30 minutes)

1. **Firebase project.** At console.firebase.google.com create a project.
   - Authentication > Sign-in method > enable **Anonymous**.
   - Firestore > create database, location **asia-south1 (Mumbai)**.
   - Project settings > Add app > Android, package name `com.dawaireminder.app`.
     Download `google-services.json` into `android/app/`.
2. **Blaze plan** (needed for the scheduled functions; a card is required but this
   app's usage stays inside the free quota). Then in Google Cloud Billing >
   Budgets, add a budget of ₹100 with email alerts.
3. **Deploy the backend** (needs Node 22):
   ```
   npm install -g firebase-tools
   firebase login
   firebase use --add            # pick your project
   cd functions && npm ci && cd ..
   firebase deploy --only firestore:rules,functions
   ```
4. **Build the APK** (needs Flutter stable and Android Studio's SDK):
   ```
   flutter pub get
   flutter build apk --release
   ```
   The APK is at `build/app/outputs/flutter-apk/app-release.apk`. Share it directly
   or through Firebase App Distribution.
   No computer set up? Push this folder to a GitHub repo, add a repository secret
   `GOOGLE_SERVICES_JSON` with the file's contents, and the `Build APK` workflow
   builds it; download it from the run's Artifacts.

Before the Play Store, create your own upload keystore and set `signingConfig`
in `android/app/build.gradle.kts`; it is signed with a debug key for now.

## Test checklist (do this on every phone brand before giving it to families)

On the parent's phone, after connecting with the code:
1. Settings icon > allow Notifications, Exact alarms, Full-screen alarms.
2. Follow the battery steps for the phone's brand.
3. Tap **Test: ring in 1 minute**, lock the phone, put it down.
   It must light up and ring with the screen locked.
4. Add a real medicine 3 minutes ahead from the child's phone. Confirm:
   - the parent's phone rings full screen, shows the photo, speaks the name;
   - "Taken" stops it and the child's Today tab shows Taken;
   - a second one left alone stops after 30 minutes, and the child gets
     a "Missed medicine" push within about 5 minutes after that.
5. Repeat step 4 with the phone restarted, and with mobile data off
   (the alarm must still ring; the log syncs when back online).

## Running the tests

```
flutter test                                   # dose logic
cd functions && npm test                       # backend dose logic
# security rules + missed-dose job, against the local emulator:
npm i -D firebase-tools @firebase/rules-unit-testing firebase   # once, in test_backend/
firebase emulators:exec --project demo-dawai --only firestore \
  "node --test --test-concurrency=1 test_backend/rules.test.mjs test_backend/functions.test.cjs"
```

## Known limits

- Sign-in is anonymous: reinstalling the app or clearing its data loses that
  phone's link. Fix: the child taps "Disconnect parent's phone" and pairs again
  (for the child's own phone, set up again from scratch).
- The daily summary runs at 9 PM India time for everyone.
- History is rebuilt from the current medicine list, so deleting a medicine
  removes it from past days.
- Google Play only allows full-screen alarm permission for alarm-type apps.
  Medicine reminders usually qualify, but expect to justify it in the Play
  Console declaration.
- iOS is not set up (no Firebase iOS config, and iOS cannot show a true
  full-screen alarm).
