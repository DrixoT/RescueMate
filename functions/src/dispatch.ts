import { DocumentReference, FieldValue, Transaction } from "firebase-admin/firestore";
import { logger } from "firebase-functions/v2";
import type {
  AttemptChannel, AttemptPurpose, AttemptStatus, EmergencyPrivateDocument, EmergencyPushData, EmergencyStatus,
} from "./contract";
import { alertPush, alertText, allClearText, responsePush } from "./messages";
import {
  DAY, MINUTE, RETENTION, SECOND, failureReason, raise, settled, transition,
} from "./state";
import {
  Deps, StoredAttempt, StoredEmergency, Task, attemptRef, emergencyRef, newToken, privateRef, sha256,
  smsRouteRef, ts, unconfirmed,
} from "./store";

// The dispatcher. Every run reads the emergency and its attempts and does
// whatever is still owed: it is safe to run any number of times, from the
// deadline task, a webhook, a watchdog tick or the sweeper.
//
// Each send is claimed in a transaction before the provider is called, so
// two runs never both send. If a run dies or the provider times out after
// the claim, the attempt stays unconfirmed; after GRACE a later run asks
// the provider whether it went out, adopts it if so, and only otherwise
// sends again.

export type SendResult =
  | { ok: true; sid: string; status: AttemptStatus }
  /**
   * rejected: refused for good. retryable: certainly not accepted (429, 503,
   * connection refused). ambiguous: may have been accepted (timeout, 5xx).
   */
  | { ok: false; kind: "rejected" | "retryable" | "ambiguous"; code?: number };

export interface Telephony {
  call(to: string, urls: { voice: string; status: string }): Promise<SendResult>;
  sms(to: string, body: string, statusUrl: string): Promise<SendResult>;
  /**
   * The call or message to `to` created at or after `since` (or the one
   * with `sid`), or null if there is none. Throws when it cannot tell.
   */
  lookup(channel: "call" | "sms", query: { to: string; since: number; sid?: string }):
    Promise<{ sid: string; status: AttemptStatus } | null>;
}

export interface PushMessage { data: EmergencyPushData; title: string; body: string }

export interface Push {
  /** Sends to every token; reports how many FCM accepted and which tokens are dead. */
  send(tokens: string[], message: PushMessage): Promise<{ sent: number; invalid: string[] }>;
}

export interface DispatchDeps extends Deps {
  telephony: Telephony;
  push: Push;
  /** Origin and path prefix of the webhook functions, without a trailing slash. */
  baseUrl: string;
  sleep: (ms: number) => Promise<void>;
}

/** Longer than one provider request with all its in-task retries. */
export const GRACE = 90 * SECOND;
export const TICK = MINUTE;
/** A call still "calling" after this is looked up at the provider. */
const CALL_STALE = 6 * MINUTE;
const MAX_SENDS = 3;
/** After this, unconfirmed sends are reported failed and ticking stops. */
export const DISPATCH_WINDOW = 30 * MINUTE;
const RETRY_DELAYS = [500, 2000];

const UNCONFIRMED = "We could not confirm this went through.";
const ALL_FAILED = "We could not reach any of your contacts. Call them or local emergency services directly.";

interface Run {
  d: DispatchDeps;
  task: Task;
  ref: DocumentReference;
  emergency: StoredEmergency;
  dispatch: EmergencyPrivateDocument;
  attempts: Map<string, StoredAttempt>;
}

interface Meta { contactIndex: number; channel: AttemptChannel; purpose: AttemptPurpose }

type Guard = (tx: Transaction, emergency: StoredEmergency) => Promise<boolean>;

export async function advance(d: DispatchDeps, task: Task): Promise<void> {
  const ref = emergencyRef(d.db, task.uid, task.id);
  const emergency = await fireIfDue(d, ref);
  if (!emergency || emergency.status === "armed") return;
  let pending = false;
  let crash: PromiseRejectedResult | undefined;
  if (emergency.status === "alerting" || emergency.status === "resolved") {
    const dispatch = (await privateRef(ref).get()).data() as EmergencyPrivateDocument | undefined;
    if (!dispatch) return;
    const attempts = new Map((await ref.collection("attempts").get()).docs
      .map((doc) => [doc.id, doc.data() as StoredAttempt]));
    const run: Run = { d, task, ref, emergency, dispatch, attempts };
    const work = emergency.status === "alerting"
      ? [...alertContacts(run), callNext(run), ackOwner(run)]
      : allClear(run);
    // Settle every contact's work before surfacing a crash, so one failure
    // never leaves the others half done.
    const results = await Promise.allSettled(work);
    crash = results.find((result) => result.status === "rejected");
    pending = !!crash || results.some((result) => result.status === "fulfilled" && result.value);
  }
  await settle(d, task, ref, pending);
  if (crash) throw crash.reason;
}

/** armed → alerting once the deadline has passed. Exactly one run wins. */
async function fireIfDue(d: DispatchDeps, ref: DocumentReference): Promise<StoredEmergency | undefined> {
  return d.db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) return undefined;
    const emergency = snap.data() as StoredEmergency;
    const now = d.now();
    // A little slack so a task delivered a hair early, or a skewed clock, still fires.
    if (emergency.status !== "armed" || emergency.deadline.toMillis() > now + 5 * SECOND) return emergency;
    const status = transition("armed", "alert") as EmergencyStatus;
    const patch = { status, alertingAt: ts(now), updatedAt: ts(now), nextCheckAt: now + TICK };
    tx.update(ref, patch);
    logger.info("emergency alerting", { id: emergency.id, via: "deadline" });
    return { ...emergency, ...patch };
  });
}

function webhookUrl(run: Run, fn: string, attemptId: string, token: string): string {
  const query = new URLSearchParams({ u: run.task.uid, e: run.task.id, a: attemptId, t: token });
  return `${run.d.baseUrl}/${fn}?${query}`;
}

function alertContacts(run: Run): Promise<boolean>[] {
  const { emergency, dispatch } = run;
  return dispatch.contacts.flatMap((contact, contactIndex) => {
    const sms = ensureSent(run, `sms-${contactIndex}`, { contactIndex, channel: "sms", purpose: "alert" },
      contact.phone, "alerting",
      (token) => run.d.telephony.sms(contact.phone, alertText(emergency.person.name, emergency.trigger, emergency.location),
        webhookUrl(run, "twilioMessageStatus", `sms-${contactIndex}`, token)),
      undefined,
      (tx) => tx.set(smsRouteRef(run.d.db, contact.phone), {
        uid: run.task.uid, emergencyId: run.task.id, contactIndex, expiresAt: ts(run.d.now() + DAY),
      }));
    if (!contact.uid) return [sms];
    const push = ensurePushed(run, `push-${contactIndex}`, { contactIndex, channel: "push", purpose: "alert" },
      contact.uid, { data: data(run, "emergencyAlert"), ...alertPush(emergency.person.name) });
    return [sms, push];
  });
}

/** Calls go one contact at a time, and stop once anyone has responded. */
async function callNext(run: Run): Promise<boolean> {
  const { contacts } = run.dispatch;
  for (let i = 0; i < contacts.length; i++) {
    const id = `call-${i}`;
    const attempt = run.attempts.get(id);
    if (attempt && !unconfirmed(attempt) && settled("call", attempt.status)) {
      if (attempt.status === "reached") return false;
      continue;
    }
    if (!attempt && run.emergency.firstResponseAt) return false;
    const phone = contacts[i]!.phone;
    const previous = i === 0 ? undefined : attemptRef(run.ref, `call-${i - 1}`);
    const guard: Guard = async (tx, emergency) => {
      if (emergency.firstResponseAt) return false;
      if (!previous) return true;
      const before = (await tx.get(previous)).data() as StoredAttempt | undefined;
      return !!before && !unconfirmed(before) && settled("call", before.status);
    };
    const pending = await ensureSent(run, id, { contactIndex: i, channel: "call", purpose: "alert" }, phone,
      "alerting", (token) => run.d.telephony.call(phone, {
        voice: webhookUrl(run, "twilioVoice", id, token),
        status: webhookUrl(run, "twilioCallStatus", id, token),
      }), guard);
    // A call refused outright moves straight on to the next contact.
    const latest = (await attemptRef(run.ref, id).get()).data() as StoredAttempt | undefined;
    if (pending || !latest || unconfirmed(latest) || latest.status !== "failed") return pending;
    run.attempts.set(id, latest);
  }
  return false;
}

/** One push to the owner when the first contact responds. */
function ackOwner(run: Run): Promise<boolean> {
  const index = run.emergency.respondingContactIndex;
  if (!run.emergency.firstResponseAt || index === undefined) return Promise.resolve(false);
  const name = run.dispatch.contacts[index]?.name ?? "A contact";
  return ensurePushed(run, "ack", { contactIndex: index, channel: "push", purpose: "firstResponse" },
    run.task.uid, { data: data(run, "emergencyResponse"), ...responsePush(name) });
}

/** One all-clear text to every contact any alert may have reached. */
function allClear(run: Run): Promise<boolean>[] {
  return run.dispatch.contacts.flatMap((contact, contactIndex) => {
    const alerted = ["sms", "call", "push"].some((channel) => {
      const attempt = run.attempts.get(`${channel}-${contactIndex}`);
      return attempt !== undefined && attempt.status !== "failed";
    });
    if (!alerted) return [];
    const id = `clear-${contactIndex}`;
    return [ensureSent(run, id, { contactIndex, channel: "sms", purpose: "allClear" }, contact.phone, "resolved",
      (token) => run.d.telephony.sms(contact.phone, allClearText(run.emergency.person.name),
        webhookUrl(run, "twilioMessageStatus", id, token)))];
  });
}

function data(run: Run, kind: EmergencyPushData["kind"]): EmergencyPushData {
  return { kind, ownerUid: run.task.uid, emergencyId: run.task.id };
}

/**
 * Claims the attempt for a fresh send. Returns the new webhook token,
 * "busy" if another run holds it, or "skip" if it is no longer wanted.
 */
async function claim(
  run: Run, attemptId: string, meta: Meta, required: EmergencyStatus, previousClaim: number | undefined,
  guard?: Guard, also?: (tx: Transaction) => void,
): Promise<string | "busy" | "skip"> {
  const ref = attemptRef(run.ref, attemptId);
  return run.d.db.runTransaction(async (tx) => {
    const [emergencySnap, attemptSnap] = await tx.getAll(run.ref, ref);
    const emergency = emergencySnap!.data() as StoredEmergency | undefined;
    if (emergency?.status !== required || (guard && !(await guard(tx, emergency)))) return "skip";
    const now = run.d.now();
    const token = newToken();
    const lease = { tokenHash: sha256(token), claimedAt: now, updatedAt: ts(now) };
    const current = attemptSnap!.data() as StoredAttempt | undefined;
    if (current) {
      if (!unconfirmed(current) || current.claimedAt !== previousClaim) return "busy";
      tx.update(ref, { ...lease, sends: current.sends + 1 });
    } else {
      if (previousClaim !== undefined) return "busy";
      tx.create(ref, { ...meta, ...lease, status: "queued", sends: 1, submitted: false });
    }
    also?.(tx);
    return token;
  });
}

/** Applies provider evidence to an attempt; status only moves up. */
async function record(run: Run, attemptId: string, patch: {
  status?: AttemptStatus; providerSid?: string; failureReason?: string; submitted?: boolean; claimedAt?: number;
}): Promise<StoredAttempt | undefined> {
  const ref = attemptRef(run.ref, attemptId);
  return run.d.db.runTransaction(async (tx) => {
    const current = (await tx.get(ref)).data() as StoredAttempt | undefined;
    if (!current) return undefined;
    const next = applyEvidence(current, patch, run.d.now());
    tx.update(ref, next);
    return { ...current, ...next } as StoredAttempt;
  });
}

/** The update that applies `patch` to `current`; shared with the webhooks. */
export function applyEvidence(current: StoredAttempt, patch: {
  status?: AttemptStatus; providerSid?: string; failureReason?: string; submitted?: boolean; claimedAt?: number;
}, now: number): Record<string, unknown> {
  const status = patch.status ? raise(current.status, patch.status) : current.status;
  const next: Record<string, unknown> = { updatedAt: ts(now), status };
  if (patch.submitted !== undefined) next.submitted = patch.submitted;
  if (patch.claimedAt !== undefined) next.claimedAt = patch.claimedAt;
  if (patch.providerSid && !current.providerSid) next.providerSid = patch.providerSid;
  if (status === "failed" && current.status !== "failed") {
    next.failureReason = patch.failureReason ?? failureReason(current.channel);
  } else if (status !== "failed" && current.failureReason) {
    next.failureReason = FieldValue.delete();
  }
  return next;
}

async function withRetry(run: Run, send: () => Promise<SendResult>): Promise<SendResult> {
  let result = await send();
  for (const delay of RETRY_DELAYS) {
    if (result.ok || result.kind !== "retryable") break;
    await run.d.sleep(delay);
    result = await send();
  }
  return result;
}

async function giveUp(run: Run, attemptId: string): Promise<false> {
  await record(run, attemptId, { status: "failed", failureReason: UNCONFIRMED, submitted: true });
  return false;
}

/**
 * Makes sure one Twilio call or text has gone out. Returns true while the
 * attempt still needs a later run.
 */
async function ensureSent(
  run: Run, attemptId: string, meta: Meta, to: string, required: EmergencyStatus,
  send: (token: string) => Promise<SendResult>, guard?: Guard, also?: (tx: Transaction) => void,
): Promise<boolean> {
  const now = run.d.now();
  const channel = meta.channel as "call" | "sms";
  const existing = run.attempts.get(attemptId);
  if (existing && !unconfirmed(existing)) {
    if (channel === "call" && existing.status === "calling" && existing.providerSid &&
        now - existing.claimedAt > CALL_STALE) {
      try {
        const found = await run.d.telephony.lookup(channel, { to, since: existing.claimedAt, sid: existing.providerSid });
        if (found) await record(run, attemptId, { status: found.status });
      } catch {
        // Ask again on the next tick.
      }
      return true;
    }
    return !settled(channel, existing.status);
  }
  if (existing) {
    if (now - existing.claimedAt < GRACE) return true;
    let found;
    try {
      found = await run.d.telephony.lookup(channel, { to, since: existing.claimedAt - 5 * SECOND });
    } catch {
      return true;
    }
    if (found) {
      const adopted = await record(run, attemptId, { status: found.status, providerSid: found.sid, submitted: true });
      return !adopted || !settled(channel, adopted.status);
    }
    if (existing.sends >= MAX_SENDS) return giveUp(run, attemptId);
  }
  const token = await claim(run, attemptId, meta, required, existing?.claimedAt, guard, also);
  if (token === "busy") return true;
  if (token === "skip") return false;
  const result = await withRetry(run, () => send(token));
  if (result.ok) {
    const updated = await record(run, attemptId, { status: result.status, providerSid: result.sid, submitted: true });
    return !updated || !settled(channel, updated.status);
  }
  if (result.kind === "rejected") {
    await record(run, attemptId, { status: "failed", failureReason: failureReason(channel, result.code), submitted: true });
    return false;
  }
  logger.warn("send unconfirmed", { id: run.task.id, attemptId, kind: result.kind, code: result.code });
  // Certainly-not-sent can go again on the next run; maybe-sent waits out GRACE.
  if (result.kind === "retryable") await record(run, attemptId, { claimedAt: 0 });
  return true;
}

/** Makes sure one push went to every device of `recipientUid`. */
async function ensurePushed(
  run: Run, attemptId: string, meta: Meta, recipientUid: string, message: PushMessage,
): Promise<boolean> {
  const existing = run.attempts.get(attemptId);
  if (existing && !unconfirmed(existing)) return false;
  if (existing && run.d.now() - existing.claimedAt < GRACE) return true;
  if (existing && existing.sends >= MAX_SENDS) return giveUp(run, attemptId);
  const token = await claim(run, attemptId, meta, "alerting", existing?.claimedAt);
  if (token === "busy") return true;
  if (token === "skip") return false;
  const devices = (await run.d.db.collection(`users/${recipientUid}/devices`).get()).docs;
  if (!devices.length) {
    await record(run, attemptId, {
      status: "failed", failureReason: "They have no device signed in to RescueMate.", submitted: true,
    });
    return false;
  }
  let outcome;
  try {
    outcome = await run.d.push.send(devices.map((doc) => doc.get("token") as string), message);
  } catch (error) {
    logger.warn("push unconfirmed", { id: run.task.id, attemptId });
    await record(run, attemptId, { claimedAt: 0 });
    return true;
  }
  const dead = new Set(outcome.invalid);
  await Promise.all(devices.filter((doc) => dead.has(doc.get("token"))).map((doc) => doc.ref.delete()));
  await record(run, attemptId, outcome.sent > 0
    ? { submitted: true }
    : { status: "failed", failureReason: "Their devices could not be reached.", submitted: true });
  return false;
}

/**
 * Ends the run: fails the emergency if every alert failed, expires sends
 * that never confirmed, and books the next tick while work is pending.
 */
async function settle(d: DispatchDeps, task: Task, ref: DocumentReference, pending: boolean): Promise<void> {
  const next = await d.db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) return undefined;
    const emergency = snap.data() as StoredEmergency;
    const now = d.now();
    const attempts = (await tx.get(ref.collection("attempts"))).docs;
    let waiting = pending && (emergency.status === "alerting" || emergency.status === "resolved");
    const since = (emergency.status === "alerting" ? emergency.alertingAt : emergency.resolvedAt)?.toMillis() ?? now;
    const statuses = new Map(attempts.map((doc) => [doc.id, (doc.data() as StoredAttempt)]));
    if (waiting && now - since > DISPATCH_WINDOW) {
      waiting = false;
      for (const doc of attempts) {
        if (!unconfirmed(doc.data() as StoredAttempt)) continue;
        const patch = { status: "failed" as const, failureReason: UNCONFIRMED, submitted: true, updatedAt: ts(now) };
        tx.update(doc.ref, patch);
        statuses.set(doc.id, { ...(doc.data() as StoredAttempt), ...patch });
      }
    }
    const alerts = [...statuses.values()].filter((attempt) => attempt.purpose === "alert");
    if (emergency.status === "alerting" && !waiting && alerts.length &&
        alerts.every((attempt) => attempt.status === "failed")) {
      tx.update(ref, {
        status: transition("alerting", "fail"), failureReason: ALL_FAILED, updatedAt: ts(now),
        expiresAt: ts(now + RETENTION), nextCheckAt: FieldValue.delete(),
      });
      logger.warn("emergency failed", { id: task.id });
      return undefined;
    }
    const at = waiting ? now + TICK : undefined;
    if (at !== undefined || emergency.nextCheckAt !== undefined) {
      tx.update(ref, { nextCheckAt: at ?? FieldValue.delete() });
    }
    return at;
  });
  if (next !== undefined) await d.schedule(task, `tick-${Math.floor(next / TICK)}`, next);
}
