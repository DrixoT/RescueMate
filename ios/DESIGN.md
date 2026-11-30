# RescueMate iOS design language

RescueMate is a personal safety app. It watches for a fall, a dangerous heart rate or a held SOS, gives the
person 60 seconds to say "I'm OK", and then calls and texts the people they trust with their location and
medical details. People open it calm and use it frightened, so the interface has two jobs: feel alive and
reassuring at rest, and be impossible to misread in an emergency.

The visual identity comes from the website (tryrescuemate.netlify.app): pure black space, one hot pink, a
living plasma eclipse, wide display type, small monospaced telemetry labels. This document adapts that
language to a native iPhone app and tightens it. Where the two disagree, this file wins for iOS.

**Design read:** a cinematic instrument. Calm, dark, precise; one living object on screen; everything else quiet.
The direction is **Living Eclipse**: the Eclipse is the app's pulse. Its colour and energy say the state
(protected, needs attention, counting down, alerting, safe) before a word is read, and it moves only with
real signals: the measured heart rate, the finger on SOS, the assistant's voice, the tilt of the phone.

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

Anatomy of an orb, inside out: the dark disc; a ring of 60 fine **rim ticks** just inside the rim (a watch
bezel); the bright **rim**; the **corona** of plasma; a thin **pulse ring** that leaves the rim and fades
(once per heartbeat when a sensor is delivering readings, else one slow breath every 5 s; always quieter than
the ticks); and, only while a heart-rate sensor is delivering readings on Guard, a **heartbeat line**: an ECG
trace on each side of the orb, from the rim to the screen edge, moving outward one complex per measured beat,
so any still frame shows a pulse. No sensor, no line.

| State | Where | Shape | Hue and behaviour |
|---|---|---|---|
| `hero` | Onboarding, sign-in | Orb, diameter 48% of width, centre at 26% of height; words start below its rim | Pink. Rises into place on first appearance; pulse ring breathes every 5 s |
| `horizon` | Spare: a wide arc rising from the bottom edge, rim ticks along the crest | — | Pink. Slow corona drift, rises on appear |
| `guarding` | Home, protection on, nothing open | Orb, diameter 52% of width, centre at 36% of height | Pink. Bright corona; pulse ring at the measured heart rate, else every 5 s; heartbeat line only with live readings |
| `attention` | Home, protection on, a readiness item open | Same orb | Amber corona, ticks and pulse ring at 70% energy; same heart-rate rules |
| `paused` | Home, protection off | Same orb | Corona at 30%, no pulse ring, no heartbeat line, ticks dim |
| `charging` | SOS being held | Same orb | A white-hot arc grows clockwise from 12 o'clock on the rim, its ticks lit and staying lit (60 over 1.5 s, complete exactly when the hold completes); the corona brightens and calms rather than flickering; let go early and the arc drains back on the `fluid` spring, never cuts. The disc stays dark |
| `countdown` | Phase 1 | Orb grows to 86% of width | Hot pink, a clean dark disc under the numerals, one shockwave per second; the lit arc and ticks are the time left and go out one second at a time |
| `alerting` | Phase 2 | A white-hot cap cropped by the top edge; content starts below its rim | White-hot, steady high energy, no pulses |
| `safe` | Cancelled and marked-safe screens | The Home orb | Calm, low corona. Confirmed (the cancel or all-clear was delivered, or nothing needed sending): the whole Eclipse turns `signal` green, its ticks green, one slow breath. Not yet confirmed: a quieter pink ring, neutral ticks, no pulse |
| `voice` | Assist | Orb, diameter 44% of width, centre at 33% of height (so the intro card fits whole) | Pink. Corona, plasma and the pulse ring follow the audio level |
| `ambient` | Every other screen | Low arc just under the bottom edge, 45% brightness; only its haze shows | Barely moving; content owns the screen, and the tab bar's glass is never flooded |

**Parallax.** The starfield and nebula drift up to 10 pt against the phone's tilt (device motion, 30 Hz, only
while the scene is active); the orb itself never moves, so SOS stays exactly under the finger.

Rules:
- There is exactly one Eclipse. Screens claim it while they are on screen (the most recent claim wins and
  hands back when it leaves); they do not draw their own glows, orbs, rings, ticks or gradients. The rim
  ticks, the pulse ring and the heartbeat line are all drawn by the one shader.
- The orb on Home **is** the SOS control. No second panic button anywhere.
- Hue is state, never decoration: pink (guarding, voice), amber (needs attention), hot pink to ember
  (countdown), white-hot (alerting), green ticks (confirmed safe). Every hue is also said in words on screen.
- With Reduce Motion on, the shader renders a still frame per state and cross-fades between states; no
  shockwaves, no pulse ring, no heartbeat travel, no parallax, no breathing. The hold still lights its ticks.
- With Low Power Mode on, the frame rate drops to 30, the nebula layer is skipped and parallax stops.

---

## 2. Color

Black is real black (`#000000`) so the OLED panel turns off around the corona.

| Token | Value | Use |
|---|---|---|
| `void` | `#000000` | App background. Nothing else is the background. |
| `ink` | `#0C060C` | Tint of glass surfaces (40% in the glass, solid under Reduce Transparency) |
| `line` | white 8% | Hairlines, dividers inside a glass group |
| `edgeLight` | white 22% | The lit top-leading edge of a glass surface, fading to clear |
| `lineStrong` | white 16% | Focused field border, selected row |
| `pink` | `#FF005C` | The brand and the emergency color: the corona, the one primary action, emergency states |
| `pinkHot` | `#FF4B8B` | Highlighted pink in the corona and progress rings |
| `pinkAction` | `#E60053` | Fill of the one primary button (white label at 4.68:1) |
| `pinkActionDeep` | `#C70048` | Its gradient partner and pressed fill (white label at 5.97:1) |
| `ember` | `#FF9EC7` | The white-hot rim, and the SOS word while it is held |
| `pinkSoft` | pink 16% | Selected pill background, pink-tinted chips |
| `violet` | `#52056B` | Nebula only. Never a UI color. |
| `signal` | `#00FF9D` | Safe or protected, and nothing else: `PROTECTED`, a confirmed cancel or all-clear (the green Eclipse), the incoming "Marked safe". Always with a word or icon. Granted permissions, saved lists, connections, delivery and online/on-device status are neutral (`textSecondary`, with a checkmark where a status is needed); a contact reached or texted is white with its symbol. |
| `amber` | `#FFB020` | Needs attention: missing permission, sensor disconnected, offline |
| `textPrimary` | `#FFFFFF` | Titles, values, body |
| `textSecondary` | `#B0B0B0` | Supporting text (9.6:1 on black) |
| `textTertiary` | `#8A858D` | Captions, placeholders, mono labels at rest (5.8:1 on black) |

Rules:
- Pink is spent once per screen besides the Eclipse: the primary action, or the thing that is in an
  emergency state. A screen with three pink things has no primary action.
- State is never color alone. `signal`, `amber` and `pink` statuses always carry a word and an SF Symbol.
- White text on `pink` is only 3.9:1, so text never sits on raw `pink`: the filled primary button uses
  `pinkAction → pinkActionDeep`, which keeps its white label above 4.5:1.
- No other hues. (The assistant's former cyan `ice` is retired: on black it read as the safe green. Speaking
  is shown by the Eclipse's pink waveform and the word under the orb.) No gradients except the corona itself and the primary button's fill.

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
| `telemetry` | SF Mono medium, 11 pt, uppercase, tracking +2.2 | `.caption2` |
| `telemetryLarge` | SF Mono medium, 13 pt, uppercase, tracking +2.8 | `.footnote` |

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
- **Glass, not boxes.** Every raised surface is iOS 26 Liquid Glass (`glassEffect`, `.regular` tinted with
  `ink` at 40%): tiles, cards, rows, fields, capsules, the status pill, secondary buttons, the tab bar and
  sheets. One modifier does it: `.glassSurface(...)` in `Tokens.swift`. Its edge is light, not a border: a
  1 px stroke that is `edgeLight` at the top-leading corner and fades to clear by the middle, plus a soft
  glow of the same light (a blurred copy of that stroke). A surface that carries a state (needs attention,
  failed) tints its edge with that state's colour at 50%; nothing else is tinted.
- Interactive glass (`interactive: true`) is for things you press: buttons, tiles, rows that open something.
  It responds to the finger with the system's glass press.
- Never glass on glass: a control inside a glass card is drawn flat on the card (`isEmbedded`), and rows in
  a list group share one glass surface divided by `line` hairlines.
- **Light, not shadow:** depth on black comes from the corona's light and the glass edges. No drop shadows.
- **Nothing at rest is sliced.** A pinned bottom bar sits under a scroll viewport that fades out above it
  through a mask (`pinnedBottomBar`), never a painted band content runs under; the same mask stops content
  at the tab bar. Content's bottom padding is at least `Metrics.viewportFade`, so its end rests clear of the
  fade.
- With Reduce Transparency on, every glass surface becomes opaque `ink` with a 1 px `lineStrong` border;
  with Increase Contrast the border is `lineHighContrast` at 1.5 px whether or not glass is on.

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

- Hold-to-SOS is driven by the finger, not a timer animation: the rim ticks and the corona track real progress
  and fall back on the `fluid` spring (evaluated in the shader, so it is never cut) when released early.
- **Hold → countdown → alerting → resolved is one piece of choreography carried by the Eclipse.** The screen
  being left goes first and fast (`press`); the Eclipse morphs on `morph`, keeping its velocity if the state
  changes again mid-flight; the next screen's words arrive `handOffDelay` later on `fluid`. Two screens are
  never legible at the same moment, nothing scales or slides as a page, and every element is laid out at
  its resting place from its first frame (no jump on arrival). The `handOff` transition in `Motion.swift`
  is the only screen-to-screen transition in the emergency flow.
- Lists reveal with a 30 ms stagger, 12 pt rise, once. Never on scroll. Reordering a list moves rows on `fluid`.
- Numbers in tiles change with a numeric content transition, never a cross-fade of the whole label. The
  countdown is the exception: its digits change at once, with no roll or blur (two numerals overlapping at
  112 pt misread); the rim ticks going out carry its motion.
- Tab changes cross-fade the content on `fluid` while the Eclipse morphs; sheets use the system presentation.
- Pressed things go to scale 0.97 on `press` and come back on the same spring; interactive glass adds the
  system's glass response.

Haptics are part of the interface, not garnish, because a frightened person may not be looking:

| Moment | Haptic |
|---|---|
| Holding SOS | Continuous, intensity 0.2 → 1.0 with progress |
| SOS triggered | Heavy impact, then warning notification |
| Each countdown second | Soft tick; rigid tick for the last 10 |
| Cancelled / "I'm OK" | Success notification |
| Contact responded | Light impact |
| Any error | Error notification |

---

## 6. Components

| Component | What it is |
|---|---|
| `EclipseBackground` | The shader, driven by one `EclipseState`. Placed once at the app root. Draws the rim ticks, the pulse ring, the heartbeat line and the parallax. |
| `SOSCore` | The hold target over the orb: the word SOS and "Hold to alert your circle" (the ticks it charges are the Eclipse's own) (it alerts the circle; calling emergency services is its own button). Hold 1.5 s; only a finger that is still down, with the app in the foreground and the control uncovered, can complete it. Return or Space activates it under Full Keyboard Access. It works whether or not automatic protection is paused. |
| `StatusPill` | One mark and a telemetry word: a breathing dot for a live state (`PROTECTED`, `ALERTING`), a symbol for a still one (`PAUSED`, `OFFLINE`, `NEEDS ATTENTION`). It never says `PROTECTED` while something protection depends on is missing. |
| `GlassCard` | A glass surface, radius `card`, padding `l`. |

| `VitalTile` | Interactive glass tile: telemetry label, hero number, optional live trace (heart rate, drawn only from real samples). Shows `—` and what is missing when empty; never fake values. Opens its detail. |
| `ContactRow` | Initials avatar, name, relationship, live status during an emergency: queued, calling (pink, live dot), texted, failed (amber), and responded (they pressed 1 on the alert call or replied to the text: "Responded", with when, e.g. "2 min ago"; the server writes nothing less as a response). VoiceOver says the same words. |
| `PrimaryButton` | Full-width, 56 pt, `pinkAction` fill, white 17 pt semibold. One per screen. A pinned one sits on a fade to black (`BottomFade`), never in a glass tray. |
| `SecondaryButton` | Full-width, 56 pt glass capsule, one press scale. A brand mark (Google's "G" from the GoogleSignIn package's own resources) may stand in for its symbol. |
| `QuietButton` | Text-only, `textSecondary`, 44 pt. |
| `SlideToCancel` | A thumb dragged across a track: the only way to cancel a countdown, and the only way to tell the circle "I'm safe" during an alert. Neither can be done by an accidental tap. |
| `Field` | Glass text field, 56 pt, label above in `footnote`, error below in `amber` with an icon. |
| `TagPicker` | Searchable chips for conditions, allergies, medications. |
| `TelemetryLabel` | The mono eyebrow. |
| `ReadinessRow` | One thing that needs attention, with the action that fixes it as an amber capsule beside the words (under them at accessibility sizes). Amber glass edge. On Guard it is the one needs-attention banner: only the first open item shows, with "1 of 3" when more are open. |
| `EmptyState` | One line of what will appear here, one action. No illustrations. |

Every interactive component has pressed, disabled, loading and VoiceOver states. Loading is the control's own
state (a spinner inside the button), never a full-screen blocker, except while an alert is being sent.

---

## 7. Screens

Structure: four tabs in the system Liquid Glass tab bar, **Guard · Circle · Assist · You**. The emergency
flow covers the tab bar entirely; nothing else is reachable until it resolves.

1. **Onboarding** (3 pages, `hero`): what it does ("When seconds matter"), how it works (Speak · Locate ·
   Alert), what it needs. One `PrimaryButton`: "Get protected". The orb is the hero; the page words sit below
   its rim on clean dark.
2. **Sign in** (`hero`): the wordmark as a tracked telemetry line, "Sign in to stay
   protected" and one sentence of why, then Sign in with Apple (the system white button), Continue with
   Google and Continue with email as glass capsules, then Terms and Privacy. Errors keep their existing copy
   and place.
3. **Setup** (`ambient`, 4 steps with a progress bar): You → Medical details → Your circle (at least one
   contact) → Permissions (each with one sentence of why). Ends on "You're protected".
4. **Guard** (`guarding` / `attention` / `paused`): wordmark and `StatusPill` on top (`PROTECTED`,
   `ATTENTION` or `PAUSED`); the orb with `SOSCore` centred in the upper half and fixed to the Eclipse even
   when the cards below scroll. Under the orb, in order: when something is open, one `ReadinessRow` banner (the
   first readiness item and the one action that fixes it); when paused, one line says what is paused and that
   SOS still works, with "Resume"; two live `VitalTile`s (heart rate with its real trace, location), each
   opening its detail (the sensor, live location); the circle tile ("3 people ready", who is called first)
   opening Circle; and the fall-detection line when it is on.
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
8. **Circle** (`ambient`): "Scan a code" and "Share my code" as two equal glass capsules, one line on call
   order, then the people in call order on one glass group (hold and drag to reorder; order is call order),
   each saying how they're reached: "Also alerted in the app." (linked by scanning their code) or "Texts and
   calls only." with a Scan action beside it. Add from Contacts, by hand or by scanning. "Share my code" shows
   your QR and explains what someone gets when they scan it.
9. **Assist** (`voice`): the orb listens and speaks; transcript below as it happens; a text field as fallback;
   a `StatusPill` says `ONLINE` or `ON DEVICE`.
10. **You** (`ambient`): Medical ID card first, then Heart-rate sensor, Detection (fall detection,
    countdown length), History, Account, About.
11. **Live location** (`ambient`, pushed from Guard): dark map, accuracy, last update, share link.

**One language on every screen.** Screen titles are `screenTitle`, left-aligned under the status bar; a
short telemetry label names a group only where it carries information (`CONTACTS`, `MEDICAL ID`). Rows that
belong together share one glass group with hairline dividers (Circle's people, You's settings, the alerting
contacts); a single thing that opens a detail is one interactive glass tile. Capsules (status pills, "Share
my code", "Call 911" in a top bar) are glass. The tab bar is the system Liquid Glass bar tinted pink for the
selected tab. The exception: Assist's transcript bubbles are flat (ink for the assistant, a lighter fill for
the person), because they scroll through a fade under the orb, where glass does not render reliably.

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
  Alerting) through AX5. Some things stop growing early because their box cannot: a status pill and every
  telemetry label at AX1 (tracked uppercase words otherwise break mid-word; the pill shows in the large content
  viewer instead), the slide's label and chevrons at xxxLarge, on two lines, and the word SOS and its prompt at
  xxxLarge, inside the square inscribed in the disc, so no text reaches the rim. Assist at accessibility sizes
  gives the sky back (`ambient`) and puts its talk control and caption at the top of the transcript, so the
  conversation scrolls with them and can never sit under them.
  At accessibility sizes no text sits on a ring: the countdown, alerting and the incoming alert claim the
  `ambient` sky (content starts under the status bar, so the first contact's state and Directions are in view);
  the countdown and stacks its title,
  numerals, reason and reassurance on clean dark, and a `ContactRow` drops its avatar and status pill and
  writes the status into its second line with its symbol ("Sister · Responded"). The resolved screens
  (cancelled, marked safe) and setup's finish do the same: they claim `ambient` and stack the status pill,
  title, detail and actions from under the status bar, with the main action pinned. At accessibility sizes a
  pinned bar holds only the state's one primary action (Call <name>, Text your circle, the setup fix, or the way
  back when nothing else leads); the quiet way back or the honest skip ends the scroll content, as the incoming
  alert pins only Call.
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
