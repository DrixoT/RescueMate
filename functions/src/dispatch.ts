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
import { isDialable } from "./validation";

// The dispatcher. Every run reads the emergency and its attempts and does
// whatever is still owed: it is safe to run any number of times, from the
// deadline task, a webhook, a watchdog tick or the sweeper.
//
// Each send is claimed in a transaction before the provider is called, so
// two runs never both send. If a run dies or the provider times out after
// the claim, the attempt stays unconfirmed. Only evidence tied to this
// exact attempt confirms it: the provider's answer, or a callback carrying
// one of the attempt's webhook tokens. Twilio cannot be searched for "this
// attempt" (a search by number also finds other people's alerts to the same
// contact), so after GRACE a later run sends again: a duplicate text is far
// less harmful than a missing one.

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
   * The current status of the call or message with this SID, or null if
   * there is none. Throws when it cannot tell. Lookups are by SID only.
   */
  lookup(channel: "call" | "sms", sid: string): Promise<{ sid: string; status: AttemptStatus } | null>;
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

/**
 * How long a send whose worker returned an ambiguous answer (a timeout) waits
 * for a callback before it is sent again. It is not a bound on a live worker:
 * Twilio's own requests are bounded (15 s each, `autoRetry: false`, at most 3
 * with 2.5 s of backoff = 47.5 s), but the Firestore transactions between
 * them are not (a commit's acknowledgement can take up to its 60 s RPC
 * timeout), so no claim, text, call or push, is ever taken over while its
 * worker may still run: only once it recorded that it finished
 * (`workerDone`, or a certain refusal) or LEASE has passed.
 */
export const GRACE = 90 * SECOND;
/** How long Cloud Tasks lets one dispatch run (timeoutSeconds in index.ts). */
export const TASK_TIMEOUT = 5 * MINUTE;
/**
 * Longer than the claiming task can live. The all-clear waits this long for
 * an alert claim whose worker has not said it finished, and a push claim is
 * not taken over before it, so a slow worker (FCM's own retries honour
 * Retry-After for up to a minute each) can never send after the all-clear.
 */
export const LEASE = TASK_TIMEOUT + MINUTE;
export const TICK = MINUTE;
/** A send still unsettled after this (its callbacks lost) is looked up at the provider by SID. */
const STALE = { call: 6 * MINUTE, sms: 2 * MINUTE };
const MAX_SENDS = 3;
/** After this, unconfirmed sends are reported failed and ticking stops. */
export const DISPATCH_WINDOW = 30 * MINUTE;
const RETRY_DELAYS = [500, 2000];

const UNCONFIRMED = "We could not confirm this went through.";
const NOT_SENT = "Not sent, because you marked yourself safe first.";
const NOT_CALLED = "Not called again, because someone already responded.";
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
  if (!emergency) return;
  if (emergency.status === "armed") {
    // Delivered before the deadline: book the deadline itself rather than leave the alert to the sweeper.
    await d.schedule(task, `early-${d.now()}`, emergency.deadline.toMillis());
    return;
  }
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
  await settle(d, task, ref, pending, emergency.status);
  if (crash) throw crash.reason;
}

/** armed → alerting once the deadline has passed. Exactly one run wins. */
async function fireIfDue(d: DispatchDeps, ref: DocumentReference): Promise<StoredEmergency | undefined> {
  return d.db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) return undefined;
    const emergency = snap.data() as StoredEmergency;
    const now = d.now();
    // Never before the deadline: until then the person may still cancel.
    if (emergency.status !== "armed" || emergency.deadline.toMillis() > now) return emergency;
    const status = transition("armed", "alert") as EmergencyStatus;
    const patch = {
      status, alertingAt: ts(now), updatedAt: ts(now), nextCheckAt: now + TICK, expiresAt: ts(now + RETENTION),
    };
    tx.update(ref, patch);
    logger.info("emergency alerting", { id: emergency.id, via: "deadline" });
    return { ...emergency, ...patch };
  });
}

function webhookUrl(run: Run, fn: string, attemptId: string, token: string): string {
  const query = new URLSearchParams({ u: run.task.uid, e: run.task.id, a: attemptId, t: token });
  return `${run.d.baseUrl}/${fn}?${query}`;
}

const NOT_DIALABLE = failureReason("sms", 21211);

/** Records that this contact's number cannot be called or texted; nothing is sent to it. */
async function undialable(run: Run, attemptId: string, meta: Meta): Promise<false> {
  if (run.attempts.has(attemptId)) return false;
  const attempt = {
    ...meta, status: "failed", failureReason: NOT_DIALABLE, updatedAt: ts(run.d.now()),
    tokenHash: "", claimedAt: 0, sends: 0, submitted: true, uncertain: false,
  };
  await attemptRef(run.ref, attemptId).create(attempt).catch((error: { code?: unknown }) => {
    if (error.code !== 6) throw error; // ALREADY_EXISTS: another run recorded it
  });
  run.attempts.set(attemptId, attempt as StoredAttempt);
  return false;
}

function alertContacts(run: Run): Promise<boolean>[] {
  const { emergency, dispatch } = run;
  return dispatch.contacts.flatMap((contact, contactIndex) => {
    const sms = !isDialable(contact.phone)
      ? undialable(run, `sms-${contactIndex}`, { contactIndex, channel: "sms", purpose: "alert" })
      : ensureSent(run, `sms-${contactIndex}`, { contactIndex, channel: "sms", purpose: "alert" },
      "alerting",
      (token) => run.d.telephony.sms(contact.phone, alertText(emergency.person.name, emergency.trigger, emergency.location),
        webhookUrl(run, "twilioMessageStatus", `sms-${contactIndex}`, token)),
      undefined,
      // Only once Twilio accepted it: a text that never went cannot be what they are answering.
      (tx) => tx.set(smsRouteRef(run.d.db, contact.phone, run.task.uid, run.task.id), {
        phoneHash: sha256(contact.phone), uid: run.task.uid, emergencyId: run.task.id, contactIndex,
        expiresAt: ts(run.d.now() + DAY),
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
    // Someone responded, so this call is never placed again: once nothing of it can still send, it is
    // finished (with any held evidence that it reached them) rather than left waiting with no next check.
    if (attempt && unconfirmed(attempt) && run.emergency.firstResponseAt) {
      if (inFlight(attempt, run.d.now())) return true;
      run.attempts.set(id, await abandon(run, id, attempt, NOT_CALLED));
      return false;
    }
    const phone = contacts[i]!.phone;
    if (!isDialable(phone)) {
      await undialable(run, id, { contactIndex: i, channel: "call", purpose: "alert" });
      continue;
    }
    const previous = i === 0 ? undefined : attemptRef(run.ref, `call-${i - 1}`);
    const guard: Guard = async (tx, emergency) => {
      if (emergency.firstResponseAt) return false;
      if (!previous) return true;
      const before = (await tx.get(previous)).data() as StoredAttempt | undefined;
      return !!before && !unconfirmed(before) && settled("call", before.status);
    };
    const pending = await ensureSent(run, id, { contactIndex: i, channel: "call", purpose: "alert" },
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

/**
 * One all-clear text to every contact any alert may have reached, sent only
 * once no alert to them is still in flight, so it can never arrive first.
 */
function allClear(run: Run): Promise<boolean>[] {
  const now = run.d.now();
  return run.dispatch.contacts.map(async (contact, contactIndex) => {
    const ids = ["sms", "call", "push"].map((channel) => `${channel}-${contactIndex}`);
    if (ids.some((id) => inFlight(run.attempts.get(id), now))) return true;
    // No alert can start any more: a claim nobody answered for is finished now, so nothing waits on it.
    const alerts = await Promise.all(ids.flatMap((id) => {
      const attempt = run.attempts.get(id);
      return !attempt ? [] : [unconfirmed(attempt) ? abandon(run, id, attempt) : attempt];
    }));
    const alerted = alerts.some((attempt) => (attempt.submitted && attempt.status !== "failed") || mayHaveSent(attempt));
    if (!alerted) return false;
    // Alerted in the app but the number cannot be texted: a terminal receipt, so the phone stops waiting
    // for it and can name who could not be told.
    if (!isDialable(contact.phone)) {
      return undialable(run, `clear-${contactIndex}`, { contactIndex, channel: "sms", purpose: "allClear" });
    }
    const id = `clear-${contactIndex}`;
    return ensureSent(run, id, { contactIndex, channel: "sms", purpose: "allClear" }, "resolved",
      (token) => run.d.telephony.sms(contact.phone, allClearText(run.emergency.person.name),
        webhookUrl(run, "twilioMessageStatus", id, token)));
  });
}

/**
 * The update that finishes a claim that sent nothing more; `prior` is whether
 * an earlier send of it may have gone. Held evidence that an earlier send
 * reached them (`earlierEvidence`) is what it ends with instead.
 */
function notSent(prior: boolean, now: number, current?: StoredAttempt, reason = NOT_SENT) {
  const status = reconciled("failed", current?.earlierEvidence);
  return {
    status, submitted: true, uncertain: prior, claimedAt: 0, updatedAt: ts(now),
    ...(status === "failed" ? { failureReason: prior ? UNCONFIRMED : reason } : { failureReason: FieldValue.delete() }),
  };
}

/** Finishes an unanswered alert claim whose worker can no longer send, unless something answered it meanwhile. */
async function abandon(run: Run, attemptId: string, seen: StoredAttempt, reason = NOT_SENT): Promise<StoredAttempt> {
  const ref = attemptRef(run.ref, attemptId);
  return run.d.db.runTransaction(async (tx) => {
    const current = (await tx.get(ref)).data() as StoredAttempt | undefined;
    if (!current || !unconfirmed(current) || current.claimedAt !== seen.claimedAt) return current ?? seen;
    const patch = notSent(mayHaveSent(current), run.d.now(), current, reason);
    tx.update(ref, patch);
    return { ...current, ...patch } as unknown as StoredAttempt; // a deleted failureReason reads as absent
  });
}

function data(run: Run, kind: EmergencyPushData["kind"]): EmergencyPushData {
  return { kind, ownerUid: run.task.uid, emergencyId: run.task.id };
}

/** Positive evidence an earlier claim's callback left while a newer claim was in flight (`earlierEvidence`). */
const REACHED_THEM = new Set<AttemptStatus>(["texted", "delivered", "reached"]);

/**
 * The status an attempt ends with once its current claim is done with (its
 * worker answered, or the claim is abandoned or expired): an earlier send's
 * held evidence that it reached the contact is kept and wins over this
 * claim's failure, and a later, lower status never erases it.
 */
export function reconciled(status: AttemptStatus, earlier?: { status: AttemptStatus }): AttemptStatus {
  const held = earlier?.status;
  if (!held || !REACHED_THEM.has(held)) return status;
  return status === "failed" || status === "queued" ? held : raise(status, held);
}

/** Whether a send claimed for this attempt may have reached the provider without our knowing. */
function mayHaveSent(attempt: StoredAttempt): boolean {
  return attempt.uncertain ?? !attempt.submitted;
}

/** A claimed send whose worker may still be talking to the provider. Shared with the webhooks. */
export function inFlight(attempt: StoredAttempt | undefined, now: number): boolean {
  return !!attempt && unconfirmed(attempt) && attempt.claimedAt > 0 && !attempt.workerDone &&
    now - attempt.claimedAt < LEASE;
}

interface Claim {
  token: string;
  /** `uncertain` before this claim, restored once a request is known not to have gone (or to have gone). */
  prior: boolean;
}

/**
 * Claims the attempt for a fresh send, which goes out at once: the claim
 * marks it uncertain. Returns "busy" if another run holds it, or "skip" if it
 * is no longer wanted.
 */
async function claim(
  run: Run, attemptId: string, meta: Meta, required: EmergencyStatus, previousClaim: number | undefined,
  guard?: Guard,
): Promise<Claim | "busy" | "skip"> {
  const ref = attemptRef(run.ref, attemptId);
  return run.d.db.runTransaction(async (tx) => {
    const [emergencySnap, attemptSnap] = await tx.getAll(run.ref, ref);
    const emergency = emergencySnap!.data() as StoredEmergency | undefined;
    if (emergency?.status !== required || (guard && !(await guard(tx, emergency)))) return "skip";
    const now = run.d.now();
    const token = newToken();
    const lease = { tokenHash: sha256(token), claimedAt: now, updatedAt: ts(now), uncertain: true, workerDone: false };
    const current = attemptSnap!.data() as StoredAttempt | undefined;
    if (current) {
      if (!unconfirmed(current) || current.claimedAt !== previousClaim) return "busy";
      // The earlier send may still be ringing or report back: its callbacks stay valid.
      tx.update(ref, { ...lease, sends: current.sends + 1, priorTokenHashes: FieldValue.arrayUnion(current.tokenHash) });
    } else {
      if (previousClaim !== undefined) return "busy";
      tx.create(ref, { ...meta, ...lease, status: "queued", sends: 1, submitted: false });
    }
    return { token, prior: current ? mayHaveSent(current) : false };
  });
}

/**
 * Right before a request goes out (a retry, or a push): marks the attempt
 * uncertain if it is still this claim's and still wanted. Otherwise nothing
 * more is sent, and a claim the emergency has moved past is recorded as not
 * sent so nothing waits on it.
 */
async function resume(run: Run, attemptId: string, required: EmergencyStatus, claimed: Claim): Promise<boolean> {
  const ref = attemptRef(run.ref, attemptId);
  return run.d.db.runTransaction(async (tx) => {
    const [emergencySnap, attemptSnap] = await tx.getAll(run.ref, ref);
    const attempt = attemptSnap!.data() as StoredAttempt | undefined;
    if (!attempt || attempt.tokenHash !== sha256(claimed.token) || !unconfirmed(attempt)) return false;
    const wanted = (emergencySnap!.data() as StoredEmergency | undefined)?.status === required;
    tx.update(ref, wanted ? { uncertain: true } : notSent(claimed.prior, run.d.now(), attempt));
    return wanted;
  });
}

/**
 * Applies what a worker learned to an attempt; status only moves up. `holder`
 * is the worker's claim, or the attempt as it saw it when it holds none.
 * Once the attempt is no longer that (a later run claimed it), nothing is
 * written: a newer claim's worker may still be sending, and only its own
 * answer may end its claim. Only `also`, evidence that holds whatever the
 * claim (a text Twilio accepted), still applies.
 */
async function record(run: Run, attemptId: string, holder: Claim | StoredAttempt, patch: Evidence,
  also?: (tx: Transaction) => void): Promise<StoredAttempt | undefined> {
  const ref = attemptRef(run.ref, attemptId);
  return run.d.db.runTransaction(async (tx) => {
    const current = (await tx.get(ref)).data() as StoredAttempt | undefined;
    if (!current) return undefined;
    const own = "token" in holder ? current.tokenHash === sha256(holder.token) : current.claimedAt === holder.claimedAt;
    if (!own) {
      also?.(tx);
      return current;
    }
    const next = applyEvidence(current, patch, run.d.now());
    tx.update(ref, next);
    also?.(tx);
    return { ...current, ...next } as StoredAttempt;
  });
}

interface Evidence {
  status?: AttemptStatus; providerSid?: string; failureReason?: string; submitted?: boolean; claimedAt?: number;
  uncertain?: boolean;
  /** This claim certainly sent nothing, so it does not count toward MAX_SENDS. */
  unsent?: boolean;
  /** This claim's worker has returned: nothing of it can still send. */
  workerDone?: boolean;
}

/** The update that applies `patch` to `current`; shared with the webhooks. */
export function applyEvidence(current: StoredAttempt, patch: Evidence, now: number): Record<string, unknown> {
  const raised = patch.status ? raise(current.status, patch.status) : current.status;
  // The worker of the claim that held it back is done with this attempt: earlier evidence now counts.
  const done = patch.status !== undefined || patch.workerDone || patch.claimedAt === 0;
  const status = done ? reconciled(raised, current.earlierEvidence) : raised;
  const next: Record<string, unknown> = { updatedAt: ts(now), status };
  if (patch.submitted !== undefined) next.submitted = patch.submitted;
  if (patch.claimedAt !== undefined) next.claimedAt = patch.claimedAt;
  if (patch.uncertain !== undefined) next.uncertain = patch.uncertain;
  if (patch.workerDone) next.workerDone = true;
  if (patch.unsent) next.sends = Math.max(0, current.sends - 1);
  if (patch.providerSid && !current.providerSid) next.providerSid = patch.providerSid;
  if (status === "failed" && current.status !== "failed") {
    next.failureReason = patch.failureReason ?? failureReason(current.channel);
  } else if (status !== "failed" && current.failureReason) {
    next.failureReason = FieldValue.delete();
  }
  return next;
}

/**
 * Sends, retrying certain refusals with backoff. Each retry first checks the
 * emergency still wants it, so a send never starts after the state it was
 * for has ended (an alert after the all-clear). Undefined when it stopped.
 */
async function withRetry(run: Run, attemptId: string, required: EmergencyStatus, claimed: Claim,
  send: (token: string) => Promise<SendResult>): Promise<SendResult | undefined> {
  let result = await send(claimed.token);
  for (const delay of RETRY_DELAYS) {
    if (result.ok || result.kind !== "retryable") break;
    // Certainly not accepted: that request sent nothing.
    await record(run, attemptId, claimed, { uncertain: claimed.prior });
    await run.d.sleep(delay);
    if (!(await resume(run, attemptId, required, claimed))) return undefined;
    result = await send(claimed.token);
  }
  return result;
}

async function giveUp(run: Run, attemptId: string, seen: StoredAttempt): Promise<false> {
  await record(run, attemptId, seen, { status: "failed", failureReason: UNCONFIRMED, submitted: true });
  return false;
}

/**
 * Makes sure one Twilio call or text has gone out. Returns true while the
 * attempt still needs a later run.
 */
async function ensureSent(
  run: Run, attemptId: string, meta: Meta, required: EmergencyStatus,
  send: (token: string) => Promise<SendResult>, guard?: Guard, accepted?: (tx: Transaction) => void,
): Promise<boolean> {
  const now = run.d.now();
  const channel = meta.channel as "call" | "sms";
  const existing = run.attempts.get(attemptId);
  if (existing && !unconfirmed(existing)) {
    if (!settled(channel, existing.status) && existing.providerSid && now - existing.claimedAt > STALE[channel]) {
      try {
        const found = await run.d.telephony.lookup(channel, existing.providerSid);
        if (found) await record(run, attemptId, existing, { status: found.status });
      } catch {
        // Ask again on the next tick.
      }
      return true;
    }
    return !settled(channel, existing.status);
  }
  if (existing) {
    // Never taken over while its worker may still run (see GRACE).
    if (inFlight(existing, now)) return true;
    // Its worker returned without an answer: a callback with this attempt's token may still confirm it.
    if (existing.claimedAt > 0 && now - existing.claimedAt < GRACE) return true;
    if (existing.sends >= MAX_SENDS) return giveUp(run, attemptId, existing);
  }
  const claimed = await claim(run, attemptId, meta, required, existing?.claimedAt, guard);
  if (claimed === "busy") return true;
  if (claimed === "skip") return false;
  const result = await withRetry(run, attemptId, required, claimed, send);
  if (!result) return false;
  const uncertain = claimed.prior;
  if (result.ok) {
    const updated = await record(run, attemptId, claimed,
      { status: result.status, providerSid: result.sid, submitted: true, uncertain }, accepted);
    return !updated || !settled(channel, updated.status);
  }
  if (result.kind === "rejected") {
    await record(run, attemptId, claimed,
      { status: "failed", failureReason: failureReason(channel, result.code), submitted: true, uncertain });
    return false;
  }
  logger.warn("send unconfirmed", { id: run.task.id, attemptId, kind: result.kind, code: result.code });
  // Certainly-not-sent goes again on the next run, as often as the window allows: it cannot duplicate.
  // Maybe-sent waits out GRACE and counts toward MAX_SENDS; the all-clear need not wait for it, as this
  // worker has returned.
  await record(run, attemptId, claimed, result.kind === "retryable"
    ? { claimedAt: 0, uncertain: claimed.prior, unsent: true }
    : { workerDone: true });
  return true;
}

/** Makes sure one push went to every device of `recipientUid`. */
async function ensurePushed(
  run: Run, attemptId: string, meta: Meta, recipientUid: string, message: PushMessage,
): Promise<boolean> {
  const existing = run.attempts.get(attemptId);
  if (existing && !unconfirmed(existing)) return false;
  // No bound on how long a push worker talks to FCM: its claim is exclusive for as long as it can live.
  if (existing && run.d.now() - existing.claimedAt < LEASE) return true;
  if (existing && existing.sends >= MAX_SENDS) return giveUp(run, attemptId, existing);
  const claimed = await claim(run, attemptId, meta, "alerting", existing?.claimedAt);
  if (claimed === "busy") return true;
  if (claimed === "skip") return false;
  const uncertain = claimed.prior;
  const devices = (await run.d.db.collection(`users/${recipientUid}/devices`).get()).docs;
  if (!devices.length) {
    await record(run, attemptId, claimed, {
      status: "failed", failureReason: "They have no device signed in to RescueMate.", submitted: true, uncertain,
    });
    return false;
  }
  // A resolve may have landed since the claim: nothing may be pushed after it.
  if (!(await resume(run, attemptId, "alerting", claimed))) return false;
  let outcome;
  try {
    outcome = await run.d.push.send(devices.map((doc) => doc.get("token") as string), message);
  } catch (error) {
    // FCM may have taken it: this claim stays maybe-sent and counts toward MAX_SENDS.
    logger.warn("push unconfirmed", { id: run.task.id, attemptId });
    await record(run, attemptId, claimed, { claimedAt: 0 });
    return true;
  }
  const dead = new Set(outcome.invalid);
  await Promise.all(devices.filter((doc) => dead.has(doc.get("token"))).map((doc) => doc.ref.delete()));
  await record(run, attemptId, claimed, outcome.sent > 0
    ? { submitted: true, uncertain }
    : { status: "failed", failureReason: "Their devices could not be reached.", submitted: true, uncertain });
  return false;
}

/**
 * Ends the run: fails the emergency if every alert failed, expires sends
 * that never settled (unconfirmed, or accepted with no outcome since), and
 * books the next tick while work is pending.
 */
async function settle(d: DispatchDeps, task: Task, ref: DocumentReference, pending: boolean,
  phase: EmergencyStatus): Promise<void> {
  const next = await d.db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) return undefined;
    const emergency = snap.data() as StoredEmergency;
    // The emergency moved on (Mark Safe) while this run worked on the phase it read: what it found says
    // nothing about the new phase, whose own marker (nextCheckAt) and work are left alone.
    if (emergency.status !== phase) return undefined;
    const now = d.now();
    const attempts = (await tx.get(ref.collection("attempts"))).docs;
    let waiting = pending && (emergency.status === "alerting" || emergency.status === "resolved");
    const since = (emergency.status === "alerting" ? emergency.alertingAt : emergency.resolvedAt)?.toMillis() ?? now;
    const statuses = new Map(attempts.map((doc) => [doc.id, (doc.data() as StoredAttempt)]));
    if (waiting && now - since > DISPATCH_WINDOW) {
      waiting = false;
      for (const doc of attempts) {
        const attempt = doc.data() as StoredAttempt;
        if (!unconfirmed(attempt) && settled(attempt.channel, attempt.status)) continue;
        // Accepted, or maybe sent: either may have reached them, which the all-clear needs to know.
        const status = reconciled("failed", attempt.earlierEvidence);
        const patch = {
          status, submitted: true, updatedAt: ts(now), uncertain: attempt.submitted || mayHaveSent(attempt),
          failureReason: status === "failed" ? UNCONFIRMED : FieldValue.delete(),
        };
        tx.update(doc.ref, patch);
        statuses.set(doc.id, { ...(doc.data() as StoredAttempt), ...patch } as unknown as StoredAttempt);
      }
    }
    const alerts = [...statuses.values()].filter((attempt) => attempt.purpose === "alert");
    // A contact who responded was reached, whatever their attempts say.
    if (emergency.status === "alerting" && !waiting && alerts.length && !emergency.firstResponseAt &&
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
