# RescueMate iOS design language

RescueMate is a personal safety app. It watches for a fall, a dangerous heart rate or a held SOS, gives the
person 60 seconds to say "I'm OK", and then calls and texts the people they trust with their location and
medical details. People open it calm and use it frightened, so the interface has two jobs: feel alive and
reassuring at rest, and be impossible to misread in an emergency.

The visual identity comes from the website (tryrescuemate.netlify.app): pure black space, one hot pink, a
living plasma eclipse, wide display type, small monospaced telemetry labels. This document adapts that
language to a native iPhone app and tightens it. Where the two disagree, this file wins for iOS.

**Design read:** a cinematic instrument. Calm, dark, precise; one living object on screen; everything else quiet.

| Dial | Value | Meaning here |
|---|---|---|
| Variance | 6 / 10 | A strong signature object, conventional iOS structure around it |
| Motion | 7 / 10 | Continuous, physical, interruptible; never decorative loops on content |
| Density | 3 / 10 | One decision per screen in the core flow; lists stay airy |

Source of truth for every value below: `ios/RescueMate/DesignSystem/` (`Tokens.swift`, `Typography.swift`,
`Motion.swift`). Views never contain a color, font size, radius, spacing or duration literal.

Platform: iOS 26+, iPhone, portrait, dark only. The app is always dark; it does not follow the system
appearance.

---

## 1. The Eclipse (the one idea)

A single full-screen Metal shader sits behind every screen: starfield, a faint drifting nebula, and a plasma
corona around a dark disc. It is one shape whose centre, radii, energy and fill are springs, so it morphs
between states instead of cutting. It is never a picture of something; it is the app's state made visible.

| State | Where | Shape | Behaviour |
|---|---|---|---|
| `horizon` | Onboarding, sign-in | Wide arc rising from the bottom edge | Slow corona drift, rises on appear |
| `guard` | Home, protection on | Orb, diameter 52% of width, centre at 40% of height | Corona breathes at the wearer's heart rate when known, else once every 5 s |
| `paused` | Home, protection off | Same orb | Corona at 30%, no breathing, no pink label |
| `charging` | SOS being held | Same orb | Energy and interior plasma follow hold progress 0→1 |
| `countdown` | Phase 1 | Orb grows to 86% of width | One shockwave pulse per second; interior plasma at 60% |
| `alerting` | Phase 2 | A white-hot cap cropped by the top edge; content starts below its rim | Steady high energy, no pulses |
| `voice` | Assist | Orb, diameter 44% of width | Corona and plasma follow the audio level |
| `ambient` | Every other screen | Low arc just under the bottom edge, 45% brightness; only its haze shows | Barely moving; content owns the screen, and the tab bar's glass is never flooded |

Rules:
- There is exactly one Eclipse. Screens claim it while they are on screen (the most recent claim wins and
  hands back when it leaves); they do not draw their own glows, orbs or gradients.
- The orb on Home **is** the SOS control. No second panic button anywhere.
- With Reduce Motion on, the shader renders a still frame per state and cross-fades between states; no
  shockwaves, no star parallax, no breathing.
- With Low Power Mode on, the frame rate drops to 30 and the nebula layer is skipped.

---

## 2. Color

Black is real black (`#000000`) so the OLED panel turns off around the corona.

| Token | Value | Use |
|---|---|---|
| `void` | `#000000` | App background. Nothing else is the background. |
| `ink` | `#0C060C` | Tint of raised surfaces (used at 55–72% over the Eclipse) |
| `line` | white 8% | Hairlines, card borders |
| `lineStrong` | white 16% | Focused field border, selected row |
| `pink` | `#FF005C` | The brand and the emergency color: the corona, the one primary action, emergency states |
| `pinkHot` | `#FF4B8B` | Highlighted pink in the corona and progress rings |
| `pinkAction` | `#E60053` | Fill of the one primary button (white label at 4.68:1) |
| `pinkActionDeep` | `#C70048` | Its gradient partner and pressed fill (white label at 5.97:1) |
| `ember` | `#FF9EC7` | The white-hot rim, and the SOS word while it is held |
| `pinkSoft` | pink 16% | Selected pill background, pink-tinted chips |
| `violet` | `#52056B` | Nebula only. Never a UI color. |
| `signal` | `#00FF9D` | "Protected", connected, delivered, safe. Always with a word or icon. |
| `amber` | `#FFB020` | Needs attention: missing permission, sensor disconnected, offline |
| `ice` | `#00F3FF` | The assistant's voice (speaking indicator, its transcript label). Nothing else. |
| `textPrimary` | `#FFFFFF` | Titles, values, body |
| `textSecondary` | `#B0B0B0` | Supporting text (9.6:1 on black) |
| `textTertiary` | `#8A858D` | Captions, placeholders, mono labels at rest (5.8:1 on black) |

Rules:
- Pink is spent once per screen besides the Eclipse: the primary action, or the thing that is in an
  emergency state. A screen with three pink things has no primary action.
- State is never color alone. `signal`, `amber` and `pink` statuses always carry a word and an SF Symbol.
- White text on `pink` is only 3.9:1, so text never sits on raw `pink`: the filled primary button uses
  `pinkAction → pinkActionDeep`, which keeps its white label above 4.5:1.
- No other hues. No gradients except the corona itself and the primary button's fill.

---

## 3. Typography

Three faces, three jobs, the same split the website uses.

| Role | Face | Use |
|---|---|---|
| Brand | **Orbitron** (bundled, SIL OFL), weight 700 | The wordmark. Nothing else. |
| Interface | **SF Pro** (system), expanded width for screen titles and numbers | Everything a person reads: titles, body, buttons, forms, the countdown and vital values (heart rate, blood type, accuracy) |
| Telemetry | **SF Mono** (system), uppercase, tracked | Status words and eyebrows: `PROTECTED`, `LIVE LOCATION`, `SENSOR 72 BPM` |

The website sets body copy in Rajdhani. The app does not: medical details and emergency instructions must be
as legible as the system allows and must scale with Dynamic Type. For the same reason no number is set in
Orbitron: its 7, 1 and O misread at a glance, and the countdown is the one value that must never misread.

| Style | Spec | Scales with |
|---|---|---|
| `wordmark` | Orbitron 700, 17 pt, tracking +3 | fixed |
| `countdown` | SF Pro Expanded heavy, 112 pt, monospaced digits | fixed (already the largest thing on screen) |
| `heroNumber` | SF Pro Expanded bold, 44 pt, monospaced digits | `.largeTitle` |
| `screenTitle` | SF Pro Expanded semibold, 28 pt, tracking −0.4 | `.title` |
| `sectionTitle` | SF Pro semibold, 20 pt | `.title3` |
| `headline` | SF Pro semibold, 17 pt | `.headline` |
| `body` | SF Pro regular, 17 pt | `.body` |
| `callout` | SF Pro regular, 16 pt | `.callout` |
| `footnote` | SF Pro regular, 13 pt | `.footnote` |
| `telemetry` | SF Mono medium, 11 pt, uppercase, tracking +1.6 | `.caption2` |
| `telemetryLarge` | SF Mono medium, 13 pt, uppercase, tracking +2 | `.footnote` |

Rules: telemetry labels are at most three words and never a sentence. The website's `// ` eyebrow prefix is
not used in the app: to anyone who is not a developer it is noise, and it would sit on the most stressful
screens. Sentence case everywhere else; no all-caps titles in SF Pro.

---

## 4. Space, shape, material

- **Grid:** 4 pt. Spacing tokens `xs 4 · s 8 · m 12 · l 16 · xl 20 · xxl 24 · section 32 · hero 48`.
  Screen gutter is `xl` (20).
- **Radius:** `card 22` (the website's card), `control 14`, `chip 999`. Nested corners are concentric:
  inner radius = outer radius − padding.
- **Hit targets:** 44 pt minimum. The SOS orb is at least 200 pt.
- **Smoked glass** (content cards, rows, fields): `ink` at 55% over a thin material, 1 px `line` border, a 1 px
  top inner highlight at white 6%. Content cards are quiet; they never glow.
- **Liquid Glass** (floating chrome only): the tab bar, floating top controls, bottom action bars and sheets
  use the system `glassEffect`. Never glass on glass, never glass for a content card.
- **Light, not shadow:** depth on black comes from the corona's light and from hairlines. No drop shadows.
- With Reduce Transparency on, both glass kinds become opaque `ink` with the same border.

---

## 5. Motion and haptics

Everything moves on springs and can be interrupted mid-flight. Nothing animates for decoration; motion
explains a state change or follows a finger.

| Token | Spring | Use |
|---|---|---|
| `press` | response 0.28, damping 0.86 | Button and row press (scale 0.97), toggles |
| `fluid` | response 0.5, damping 0.84 | Layout changes, cards appearing, sheet content |
| `morph` | response 0.85, damping 0.78 | Eclipse shape changes, screen-to-screen hero moves |
| `settle` | response 1.4, damping 0.9 | Slow arrivals: the horizon rising, first appearance of Home |

- Hold-to-SOS is driven by the finger, not a timer animation: the ring and the corona track real progress and
  fall back with `fluid` when released early.
- Entering the countdown is one continuous move: the orb grows from Home into the countdown screen (matched
  geometry), it does not push or cut.
- Lists reveal with a 30 ms stagger, 12 pt rise, once. Never on scroll.
- Numbers in tiles change with a numeric content transition, never a cross-fade of the whole label. The
  countdown is the exception: its digits change at once, with no roll or blur.

Haptics are part of the interface, not garnish, because a frightened person may not be looking:

| Moment | Haptic |
|---|---|
| Holding SOS | Continuous, intensity 0.2 → 1.0 with progress |
| SOS triggered | Heavy impact, then warning notification |
| Each countdown second | Soft tick; rigid tick for the last 10 |
| Cancelled / "I'm OK" | Success notification |
| Contact reached | Light impact |
| Any error | Error notification |

---

## 6. Components

| Component | What it is |
|---|---|
| `EclipseBackground` | The shader, driven by one `EclipseState`. Placed once at the app root. |
| `SOSCore` | The hold target over the orb: the word SOS, tick ring, progress arc, "Hold to alert your circle" (it alerts the circle; calling emergency services is its own button). Hold 1.5 s; only a finger that is still down, with the app in the foreground and the control uncovered, can complete it. Return or Space activates it under Full Keyboard Access. It works whether or not automatic protection is paused. |
| `StatusPill` | One mark and a telemetry word: a breathing dot for a live state (`PROTECTED`, `ALERTING`), a symbol for a still one (`PAUSED`, `OFFLINE`, `NEEDS ATTENTION`). It never says `PROTECTED` while something protection depends on is missing. |
| `GlassCard` | Smoked-glass container, radius `card`, padding `l`. |
| `VitalTile` | Hero number + telemetry label + optional live trace (heart rate). Shows `—` and "No sensor" when empty; never fake values. |
| `ContactRow` | Initials avatar, name, relationship, live status during an emergency (calling, reached, texted, failed). |
| `PrimaryButton` | Full-width, 56 pt, `pinkAction` fill, white 17 pt semibold. One per screen. A pinned one sits on a fade to black (`BottomFade`), never in a glass tray. |
| `SecondaryButton` | Full-width, 56 pt, smoked glass, 1 px `lineStrong`. |
| `QuietButton` | Text-only, `textSecondary`, 44 pt. |
| `SlideToCancel` | A thumb dragged across a track: the only way to cancel a countdown, and the only way to tell the circle "I'm safe" during an alert. Neither can be done by an accidental tap. |
| `Field` | Smoked-glass text field, 56 pt, label above in `footnote`, error below in `amber` with an icon. |
| `TagPicker` | Searchable chips for conditions, allergies, medications. |
| `TelemetryLabel` | The mono eyebrow. |
| `ReadinessRow` | One thing that needs attention, with the action that fixes it. |
| `EmptyState` | One line of what will appear here, one action. No illustrations. |

Every interactive component has pressed, disabled, loading and VoiceOver states. Loading is the control's own
state (a spinner inside the button), never a full-screen blocker, except while an alert is being sent.

---

## 7. Screens

Structure: four tabs in the system Liquid Glass tab bar, **Guard · Circle · Assist · You**. The emergency
flow covers the tab bar entirely; nothing else is reachable until it resolves.

1. **Onboarding** (3 pages, `horizon`): what it does ("When seconds matter"), how it works (Speak · Locate ·
   Alert), what it needs. One `PrimaryButton`: "Get protected".
2. **Sign in** (`horizon`): Sign in with Apple, Continue with Google, Continue with email. Wordmark above.
3. **Setup** (`ambient`, 4 steps with a progress bar): You → Medical details → Your circle (at least one
   contact) → Permissions (each with one sentence of why). Ends on "You're protected".
4. **Guard** (`guard` / `paused`): wordmark and `StatusPill` on top (`PROTECTED`, `NEEDS ATTENTION` or
   `PAUSED`); when paused, one line says what is paused and that SOS still works, with a visible "Resume
   protection"; the orb with `SOSCore` centred in the upper half and fixed to the Eclipse even when the cards
   below scroll; below it a row of two `VitalTile`s (heart rate, location) and a circle summary
   ("3 people ready"); `ReadinessRow`s appear above the tiles only when something is wrong.
5. **Countdown** (`countdown`): "Alerting your circle in", the countdown numerals inside the orb, the reason
   ("You held SOS" / "Possible fall detected" / "Unusual heart rate"), `SlideToCancel` ("Slide if you're OK"),
   and a `SecondaryButton` "Alert now". A held SOS counts down 10 seconds (the person has already asked for
   help; the pause only catches an accidental hold); a fall or a heart-rate trigger uses the length set in
   Detection (60 seconds by default).
6. **Alerting** (`alerting`): "Your circle is being alerted", `ContactRow`s with live status, the location
   (said to be shared only once the server has it), "Call <local emergency number>" as the `PrimaryButton`,
   and a slide to tell the circle "I'm safe". After the all-clear is accepted, "You're marked safe" says in
   one sentence who has been texted (§8). There is no list: only a failed text adds something, "Call <name>"
   and "Text <name>" for that person, directly under the sentence and above the fold. While a text has
   failed, the first such person's "Call" is the `PrimaryButton` and "Return to Guard" steps down to a
   `QuietButton`. When every automated call and text failed, the title is "We couldn't reach your circle"
   and the lede sends the person to call or text them directly, or the local emergency number. A text the
   person sends themselves carries who, why and where only: medical details are never put in a text or on
   the clipboard.
7. **Incoming alert** (`alerting`, for a contact who has the app): "<Name> needs help", the reason, a map
   with their live position and the address (street and city; the country only when it is not the viewer's),
   Call and Directions side by side. At accessibility sizes the map preview is left out, the address row
   comes first with Directions under it, only Call is pinned, and Close sits above the pill when the two do
   not fit on one line. "Call" dials only the contact linked to the sender's account (added by scanning
   their code), never one matched by name. When the sender shares medical details,
   the map shortens (`Metrics.incomingMapCompactHeight`) and a compact Medical ID card sits under it, so
   both are in view above the pinned actions: the eyebrow with the blood type beside it, then one line each
   for conditions, allergies and medications, and "Shared by <first name> for this alert." under it. It loads after the alert is on screen, never in front
   of it, appears with `fluid` (opacity only under Reduce Motion), and is simply absent when nothing was
   shared: no placeholder. When the sender marks themselves safe while the alert is open, the screen stands
   down with them: the `ambient` sky, a "Marked safe" pill, "<Name> is safe", and the Medical ID goes (it is
   shared only for as long as they need help).
8. **Circle** (`ambient`): ordered list of contacts (drag to reorder; order is call order), add from Contacts,
   by hand or by scanning a RescueMate QR. Scanning a signed-in contact's code can also link their account
   to their existing number. The linked row quietly says "Also alerted in the app."
   "Share my code" shows your QR and explains what someone gets when they scan it.
9. **Assist** (`voice`): the orb listens and speaks; transcript below as it happens; a text field as fallback;
   a `StatusPill` says `ONLINE` or `ON DEVICE`.
10. **You** (`ambient`): Medical ID card first, then Heart-rate sensor, Detection (fall detection,
    countdown length), History, Account, About.
11. **Live location** (`ambient`, pushed from Guard): dark map, accuracy, last update, share link.

---

## 8. Voice of the copy

- Calm, plain, second person. "Your circle is being alerted." not "EMERGENCY PROTOCOL INITIATED".
- Say what will happen and when. "We'll call Maya first, then text everyone your location."
- No internals: no "risk score", "LLM", "FCM", "phase 2". Say "unusual heart rate", "assistant",
  "notification", "alerting your circle".
- Buttons are verbs: "Add a contact", "Alert now", "I'm safe".
- Errors say what happened and what to do, in one sentence each. Never blame, never "Oops".
- For an accepted all-clear, keep "Everyone who was alerted is being texted that you're OK" while texts are
  sending, a recipient's attempt is pending, or no receipts are available. Once the texts are sent, say
  who was texted, or "Everyone alerted" for more than three. "Texted" means the carrier accepted the text.
  If any text fails, name the people who didn't get it and say "Call or text them so they don't worry."
  When no alert had reached anyone, say "No alert had reached anyone yet, so there's nobody to tell."
- Fall detection reads motion only while RescueMate is open; wherever it is described as on, say so
  ("Falls are detected while RescueMate is open."). Never imply it runs in the background.
- Telemetry labels are status words, not prose.
- No emoji. No exclamation marks.

---

## 9. Accessibility floor

- Dynamic Type through AX3 on every screen without truncation or overlap; the core flow (Guard, Countdown,
  Alerting) through AX5. Two things stop growing early because their box cannot: a status pill at AX1 (it
  shows in the large content viewer instead) and the slide's label and chevrons at xxxLarge, on two lines.
  At accessibility sizes no text sits on a ring: the countdown claims the `ambient` sky and stacks its title,
  numerals, reason and reassurance on clean dark, and a `ContactRow` drops its avatar and status pill and
  writes the status into its second line with its symbol ("Sister · Reached"). The resolved screens
  (cancelled, marked safe) and setup's finish do the same: they claim `ambient` and stack the status pill,
  title, detail and actions from under the status bar, with the main action pinned. A pinned bar's top
  padding is larger than its fade's feather, so the last line above it is never half-covered.
- VoiceOver: every control labelled; the orb is one element, "SOS. Double-tap and hold to alert your circle",
  with an accessibility action that starts the countdown without a hold. The countdown announces every 10 s
  and every second in the last 10.
- Contrast: body text ≥ 4.5:1, large text and glyphs ≥ 3:1, including over the corona (text never sits on the
  bright rim without a scrim).
- Reduce Motion, Reduce Transparency, Increase Contrast and Bold Text are all honoured (see sections 1, 4).
- Every emergency state change is given three ways: on screen, by haptic, by sound or speech.
- Switch Control and Voice Control can perform every action, including cancel: `SlideToCancel` exposes an
  "I'm OK" accessibility action.

---

## 10. Never

- A second glowing object, orb or panic button.
- Fake or placeholder data in a live screen ("SEARCHING..." that never resolves, sample heart rates).
- Orbitron for anything but the wordmark.
- Pink used as decoration; purple, blue or rainbow gradients; neon outlines on content cards.
- Drop shadows, glass on glass, cards inside cards.
- Emoji, exclamation marks, jargon, all-caps SF Pro.
- Animations that loop on content, block input, or cannot be interrupted.
- A cancel that can be hit by accident, or an alert that can be sent by accident without the countdown.
