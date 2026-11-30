/**
 * The RescueMate client contract: every callable request and response, and
 * every Firestore document a client may read.
 *
 * Callables are Firebase HTTPS callables in us-central1. Each one requires a
 * signed-in Firebase Auth user and, unless the server's ENFORCE_APP_CHECK
 * parameter is false, a valid App Check token. The caller's identity is always
 * the Auth uid; nothing in a payload can name another user.
 *
 * Times in callable payloads are Unix milliseconds. Times in Firestore
 * documents are Firestore Timestamps (the `T` type parameter below).
 *
 * Errors are HttpsErrors whose `message` is safe to show the user and whose
 * `details` is an `ErrorDetails`. Branch on `details.reason`, never on the
 * code or message. A transport failure with no details (offline, timeout)
 * is transient: retry with the same id. Every mutating call is idempotent.
 *
 * Documents may carry fields not listed here; clients must ignore them.
 */

/**
 * Why a call was refused. Permanent reasons mean the same request will never
 * succeed: stop retrying and act on it. Transient ones: retry with backoff.
 *
 * | reason           | code                | permanent | meaning / what the client does |
 * |------------------|---------------------|-----------|--------------------------------|
 * | unauthenticated  | unauthenticated     | yes       | No Auth user, or (for arm, alertNow, registerDevice, |
 * |                  |                     |           | getConversationToken, deleteMyData) the account was deleted, |
 * |                  |                     |           | disabled or signed out everywhere. Sign in again. |
 * | app-check        | unauthenticated     | yes       | App Check token missing or invalid. |
 * | invalid          | invalid-argument    | yes       | The payload breaks a rule in this file. A client bug. |
 * | not-found        | not-found           | yes       | No emergency with that id belongs to the caller. |
 * |                  |                     |           | For a cancel or an all-clear the server remembers the id: a later arm for it alerts nobody. |
 * | already-alerting | failed-precondition | yes       | cancelEmergency after contacts were alerted: send resolveEmergency instead. |
 * | already-ended    | failed-precondition | yes       | The emergency is resolved or cancelled (or failed, for anything but |
 * |                  |                     |           | resolveEmergency); nothing more to do. For registerDevice: that |
 * |                  |                     |           | session was signed out; register again only with a new session. |
 * | not-alerted      | failed-precondition | yes       | resolveEmergency while still armed: send cancelEmergency instead. |
 * | too-old          | failed-precondition | yes       | armEmergency with a deadline over 6 hours old. Start a new one. |
 * | rate-limited     | resource-exhausted  | yes       | A limit was hit. Tell the user to call their contacts or emergency services directly. |
 * | unavailable      | unavailable         | no        | A provider is down (voice assistant), or the account could not be |
 * |                  |                     |           | checked (registerDevice, getConversationToken, deleteMyData; arm and |
 * |                  |                     |           | alertNow never wait on that check). Retry later. |
 * | wrong-account    | failed-precondition | no        | An emergency request or registerDevice whose ownerUid is not the |
 * |                  |                     |           | signed-in account. Nothing was read or written. Sign in as that |
 * |                  |                     |           | account and retry; a registration for an account no longer signed |
 * |                  |                     |           | in is dropped. |
 * | internal         | internal            | no        | A server fault. Retry with the same id. |
 */
export type ErrorReason =
  | "unauthenticated" | "app-check" | "invalid" | "not-found" | "already-alerting" | "already-ended"
  | "not-alerted" | "too-old" | "rate-limited" | "unavailable" | "wrong-account" | "internal";

export interface ErrorDetails {
  reason: ErrorReason;
  /** The emergency's status, on failed-precondition refusals about one emergency. */
  status?: EmergencyStatus;
}

export type EmergencyTrigger = "sos" | "fall" | "heartRate";
export type EmergencyStatus = "armed" | "alerting" | "resolved" | "cancelled" | "failed";
export type EmergencyOutcome = "safe";

export interface EmergencyLocation {
  /** Degrees, -90...90. */
  latitude: number;
  /** Degrees, -180...180. */
  longitude: number;
  /** Optional human-readable place, at most 180 characters. Spoken on calls. */
  address?: string;
  /** Horizontal accuracy in meters, 0...100000. Omit when unknown. */
  accuracy?: number;
}

/** A stored location: what the phone sent, plus when the server accepted that fix. */
export interface EmergencyStoredLocation<T> extends EmergencyLocation {
  /**
   * When the server accepted this fix (at arm, or the latest
   * updateEmergencyLocation). Other writes to the emergency never change it,
   * so it, not updatedAt, is the fix's age.
   */
  at: T;
}

export interface EmergencyContact {
  /** 1–100 characters. */
  name: string;
  /**
   * E.164 (`+` and up to 15 digits) of a landline, mobile or VoIP number,
   * at most 32 characters. Premium-rate, shared-cost, toll-free, personal,
   * pager, short-code and invalid numbers are not dialable: such a contact
   * keeps its place, nothing is sent to it, and once alerting its `sms-{i}`
   * and `call-{i}` attempts are failed with "This phone number is not
   * valid." The arm is refused (invalid) only when no contact is dialable.
   */
  phone: string;
  /** 1–80 characters, for example "Mother". */
  relationship: string;
  /**
   * Firebase uid of this contact's own RescueMate account, if the owner
   * linked them. A linked contact also gets a push and may read the
   * emergency document while it is alerting, resolved or failed.
   */
  uid?: string;
}

export interface EmergencyMedical {
  /** At most 12 characters, e.g. "O+". */
  bloodType?: string;
  /** Up to 4 entries of at most 45 characters each. */
  conditions?: string[];
  medications?: string[];
  allergies?: string[];
}

export interface EmergencyPerson {
  /** 1–100 characters. Used in calls, texts and pushes. */
  name: string;
  /**
   * Spoken on calls, and readable by linked contacts in the app while the
   * owner still needs help (see EmergencySharedMedical). Never texted or
   * pushed. Send only what the user agreed to share with their contacts.
   */
  medical?: EmergencyMedical;
}

export interface EmergencyIdRequest {
  /**
   * Lowercase UUID v4 generated by the client once per incident. It is the
   * idempotency key and the one id used everywhere, including Firestore.
   */
  id: string;
  /**
   * The uid of the account this emergency belongs to, as the phone saw it
   * when it queued the request. When present and not the uid of the
   * credential the call actually carried, the call is refused as
   * wrong-account before anything is read or written. Omit to skip the check.
   */
  ownerUid?: string;
}

/**
 * Arms the dead-man switch. The server alerts the contacts at `deadline`
 * unless `cancelEmergency` commits first, even if the phone dies.
 * Calling it again with the same id returns the existing emergency; the
 * other fields of the repeat call are ignored, with one exception: a repeat
 * whose `deadline` has passed moves an emergency that is still armed to
 * alerting at once (the person chose "alert now" while the first reply was
 * lost). If a cancel or an all-clear for this id arrived first, the arm is
 * refused as `already-ended` and nothing is stored.
 * Limits: 3 new emergencies per rolling hour, 10 per rolling day.
 */
export interface ArmEmergencyRequest extends EmergencyIdRequest {
  trigger: EmergencyTrigger;
  /**
   * When contacts are alerted, in Unix ms, at most 15 minutes ahead of server
   * time. A deadline already past (the phone was offline through its
   * countdown) creates the emergency as alerting and alerts immediately,
   * if it is at most 6 hours old; older is refused with reason too-old.
   */
  deadline: number;
  /**
   * Best known location. An unusable value (NaN, out of range, exactly 0,0,
   * negative accuracy) is dropped rather than failing the alarm.
   */
  location?: EmergencyLocation;
  /** 1–5 contacts with distinct phones, in the order they will be called. */
  contacts: EmergencyContact[];
  person: EmergencyPerson;
  /** BCP 47 tag, e.g. "en-US". Recorded; calls and texts are in English today. */
  locale: string;
}

/**
 * `armed → cancelled`: while the emergency is still armed the cancel wins,
 * even if the deadline has passed and its task has not run yet; nothing is
 * sent. Repeating it is fine. Fails with already-alerting once alerting:
 * send resolveEmergency instead.
 */
export type CancelEmergencyRequest = EmergencyIdRequest;

/**
 * Skip the countdown: `armed → alerting` now. Repeating it, or calling it
 * after the deadline fired, returns the current state. Fails with
 * failed-precondition after a cancel.
 */
export type AlertNowRequest = EmergencyIdRequest;

/**
 * Replaces the live location while armed or alerting. Texts already sent
 * keep the location they were sent with; linked contacts watching the
 * document see the new one.
 */
export interface UpdateEmergencyLocationRequest extends EmergencyIdRequest {
  location: EmergencyLocation;
}

/**
 * The user says they are safe: `alerting → resolved` or `failed → resolved`.
 * Every contact any alert was accepted for, or may have reached, gets one
 * all-clear text, after that alert. Linked contacts lose the shared medical
 * details at once. Only the owner can resolve; a contact responding never does.
 */
export interface ResolveEmergencyRequest extends EmergencyIdRequest {
  outcome: EmergencyOutcome;
}

/** The state after the call. Watch the Firestore document for live progress. */
export interface EmergencyResponse {
  id: string;
  status: EmergencyStatus;
  /** Unix ms. */
  deadline: number;
  outcome?: EmergencyOutcome;
}

export type ArmEmergencyResponse = EmergencyResponse;
export type CancelEmergencyResponse = EmergencyResponse;
export type AlertNowResponse = EmergencyResponse;
export type UpdateEmergencyLocationResponse = EmergencyResponse;
export type ResolveEmergencyResponse = EmergencyResponse;

export type DevicePlatform = "ios" | "android";

/**
 * Stores this device's FCM registration token for the caller. Call it after
 * sign-in and whenever FCM rotates the token. A token registered by another
 * account before is moved to the caller.
 */
export interface RegisterDeviceRequest {
  /**
   * The uid of the account the phone is registering for, as it saw it when
   * it made the request. Required with `session`. When present and not the
   * uid of the credential the call actually carried, the call is refused as
   * wrong-account before anything is read or written.
   */
  ownerUid?: string;
  platform: DevicePlatform;
  /** The FCM registration token (not the raw APNs token). */
  token: string;
  /**
   * Optional id of this sign-in, `/^[A-Za-z0-9_-]{16,64}$/`, new for every
   * sign-in. At sign-out the app first creates
   * `users/{uid}/signedOutSessions/{session}` with exactly
   * `{ at: serverTimestamp(), expiresAt: <Timestamp> }` (the only write the
   * rules allow there), then deletes its device document. A registration for
   * that session that reaches the server afterwards is refused as
   * already-ended and does not recreate the device.
   */
  session?: string;
}

export interface RegisterDeviceResponse {
  /** Document id under users/{uid}/devices. Delete that document at sign-out. */
  deviceId: string;
}

/** Send `{}` or nothing to callables that take no arguments. */
export type EmptyRequest = Record<string, never>;

/**
 * Returns a short-lived ElevenLabs conversation token for the server's
 * configured agent. The client cannot pick the agent.
 * Limits: 10 per rolling hour, 30 per rolling day.
 */
export type GetConversationTokenRequest = EmptyRequest;

export interface GetConversationTokenResponse {
  /** Pass to the ElevenLabs SDK as the conversation token. Keep it in memory only. */
  token: string;
}

/**
 * Deletes everything under users/{uid}, the profile photo, the reply routes
 * of the caller's emergencies, and finally the Firebase Auth account itself.
 * Any armed or alerting emergency stops. Sign out locally afterwards. The
 * rate-limit log is kept until it ages out (a day), and a token of the deleted
 * account cannot arm again.
 */
export type DeleteMyDataRequest = EmptyRequest;

export interface DeleteMyDataResponse {
  deleted: true;
}

/**
 * `users/{ownerUid}/emergencies/{id}`. Readable by the owner (get and query)
 * and by a linked contact (get by path only, while alerting, resolved or
 * failed). Written only by the server.
 */
export interface EmergencyDocument<T> {
  id: string;
  ownerUid: string;
  trigger: EmergencyTrigger;
  status: EmergencyStatus;
  person: { name: string };
  /** Uids of linked contacts. */
  linkedUids: string[];
  deadline: T;
  createdAt: T;
  updatedAt: T;
  /** Set when contacts started being alerted. */
  alertingAt?: T;
  location?: EmergencyStoredLocation<T>;
  outcome?: EmergencyOutcome;
  /** Set when the owner resolved it. */
  resolvedAt?: T;
  /** First time any contact pressed 1 or replied to the text. */
  firstResponseAt?: T;
  /** Index into the armed contacts of that first responder. */
  respondingContactIndex?: number;
  /** Present when status is failed: tell the user to call directly. */
  failureReason?: string;
  /** Firestore TTL deletes the emergency after this (30 days after it ends). */
  expiresAt?: T;
}

/**
 * `users/{ownerUid}/emergencies/{id}/private/dispatch`. Owner only. The
 * snapshot taken when arming, so the app can label attempts.
 */
export interface EmergencyPrivateDocument {
  contacts: EmergencyContact[];
  medical?: EmergencyMedical;
  locale: string;
}

/**
 * `users/{ownerUid}/emergencies/{id}/shared/medical`. Written when arming if
 * the request carried medical details and at least one contact is linked.
 * The owner may read it; a linked contact may get it by path only while the
 * emergency is alerting or failed (the owner still needs help), never once
 * it is resolved. Absent when nothing was shared.
 */
export type EmergencySharedMedical = EmergencyMedical;

export type AttemptChannel = "call" | "sms" | "push";
export type AttemptPurpose = "alert" | "allClear" | "firstResponse";
export type AttemptStatus =
  | "queued" | "calling" | "reached" | "texted" | "delivered" | "noAnswer" | "failed";

/**
 * `users/{ownerUid}/emergencies/{id}/attempts/{attemptId}`. Owner only.
 * Attempt ids: `call-{i}`, `sms-{i}`, `push-{i}` (alert to contact i),
 * `clear-{i}` (all-clear text to contact i), `ack` (push to the owner when
 * the first contact responds).
 *
 * Status changes only on provider evidence:
 * - queued: recorded and submitted, not yet confirmed. Pushes stay queued
 *   because FCM gives no delivery receipt. A call or text with no outcome
 *   30 minutes after alerting (or after the all-clear) becomes failed with
 *   "We could not confirm this went through."
 * - calling: Twilio accepted the call (ringing or in progress).
 * - texted: the carrier took the text. delivered: the handset confirmed it.
 * - reached: the contact pressed 1 on the call or replied to the text.
 * - noAnswer: the call ended (busy, unanswered, voicemail, hung up) without 1.
 * - failed: the provider refused or lost it, or it was never sent (the owner
 *   marked safe first, or the number is not dialable); see failureReason.
 * Calls go one contact at a time and stop once any contact responds. Texts
 * go to everyone at once.
 */
export interface EmergencyAttempt<T> {
  /** Index into the armed contacts. For `ack`, the responding contact. */
  contactIndex: number;
  channel: AttemptChannel;
  purpose: AttemptPurpose;
  status: AttemptStatus;
  /** Twilio Call or Message SID. */
  providerSid?: string;
  updatedAt: T;
  /** Plain words, safe to show the user. Present when status is failed. */
  failureReason?: string;
}

/**
 * FCM data payload (all values are strings). Notification text carries a
 * name only: no location or medical data. Read details from Firestore.
 * - emergencyAlert: to a linked contact; read
 *   users/{ownerUid}/emergencies/{emergencyId}.
 * - emergencyResponse: to the owner when the first contact responds.
 */
export interface EmergencyPushData {
  kind: "emergencyAlert" | "emergencyResponse";
  ownerUid: string;
  emergencyId: string;
}
