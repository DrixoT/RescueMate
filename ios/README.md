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
| `-screen <name>` | Opens straight into a state (implies `-demo`): `onboarding`, `signin`, `setup`, `guard`, `guard-paused`, `guard-attention`, `countdown`, `alerting`, `incoming`, `circle`, `assist`, `you`, `location`, `gallery`. |

In SwiftUI previews, wrap a screen with `.previewApp(.guard)` (any `DemoScreen`).

## Folders

| Path | What lives there |
|---|---|
| `Core/` | `RescueMateCore`, Foundation only: models shared with Android's Firestore documents, `Validation`, `EmergencyMachine`, `HeartRateAnalyzer`, `FallDetector`, `LocalStore`. |
| `RescueMate/App/` | `RescueMateApp`, `AppModel` (session, data, readiness, navigation), `EmergencyCoordinator` (runs the machine), `RootView`, `MainTabs`, `LaunchOptions`. |
| `RescueMate/Services/` | The service protocols (`Services.swift`), `AppEnvironment` (`.live()` / `.preview()`), `Unavailable…` stand-ins, and `Preview/` (sample persona and deterministic fakes). |
| `RescueMate/Features/` | One folder per screen area. Today each root view is a placeholder. |
| `RescueMate/DesignSystem/` | Tokens, type, motion, haptics, the Eclipse and the shared components. |
| `RescueMate/Resources/` | Asset catalog and fonts. |
| `RescueMateTests/` | App-level tests (Swift Testing). |

## The dead-man switch

1. iOS does not run a suspended app when its countdown ends, so the phone is not the only thing that alerts.
2. On trigger the app arms the backend with the deadline, the circle, the location and the medical summary.
3. The backend alerts the circle at the deadline unless the app cancels first; "I'm OK" before the deadline cancels. A cancel that arrives after alerting began becomes an all-clear to the circle.
4. Offline, the app keeps the countdown and retries with backoff (2, 4, 8, 16, then every 30 s); a permanent refusal from the backend (rate limit, too old, invalid…) is never retried. While the backend has not acknowledged, or has refused, the alerting screen offers "Call <first contact>" and a pre-filled message.
5. Cancels and all-clears wait in a saved outbox that survives dismissing the screen, a new emergency and a relaunch; they are re-sent at launch and when the network returns, for up to 24 hours. With nobody in the circle nothing is sent, and the screens offer the local emergency number (`EmergencyNumber`: 911, 112, 999…).

The full policy is the comment at the top of `Core/Sources/RescueMateCore/EmergencyMachine.swift`.

## Not wired yet

- Every real service: sign-in, cloud sync, alert dispatch to the backend, location, motion, heart-rate
  sensors, notifications, the assistant, the contacts picker and permission prompts. `.live()` uses
  `Unavailable…` implementations that say so; only `LocalStore` and network reachability are real.
- The backend endpoints the dispatcher will call (arm, cancel, alert now, location, resolve, status).
- Feature screens: every view under `Features/` is a placeholder.
- Incoming alerts arrive only through `-screen incoming`; push handling comes with notifications.
- Fall detection only runs while the app is in the foreground or kept alive by an active emergency.
