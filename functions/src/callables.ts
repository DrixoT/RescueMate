import { DocumentSnapshot, FieldValue, Timestamp } from "firebase-admin/firestore";
import { logger } from "firebase-functions/v2";
import { HttpsError } from "firebase-functions/v2/https";
import type {
  DeleteMyDataResponse, EmergencyPrivateDocument, EmergencyResponse, EmergencyStatus, ErrorReason,
  RegisterDeviceResponse,
} from "./contract";
import {
  ARM_LIMITS, DAY, EmergencyAction, LATE_ARM_LIMIT, Limit, MINUTE, RETENTION, TOKEN_LIMITS, admit, transition,
} from "./state";
import {
  Deps, StoredEmergency, deletedUserRef, emergencyRef, endedEarlyRef, limitsRef, privateRef, sha256, sharedMedicalRef,
  signedOutSessionRef, ts,
} from "./store";
import {
  armFrom, deviceFrom, idFrom, locationFrom, refuse, requireEmpty, requireOwner, resolveFrom,
} from "./validation";

// The logic behind each callable. `uid` is always the verified Auth uid.

/** Whether the account still exists, is enabled and has not revoked the token signed in at `authTime`. */
export type AccountCheck = (uid: string, authTime: number | undefined) => Promise<boolean>;

const SIGNED_OUT = "Your session has ended. Sign in again to continue.";

/**
 * Auth, App Check and error hygiene around every callable: any refusal has a
 * contract reason, and anything unexpected becomes a transient "internal".
 * With `live`, a deleted, disabled or revoked account is refused even though
 * its unexpired JWT still verifies. When Auth cannot answer, only an `alarm`
 * goes through (the JWT itself was verified, and an alarm must not wait on
 * Auth); anything else is refused as transient.
 */
export async function guarded<T>(
  request: { auth?: { uid: string; token?: { auth_time?: number } }; app?: unknown; data: unknown },
  enforceAppCheck: boolean, handler: (uid: string, data: unknown) => Promise<T>, live?: AccountCheck, alarm = false,
): Promise<T> {
  if (!request.auth) refuse("unauthenticated", "unauthenticated", "Sign in to continue.");
  if (enforceAppCheck && !request.app) refuse("unauthenticated", "app-check", "This app could not be verified.");
  const { uid } = request.auth;
  if (live) {
    let ok: boolean;
    try {
      ok = await live(uid, request.auth.token?.auth_time);
    } catch (error) {
      logger.warn("account check unavailable", { code: (error as { code?: unknown }).code ?? "unknown" });
      if (!alarm) refuse("unavailable", "unavailable", "We could not check your account just now. Try again shortly.");
      ok = true;
    }
    if (!ok) refuse("unauthenticated", "unauthenticated", SIGNED_OUT);
  }
  try {
    return await handler(uid, request.data);
  } catch (error) {
    if (error instanceof HttpsError && (error.details as { reason?: unknown } | undefined)?.reason) throw error;
    // Codes only: provider and database errors can quote user data.
    logger.error("callable failed", { code: (error as { code?: unknown }).code ?? "unknown" });
    refuse("internal", "internal", "Something went wrong. If this is an emergency, call for help directly.");
  }
}

function response(emergency: StoredEmergency): EmergencyResponse {
  return {
    id: emergency.id,
    status: emergency.status,
    deadline: emergency.deadline.toMillis(),
    ...(emergency.outcome ? { outcome: emergency.outcome } : {}),
  };
}

/** Schedules the dispatcher; a durable `nextCheckAt` already covers a failure here. */
async function kick(d: Deps, uid: string, id: string, name: string, at?: number): Promise<void> {
  try {
    await d.schedule({ uid, id }, name, at);
  } catch (error) {
    logger.error("schedule failed; the sweeper will pick it up", { id, name });
  }
}

/**
 * How long the deletion barrier refuses the account: it guards the erase,
 * which takes seconds. After that the live-account check is the guard, so a
 * deletion that failed halfway never locks a still-existing account out.
 */
const ERASING = 10 * MINUTE;

/** Refuses while `deletedUsers/{uid}` says the account's data is being erased. */
function refuseIfErasing(barrier: DocumentSnapshot, now: number): void {
  const at = barrier.get("at") as Timestamp | undefined;
  if (at && now - at.toMillis() < ERASING) refuse("unauthenticated", "unauthenticated", SIGNED_OUT);
}

/** Takes one slot of `field`; returns the time it was taken at. */
async function takeSlot(d: Deps, uid: string, field: "arms" | "tokens", limits: Limit[],
  message: string): Promise<number> {
  const ref = limitsRef(d.db, uid);
  return d.db.runTransaction(async (tx) => {
    const [limitSnap, barrier] = await tx.getAll(ref, deletedUserRef(d.db, uid));
    // Read in this transaction, so a slot racing deleteMyData is either taken first or refused here.
    refuseIfErasing(barrier!, d.now());
    const times = (limitSnap!.get(field) as number[] | undefined) ?? [];
    const next = admit(times, d.now(), limits);
    if (!next) refuse("resource-exhausted", "rate-limited", message);
    tx.set(ref, { [field]: next, expiresAt: ts(d.now() + DAY) }, { merge: true });
    return next[next.length - 1]!;
  });
}

export async function armEmergency(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  requireOwner(data, uid);
  const now = d.now();
  const request = armFrom(data, now);
  const ref = emergencyRef(d.db, uid, request.id);
  const limits = limitsRef(d.db, uid);
  const emergency = await d.db.runTransaction(async (tx) => {
    const [existing, limitSnap, endedEarly, deleted] =
      await tx.getAll(ref, limits, endedEarlyRef(d.db, uid, request.id), deletedUserRef(d.db, uid));
    // Read in this transaction, so an arm racing deleteMyData is either erased by it or refused here.
    refuseIfErasing(deleted!, now);
    if (existing!.exists) {
      const stored = existing!.data() as StoredEmergency;
      // A repeat whose deadline has passed is the phone saying "alert now" after the first arm's reply was
      // lost. Without this the phone shows alerting while the server waits for the original deadline.
      if (stored.status !== "armed" || request.deadline > now) return { emergency: stored, late: false };
      tx.update(ref, { status: transition("armed", "alert"), ...alertPatch(now), updatedAt: ts(now) });
      logger.info("emergency alerting", { id: request.id, via: "repeatArm" });
      return { emergency: { ...stored, status: "alerting" as EmergencyStatus }, late: true };
    }
    // The person already said they were OK and that call overtook this one on a slow network.
    if (endedEarly!.exists) {
      refuse("failed-precondition", "already-ended", "This emergency was cancelled. Start a new one if you need help.");
    }
    if (request.deadline < now - LATE_ARM_LIMIT) {
      refuse("failed-precondition", "too-old", "This emergency is too old to alert. Start a new one.");
    }
    const arms = admit((limitSnap!.get("arms") as number[] | undefined) ?? [], now, ARM_LIMITS);
    if (!arms) {
      refuse("resource-exhausted", "rate-limited",
        "Too many emergencies in a short time. Call your contacts or local emergency services directly.");
    }
    // The phone was offline through its countdown: it is already due, so it
    // is created alerting and dispatched now, in this one transaction.
    const late = request.deadline <= now;
    const linkedUids = [...new Set(request.contacts.flatMap(({ uid: linked }) => linked && linked !== uid ? [linked] : []))];
    const created: StoredEmergency = {
      id: request.id, ownerUid: uid, trigger: request.trigger,
      status: late ? transition("armed", "alert") as EmergencyStatus : "armed",
      person: { name: request.person.name }, linkedUids,
      deadline: ts(request.deadline), createdAt: ts(now), updatedAt: ts(now),
      ...(late ? { alertingAt: ts(now), expiresAt: ts(now + RETENTION) } : {}),
      ...(request.location ? { location: { ...request.location, at: ts(now) } } : {}),
      nextCheckAt: late ? now : request.deadline,
    };
    const dispatch: EmergencyPrivateDocument = {
      contacts: request.contacts, locale: request.locale,
      ...(request.person.medical ? { medical: request.person.medical } : {}),
    };
    tx.set(limits, { arms, expiresAt: ts(now + DAY) }, { merge: true });
    tx.create(ref, created);
    tx.create(privateRef(ref), dispatch);
    if (request.person.medical && linkedUids.length) tx.create(sharedMedicalRef(ref), request.person.medical);
    logger.info(late ? "emergency alerting" : "emergency armed",
      { id: request.id, trigger: request.trigger, contacts: request.contacts.length, ...(late ? { via: "lateArm" } : {}) });
    return { emergency: created, late };
  });
  // A repeat of an existing emergency schedules nothing new; nextCheckAt and
  // the sweeper already cover a lost first schedule.
  if (emergency.late) await kick(d, uid, request.id, "now");
  else if (emergency.emergency.status === "armed") {
    await kick(d, uid, request.id, "deadline", emergency.emergency.deadline.toMillis());
  }
  return response(emergency.emergency);
}

/** The reason and words for every move the state machine refuses. */
function refusal(action: EmergencyAction, status: EmergencyStatus): [ErrorReason, string] {
  if (action === "cancel" && status === "alerting") {
    return ["already-alerting", "Your contacts are already being alerted. Tell them you are safe instead."];
  }
  if (action === "resolve" && status === "armed") {
    return ["not-alerted", "Contacts have not been alerted. Cancel the countdown instead."];
  }
  if (status === "cancelled") return ["already-ended", "This emergency was cancelled. Start a new one if you need help."];
  return ["already-ended", "This emergency has already ended."];
}

/**
 * One state-machine step in a transaction. Repeats are no-ops; illegal moves
 * are refused.
 */
async function step(d: Deps, uid: string, id: string, action: EmergencyAction,
  patch: (now: number) => Record<string, unknown>,
): Promise<{ emergency: StoredEmergency; moved: boolean }> {
  const ref = emergencyRef(d.db, uid, id);
  const found = await d.db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const now = d.now();
    if (!snap.exists) {
      // A cancel or an all-clear can overtake its own arm. Record that the person ended it, so the arm
      // alerts nobody when it lands; the refusal below is thrown after this commits.
      if (action === "cancel" || action === "resolve") {
        tx.set(endedEarlyRef(d.db, uid, id), { at: ts(now), expiresAt: ts(now + RETENTION) });
      }
      return undefined;
    }
    const emergency = snap.data() as StoredEmergency;
    const next = transition(emergency.status, action);
    if (!next) {
      const [reason, message] = refusal(action, emergency.status);
      refuse("failed-precondition", reason, message, { status: emergency.status });
    }
    if (next === emergency.status && action !== "locate") return { emergency, moved: false };
    const fields = { ...patch(now), status: next, updatedAt: ts(now) };
    tx.update(ref, fields);
    return { emergency: { ...emergency, status: next }, moved: true };
  });
  if (!found) refuse("not-found", "not-found", "No such emergency.");
  return found!;
}

/**
 * The fields every move to alerting writes. Its retention deadline starts with the alert, so an emergency
 * nobody marks safe still goes with its private snapshot and shared details (TTL on expiresAt), and the
 * shared read ends then (firestore.rules).
 */
const alertPatch = (now: number) => ({ alertingAt: ts(now), nextCheckAt: now, expiresAt: ts(now + RETENTION) });

/**
 * The person's own "I'm OK" wins over an alert that has not started: a cancel
 * that finds the emergency armed cancels it, whatever the clock says, and
 * nothing is sent. Once alerting it is refused as already-alerting.
 */
export async function cancelEmergency(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  requireOwner(data, uid);
  const id = idFrom(data);
  const { emergency, moved } = await step(d, uid, id, "cancel",
    (now) => ({ expiresAt: ts(now + RETENTION), nextCheckAt: FieldValue.delete() }));
  if (moved) logger.info("emergency cancelled", { id });
  return response(emergency);
}

export async function alertNow(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  requireOwner(data, uid);
  const id = idFrom(data);
  const { emergency, moved } = await step(d, uid, id, "alert", alertPatch);
  if (moved) {
    logger.info("emergency alerting", { id, via: "alertNow" });
    await kick(d, uid, id, "now");
  }
  return response(emergency);
}

export async function updateEmergencyLocation(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  requireOwner(data, uid);
  const id = idFrom(data);
  const location = locationFrom((data as { location?: unknown }).location);
  return response((await step(d, uid, id, "locate", (now) => ({ location: { ...location, at: ts(now) } }))).emergency);
}

export async function resolveEmergency(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  requireOwner(data, uid);
  const { id, outcome } = resolveFrom(data);
  const { emergency, moved } = await step(d, uid, id, "resolve", (now) => ({
    outcome, resolvedAt: ts(now), expiresAt: ts(now + RETENTION), nextCheckAt: now, failureReason: FieldValue.delete(),
  }));
  if (moved) {
    logger.info("emergency resolved", { id });
    await kick(d, uid, id, "resolved");
  }
  return response({ ...emergency, outcome });
}

export async function registerDevice(d: Deps, uid: string, data: unknown): Promise<RegisterDeviceResponse> {
  // Before anything is read or written: a token meant for another account must not move to this one.
  requireOwner(data, uid, "This sign-in belongs to another account.");
  const { platform, token, session } = deviceFrom(data);
  const deviceId = sha256(token).slice(0, 40);
  const mine = d.db.doc(`users/${uid}/devices/${deviceId}`);
  // A token belongs to one install; drop it from any account it was on before.
  const elsewhere = await d.db.collectionGroup("devices").where("token", "==", token).get();
  await d.db.runTransaction(async (tx) => {
    // Read in this transaction, so a registration racing deleteMyData or its own sign-out is either
    // removed by it or refused here.
    const [barrier, signedOut] = await tx.getAll(deletedUserRef(d.db, uid),
      ...(session ? [signedOutSessionRef(d.db, uid, session)] : []));
    refuseIfErasing(barrier!, d.now());
    if (signedOut?.exists) refuse("failed-precondition", "already-ended", "This sign-in has ended.");
    for (const doc of elsewhere.docs) if (doc.ref.path !== mine.path) tx.delete(doc.ref);
    tx.set(mine, { platform, token, updatedAt: ts(d.now()), ...(session ? { session } : {}) });
  });
  return { deviceId };
}

/** Firestore part of account deletion; index.ts also removes the photo and the Auth user. */
export async function deleteUserData(d: Deps, uid: string, data: unknown): Promise<DeleteMyDataResponse> {
  requireEmpty(data);
  // The barrier first, so nothing can recreate the data while it is erased. The rate limits are kept.
  const now = d.now();
  await deletedUserRef(d.db, uid).set({ at: ts(now), expiresAt: ts(now + RETENTION) });
  await d.db.recursiveDelete(d.db.doc(`users/${uid}`));
  const routes = await d.db.collection("smsRoutes").where("uid", "==", uid).get();
  await Promise.all(routes.docs.map((doc) => doc.ref.delete()));
  logger.info("user data deleted");
  return { deleted: true };
}

/** Takes one voice-assistant slot; returns its time, for `giveBackConversationSlot`. */
export async function takeConversationSlot(d: Deps, uid: string, data: unknown): Promise<number> {
  requireEmpty(data);
  return takeSlot(d, uid, "tokens", TOKEN_LIMITS, "Voice assistant limit reached. Try again later.");
}

/** No token came of the slot taken at `at` (the provider failed): it is not counted against the person. */
export async function giveBackConversationSlot(d: Deps, uid: string, at: number): Promise<void> {
  const ref = limitsRef(d.db, uid);
  await d.db.runTransaction(async (tx) => {
    const times = ((await tx.get(ref)).get("tokens") as number[] | undefined) ?? [];
    const index = times.indexOf(at);
    if (index < 0) return;
    tx.set(ref, { tokens: [...times.slice(0, index), ...times.slice(index + 1)] }, { merge: true });
  });
}
