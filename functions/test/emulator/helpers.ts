import { randomUUID } from "node:crypto";
import { getApps, initializeApp } from "firebase-admin/app";
import { Firestore, getFirestore } from "firebase-admin/firestore";
import twilio from "twilio";
import type { Request } from "firebase-functions/v2/https";
import type { Response } from "express";
import type { AttemptStatus } from "../../src/contract";
import type { DispatchDeps, Push, PushMessage, SendResult, Telephony } from "../../src/dispatch";
import { MINUTE } from "../../src/state";
import type { Task } from "../../src/store";
import type { WebhookDeps } from "../../src/webhooks";

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  throw new Error("Run these through `npm test` (firebase emulators:exec).");
}
if (!getApps().length) initializeApp({ projectId: "demo-rescuemate" });
export const db = getFirestore();

/** The test database with some of its methods replaced, to stall or kill a worker at an exact point. */
export function dbWith(overrides: Partial<Record<keyof Firestore, unknown>>): Firestore {
  return new Proxy(db, {
    get(target, key) {
      if (key in overrides) return overrides[key as keyof Firestore];
      const value = Reflect.get(target, key, target);
      return typeof value === "function" ? value.bind(target) : value;
    },
  });
}

export const AUTH_TOKEN = "test-auth-token";
export const BASE_URL = "https://webhooks.test";

export interface Sent {
  channel: "call" | "sms";
  to: string;
  body?: string;
  urls: string[];
  sid: string;
  at: number;
}

/**
 * Records every send. `script` can override the result for a send, or
 * throw to simulate the process dying mid-dispatch.
 */
export class FakeTelephony implements Telephony {
  sent: Sent[] = [];
  /** Sends the provider accepted, whatever we were told. */
  accepted: Sent[] = [];
  script?: (channel: "call" | "sms", to: string, n: number) => SendResult | "crashAfterAccept" | "crashBefore" | undefined;
  private count = 0;

  constructor(private clock: Clock) {}

  private async send(channel: "call" | "sms", to: string, urls: string[], body?: string): Promise<SendResult> {
    const n = this.count++;
    const scripted = this.script?.(channel, to, n);
    if (scripted === "crashBefore") throw new Error("process died before the request");
    const sid = `${channel === "call" ? "CA" : "SM"}fake${n}`;
    const record = { channel, to, body, urls, sid, at: this.clock.now };
    this.sent.push(record);
    if (scripted && scripted !== "crashAfterAccept" && !scripted.ok && scripted.kind !== "ambiguous") return scripted;
    this.accepted.push(record);
    if (scripted === "crashAfterAccept") throw new Error("process died after the provider accepted");
    if (scripted) return scripted;
    return { ok: true, sid, status: channel === "call" ? "calling" : "queued" };
  }

  call(to: string, urls: { voice: string; status: string }) {
    return this.send("call", to, [urls.voice, urls.status]);
  }

  sms(to: string, body: string, statusUrl: string) {
    return this.send("sms", to, [statusUrl], body);
  }

  /** What the provider reports for each SID; unset means still calling/queued. */
  statuses = new Map<string, AttemptStatus>();

  /** By SID only, like the real adapter. */
  async lookup(channel: "call" | "sms", sid: string) {
    const hit = this.accepted.find((s) => s.channel === channel && s.sid === sid);
    return hit ? { sid, status: this.statuses.get(sid) ?? (channel === "call" ? "calling" : "queued") as AttemptStatus } : null;
  }

  to(phone: string, channel: "call" | "sms") {
    return this.accepted.filter((s) => s.to === phone && s.channel === channel);
  }
}

export class FakePush implements Push {
  sent: { tokens: string[]; message: PushMessage }[] = [];
  async send(tokens: string[], message: PushMessage): Promise<{ sent: number; invalid: string[] }> {
    this.sent.push({ tokens, message });
    return { sent: tokens.length, invalid: [] };
  }
}

export class Clock {
  now = Date.UTC(2026, 10, 28, 12);
  tick(ms: number) {
    this.now += ms;
  }
}

export interface World {
  clock: Clock;
  telephony: FakeTelephony;
  push: FakePush;
  scheduled: { task: Task; name: string; at?: number }[];
  deps: DispatchDeps;
  webhooks: WebhookDeps;
}

export function world(): World {
  const clock = new Clock();
  const telephony = new FakeTelephony(clock);
  const push = new FakePush();
  const scheduled: World["scheduled"] = [];
  const base = {
    db, now: () => clock.now,
    schedule: async (task: Task, name: string, at?: number) => {
      scheduled.push({ task, name, at });
    },
  };
  return {
    clock, telephony, push, scheduled,
    deps: { ...base, telephony, push, baseUrl: BASE_URL, sleep: async () => undefined },
    webhooks: { ...base, authToken: AUTH_TOKEN, baseUrl: BASE_URL },
  };
}

export const uid = () => `user-${randomUUID()}`;
export const emergencyId = () => randomUUID();

export const PHONES = ["+14155552671", "+61491570156", "+919876543210", "+33612345678", "+12025550123"];

export function armRequest(clock: Clock, overrides: Record<string, unknown> = {}) {
  return {
    id: emergencyId(),
    trigger: "fall",
    deadline: clock.now + MINUTE,
    location: { latitude: 37.77493, longitude: -122.41942, accuracy: 10 },
    contacts: PHONES.slice(0, 3).map((phone, i) => ({ name: `Contact ${i}`, phone, relationship: "Friend" })),
    person: { name: "Sam", medical: { bloodType: "O+", allergies: ["Penicillin"] } },
    locale: "en-US",
    ...overrides,
  };
}

/** Earlier tests leave emergencies alerting to the same PHONES; a reply test starts without their routes. */
export async function forgetReplyRoutes() {
  const snap = await db.collection("smsRoutes").get();
  await Promise.all(snap.docs.map((doc) => doc.ref.delete()));
}

export async function attempts(owner: string, id: string) {
  const snap = await db.collection(`users/${owner}/emergencies/${id}/attempts`).get();
  return Object.fromEntries(snap.docs.map((doc) => [doc.id, doc.data()]));
}

/** What AllClearProgress on the phone reads: nothing still owed, and whether anyone was told. */
export function phoneProgress(stored: Record<string, Record<string, unknown>>) {
  const values = Object.values(stored);
  const cleared = new Set(values.filter((a) => a.purpose === "allClear").map((a) => a.contactIndex));
  return {
    awaitsRecipients: values.some((a) => a.purpose === "alert" && a.status !== "failed" && !cleared.has(a.contactIndex)),
    hadNobodyToTell: cleared.size === 0,
    allTerminal: values.every((a) => a.status !== "queued" || (a.channel === "push" && a.submitted === true)),
    /** Claims nobody has answered for: the phone would show these as still sending. */
    unanswered: Object.keys(stored).filter((id) => stored[id]!.status === "queued" && !stored[id]!.submitted),
  };
}

export async function emergency(owner: string, id: string) {
  return (await db.doc(`users/${owner}/emergencies/${id}`).get()).data();
}

export interface FakeResponse {
  statusCode: number;
  body: string;
  contentType?: string;
  headersSent: boolean;
}

/** A Twilio-signed POST to `url` (or a tampered one when `signature` is given). */
export function twilioRequest(url: string, body: Record<string, string>, signature?: string): {
  req: Request; res: Response; out: FakeResponse;
} {
  const parsed = new URL(url);
  const headers: Record<string, string> = {
    "x-twilio-signature": signature ?? twilio.getExpectedTwilioSignature(AUTH_TOKEN, url, body),
  };
  const req = {
    method: "POST",
    originalUrl: `${parsed.pathname}${parsed.search}`,
    query: Object.fromEntries(parsed.searchParams),
    body,
    get: (name: string) => headers[name.toLowerCase()],
  } as unknown as Request;
  const out: FakeResponse = { statusCode: 200, body: "", headersSent: false };
  const res = {
    status(code: number) { out.statusCode = code; return this; },
    type(type: string) { out.contentType = type; return this; },
    send(body?: string) { out.body = body ?? ""; out.headersSent = true; return this; },
    get headersSent() { return out.headersSent; },
  } as unknown as Response;
  return { req, res, out };
}

export function withQuery(url: string, patch: Record<string, string>): string {
  const parsed = new URL(url);
  for (const [key, value] of Object.entries(patch)) parsed.searchParams.set(key, value);
  return parsed.toString();
}
