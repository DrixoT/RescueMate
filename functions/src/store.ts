import { createHash, randomBytes } from "node:crypto";
import { DocumentReference, Firestore, Timestamp } from "firebase-admin/firestore";
import type { AttemptStatus, EmergencyAttempt, EmergencyDocument } from "./contract";

/** Server-only fields ride along on the client-visible documents. */
export interface StoredEmergency extends EmergencyDocument<Timestamp> {
  /** Unix ms when the dispatcher next wants to run; absent when idle. The sweeper's outbox. */
  nextCheckAt?: number;
}

export interface StoredAttempt extends EmergencyAttempt<Timestamp> {
  /** SHA-256 of the webhook token in this attempt's callback URLs. */
  tokenHash: string;
  /** Hashes of earlier claims' tokens: their sends may still call back. */
  priorTokenHashes?: string[];
  /** Unix ms of the latest send claim; 0 means resend on the next run. */
  claimedAt: number;
  /** How many times a send was claimed. */
  sends: number;
  /** True once the provider answered definitively (accepted or refused). */
  submitted: boolean;
  /**
   * True while some request for this attempt may have reached the provider
   * with no answer (a timeout, or a worker that died mid-request). Absent on
   * older attempts: read it as `!submitted`.
   */
  uncertain?: boolean;
  /** True once the worker holding the latest claim has returned, so nothing of it can still send. */
  workerDone?: boolean;
  /**
   * A callback for an earlier claim that landed while a newer claim's request
   * was still in flight: that earlier send reached the provider. Kept apart,
   * so it never ends the newer claim's wait.
   */
  earlierEvidence?: { status: AttemptStatus; providerSid?: string; at: Timestamp };
}

/**
 * `smsRoutes/{id}`: one emergency whose alert text Twilio accepted for this
 * phone. A phone can have several; a reply is applied only when exactly one
 * of them has not expired, whatever the others' status.
 */
export interface SmsRoute {
  /** sha256 of the contact's E.164 phone. */
  phoneHash: string;
  uid: string;
  emergencyId: string;
  contactIndex: number;
  expiresAt: Timestamp;
}

export interface Task { uid: string; id: string }

/**
 * Enqueues the dispatcher for one emergency. `name` makes the task id
 * unique per purpose, so repeating a schedule is a no-op. `at` is Unix ms.
 */
export type Schedule = (task: Task, name: string, at?: number) => Promise<void>;

export interface Deps {
  db: Firestore;
  now: () => number;
  schedule: Schedule;
}

export const ts = (ms: number) => Timestamp.fromMillis(ms);
export const sha256 = (value: string) => createHash("sha256").update(value).digest("hex");
export const newToken = () => randomBytes(24).toString("base64url");

export function emergencyRef(db: Firestore, uid: string, id: string): DocumentReference {
  return db.doc(`users/${uid}/emergencies/${id}`);
}

export const privateRef = (emergency: DocumentReference) => emergency.collection("private").doc("dispatch");
/** What the owner chose to share with the people alerted. A linked contact may read it while it is alerting. */
export const sharedMedicalRef = (emergency: DocumentReference) => emergency.collection("shared").doc("medical");
export const attemptRef = (emergency: DocumentReference, attemptId: string) =>
  emergency.collection("attempts").doc(attemptId);
/** Outside users/{uid}, so deleting the account data never resets its budget. TTL removes it once idle. */
export const limitsRef = (db: Firestore, uid: string) => db.doc(`limits/${uid}`);
/** Written before an account's data is erased; arming checks it in the same transaction. */
export const deletedUserRef = (db: Firestore, uid: string) => db.doc(`deletedUsers/${uid}`);

/**
 * Created by the app at sign-out (rules allow only that), before it deletes
 * its device: a registration for that sign-in that lands later is refused.
 */
export const signedOutSessionRef = (db: Firestore, uid: string, session: string) =>
  db.doc(`users/${uid}/signedOutSessions/${session}`);

/** Left when a cancel or an all-clear arrives before its own arm, so that arm alerts nobody when it lands. */
export const endedEarlyRef = (db: Firestore, uid: string, id: string) => db.doc(`users/${uid}/private/ended-${id}`);
export const smsRouteRef = (db: Firestore, phone: string, uid: string, id: string) =>
  db.collection("smsRoutes").doc(sha256(`${phone}|${uid}/${id}`));
/**
 * The unexpired routes for replies from this phone, read only far enough to
 * tell whether there is exactly one (TTL deletion lags, so expiry is in the
 * query). Index: smsRoutes (phoneHash, expiresAt).
 */
export const smsRoutesFrom = (db: Firestore, phone: string, now: number) =>
  db.collection("smsRoutes").where("phoneHash", "==", sha256(phone)).where("expiresAt", ">", ts(now)).limit(2);

/** Cloud Tasks ids are global per queue, so they are derived from owner and id together. */
export function taskId(task: Task, name: string): string {
  return `${sha256(`${task.uid}/${task.id}`).slice(0, 32)}-${name}`;
}

/** A send that was claimed but never answered by the provider. */
export function unconfirmed(attempt: StoredAttempt): boolean {
  return attempt.status === "queued" && !attempt.submitted;
}
