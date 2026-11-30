# RescueMate for iOS

Native SwiftUI app, iOS 26+, iPhone, portrait, dark only. The Android app in `../app` is the behaviour
reference; `DESIGN.md` is the visual contract.

## Build and run

```sh
brew install xcodegen          # once
cd ios
xcodegen generate              # writes RescueMate.xcodeproj (not committed)
open RescueMate.xcodeproj      # scheme: RescueMate
```

From the command line:

```sh
xcodebuild -project RescueMate.xcodeproj -scheme RescueMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

The domain logic is a plain Swift package and tests on the Mac, no simulator needed:

```sh
cd ios/Core && swift test
```

### Launch arguments

Set them in the scheme (Run › Arguments) or pass them to `simctl launch`. They work in Debug builds, and in
Release only together with `-demo`.

| Argument | Effect |
|---|---|
| `-demo` | Preview services and the sample persona (Alex Rivera, a circle of three), setup already done. |
| `-screen <name>` | Opens straight into a state (implies `-demo`): `onboarding`, `signin`, `setup`, `guard`, `guard-paused`, `guard-attention`, `countdown`, `alerting`, `incoming`, `incoming-safe`, `circle`, `assist`, `you`, `location`, `gallery`. |
| `-attention` | With `-demo`: the sample persona has open readiness items (location and notifications off) on any screen. |
| `-setup-step <step>` | With `-screen setup`: opens at `you`, `medical`, `circle`, `permissions` or `done`. |
| `-assist <state>` | With `-screen assist`: `intro`, `intro-online`, `denied`, `scripted`, `stopped` or `long` instead of the scripted exchange. |
| `-resolve <delivery>` | With `-screen countdown` (cancelled) or `-screen alerting` (marked safe): opens the resolved screen as `sending`, `delivered`, `not-needed`, `retrying`, `refused`, `already-ended` or `not-found`. On `alerting`, `delivered` shows all three contacts as texted once the scripted texts finish, and `partial` shows a failed text for Jordan with direct call and text actions. |

In SwiftUI previews, wrap a screen with `.previewApp(.guard)` (any `DemoScreen`).

## Folders

| Path | What lives there |
|---|---|
| `Core/` | `RescueMateCore`, Foundation only: models shared with Android's Firestore documents, `Validation`, `EmergencyMachine`, `HeartRateAnalyzer`, `FallDetector`, `LocalStore`. |
| `RescueMate/App/` | `RescueMateApp`, `AppModel` (session, data, readiness, navigation), `EmergencyCoordinator` (runs the machine), `RootView`, `MainTabs`, `LaunchOptions`. |
| `RescueMate/Services/` | The service protocols (`Services.swift`), `AppEnvironment` (`.live()` / `.preview()`), `Unavailable…` stand-ins, and `Preview/` (sample persona and deterministic fakes). |
| `RescueMate/Features/` | One folder per screen area: onboarding, sign-in, setup, Guard, the emergency flow, Circle, Assist, You and live location. |
| `RescueMate/DesignSystem/` | Tokens, type, motion, haptics, the Eclipse and the shared components. |
| `RescueMate/Resources/` | Asset catalog and fonts. |
| `RescueMateTests/` | App-level tests (Swift Testing). |

## The dead-man switch

1. iOS does not run a suspended app when its countdown ends, so the phone is not the only thing that alerts.
2. On trigger the app arms the backend with the deadline, the circle, the location and the medical summary.
   A held SOS counts down 10 seconds (it is already a call for help; the countdown only catches an
   accidental hold); a fall or an unusual heart rate counts down the length set in Detection (60 s by
   default, 30–900 s).
3. The backend alerts the circle at the deadline unless the app cancels first; "I'm OK" before the deadline cancels. A cancel that arrives after alerting began becomes an all-clear to the circle.
4. Offline, the app keeps the countdown and retries with backoff (2, 4, 8, 16, then every 30 s); a permanent refusal from the backend (rate limit, too old, invalid…) is never retried. A refused cancel or all-clear is shown as refused, with the backend's reason, never as delivered; the resolved screen reads `EmergencyState.resolutionDelivery` (`ResolutionDelivery`: not needed, sending, delivered, retrying, refused). While the backend has not acknowledged, or has refused, the alerting screen offers "Call <first contact>" and a pre-filled message.
5. Cancels and all-clears wait in a saved outbox that survives dismissing the screen, a new emergency and a relaunch; they are re-sent at launch and when the network returns, for up to 24 hours. With nobody in the circle nothing is sent, and the screens offer the local emergency number (`EmergencyNumber`: 911, 112, 999…).
6. "Shared" means acknowledged: `EmergencyCoordinator.lastSharedLocation` is the last fix the backend accepted for the active emergency (in the arm or a location update) and when; the phone's latest fix may be newer.
7. "I'm OK" on the countdown notification needs the phone unlocked and cancels only while that countdown is still running. Once alerting has begun no notification marks the person safe; tapping it opens the alerting screen.
8. "You're marked safe" means the backend accepted the all-clear. The resolved screen follows the all-clear texts live: it says they are being sent, then who has been texted (the carrier accepted the message; nothing claims it was read). If a text fails, the screen names that person and offers to call or text them directly.

The full policy is the comment at the top of `Core/Sources/RescueMateCore/EmergencyMachine.swift`.

### What screens may say about medical details

With sharing on (`sharesMedicalDetails`), the arm carries blood type, conditions, medications and allergies.
They are read out in the emergency call and shown in the app to the people alerted (the incoming alert reads
`emergencies/{id}/shared/medical`, which the server allows only while that person still needs help: alerting, or failed to reach anyone by call or text; when they mark themselves safe an open alert says so and drops the details). Setup and
You say exactly that; with sharing off they say the alerts won't include them.

## Connecting the cloud

The app builds and runs without any of this: sign-in, backup, alerts to the backend and the online assistant
then say plainly that they are not set up, and everything on the phone still works. Debug builds log once
that cloud is not configured. Two files make it real; both are git-ignored and stay on your Mac.

1. **Register the app in Firebase.** Firebase console › the RescueMate project › Project settings › General ›
   Add app › iOS. Bundle ID `com.drixot.rescuemate.ios`. Download `GoogleService-Info.plist` and put it at
   `ios/RescueMate/GoogleService-Info.plist` (git-ignored; `xcodegen` adds it to the app only when it is there).
2. **Google Sign-In URL scheme.** `cp ios/Config/Local.example.xcconfig ios/Config/Local.xcconfig` and set
   `GOOGLE_REVERSED_CLIENT_ID` to the `REVERSED_CLIENT_ID` value from that plist. Without it the Google
   button says it isn't set up rather than opening.
3. Run `xcodegen generate` again so the plist is added to the app.
4. **Sign-in providers.** Firebase console › Authentication › Sign-in method: enable Apple, Google and
   Email/Password.
5. **Push.** Apple Developer › Certificates, IDs & Profiles › Keys › create a key with Apple Push
   Notifications service. Firebase console › Project settings › Cloud Messaging › Apple app configuration ›
   upload that APNs key (key ID and team ID).
6. **App ID capabilities.** Apple Developer › Identifiers › `com.drixot.rescuemate.ios`: Sign in with Apple,
   Push Notifications, App Attest. Time Sensitive Notifications is enabled in Xcode › Signing & Capabilities
   (the entitlement is in `project.yml`).
7. **App Check.** Firebase console › App Check › Apps › the iOS app › register App Attest. Release builds use
   App Attest (DeviceCheck on devices without it), in the production environment `project.yml` declares, even
   when development-signed: Firebase rejects the sandbox. Debug builds use the debug provider: run once, copy the
   debug token Xcode's console prints (`Firebase App Check debug token: …`), and add it under App Check ›
   Apps › the iOS app › Manage debug tokens. The simulator needs this to call the backend.
8. **Backend.** The callables in `functions/` must be deployed to the same project (region `us-central1`)
   with the ElevenLabs agent configured there; the app never holds the agent id or any key.

What the app talks to:

| Path | What |
|---|---|
| `Services/Firebase/` | Auth (Apple with a nonce, Google, email, password reset, delete), Firestore sync of `users/{uid}`, `medical_info/default` and `contacts/{id}`, the alert dispatcher (callables plus a live read of `emergencies/{id}` and its attempts), push registration and incoming alerts (with the sender's shared medical details), App Check. |
| `Services/Online/` | The ElevenLabs conversational assistant (token from `getConversationToken`) and the switch that falls back to the on-device assistant when offline. |
| `Config/` | `App.xcconfig` (committed defaults), `Local.example.xcconfig`, and your git-ignored `Local.xcconfig`. |

Sync never sits in front of an alert: alerts use the phone's copy of the circle, and a failed backup shows as
a quiet "Not backed up yet" readiness item. Signing out needs a connection, so the device's push registration
is removed from the server before the session ends; then this person's details are cleared from the phone.

## Linking

An account ID is a shareable identifier that controls who can read a live emergency. A new link comes
only from a RescueMate code you choose to scan. The address book and URLs do not create links, and cloud sync
only backs up and restores links you already made. Changing a contact's number removes their link.
RescueMate never logs a linked account ID.

## Not wired yet

- HealthKit: heart rate comes only from a Bluetooth sensor. The HealthKit entitlement and usage string are
  not in this build.
- Revoking the Sign in with Apple token on account deletion (App Review asks for it): deleting the account
  removes the Firebase user and data, but does not yet call Apple's revoke endpoint.
- The assistant's "thinking" state: the on-device and online assistants report it as `connecting`.
- Fall detection only runs while the app is in the foreground or kept alive by an active emergency.
