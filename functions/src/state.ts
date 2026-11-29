import type { AttemptChannel, AttemptStatus, EmergencyStatus } from "./contract";

export const SECOND = 1000;
export const MINUTE = 60 * SECOND;
export const HOUR = 60 * MINUTE;
export const DAY = 24 * HOUR;

/** The oldest deadline a first arm may carry (a phone offline through its countdown). */
export const LATE_ARM_LIMIT = 6 * HOUR;

/** How long ended emergencies are kept before Firestore TTL deletes them. */
export const RETENTION = 30 * DAY;

export type EmergencyAction = "alert" | "cancel" | "resolve" | "fail" | "locate";

// A self-loop is an idempotent repeat; a missing entry is an illegal move.
const transitions: Record<EmergencyStatus, Partial<Record<EmergencyAction, EmergencyStatus>>> = {
  armed: { alert: "alerting", cancel: "cancelled", locate: "armed" },
  alerting: { alert: "alerting", resolve: "resolved", fail: "failed", locate: "alerting" },
  cancelled: { cancel: "cancelled" },
  resolved: { alert: "resolved", resolve: "resolved" },
  // Nobody confirmed an alert, but the owner can still say they are safe: that ends shared access.
  failed: { alert: "failed", fail: "failed", resolve: "resolved" },
};

export function transition(status: EmergencyStatus, action: EmergencyAction): EmergencyStatus | undefined {
  return transitions[status][action];
}

export function isFinal(status: EmergencyStatus): boolean {
  return status === "resolved" || status === "cancelled" || status === "failed";
}

/**
 * Whether the account behind a verified ID token may still act: not disabled,
 * and the token not issued before a revocation. The same rule as Admin's
 * verifyIdToken(token, true), which the callable runtime does not apply.
 */
export function accountIsLive(user: { disabled: boolean; tokensValidAfterTime?: string }, authTime?: number): boolean {
  if (user.disabled) return false;
  if (!user.tokensValidAfterTime || authTime === undefined) return true;
  return authTime * 1000 >= new Date(user.tokensValidAfterTime).getTime();
}

export interface Limit { windowMs: number; max: number }

export const ARM_LIMITS: Limit[] = [{ windowMs: HOUR, max: 3 }, { windowMs: DAY, max: 10 }];
export const TOKEN_LIMITS: Limit[] = [{ windowMs: HOUR, max: 10 }, { windowMs: DAY, max: 30 }];

/** Returns the new event log if one more event fits every rolling window. */
export function admit(times: readonly number[], now: number, limits: readonly Limit[]): number[] | undefined {
  const horizon = Math.max(...limits.map(({ windowMs }) => windowMs));
  const kept = times.filter((time) => time > now - horizon);
  const fits = limits.every(({ windowMs, max }) => kept.filter((time) => time > now - windowMs).length < max);
  return fits ? [...kept, now] : undefined;
}

// Status only ever moves up. Ties keep the current value, so a late or
// replayed callback never undoes newer evidence.
const rank: Record<AttemptStatus, number> = {
  queued: 0, calling: 1, texted: 1, noAnswer: 2, delivered: 2, failed: 2, reached: 3,
};

export function raise(current: AttemptStatus, next: AttemptStatus): AttemptStatus {
  return rank[next] > rank[current] ? next : current;
}

/** True once an attempt needs nothing more from us. */
export function settled(channel: AttemptChannel, status: AttemptStatus): boolean {
  if (channel === "call") return status === "reached" || status === "noAnswer" || status === "failed";
  if (channel === "sms") return status !== "queued";
  return true;
}

export function callStatusFrom(twilio: string): AttemptStatus | undefined {
  switch (twilio) {
    case "queued": case "initiated": case "ringing": case "in-progress": return "calling";
    case "completed": case "busy": case "no-answer": return "noAnswer";
    case "failed": case "canceled": return "failed";
    default: return undefined;
  }
}

export function messageStatusFrom(twilio: string): AttemptStatus | undefined {
  switch (twilio) {
    case "accepted": case "scheduled": case "queued": case "sending": return "queued";
    case "sent": return "texted";
    case "delivered": case "read": return "delivered";
    case "undelivered": case "failed": case "canceled": return "failed";
    default: return undefined;
  }
}

/** User-safe words for Twilio error codes; never echoes provider text. */
export function failureReason(channel: AttemptChannel, code?: number | string): string {
  switch (Number(code)) {
    case 21211: case 21217: case 30005: return "This phone number is not valid.";
    case 21610: return "This number has opted out of texts from RescueMate.";
    case 21614: case 30006: return "This number cannot receive texts.";
    case 21215: case 21408: case 13227: return "Calling or texting this country is not enabled.";
    case 30003: return "The phone was off or out of coverage.";
    case 30007: return "The carrier filtered the text.";
    default: return channel === "call" ? "The call could not be placed." : "The text could not be delivered.";
  }
}
