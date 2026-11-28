import assert from "node:assert/strict";
import { test } from "node:test";
import * as callables from "../../src/callables";
import { DISPATCH_WINDOW, GRACE, advance } from "../../src/dispatch";
import { MINUTE } from "../../src/state";
import { callStatusWebhook } from "../../src/webhooks";
import { PHONES, armRequest, attempts, db, emergency, twilioRequest, uid, world } from "./helpers";

async function alerting(w: ReturnType<typeof world>, overrides: Record<string, unknown> = {}) {
  const owner = uid();
  const request = armRequest(w.clock, overrides);
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  const task = { uid: owner, id: request.id };
  await advance(w.deps, task);
  return { owner, request, task };
}

/** Ends the current call the way Twilio would report it. */
async function endCall(w: ReturnType<typeof world>, index: number, CallStatus: string) {
  const call = w.telephony.sent.filter((s) => s.channel === "call")[index]!;
  const { req, res } = twilioRequest(call.urls[1]!, { CallSid: call.sid, CallStatus });
  await callStatusWebhook(w.webhooks, req, res);
}

test("texts go to everyone at once; calls go one at a time", async () => {
  const w = world();
  const { owner, request } = await alerting(w);
  for (const { phone } of request.contacts) assert.equal(w.telephony.to(phone, "sms").length, 1);
  const calls = w.telephony.sent.filter((s) => s.channel === "call");
  assert.deepEqual(calls.map((c) => c.to), [PHONES[0]]);
  const a = await attempts(owner, request.id);
  assert.equal(a["call-0"]?.status, "calling");
  assert.equal(a["sms-0"]?.status, "queued", "accepted by the API is not delivered");
  assert.ok(!("call-1" in a));
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.status, "alerting");
  assert.ok(typeof stored?.nextCheckAt === "number", "a watchdog tick is booked");
  assert.ok(w.scheduled.some((s) => s.name.startsWith("tick-")));
});

test("a call failure still texts that contact and moves on to the next call", async () => {
  const w = world();
  w.telephony.script = (channel, to) =>
    channel === "call" && to === PHONES[0] ? { ok: false, kind: "rejected", code: 21215 } : undefined;
  const { owner, request, task } = await alerting(w);
  let a = await attempts(owner, request.id);
  assert.equal(a["call-0"]?.status, "failed");
  assert.equal(a["call-0"]?.failureReason, "Calling or texting this country is not enabled.");
  assert.equal(w.telephony.to(PHONES[0]!, "sms").length, 1, "the failed call's contact is still texted");
  assert.equal(w.telephony.to(PHONES[1]!, "call").length, 1, "next contact is called in the same run");
  await advance(w.deps, task);
  assert.equal(w.telephony.to(PHONES[1]!, "call").length, 1);
  await endCall(w, 1, "no-answer");
  assert.ok(w.scheduled.some((s) => s.name === "call-1-noAnswer"), "a finished call wakes the dispatcher");
  await advance(w.deps, task);
  assert.equal(w.telephony.to(PHONES[2]!, "call").length, 1);
  a = await attempts(owner, request.id);
  assert.equal(a["call-1"]?.status, "noAnswer");
  assert.equal((await emergency(owner, request.id))?.status, "alerting");
});

test("transient provider errors are retried with backoff inside the run", async () => {
  const w = world();
  let failures = 0;
  w.telephony.script = (channel, to) => {
    if (channel === "sms" && to === PHONES[1] && failures < 2) {
      failures++;
      return { ok: false, kind: "retryable", code: 20429 };
    }
    return undefined;
  };
  const { request } = await alerting(w);
  assert.equal(w.telephony.to(request.contacts[1]!.phone, "sms").length, 1);
  assert.equal(failures, 2);
});

test("every channel to every contact failing marks the emergency failed", async () => {
  const w = world();
  w.telephony.script = () => ({ ok: false, kind: "rejected", code: 21211 });
  const { owner, request, task } = await alerting(w);
  for (let i = 0; i < 3; i++) await advance(w.deps, task);
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.status, "failed");
  assert.match(stored?.failureReason, /Call them or local emergency services directly/);
  assert.ok(stored?.expiresAt);
  assert.equal(stored?.nextCheckAt, undefined);
  const a = await attempts(owner, request.id);
  assert.equal(Object.values(a).filter((x) => x.status === "failed").length, 6);
  assert.equal(a["sms-0"]?.failureReason, "This phone number is not valid.");
});

test("a task retry after a crash halfway never calls or texts anyone twice", async () => {
  const w = world();
  // Contact 1's text is accepted but we die before recording it; contact 2's
  // text never leaves because we die first.
  const crashes = new Set([PHONES[1], PHONES[2]]);
  w.telephony.script = (channel, to) => {
    if (channel !== "sms" || !crashes.delete(to)) return undefined;
    return to === PHONES[1] ? "crashAfterAccept" : "crashBefore";
  };
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  const task = { uid: owner, id: request.id };
  await assert.rejects(advance(w.deps, task));

  // Cloud Tasks retries quickly: in-flight claims are left alone.
  w.clock.tick(5_000);
  await advance(w.deps, task);
  assert.equal(w.telephony.to(PHONES[1]!, "sms").length, 1);
  assert.equal(w.telephony.to(PHONES[2]!, "sms").length, 0);

  // After the grace period the provider is asked before anything is resent.
  w.clock.tick(GRACE);
  await advance(w.deps, task);
  await advance(w.deps, task);
  for (const phone of PHONES.slice(0, 3)) {
    assert.equal(w.telephony.to(phone, "sms").length, 1, `${phone} texted once`);
  }
  assert.equal(w.telephony.to(PHONES[0]!, "call").length, 1, "called once");
  const a = await attempts(owner, request.id);
  assert.equal(a["sms-1"]?.providerSid, w.telephony.to(PHONES[1]!, "sms")[0]!.sid, "adopted the accepted text");
  assert.equal(a["sms-1"]?.sends, 1);
  assert.equal(a["sms-2"]?.sends, 2);
});

test("a timeout after the provider accepted waits for evidence instead of resending", async () => {
  const w = world();
  w.telephony.script = (channel, to) =>
    channel === "call" && to === PHONES[0] && w.telephony.to(PHONES[0]!, "call").length === 0
      ? { ok: false, kind: "ambiguous" } : undefined;
  const { owner, request, task } = await alerting(w);
  assert.equal((await attempts(owner, request.id))["call-0"]?.status, "queued");
  await advance(w.deps, task);
  w.clock.tick(GRACE);
  await advance(w.deps, task);
  assert.equal(w.telephony.to(PHONES[0]!, "call").length, 1, "no duplicate call");
  const a = await attempts(owner, request.id);
  assert.equal(a["call-0"]?.status, "calling");
  assert.equal(a["call-0"]?.providerSid, w.telephony.to(PHONES[0]!, "call")[0]!.sid);
  assert.equal(w.telephony.to(PHONES[1]!, "call").length, 0, "the chain waits for that call to end");
});

test("unconfirmed sends are reported failed once the dispatch window closes", async () => {
  const w = world();
  w.telephony.script = (channel) => (channel === "sms" ? { ok: false, kind: "ambiguous" } : undefined);
  w.telephony.lookup = async () => { throw new Error("provider unreachable"); };
  const { owner, request, task } = await alerting(w);
  w.clock.tick(DISPATCH_WINDOW + MINUTE);
  await advance(w.deps, task);
  const a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.status, "failed");
  assert.equal(a["sms-0"]?.failureReason, "We could not confirm this went through.");
  assert.equal((await emergency(owner, request.id))?.nextCheckAt, undefined, "ticking stops");
});

test("linked contacts get a push; dead tokens are dropped", async () => {
  const w = world();
  const linked = uid();
  await db.doc(`users/${linked}/devices/d1`).set({ platform: "ios", token: "tok-live-0000000000000000" });
  await db.doc(`users/${linked}/devices/d2`).set({ platform: "ios", token: "tok-dead-0000000000000000" });
  w.push.send = async (tokens, message) => {
    w.push.sent.push({ tokens, message });
    return { sent: 1, invalid: ["tok-dead-0000000000000000"] };
  };
  const contacts = [{ name: "Linked", phone: PHONES[0], relationship: "Partner", uid: linked }];
  const { owner, request } = await alerting(w, { contacts });
  assert.equal(w.push.sent.length, 1);
  assert.deepEqual(w.push.sent[0]!.message.data, { kind: "emergencyAlert", ownerUid: owner, emergencyId: request.id });
  assert.doesNotMatch(w.push.sent[0]!.message.body, /37\.|Penicillin/, "no location or medical data in a push");
  assert.equal((await db.doc(`users/${linked}/devices/d2`).get()).exists, false);
  assert.equal((await attempts(owner, request.id))["push-0"]?.status, "queued");
  assert.deepEqual((await emergency(owner, request.id))?.linkedUids, [linked]);
});
