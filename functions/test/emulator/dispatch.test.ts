import assert from "node:assert/strict";
import { test } from "node:test";
import * as callables from "../../src/callables";
import { DISPATCH_WINDOW, GRACE, advance } from "../../src/dispatch";
import { MINUTE, SECOND } from "../../src/state";
import { callStatusWebhook, messageStatusWebhook, voiceWebhook } from "../../src/webhooks";
import { PHONES, armRequest, attempts, db, dbWith, emergency, phoneProgress, twilioRequest, uid, world } from "./helpers";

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

test("after a crash halfway, a send confirmed by its own callback is kept and an unknown one is sent again", async () => {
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

  // Contact 1's text reports back on its own attempt's URL: that is exact evidence.
  const first = w.telephony.to(PHONES[1]!, "sms")[0]!;
  const { req, res } = twilioRequest(first.urls[0]!, { MessageSid: first.sid, MessageStatus: "sent" });
  await messageStatusWebhook(w.webhooks, req, res);

  // After the grace period, only what nothing confirmed is sent again.
  w.clock.tick(GRACE);
  await advance(w.deps, task);
  await advance(w.deps, task);
  for (const phone of PHONES.slice(0, 3)) {
    assert.equal(w.telephony.to(phone, "sms").length, 1, `${phone} texted once`);
  }
  assert.equal(w.telephony.to(PHONES[0]!, "call").length, 1, "called once");
  const a = await attempts(owner, request.id);
  assert.equal(a["sms-1"]?.providerSid, first.sid, "confirmed by its callback");
  assert.equal(a["sms-1"]?.status, "texted");
  assert.equal(a["sms-1"]?.sends, 1);
  assert.equal(a["sms-2"]?.sends, 2);
});

test("a call whose request timed out is confirmed by its own callback, or else placed again", async () => {
  const w = world();
  w.telephony.script = (channel, to) =>
    channel === "call" && to === PHONES[0] && w.telephony.to(PHONES[0]!, "call").length === 0
      ? { ok: false, kind: "ambiguous" } : undefined;
  const { owner, request, task } = await alerting(w);
  assert.equal((await attempts(owner, request.id))["call-0"]?.status, "queued");
  // Twilio placed it: the call's "ringing" callback reaches this attempt's URL.
  const call = w.telephony.to(PHONES[0]!, "call")[0]!;
  const ringing = twilioRequest(call.urls[1]!, { CallSid: call.sid, CallStatus: "ringing" });
  await callStatusWebhook(w.webhooks, ringing.req, ringing.res);
  w.clock.tick(GRACE);
  await advance(w.deps, task);
  assert.equal(w.telephony.to(PHONES[0]!, "call").length, 1, "no duplicate call");
  const a = await attempts(owner, request.id);
  assert.equal(a["call-0"]?.status, "calling");
  assert.equal(a["call-0"]?.providerSid, call.sid);
  assert.equal(w.telephony.to(PHONES[1]!, "call").length, 0, "the chain waits for that call to end");

  // With no callback at all, the call is placed again rather than assumed.
  const v = world();
  v.telephony.script = (channel, to) =>
    channel === "call" && to === PHONES[0] && v.telephony.to(PHONES[0]!, "call").length === 0
      ? { ok: false, kind: "ambiguous" } : undefined;
  const silent = await alerting(v);
  v.clock.tick(GRACE);
  await advance(v.deps, silent.task);
  assert.equal(v.telephony.to(PHONES[0]!, "call").length, 2);
  const b = await attempts(silent.owner, silent.request.id);
  assert.equal(b["call-0"]?.providerSid, v.telephony.to(PHONES[0]!, "call")[1]!.sid);
  // The first call's callbacks still bind to this attempt in case it rings after all.
  const late = v.telephony.to(PHONES[0]!, "call")[0]!;
  const answered = twilioRequest(late.urls[0]!, {});
  await voiceWebhook(v.webhooks, answered.req, answered.res);
  assert.equal(answered.out.statusCode, 200);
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

test("a push still claimed when the dispatch window closes is reported failed", async () => {
  const w = world();
  const linked = uid();
  await db.doc(`users/${linked}/devices/d1`).set({ platform: "ios", token: "tok-live-0000000000000000" });
  const contacts = [{ name: "Linked", phone: PHONES[0], relationship: "Partner", uid: linked }];
  const { owner, request, task } = await alerting(w, { contacts });
  w.clock.tick(DISPATCH_WINDOW + MINUTE);
  // A worker claimed the push and has not answered.
  await db.doc(`users/${owner}/emergencies/${request.id}/attempts/push-0`)
    .update({ status: "queued", submitted: false, claimedAt: w.clock.now, uncertain: true });
  await advance(w.deps, task);
  const a = await attempts(owner, request.id);
  assert.equal(a["push-0"]?.status, "failed");
  assert.equal(a["push-0"]?.failureReason, "We could not confirm this went through.");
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

test("recoveryDoesNotAdoptAnotherEmergencyOrAllClearToTheSamePhone", async () => {
  const shared = [{ name: "Ana", phone: PHONES[0], relationship: "Friend" }];
  const textsTo = (w: ReturnType<typeof world>, pattern: RegExp) =>
    w.telephony.to(PHONES[0]!, "sms").filter((s) => pattern.test(s.body ?? ""));
  /** Arms Bob's emergency to the same phone; its alert text is accepted while Alice's outcome is unknown. */
  const bobAlerts = async (w: ReturnType<typeof world>) => {
    const bob = uid();
    const request = armRequest(w.clock, { contacts: shared, person: { name: "Bob" }, deadline: w.clock.now - MINUTE });
    await callables.armEmergency(w.deps, bob, request);
    await advance(w.deps, { uid: bob, id: request.id });
    return textsTo(w, /Bob/)[0]!.sid;
  };
  const crashNextText = (w: ReturnType<typeof world>) => {
    let armed = true;
    w.telephony.script = (channel) => (channel === "sms" && armed ? ((armed = false), "crashBefore") : undefined);
  };

  // Alice's alert never left; Bob's alert to the same phone was accepted in her lookup window.
  {
    const w = world();
    const alice = uid();
    const request = armRequest(w.clock, { contacts: shared, person: { name: "Alice" } });
    await callables.armEmergency(w.deps, alice, request);
    w.clock.tick(2 * MINUTE);
    crashNextText(w);
    await assert.rejects(advance(w.deps, { uid: alice, id: request.id }));
    w.clock.tick(1000);
    const bobSid = await bobAlerts(w);
    w.clock.tick(GRACE);
    await advance(w.deps, { uid: alice, id: request.id });
    const a = await attempts(alice, request.id);
    assert.notEqual(a["sms-0"]?.providerSid, bobSid, "Bob's text is not Alice's");
    assert.equal(textsTo(w, /Alice/).length, 1, "Alice's alert is sent");
  }

  // Alice's all-clear never left; neither her own alert nor Bob's counts as it.
  {
    const w = world();
    const alice = uid();
    const request = armRequest(w.clock, { contacts: shared, person: { name: "Alice" } });
    await callables.armEmergency(w.deps, alice, request);
    w.clock.tick(2 * MINUTE);
    await advance(w.deps, { uid: alice, id: request.id });
    await callables.resolveEmergency(w.deps, alice, { id: request.id, outcome: "safe" });
    crashNextText(w);
    await assert.rejects(advance(w.deps, { uid: alice, id: request.id }));
    w.clock.tick(1000);
    const bobSid = await bobAlerts(w);
    w.clock.tick(GRACE);
    await advance(w.deps, { uid: alice, id: request.id });
    const a = await attempts(alice, request.id);
    assert.notEqual(a["clear-0"]?.providerSid, bobSid);
    assert.notEqual(a["clear-0"]?.providerSid, a["sms-0"]?.providerSid, "her own alert is not her all-clear");
    assert.equal(textsTo(w, /Alice has marked themselves safe/).length, 1, "the all-clear is sent");
  }
});

/** Every alert text to `phone` went before every all-clear text to it. */
function alertsPrecedeAllClears(w: ReturnType<typeof world>, phone: string) {
  const bodies = w.telephony.to(phone, "sms").map((s) => (/marked themselves safe/.test(s.body ?? "") ? "clear" : "alert"));
  const clear = bodies.indexOf("clear");
  assert.ok(clear < 0 || bodies.lastIndexOf("alert") < clear, `${phone}: ${bodies}`);
  return bodies;
}

test("resolveDuringProviderBackoffCannotSendAnAlertAfterAllClear", async () => {
  const w = world();
  let first = true;
  w.telephony.script = (channel, to) =>
    channel === "sms" && to === PHONES[0] && first ? ((first = false), { ok: false, kind: "retryable", code: 20429 }) : undefined;
  const owner = uid();
  const request = armRequest(w.clock);
  const task = { uid: owner, id: request.id };
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  let slept = false;
  w.deps.sleep = async () => {
    if (slept) return;
    slept = true;
    // While the worker backs off, the owner marks safe and another run handles the all-clear.
    await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
    await advance(w.deps, task);
  };
  await advance(w.deps, task);
  assert.ok(slept);
  for (let i = 0; i < 3; i++) {
    w.clock.tick(GRACE);
    await advance(w.deps, task);
  }
  for (const phone of PHONES.slice(0, 3)) alertsPrecedeAllClears(w, phone);
  assert.equal(w.telephony.to(PHONES[0]!, "sms").filter((s) => !/safe/.test(s.body ?? "")).length, 0,
    "the alert text is not sent once the owner is safe");
  assert.equal((await attempts(owner, request.id))["sms-0"]?.failureReason, "Not sent, because you marked yourself safe first.");
  // Contact 0 was called, so they still hear the all-clear, after the call.
  assert.equal(w.telephony.to(PHONES[0]!, "sms").filter((s) => /safe/.test(s.body ?? "")).length, 1);
});

test("resolveDuringProviderBackoffCannotSendAnAlertAfterAllClear: worker death", async () => {
  const w = world();
  let first = true;
  w.telephony.script = (channel, to) => {
    if (channel === "call") return { ok: false, kind: "rejected", code: 21215 };
    if (to === PHONES[0] && first) return (first = false), { ok: false, kind: "retryable", code: 20429 };
    if (to === PHONES[1] && w.telephony.to(PHONES[1]!, "sms").length === 0) return "crashAfterAccept";
    return undefined;
  };
  const owner = uid();
  const request = armRequest(w.clock);
  const task = { uid: owner, id: request.id };
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  w.deps.sleep = async () => {
    // The owner marks safe, then this worker dies during its backoff without sending again.
    await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
    throw new Error("worker died");
  };
  await assert.rejects(advance(w.deps, task));
  w.deps.sleep = async () => undefined;
  await advance(w.deps, task);
  w.clock.tick(GRACE);
  await advance(w.deps, task);
  assert.deepEqual(alertsPrecedeAllClears(w, PHONES[1]!), ["alert"], "the dead worker's claim is waited out past GRACE");
  // Its claim is given up once the task that made it can no longer be running.
  for (let i = 0; i < 3; i++) {
    w.clock.tick(2 * MINUTE);
    await advance(w.deps, task);
  }
  assert.deepEqual(w.telephony.to(PHONES[0]!, "sms").map((s) => s.body), [],
    "no alert reached contact 0, so neither the alert nor an all-clear goes to them");
  assert.deepEqual(alertsPrecedeAllClears(w, PHONES[1]!), ["alert", "clear"], "a send that may have landed is followed by the all-clear");
  assert.deepEqual(alertsPrecedeAllClears(w, PHONES[2]!), ["alert", "clear"]);

  // The dead worker's claims are finished, so the phone stops showing them as still being sent.
  for (const sent of w.telephony.accepted) w.telephony.statuses.set(sent.sid, "delivered");
  for (let i = 0; i < 3; i++) {
    w.clock.tick(3 * MINUTE);
    await advance(w.deps, task);
  }
  const a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.status, "failed");
  assert.equal(a["sms-0"]?.failureReason, "Not sent, because you marked yourself safe first.");
  assert.equal(a["sms-1"]?.status, "failed", "a claim that may have gone is finished as unconfirmed");
  assert.equal(a["sms-1"]?.failureReason, "We could not confirm this went through.");
  const progress = phoneProgress(a);
  assert.equal(progress.awaitsRecipients, false);
  assert.deepEqual(progress.unanswered, []);
  assert.equal((await emergency(owner, request.id))?.nextCheckAt, undefined, "nothing waits");
});

test("aPushWorkerOutlivingGraceCannotLandAfterTheAllClear", async () => {
  const w = world();
  const linked = uid();
  await db.doc(`users/${linked}/devices/d1`).set({ platform: "ios", token: "tok-live-0000000000000000" });
  w.telephony.script = (channel) => (channel === "call" ? { ok: false, kind: "rejected", code: 21215 } : undefined);
  const events: string[] = [];
  const realSms = w.telephony.sms.bind(w.telephony);
  w.telephony.sms = async (to, body, url) => {
    if (to === PHONES[0]) events.push(/safe/.test(body) ? "clear sms" : "alert sms");
    return realSms(to, body, url);
  };
  let release!: () => void;
  let entered!: () => void;
  const inSend = new Promise<void>((resolve) => (entered = resolve));
  w.push.send = async (tokens, message) => {
    entered();
    // FCM's own retries honour Retry-After for up to a minute each.
    await new Promise<void>((resolve) => (release = resolve));
    events.push("alert push");
    w.push.sent.push({ tokens, message });
    return { sent: tokens.length, invalid: [] };
  };
  const owner = uid();
  const request = armRequest(w.clock);
  request.contacts[0] = { ...request.contacts[0]!, uid: linked } as typeof request.contacts[number];
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  const task = { uid: owner, id: request.id };
  const slow = advance(w.deps, task);
  await inSend;
  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  w.clock.tick(4 * MINUTE); // well past GRACE, still inside the task's own lifetime
  await advance(w.deps, task);
  assert.deepEqual(events, ["alert sms"], "no all-clear while that worker may still push");
  release();
  await slow;
  await advance(w.deps, task);
  assert.deepEqual(events, ["alert sms", "alert push", "clear sms"]);

  // A resolve that lands after the push was claimed but before it went: the push is not sent.
  const v = world();
  const owner2 = uid();
  const late = armRequest(v.clock);
  late.contacts[0] = { ...late.contacts[0]!, uid: linked } as typeof late.contacts[number];
  await callables.armEmergency(v.deps, owner2, late);
  v.clock.tick(2 * MINUTE);
  const devices = `users/${linked}/devices`;
  v.deps.db = dbWith({ collection: (path: string) => path !== devices ? db.collection(path) : {
    get: async () => {
      await callables.resolveEmergency(v.deps, owner2, { id: late.id, outcome: "safe" });
      return db.collection(path).get();
    },
  } });
  await advance(v.deps, { uid: owner2, id: late.id });
  assert.equal(v.push.sent.length, 0, "the status is checked again right before the push");
  const b = await attempts(owner2, late.id);
  assert.equal(b["push-0"]?.status, "failed");
  assert.equal(b["push-0"]?.failureReason, "Not sent, because you marked yourself safe first.");
});

test("overlappingPushWorkersNeverPutAnAlertAfterTheAllClear", async () => {
  const w = world();
  const linked = uid();
  await db.doc(`users/${linked}/devices/d1`).set({ platform: "ios", token: "tok-live-0000000000000000" });
  w.telephony.script = (channel) => (channel === "call" ? { ok: false, kind: "rejected", code: 21215 } : undefined);
  const events: string[] = [];
  const realSms = w.telephony.sms.bind(w.telephony);
  w.telephony.sms = async (to, body, url) => {
    if (to === PHONES[0]) events.push(/safe/.test(body) ? "clear sms" : "alert sms");
    return realSms(to, body, url);
  };
  let pushes = 0;
  let release!: () => void;
  let entered!: () => void;
  const inSend = new Promise<void>((resolve) => (entered = resolve));
  w.push.send = async (tokens, message) => {
    if (++pushes === 1) {
      entered();
      // FCM's own retries honour Retry-After for up to a minute each.
      await new Promise<void>((resolve) => (release = resolve));
    }
    events.push("alert push");
    w.push.sent.push({ tokens, message });
    return { sent: tokens.length, invalid: [] };
  };
  const owner = uid();
  const request = armRequest(w.clock);
  request.contacts[0] = { ...request.contacts[0]!, uid: linked } as typeof request.contacts[number];
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  const task = { uid: owner, id: request.id };
  const slow = advance(w.deps, task);
  await inSend;
  // Past GRACE but inside that worker's own task timeout, while still alerting.
  w.clock.tick(GRACE + 30 * SECOND);
  await advance(w.deps, task);
  assert.equal(pushes, 1, "the push claim is not taken over while its worker may still send");
  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  release();
  await slow;
  await advance(w.deps, task);
  assert.equal(pushes, 1, "exactly one push");
  assert.deepEqual(events, ["alert sms", "alert push", "clear sms"]);
  assert.equal((await attempts(owner, request.id))["push-0"]?.sends, 1);
});

test("aLateRecordFromAnEarlierTextClaimCannotReleaseTheNewerOneBeforeTheAllClear", async () => {
  const w = world();
  w.telephony.script = (channel) => (channel === "call" ? { ok: false, kind: "rejected", code: 21215 } : undefined);
  const events: string[] = [];
  const realSms = w.telephony.sms.bind(w.telephony);
  let releaseA!: () => void;
  let releaseB!: () => void;
  let enteredA!: () => void;
  let enteredB!: () => void;
  const inA = new Promise<void>((resolve) => (enteredA = resolve));
  const inB = new Promise<void>((resolve) => (enteredB = resolve));
  let alerts = 0;
  w.telephony.sms = async (to, body, url) => {
    if (to !== PHONES[0]) return realSms(to, body, url);
    if (/safe/.test(body)) {
      events.push("clear sms");
      return realSms(to, body, url);
    }
    const n = ++alerts;
    if (n === 1) {
      // Twilio answers well inside the request's bound, but this worker records the answer late.
      events.push("alert sms 1");
      const result = await realSms(to, body, url);
      enteredA();
      await new Promise<void>((resolve) => (releaseA = resolve));
      return result;
    }
    // The newer claim's request is still on its way to Twilio.
    enteredB();
    await new Promise<void>((resolve) => (releaseB = resolve));
    events.push(`alert sms ${n}`);
    return realSms(to, body, url);
  };
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  const task = { uid: owner, id: request.id };
  const first = advance(w.deps, task);
  await inA;
  w.clock.tick(GRACE);
  const second = advance(w.deps, task);
  await inB;
  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  releaseA();
  await first;
  await advance(w.deps, task);
  assert.deepEqual(events, ["alert sms 1"], "no all-clear while the newer claim's text may still go");
  releaseB();
  await second;
  await advance(w.deps, task);
  assert.deepEqual(events, ["alert sms 1", "alert sms 2", "clear sms"]);
  const a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.sends, 2);
  assert.equal(a["sms-0"]?.providerSid, w.telephony.to(PHONES[0]!, "sms")[1]!.sid, "the newer claim keeps its own SID");
});

test("anAmbiguousTextWhoseWorkerReturnedDoesNotHoldTheAllClear", async () => {
  const w = world();
  w.telephony.script = (channel, to) => {
    if (channel === "call") return { ok: false, kind: "rejected", code: 21215 };
    return to === PHONES[0] && w.telephony.to(PHONES[0]!, "sms").length === 0 ? { ok: false, kind: "ambiguous" } : undefined;
  };
  const { owner, request, task } = await alerting(w);
  assert.equal((await attempts(owner, request.id))["sms-0"]?.status, "queued", "Twilio timed out: maybe sent");
  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  await advance(w.deps, task);
  const clears = w.telephony.to(PHONES[0]!, "sms").filter((s) => /safe/.test(s.body ?? ""));
  assert.equal(clears.length, 1, "the all-clear goes on the next run, not once the claim's lease runs out");
  const a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.status, "failed");
  assert.equal(a["sms-0"]?.failureReason, "We could not confirm this went through.");
});

test("aProviderOutageNeverUsesUpTheResendsOfAnAlertThatNeverLeft", async () => {
  const w = world();
  // Four ticks of 503 (three tries each), then Twilio is back.
  let refusals = 0;
  w.telephony.script = (channel, to) => {
    if (channel === "call") return { ok: false, kind: "rejected", code: 21215 };
    if (to === PHONES[0] && refusals < 12) return refusals++, { ok: false, kind: "retryable", code: 20503 };
    return undefined;
  };
  const { owner, request, task } = await alerting(w);
  for (let i = 0; i < 4; i++) {
    w.clock.tick(MINUTE);
    await advance(w.deps, task);
  }
  assert.equal(refusals, 12);
  assert.equal(w.telephony.to(PHONES[0]!, "sms").length, 1, "exactly one text once the provider is back");
  const a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.status, "queued");
  assert.equal(a["sms-0"]?.submitted, true);
});

test("noAllClearToAContactWhoseOnlyAlertWasCertainlyRefused", async () => {
  const w = world();
  w.telephony.script = (channel, to) => {
    if (channel === "call") return { ok: false, kind: "rejected", code: 21215 };
    return to === PHONES[0] ? { ok: false, kind: "retryable", code: 20429 } : undefined;
  };
  const { owner, request, task } = await alerting(w);
  const a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.uncertain, false, "every request was refused outright");
  assert.equal(a["sms-0"]?.claimedAt, 0);
  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  for (let i = 0; i < 3; i++) {
    await advance(w.deps, task);
    w.clock.tick(GRACE);
  }
  assert.equal(w.telephony.to(PHONES[0]!, "sms").length, 0, "no all-clear to someone no alert reached");
  assert.equal(w.telephony.to(PHONES[1]!, "sms").filter((s) => /safe/.test(s.body ?? "")).length, 1);
  assert.equal((await attempts(owner, request.id))["sms-0"]?.failureReason, "Not sent, because you marked yourself safe first.");
});

test("earlyDispatchDoesNotFireBeforeDeadline", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  const task = { uid: owner, id: request.id };
  await callables.armEmergency(w.deps, owner, request);
  w.clock.now = request.deadline - 2_000; // the task arrives two seconds early
  await advance(w.deps, task);
  assert.equal((await emergency(owner, request.id))?.status, "armed");
  assert.equal(w.telephony.sent.length, 0, "nobody is alerted before the deadline");
  const again = w.scheduled.at(-1)!;
  assert.equal(again.at, request.deadline, "the early run books itself for the deadline");
  w.clock.now = request.deadline;
  await advance(w.deps, task);
  assert.equal((await emergency(owner, request.id))?.status, "alerting");
  assert.equal(w.telephony.to(PHONES[0]!, "sms").length, 1);
});

test("acceptedQueuedSMSWithoutCallbacksIsReconciledOrFailsByWindowEnd", async () => {
  // Alerts: Twilio accepted every text, and no status callback ever arrives.
  const w = world();
  w.telephony.script = (channel) => (channel === "call" ? { ok: false, kind: "rejected", code: 21215 } : undefined);
  const { owner, request, task } = await alerting(w);
  const sid = (phone: string, pattern = /emergency/) =>
    w.telephony.to(phone, "sms").find((s) => pattern.test(s.body ?? ""))!.sid;
  w.telephony.statuses.set(sid(PHONES[0]!), "delivered");
  w.clock.tick(3 * MINUTE);
  await advance(w.deps, task);
  let a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.status, "delivered", "asked Twilio by SID once the callback was overdue");
  assert.equal(a["sms-1"]?.status, "queued");
  w.clock.tick(DISPATCH_WINDOW);
  await advance(w.deps, task);
  a = await attempts(owner, request.id);
  assert.equal(a["sms-1"]?.status, "failed");
  assert.equal(a["sms-1"]?.failureReason, "We could not confirm this went through.");
  assert.equal((await emergency(owner, request.id))?.nextCheckAt, undefined, "ticking stops");

  // With nothing confirmed and every call refused, the emergency fails so the phone offers direct calls.
  const v = world();
  v.telephony.script = (channel) => (channel === "call" ? { ok: false, kind: "rejected", code: 21215 } : undefined);
  const lost = await alerting(v);
  v.clock.tick(DISPATCH_WINDOW + MINUTE);
  await advance(v.deps, lost.task);
  assert.equal((await emergency(lost.owner, lost.request.id))?.status, "failed");

  // All-clears: the same reconciliation, timed from the resolve.
  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  await advance(w.deps, task);
  w.telephony.statuses.set(sid(PHONES[0]!, /safe/), "delivered");
  w.clock.tick(3 * MINUTE);
  await advance(w.deps, task);
  a = await attempts(owner, request.id);
  assert.equal(a["clear-0"]?.status, "delivered");
  assert.equal(a["clear-1"]?.status, "queued", "the all-clear still goes to a contact whose alert may have landed");
  w.clock.tick(DISPATCH_WINDOW);
  await advance(w.deps, task);
  a = await attempts(owner, request.id);
  assert.equal(a["clear-1"]?.status, "failed");
  assert.equal(a["clear-1"]?.failureReason, "We could not confirm this went through.");
  assert.equal((await emergency(owner, request.id))?.nextCheckAt, undefined);
});

test("aCallbackFromAnEarlierClaimCannotReleaseTheNewerOneBeforeTheAllClear", async () => {
  const w = world();
  w.telephony.script = (channel) => (channel === "call" ? { ok: false, kind: "rejected", code: 21215 } : undefined);
  const events: string[] = [];
  const realSms = w.telephony.sms.bind(w.telephony);
  let releaseB!: () => void;
  let enteredB!: () => void;
  const inB = new Promise<void>((resolve) => (enteredB = resolve));
  let alerts = 0;
  w.telephony.sms = async (to, body, url) => {
    if (to !== PHONES[0]) return realSms(to, body, url);
    if (/safe/.test(body)) {
      events.push("clear sms");
      return realSms(to, body, url);
    }
    if (++alerts === 1) {
      // Twilio took it, but the answer was lost: the first claim ends ambiguous.
      events.push("alert sms 1 timed out");
      await realSms(to, body, url);
      return { ok: false, kind: "ambiguous" };
    }
    // The newer claim's request is still on its way to Twilio.
    enteredB();
    await new Promise<void>((resolve) => (releaseB = resolve));
    events.push("alert sms 2 returned");
    return realSms(to, body, url);
  };
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  const task = { uid: owner, id: request.id };
  await advance(w.deps, task);
  w.clock.tick(GRACE);
  const second = advance(w.deps, task);
  await inB;

  // The first send's own status callback, carrying the first claim's token, lands now.
  const first = w.telephony.sent.find((s) => s.to === PHONES[0] && s.channel === "sms")!;
  const { req, res, out } = twilioRequest(first.urls[0]!, { MessageSid: first.sid, MessageStatus: "sent" });
  await messageStatusWebhook(w.webhooks, req, res);
  assert.equal(out.statusCode, 204);
  let a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.status, "queued", "the newer claim is still unanswered");
  assert.equal(a["sms-0"]?.submitted, false);
  assert.equal(a["sms-0"]?.uncertain, true, "an earlier send reached Twilio: they may have the alert");

  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  await advance(w.deps, task);
  assert.deepEqual(events, ["alert sms 1 timed out"], "no all-clear while the newer request may still send");
  releaseB();
  await second;
  await advance(w.deps, task);
  assert.deepEqual(events, ["alert sms 1 timed out", "alert sms 2 returned", "clear sms"]);
  a = await attempts(owner, request.id);
  assert.equal(a["sms-0"]?.providerSid, w.telephony.to(PHONES[0]!, "sms")[1]!.sid, "the newer claim keeps its own SID");
});
