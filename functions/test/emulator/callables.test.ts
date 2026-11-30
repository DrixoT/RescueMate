import assert from "node:assert/strict";
import { test } from "node:test";
import * as callables from "../../src/callables";
import { advance } from "../../src/dispatch";
import { readFileSync } from "node:fs";
import { assertFails, assertSucceeds, initializeTestEnvironment } from "@firebase/rules-unit-testing";
import { Timestamp, deleteDoc, doc, getDoc, serverTimestamp, setDoc } from "firebase/firestore";
import { HttpsError } from "firebase-functions/v2/https";
import { HOUR, MINUTE, RETENTION, SECOND } from "../../src/state";
import { ts } from "../../src/store";
import { callStatusWebhook, voiceWebhook } from "../../src/webhooks";
import {
  PHONES, armRequest, attempts, db, dbWith, emergency, phoneProgress, twilioRequest, uid, withQuery, world,
} from "./helpers";

/** Checks a refusal's code, contract reason and, optionally, its message and status. */
const refused = (code: string, reason: string, message?: RegExp | string, status?: string) =>
  (error: HttpsError) => {
    assert.equal(error.code, code);
    assert.equal((error.details as { reason?: string }).reason, reason);
    if (typeof message === "string") assert.equal(error.message, message);
    else if (message) assert.match(error.message, message);
    if (status) assert.equal((error.details as { status?: string }).status, status);
    return true;
  };

test("arm is idempotent: same id returns the same emergency and schedules nothing new", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  const first = await callables.armEmergency(w.deps, owner, request);
  assert.deepEqual(first, { id: request.id, status: "armed", deadline: request.deadline });
  const again = await callables.armEmergency(w.deps, owner, { ...request, deadline: request.deadline + MINUTE });
  assert.deepEqual(again, first);
  const limits = (await db.doc(`limits/${owner}`).get()).data();
  assert.equal(limits?.arms.length, 1, "a repeat does not count against the limit");
  assert.equal(w.scheduled.filter((s) => s.name === "deadline").length, 2, "repeat re-enqueues; Cloud Tasks dedupes by id");
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.status, "armed");
  assert.equal(stored?.nextCheckAt, request.deadline);
  assert.equal("contacts" in (stored ?? {}), false, "contacts stay in the private document");
});

test("arming shares the medical details only when a contact is linked and details were sent", async () => {
  const w = world();
  const owner = uid();
  const shared = (id: string) => db.doc(`users/${owner}/emergencies/${id}/shared/medical`).get();
  const linked = armRequest(w.clock);
  linked.contacts[0] = { ...linked.contacts[0]!, uid: uid() } as typeof linked.contacts[number];
  await callables.armEmergency(w.deps, owner, linked);
  assert.deepEqual((await shared(linked.id)).data(), linked.person.medical);
  const unlinked = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, unlinked);
  assert.equal((await shared(unlinked.id)).exists, false, "nobody could read it");
  const silent = armRequest(w.clock, { person: { name: "Sam" } });
  silent.contacts[0] = { ...silent.contacts[0]!, uid: uid() } as typeof silent.contacts[number];
  await callables.armEmergency(w.deps, owner, silent);
  assert.equal((await shared(silent.id)).exists, false, "sharing is off");
});

test("the same id under another user is a separate emergency", async () => {
  const w = world();
  const request = armRequest(w.clock);
  const [a, b] = [uid(), uid()];
  await callables.armEmergency(w.deps, a, request);
  await callables.armEmergency(w.deps, b, request);
  assert.equal((await emergency(a, request.id))?.ownerUid, a);
  assert.equal((await emergency(b, request.id))?.ownerUid, b);
  const names = new Set(w.scheduled.map((s) => `${s.task.uid}/${s.task.id}`));
  assert.equal(names.size, 2);
});

test("rate limit: the 4th emergency in an hour and the 11th in a day are refused", async () => {
  const w = world();
  const owner = uid();
  for (let i = 0; i < 3; i++) await callables.armEmergency(w.deps, owner, armRequest(w.clock));
  await assert.rejects(callables.armEmergency(w.deps, owner, armRequest(w.clock)), refused("resource-exhausted", "rate-limited"));
  let armed = 3;
  while (armed < 10) {
    w.clock.tick(HOUR + 1);
    for (let i = 0; i < 3 && armed < 10; i++, armed++) await callables.armEmergency(w.deps, owner, armRequest(w.clock));
  }
  w.clock.tick(HOUR + 1);
  await assert.rejects(callables.armEmergency(w.deps, owner, armRequest(w.clock)), refused("resource-exhausted", "rate-limited"));
});

test("cancel committed first: the deadline task finds it cancelled and sends nothing", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  assert.equal((await callables.cancelEmergency(w.deps, owner, { id: request.id })).status, "cancelled");
  assert.equal((await callables.cancelEmergency(w.deps, owner, { id: request.id })).status, "cancelled", "idempotent");
  w.clock.tick(2 * MINUTE);
  await advance(w.deps, { uid: owner, id: request.id });
  assert.equal((await emergency(owner, request.id))?.status, "cancelled");
  assert.equal(w.telephony.sent.length, 0);
  assert.ok((await emergency(owner, request.id))?.expiresAt, "cancelled emergencies get a TTL");
});

test("deadline committed first: cancel fails cleanly and contacts are alerted", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  w.clock.tick(2 * MINUTE);
  await advance(w.deps, { uid: owner, id: request.id });
  await assert.rejects(callables.cancelEmergency(w.deps, owner, { id: request.id }),
    refused("failed-precondition", "already-alerting", /already being alerted/, "alerting"));
  assert.equal((await emergency(owner, request.id))?.status, "alerting");
  assert.equal(w.telephony.to(request.contacts[0]!.phone, "sms").length, 1);
});

test("cancel racing the deadline: exactly one wins, and the outcome is consistent", async () => {
  for (let round = 0; round < 5; round++) {
    const w = world();
    const owner = uid();
    const request = armRequest(w.clock);
    await callables.armEmergency(w.deps, owner, request);
    w.clock.tick(2 * MINUTE);
    const [cancel] = await Promise.allSettled([
      callables.cancelEmergency(w.deps, owner, { id: request.id }),
      advance(w.deps, { uid: owner, id: request.id }),
    ]);
    const status = (await emergency(owner, request.id))?.status;
    if (cancel.status === "fulfilled") {
      assert.equal(status, "cancelled");
      assert.equal(w.telephony.sent.length, 0, "a winning cancel means nobody is contacted");
    } else {
      assert.equal((cancel.reason as { details?: { reason?: string } }).details?.reason, "already-alerting");
      assert.equal(status, "alerting");
    }
  }
});

test("alertNow skips the countdown, is idempotent, and is refused after cancel", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock, { deadline: w.clock.now + 10 * MINUTE });
  await callables.armEmergency(w.deps, owner, request);
  assert.equal((await callables.alertNow(w.deps, owner, { id: request.id })).status, "alerting");
  assert.equal((await callables.alertNow(w.deps, owner, { id: request.id })).status, "alerting");
  assert.equal(w.scheduled.filter((s) => s.name === "now").length, 1);
  await advance(w.deps, { uid: owner, id: request.id });
  assert.equal(w.telephony.to(request.contacts[0]!.phone, "call").length, 1);

  const other = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, other);
  await callables.cancelEmergency(w.deps, owner, { id: other.id });
  await assert.rejects(callables.alertNow(w.deps, owner, { id: other.id }), refused("failed-precondition", "already-ended"));
});

test("unknown or foreign emergencies are not-found", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  await assert.rejects(callables.cancelEmergency(w.deps, uid(), { id: request.id }), refused("not-found", "not-found"));
});

test("location updates while armed or alerting, not after", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  const location = { latitude: 40.7128, longitude: -74.006 };
  await callables.updateEmergencyLocation(w.deps, owner, { id: request.id, location });
  assert.deepEqual((await emergency(owner, request.id))?.location, { ...location, at: ts(w.clock.now) });
  await assert.rejects(
    callables.updateEmergencyLocation(w.deps, owner, { id: request.id, location: { latitude: 0, longitude: 0 } }),
    refused("invalid-argument", "invalid"));
  await callables.cancelEmergency(w.deps, owner, { id: request.id });
  await assert.rejects(callables.updateEmergencyLocation(w.deps, owner, { id: request.id, location }),
    refused("failed-precondition", "already-ended"));
});

test("resolve needs alerting, and sends one all-clear per alerted contact", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  await assert.rejects(callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" }),
    refused("failed-precondition", "not-alerted"));
  await callables.alertNow(w.deps, owner, { id: request.id });
  await advance(w.deps, { uid: owner, id: request.id });
  const resolved = await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  assert.equal(resolved.status, "resolved");
  assert.equal(resolved.outcome, "safe");
  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  await advance(w.deps, { uid: owner, id: request.id });
  await advance(w.deps, { uid: owner, id: request.id });
  for (const { phone } of request.contacts) {
    const texts = w.telephony.to(phone, "sms").filter((s) => /marked themselves safe/.test(s.body ?? ""));
    assert.equal(texts.length, 1, phone);
  }
  const callsBefore = w.telephony.sent.filter((s) => s.channel === "call").length;
  w.clock.tick(5 * MINUTE);
  await advance(w.deps, { uid: owner, id: request.id });
  assert.equal(w.telephony.sent.filter((s) => s.channel === "call").length, callsBefore, "no calls after resolve");
});

test("registerDevice moves a token between accounts; deleteMyData removes everything", async () => {
  const w = world();
  const [a, b] = [uid(), uid()];
  const token = `fcm-${"x".repeat(40)}`;
  const { deviceId } = await callables.registerDevice(w.deps, a, { platform: "ios", token });
  await callables.registerDevice(w.deps, b, { platform: "ios", token });
  assert.equal((await db.doc(`users/${a}/devices/${deviceId}`).get()).exists, false);
  assert.equal((await db.doc(`users/${b}/devices/${deviceId}`).get()).exists, true);

  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, b, request);
  await callables.alertNow(w.deps, b, { id: request.id });
  await advance(w.deps, { uid: b, id: request.id });
  assert.ok((await db.collection("smsRoutes").where("uid", "==", b).get()).size > 0);
  await assert.rejects(callables.deleteUserData(w.deps, b, { anything: 1 }), refused("invalid-argument", "invalid"));
  assert.deepEqual(await callables.deleteUserData(w.deps, b, {}), { deleted: true });
  assert.equal((await db.collection(`users/${b}/emergencies`).get()).size, 0);
  assert.equal((await db.collection(`users/${b}/devices`).get()).size, 0);
  assert.equal((await db.collection("smsRoutes").where("uid", "==", b).get()).size, 0);
});

test("conversation tokens are rate limited per user", async () => {
  const w = world();
  const owner = uid();
  for (let i = 0; i < 10; i++) await callables.takeConversationSlot(w.deps, owner, undefined);
  await assert.rejects(callables.takeConversationSlot(w.deps, owner, {}), refused("resource-exhausted", "rate-limited"));
  await assert.rejects(callables.takeConversationSlot(w.deps, uid(), { agentId: "x" }), refused("invalid-argument", "invalid"));
});

test("a late first arm is created alerting and dispatched at once", async () => {
  for (const age of [2 * MINUTE, 5 * HOUR + 59 * MINUTE]) {
    const w = world();
    const owner = uid();
    const request = armRequest(w.clock, { deadline: w.clock.now - age });
    const armed = await callables.armEmergency(w.deps, owner, request);
    assert.equal(armed.status, "alerting", `deadline ${age} ms ago`);
    assert.deepEqual(w.scheduled.map((s) => s.name), ["now"]);
    const stored = await emergency(owner, request.id);
    assert.equal(stored?.status, "alerting");
    assert.ok(stored?.alertingAt);
    assert.equal(stored?.nextCheckAt, w.clock.now, "the sweeper backs up the kick");
    await advance(w.deps, { uid: owner, id: request.id });
    assert.equal(w.telephony.to(request.contacts[0]!.phone, "sms").length, 1);
    assert.equal(w.telephony.to(request.contacts[0]!.phone, "call").length, 1);
  }
});

test("a retry of a late arm returns the same emergency without a second dispatch", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock, { deadline: w.clock.now - 3 * MINUTE });
  const first = await callables.armEmergency(w.deps, owner, request);
  await advance(w.deps, { uid: owner, id: request.id });
  w.clock.tick(30_000);
  const again = await callables.armEmergency(w.deps, owner, request);
  assert.deepEqual(again, first);
  assert.equal(w.scheduled.filter((s) => s.name === "now" || s.name === "deadline").length, 1);
  await advance(w.deps, { uid: owner, id: request.id });
  assert.equal(w.telephony.to(request.contacts[0]!.phone, "sms").length, 1);
  assert.equal(w.telephony.to(request.contacts[0]!.phone, "call").length, 1);
  assert.equal(Object.keys(await attempts(owner, request.id)).filter((k) => k.startsWith("sms-")).length, 3);
  const limits = (await db.doc(`limits/${owner}`).get()).data();
  assert.equal(limits?.arms.length, 1);
  // Even once its deadline is over 6 hours old, the existing one is returned.
  w.clock.tick(7 * HOUR);
  assert.deepEqual(await callables.armEmergency(w.deps, owner, request), first);
});

test("a first arm over 6 hours late is refused as too-old and stores nothing", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock, { deadline: w.clock.now - 6 * HOUR - MINUTE });
  await assert.rejects(callables.armEmergency(w.deps, owner, request),
    refused("failed-precondition", "too-old", "This emergency is too old to alert. Start a new one."));
  assert.equal(await emergency(owner, request.id), undefined);
  assert.equal(w.scheduled.length, 0);
  assert.equal((await db.doc(`limits/${owner}`).get()).exists, false);
});

test("late arms still count against the rate limit", async () => {
  const w = world();
  const owner = uid();
  for (let i = 0; i < 3; i++) {
    await callables.armEmergency(w.deps, owner, armRequest(w.clock, { deadline: w.clock.now - MINUTE }));
  }
  await assert.rejects(callables.armEmergency(w.deps, owner, armRequest(w.clock, { deadline: w.clock.now - MINUTE })),
    refused("resource-exhausted", "rate-limited"));
});

test("every state-machine refusal has a stable reason", async () => {
  const w = world();
  const owner = uid();
  const make = async () => {
    w.clock.tick(HOUR + 1); // stay under the arm limit
    const request = armRequest(w.clock);
    await callables.armEmergency(w.deps, owner, request);
    return request.id;
  };
  const alerting = await make();
  await callables.alertNow(w.deps, owner, { id: alerting });
  await assert.rejects(callables.cancelEmergency(w.deps, owner, { id: alerting }),
    refused("failed-precondition", "already-alerting"));

  const resolved = await make();
  await callables.alertNow(w.deps, owner, { id: resolved });
  await callables.resolveEmergency(w.deps, owner, { id: resolved, outcome: "safe" });
  for (const call of [callables.cancelEmergency, callables.updateEmergencyLocation]) {
    await assert.rejects(call(w.deps, owner, { id: resolved, location: { latitude: 1, longitude: 1 } }),
      refused("failed-precondition", "already-ended"));
  }

  const cancelled = await make();
  await callables.cancelEmergency(w.deps, owner, { id: cancelled });
  await assert.rejects(callables.resolveEmergency(w.deps, owner, { id: cancelled, outcome: "safe" }),
    refused("failed-precondition", "already-ended"));

  const failed = await make();
  await callables.alertNow(w.deps, owner, { id: failed });
  w.telephony.script = () => ({ ok: false, kind: "rejected", code: 21211 });
  for (let i = 0; i < 3; i++) await advance(w.deps, { uid: owner, id: failed });
  assert.equal((await emergency(owner, failed))?.status, "failed");
  await assert.rejects(callables.cancelEmergency(w.deps, owner, { id: failed }), refused("failed-precondition", "already-ended"));
});

test("the callable guard refuses without auth or App Check and hides unexpected errors", async () => {
  const ok = async () => "ok";
  await assert.rejects(callables.guarded({ data: {} }, true, ok), refused("unauthenticated", "unauthenticated"));
  await assert.rejects(callables.guarded({ auth: { uid: "u" }, data: {} }, true, ok), refused("unauthenticated", "app-check"));
  assert.equal(await callables.guarded({ auth: { uid: "u" }, data: {} }, false, ok), "ok");
  assert.equal(await callables.guarded({ auth: { uid: "u" }, app: {}, data: {} }, true, ok), "ok");
  const leaky = async () => { throw Object.assign(new Error("+14155552671 is not valid"), { code: 21211 }); };
  await assert.rejects(callables.guarded({ auth: { uid: "u" }, app: {}, data: {} }, true, leaky), (error: HttpsError) => {
    assert.deepEqual([error.code, error.details], ["internal", { reason: "internal" }]);
    assert.doesNotMatch(error.message, /\+1415/);
    return true;
  });
  const bare = async () => { throw new HttpsError("internal", "no reason"); };
  await assert.rejects(callables.guarded({ auth: { uid: "u" }, app: {}, data: {} }, true, bare),
    refused("internal", "internal"));
});

test("a cancel that overtakes its own arm stops that arm from ever alerting", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await assert.rejects(callables.cancelEmergency(w.deps, owner, { id: request.id }), refused("not-found", "not-found"));
  await assert.rejects(callables.armEmergency(w.deps, owner, request), refused("failed-precondition", "already-ended"));
  assert.equal(await emergency(owner, request.id), undefined, "the late arm stores nothing");
  assert.equal(w.scheduled.length, 0, "and schedules nothing");
  assert.equal(w.telephony.sent.length, 0);
});

test("an all-clear that overtakes a late arm stops that arm too, even past its deadline", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await assert.rejects(callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" }), refused("not-found", "not-found"));
  w.clock.now = request.deadline + MINUTE;
  await assert.rejects(callables.armEmergency(w.deps, owner, request), refused("failed-precondition", "already-ended"));
  assert.equal(w.telephony.sent.length, 0);
});

test("an unknown id does not block another user's or another emergency's arm", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await assert.rejects(callables.cancelEmergency(w.deps, uid(), { id: request.id }), refused("not-found", "not-found"));
  await assert.rejects(callables.alertNow(w.deps, owner, { id: request.id }), refused("not-found", "not-found"));
  assert.equal((await callables.armEmergency(w.deps, owner, request)).status, "armed");
});

test("a repeat arm whose deadline has passed alerts now instead of waiting for the first deadline", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  // The phone never saw that reply; the person taps Alert now and the phone re-sends the arm, due now.
  const again = await callables.armEmergency(w.deps, owner, { ...request, deadline: w.clock.now });
  assert.equal(again.status, "alerting");
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.status, "alerting");
  assert.equal(stored?.nextCheckAt, w.clock.now);
  assert.equal(w.scheduled.filter((s) => s.name === "now").length, 1);
  const third = await callables.armEmergency(w.deps, owner, { ...request, deadline: w.clock.now });
  assert.equal(third.status, "alerting");
  assert.equal(w.scheduled.filter((s) => s.name === "now").length, 1, "a further repeat dispatches nothing new");
});

test("deletedOrDisabledUserCannotSpendWithAnUnexpiredJWT", async () => {
  // The callable runtime verifies the JWT without checking revocation; the guard asks about the account.
  const auth = { uid: "u", token: { auth_time: 1_700_000_000 } };
  let ran = 0;
  const spend = async () => { ran++; return "sent"; };
  await assert.rejects(callables.guarded({ auth, app: {}, data: {} }, true, spend, async () => false),
    refused("unauthenticated", "unauthenticated"));
  assert.equal(ran, 0, "nothing runs for a deleted, disabled or revoked account");
  assert.equal(await callables.guarded({ auth, app: {}, data: {} }, true, spend, async () => true), "sent");
  const down = async () => { throw new Error("auth backend unavailable"); };
  await assert.rejects(callables.guarded({ auth, app: {}, data: {} }, true, spend, down),
    refused("unavailable", "unavailable"));
  assert.equal(ran, 1, "voice, devices and deletion need a confirmed live account");
  assert.equal(await callables.guarded({ auth, app: {}, data: {} }, true, spend, down, true), "sent",
    "an Auth outage never blocks an alarm; the JWT itself was verified");

  // Deleting the data neither resets the budget nor lets a still-valid token arm again.
  const w = world();
  const owner = uid();
  for (let i = 0; i < 3; i++) await callables.armEmergency(w.deps, owner, armRequest(w.clock));
  await callables.deleteUserData(w.deps, owner, {});
  await assert.rejects(callables.armEmergency(w.deps, owner, armRequest(w.clock)), refused("unauthenticated", "unauthenticated"));
  await assert.rejects(callables.takeConversationSlot(w.deps, owner, {}), refused("unauthenticated", "unauthenticated"),
    "no voice spending while the account is being erased");
  assert.equal((await db.doc(`limits/${owner}`).get()).data()?.arms.length, 3, "the budget outlives the account data");
  assert.equal((await db.collection(`users/${owner}/emergencies`).get()).size, 0);

  // An arm racing the deletion either lands first and is erased, or is refused.
  for (let round = 0; round < 3; round++) {
    const racer = uid();
    await Promise.allSettled([
      callables.armEmergency(w.deps, racer, armRequest(w.clock)),
      callables.deleteUserData(w.deps, racer, {}),
    ]);
    assert.equal((await db.collection(`users/${racer}/emergencies`).get()).size, 0, "nothing survives the deletion");
  }
});

test("aCancelThatFindsTheEmergencyArmedCancelsItWhateverTheClockSays", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  // The deadline passes; its task is late. The person's own "I'm OK" arrives first and wins.
  w.clock.now = request.deadline + 30_000;
  assert.equal((await callables.cancelEmergency(w.deps, owner, { id: request.id })).status, "cancelled");
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.status, "cancelled");
  assert.equal(stored?.nextCheckAt, undefined);
  assert.ok(!w.scheduled.some((s) => s.name === "now"), "nothing is dispatched");
  await advance(w.deps, { uid: owner, id: request.id });
  assert.equal(w.telephony.sent.length, 0, "nobody is alerted");
  assert.equal(w.push.sent.length, 0);
  assert.deepEqual(await attempts(owner, request.id), {});
  assert.equal((await callables.cancelEmergency(w.deps, owner, { id: request.id })).status, "cancelled", "a repeat is a no-op");
  // Once the deadline task has moved it to alerting, a cancel is refused and the phone marks safe.
  const late = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, late);
  w.clock.now = late.deadline;
  await advance(w.deps, { uid: owner, id: late.id });
  await assert.rejects(callables.cancelEmergency(w.deps, owner, { id: late.id }),
    refused("failed-precondition", "already-alerting", /already being alerted/, "alerting"));
});

test("deadlineThenResolveBeforeTheFirstDispatchSendsNothingAndFinishesTheProgress", async () => {
  for (const start of ["deadline", "alertNow", "lateArm"] as const) {
    const w = world();
    const owner = uid();
    const linked = uid();
    await db.doc(`users/${linked}/devices/d1`).set({ platform: "ios", token: "tok-live-0000000000000000" });
    const request = armRequest(w.clock, start === "lateArm" ? { deadline: w.clock.now - MINUTE } : {});
    request.contacts[0] = { ...request.contacts[0]!, uid: linked } as typeof request.contacts[number];
    await callables.armEmergency(w.deps, owner, request);
    const task = { uid: owner, id: request.id };
    if (start === "alertNow") await callables.alertNow(w.deps, owner, { id: request.id });
    if (start === "deadline") {
      // The deadline task moves it to alerting, then dies before claiming any contact.
      w.clock.now = request.deadline;
      let transactions = 0;
      const dies = { ...w.deps, db: dbWith({ runTransaction: (...args: Parameters<typeof db.runTransaction>) => {
        if (transactions++ > 0) throw new Error("worker died");
        return db.runTransaction(...args);
      } }) };
      await assert.rejects(advance(dies, task));
    }
    assert.equal((await emergency(owner, request.id))?.status, "alerting", start);
    assert.equal((await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" })).status, "resolved");
    for (let i = 0; i < 3; i++) {
      await advance(w.deps, task);
      w.clock.tick(10 * MINUTE);
    }
    assert.equal(w.telephony.sent.length, 0, `${start}: no alert starts after the resolve, and nobody gets an all-clear`);
    assert.equal(w.push.sent.length, 0, start);
    const progress = phoneProgress(await attempts(owner, request.id));
    assert.deepEqual(progress, { awaitsRecipients: false, hadNobodyToTell: true, allTerminal: true, unanswered: [] }, start);
    assert.equal((await emergency(owner, request.id))?.nextCheckAt, undefined, `${start}: nothing waits`);
  }
});

test("failedEmergencyCanBeResolvedAndSharedMedicalAccessEnds", async () => {
  const w = world();
  const owner = uid();
  const friend = uid();
  const request = armRequest(w.clock);
  request.contacts[0] = { ...request.contacts[0]!, uid: friend } as typeof request.contacts[number];
  await callables.armEmergency(w.deps, owner, request);
  await callables.alertNow(w.deps, owner, { id: request.id });
  w.telephony.script = () => ({ ok: false, kind: "rejected", code: 21211 });
  for (let i = 0; i < 3; i++) await advance(w.deps, { uid: owner, id: request.id });
  assert.equal((await emergency(owner, request.id))?.status, "failed");

  const [host, port] = process.env.FIRESTORE_EMULATOR_HOST!.split(":");
  const env = await initializeTestEnvironment({
    projectId: "demo-rescuemate",
    firestore: { rules: readFileSync(`${__dirname}/../../../../firestore.rules`, "utf8"), host, port: Number(port) },
  });
  try {
    const medical = doc(env.authenticatedContext(friend).firestore(), `users/${owner}/emergencies/${request.id}/shared/medical`);
    await assertSucceeds(getDoc(medical));
    const resolved = await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
    assert.equal(resolved.status, "resolved");
    await assertFails(getDoc(medical));
    await assertSucceeds(getDoc(doc(env.authenticatedContext(friend).firestore(), `users/${owner}/emergencies/${request.id}`)));
  } finally {
    await env.cleanup();
  }
  await advance(w.deps, { uid: owner, id: request.id });
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.status, "resolved");
  assert.equal(stored?.outcome, "safe");
  assert.equal(stored?.nextCheckAt, undefined, "nothing more to do");
  assert.equal(w.telephony.sent.filter((s) => /safe/.test(s.body ?? "")).length, 0,
    "no alert could have reached anyone, so nobody is told it is over");
});

test("oneUnsupportedSavedContactDoesNotSilenceTheValidCircle", async () => {
  const w = world();
  const owner = uid();
  const contacts = [
    { name: "Ana", phone: PHONES[0], relationship: "Friend" },
    { name: "Short", phone: "+1234567", relationship: "Friend" }, // passes the app's shape check only
    { name: "Hotline", phone: "+18005551234", relationship: "Work" }, // toll-free
    { name: "Ben", phone: PHONES[1], relationship: "Brother" },
  ];
  const request = armRequest(w.clock, { contacts });
  assert.equal((await callables.armEmergency(w.deps, owner, request)).status, "armed");
  const snapshot = (await db.doc(`users/${owner}/emergencies/${request.id}/private/dispatch`).get()).data();
  assert.deepEqual(snapshot?.contacts.map((c: { phone: string }) => c.phone), contacts.map((c) => c.phone),
    "every contact keeps its place, so attempts line up with the app's circle");
  assert.deepEqual(await attempts(owner, request.id), {}, "nothing shows during the countdown");

  w.clock.tick(2 * MINUTE);
  const task = { uid: owner, id: request.id };
  await advance(w.deps, task);
  const failedAsInvalid = async (channel: string) => {
    const a = await attempts(owner, request.id);
    for (const i of [1, 2]) {
      assert.equal(a[`${channel}-${i}`]?.status, "failed", `${channel}-${i}`);
      assert.equal(a[`${channel}-${i}`]?.failureReason, "This phone number is not valid.");
      assert.equal(a[`${channel}-${i}`]?.contactIndex, i);
    }
  };
  await failedAsInvalid("sms");
  assert.equal(w.telephony.to(PHONES[0]!, "sms").length, 1);
  assert.equal(w.telephony.to(PHONES[1]!, "sms").length, 1, "the valid circle is alerted");
  assert.ok(w.telephony.sent.every((s) => s.to === PHONES[0] || s.to === PHONES[1]), "no request to a bad number");
  const call = w.telephony.to(PHONES[0]!, "call")[0]!;
  const { req, res } = twilioRequest(call.urls[1]!, { CallSid: call.sid, CallStatus: "no-answer" });
  await callStatusWebhook(w.webhooks, req, res);
  await advance(w.deps, task);
  assert.equal(w.telephony.to(PHONES[1]!, "call").length, 1, "the call chain skips the bad numbers");
  await failedAsInvalid("call");
  assert.equal((await emergency(owner, request.id))?.status, "alerting");

  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  await advance(w.deps, task);
  assert.ok(w.telephony.sent.every((s) => s.to === PHONES[0] || s.to === PHONES[1]), "no all-clear to a bad number");

  // Refused only when nobody in the circle can be reached.
  await assert.rejects(callables.armEmergency(w.deps, uid(), armRequest(w.clock, { contacts: contacts.slice(1, 3) })),
    refused("invalid-argument", "invalid", "Invalid contact phone."));
});

test("lateRegisterCommitCannotResurrectSignedOutDevice: not after the account is deleted", async () => {
  const w = world();
  const token = `fcm-${"y".repeat(40)}`;
  const gone = uid();
  await callables.deleteUserData(w.deps, gone, {});
  await assert.rejects(callables.registerDevice(w.deps, gone, { platform: "ios", token }),
    refused("unauthenticated", "unauthenticated"));
  assert.equal((await db.collection(`users/${gone}/devices`).get()).size, 0);
  // A registration racing the deletion either lands first and is erased, or is refused.
  for (let round = 0; round < 3; round++) {
    const racer = uid();
    await Promise.allSettled([
      callables.registerDevice(w.deps, racer, { platform: "ios", token: `${token}${round}` }),
      callables.deleteUserData(w.deps, racer, {}),
    ]);
    assert.equal((await db.collection(`users/${racer}/devices`).get()).size, 0, "no device outlives the account");
  }
});

test("aHalfFailedDeletionBlocksTheStillLiveAccountOnlyWhileItCouldBeErasing", async () => {
  const w = world();
  const owner = uid();
  const token = `fcm-${"z".repeat(40)}`;
  // The barrier is written, then erasing fails: the Auth account is still there and the person is told so.
  const broken = { ...w.deps, db: dbWith({ recursiveDelete: async () => { throw new Error("erase failed"); } }) };
  await assert.rejects(callables.deleteUserData(broken, owner, {}));
  await assert.rejects(callables.armEmergency(w.deps, owner, armRequest(w.clock)), refused("unauthenticated", "unauthenticated"));
  w.clock.tick(11 * MINUTE);
  assert.equal((await callables.armEmergency(w.deps, owner, armRequest(w.clock))).status, "armed",
    "the live-account check, not the barrier, guards a deleted account from here on");
  await callables.registerDevice(w.deps, owner, { platform: "ios", token });
  await callables.takeConversationSlot(w.deps, owner, {});
});

test("anEmergencyRequestForAnotherAccountIsRefusedBeforeAnythingIsReadOrWritten", async () => {
  const w = world();
  const [a, b] = [uid(), uid()];
  const wrong = refused("failed-precondition", "wrong-account",
    "This emergency belongs to another account. Sign in with that account to send it.");
  const request = armRequest(w.clock);
  const location = { latitude: 40.7128, longitude: -74.006 };
  // A's request, sent with B's credential after the phone switched accounts underneath it.
  const calls = [
    () => callables.armEmergency(w.deps, b, { ...request, ownerUid: a }),
    () => callables.cancelEmergency(w.deps, b, { id: request.id, ownerUid: a }),
    () => callables.alertNow(w.deps, b, { id: request.id, ownerUid: a }),
    () => callables.updateEmergencyLocation(w.deps, b, { id: request.id, location, ownerUid: a }),
    () => callables.resolveEmergency(w.deps, b, { id: request.id, outcome: "safe", ownerUid: a }),
  ];
  for (const call of calls) await assert.rejects(call(), wrong);
  assert.equal(await emergency(b, request.id), undefined, "no emergency under B");
  assert.equal((await db.doc(`users/${b}/private/ended-${request.id}`).get()).exists, false, "no ended-early tombstone");
  assert.equal((await db.doc(`limits/${b}`).get()).exists, false, "no rate limit spent");
  assert.equal(w.scheduled.length, 0);

  // Naming the signed-in account works as before, and so does leaving it out (older apps).
  assert.equal((await callables.armEmergency(w.deps, a, { ...request, ownerUid: a })).status, "armed");
  assert.equal((await callables.updateEmergencyLocation(w.deps, a, { id: request.id, location, ownerUid: a })).status, "armed");
  assert.equal((await callables.alertNow(w.deps, a, { id: request.id })).status, "alerting");
  assert.equal((await callables.resolveEmergency(w.deps, a, { id: request.id, outcome: "safe", ownerUid: a })).status, "resolved");
  const other = armRequest(w.clock);
  await callables.armEmergency(w.deps, a, other);
  assert.equal((await callables.cancelEmergency(w.deps, a, { id: other.id, ownerUid: a })).status, "cancelled");
  await assert.rejects(callables.cancelEmergency(w.deps, a, { id: other.id, ownerUid: 7 }), refused("invalid-argument", "invalid"));
});

test("lateRegisterCommitCannotResurrectSignedOutDevice: after an ordinary sign-out", async () => {
  const w = world();
  const owner = uid();
  const token = `fcm-${"s".repeat(40)}`;
  const session = "sess_0123456789abcdef";
  const { deviceId } = await callables.registerDevice(w.deps, owner, { platform: "ios", token, session, ownerUid: owner });
  assert.equal((await db.doc(`users/${owner}/devices/${deviceId}`).get()).get("session"), session);

  // The app signs out through the real rules: the session tombstone first, then its device.
  const [host, port] = process.env.FIRESTORE_EMULATOR_HOST!.split(":");
  const env = await initializeTestEnvironment({
    projectId: "demo-rescuemate",
    firestore: { rules: readFileSync(`${__dirname}/../../../../firestore.rules`, "utf8"), host, port: Number(port) },
  });
  try {
    const phone = env.authenticatedContext(owner).firestore();
    await assertSucceeds(setDoc(doc(phone, `users/${owner}/signedOutSessions/${session}`),
      { at: serverTimestamp(), expiresAt: Timestamp.fromMillis(Date.now() + 30 * 24 * HOUR) }));
    await assertSucceeds(deleteDoc(doc(phone, `users/${owner}/devices/${deviceId}`)));
  } finally {
    await env.cleanup();
  }

  // A registration the phone gave up on (timed out) lands on the server afterwards.
  await assert.rejects(callables.registerDevice(w.deps, owner, { platform: "ios", token, session, ownerUid: owner }),
    refused("failed-precondition", "already-ended", "This sign-in has ended."));
  assert.equal((await db.collection(`users/${owner}/devices`).get()).size, 0, "the signed-out device stays gone");

  // The next sign-in has its own session, and older apps send none.
  await callables.registerDevice(w.deps, owner, { platform: "ios", token, session: "sess_fedcba9876543210", ownerUid: owner });
  await callables.registerDevice(w.deps, uid(), { platform: "ios", token: `${token}2` });
  for (const bad of ["short", "has space in it 1234", 42, "x".repeat(65)]) {
    await assert.rejects(callables.registerDevice(w.deps, owner, { platform: "ios", token, session: bad, ownerUid: owner }),
      refused("invalid-argument", "invalid"));
  }
});

test("registerDeviceRefusesARegistrationMeantForAnotherAccount", async () => {
  const w = world();
  const [a, b] = [uid(), uid()];
  const token = `fcm-${"o".repeat(40)}`;
  const { deviceId } = await callables.registerDevice(w.deps, a,
    { platform: "ios", token, session: "sess_aaaaaaaaaaaaaaaa", ownerUid: a });

  // The phone meant this for A, but the SDK attached B's credential: refused before any read or write.
  const sealed = dbWith(Object.fromEntries(["collection", "collectionGroup", "doc", "getAll", "runTransaction", "batch"]
    .map((key) => [key, () => { throw new Error(`touched the database via ${key}`); }])));
  await assert.rejects(callables.registerDevice({ ...w.deps, db: sealed }, b,
    { platform: "ios", token, session: "sess_bbbbbbbbbbbbbbbb", ownerUid: a }), refused("failed-precondition", "wrong-account"));
  await assert.rejects(callables.registerDevice(w.deps, b,
    { platform: "ios", token, session: "sess_bbbbbbbbbbbbbbbb", ownerUid: a }), refused("failed-precondition", "wrong-account"));
  assert.equal((await db.doc(`users/${a}/devices/${deviceId}`).get()).exists, true, "A's device is not deleted");
  assert.equal((await db.collection(`users/${b}/devices`).get()).size, 0, "nothing is written for B");

  // The modern contract (a session) must say whose sign-in it is.
  await assert.rejects(callables.registerDevice(w.deps, b, { platform: "ios", token, session: "sess_bbbbbbbbbbbbbbbb" }),
    refused("invalid-argument", "invalid"));
  await assert.rejects(callables.registerDevice(w.deps, b,
    { platform: "ios", token, session: "sess_bbbbbbbbbbbbbbbb", ownerUid: 7 }), refused("invalid-argument", "invalid"));
  assert.equal((await db.doc(`users/${a}/devices/${deviceId}`).get()).exists, true);
  assert.equal((await db.collection(`users/${b}/devices`).get()).size, 0);

  // Older apps send neither, and behave as before: the token moves to the caller.
  await callables.registerDevice(w.deps, b, { platform: "ios", token });
  assert.equal((await db.doc(`users/${a}/devices/${deviceId}`).get()).exists, false);
  assert.equal((await db.doc(`users/${b}/devices/${deviceId}`).get()).exists, true);
  await callables.registerDevice(w.deps, a, { platform: "ios", token, ownerUid: a });
  assert.equal((await db.doc(`users/${a}/devices/${deviceId}`).get()).exists, true);
});

test("everyStoredLocationCarriesWhenTheServerAcceptedThatFix", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  const armedAt = w.clock.now;
  await callables.armEmergency(w.deps, owner, request);
  let stored = await emergency(owner, request.id);
  assert.equal(stored?.location?.at?.toMillis(), armedAt, "set at arm");
  assert.equal(stored?.location?.latitude, request.location.latitude);

  w.clock.tick(20_000);
  const movedAt = w.clock.now;
  await callables.updateEmergencyLocation(w.deps, owner, { id: request.id, location: { latitude: 40.7128, longitude: -74.006 } });
  await callables.alertNow(w.deps, owner, { id: request.id });
  await advance(w.deps, { uid: owner, id: request.id });
  assert.equal((await emergency(owner, request.id))?.location?.at?.toMillis(), movedAt);

  // A contact responding later rewrites the emergency, not the fix: its age stays the fix's own.
  w.clock.tick(5 * MINUTE);
  const call = w.telephony.to(PHONES[0]!, "call")[0]!;
  const { req, res } = twilioRequest(withQuery(call.urls[0]!, { s: "g", r: "1" }), { Digits: "1" });
  await voiceWebhook(w.webhooks, req, res);
  stored = await emergency(owner, request.id);
  assert.ok(stored?.firstResponseAt, "the response was written");
  assert.equal(stored?.updatedAt?.toMillis(), w.clock.now);
  assert.equal(stored?.location?.at?.toMillis(), movedAt, "location.at is unchanged by the response write");

  const blind = armRequest(w.clock, { location: undefined });
  await callables.armEmergency(w.deps, owner, blind);
  assert.equal((await emergency(owner, blind.id))?.location, undefined, "no fix, no location");
});

test("everyAlertingEmergencyHasARetentionDeadlineFromWhenItsAlertStarted", async () => {
  const w = world();
  const routes: [string, (owner: string, request: ReturnType<typeof armRequest>) => Promise<void>][] = [
    ["deadline", async (owner, request) => {
      w.clock.tick(2 * MINUTE);
      await advance(w.deps, { uid: owner, id: request.id });
    }],
    ["alertNow", async (owner, request) => { await callables.alertNow(w.deps, owner, { id: request.id }); }],
    ["repeat arm", async (owner, request) => {
      w.clock.tick(2 * MINUTE);
      await callables.armEmergency(w.deps, owner, { ...request, deadline: w.clock.now - SECOND });
    }],
  ];
  for (const [via, start] of routes) {
    const owner = uid(); // each its own person: the arm budget is three an hour
    const request = armRequest(w.clock);
    await callables.armEmergency(w.deps, owner, request);
    assert.equal((await emergency(owner, request.id))?.expiresAt, undefined, "armed: nothing to retain yet");
    await start(owner, request);
    const stored = await emergency(owner, request.id);
    assert.equal(stored?.status, "alerting", via);
    assert.equal(stored?.expiresAt?.toMillis(), stored?.alertingAt?.toMillis() + RETENTION, via);
  }
  // Created alerting (the phone was offline through its countdown).
  const owner = uid();
  const late = armRequest(w.clock, { deadline: w.clock.now - 3 * MINUTE });
  await callables.armEmergency(w.deps, owner, late);
  const stored = await emergency(owner, late.id);
  assert.equal(stored?.expiresAt?.toMillis(), stored?.alertingAt?.toMillis() + RETENTION, "late arm");
});

test("aConversationSlotIsGivenBackWhenNoTokenCouldBeFetched", async () => {
  const w = world();
  const owner = uid();
  // Ten failed fetches would use up the hour's ten slots if they were kept.
  for (let i = 0; i < 10; i++) {
    const slot = await callables.takeConversationSlot(w.deps, owner, {});
    await callables.giveBackConversationSlot(w.deps, owner, slot);
  }
  await callables.takeConversationSlot(w.deps, owner, {});
  const log = (await db.doc(`limits/${owner}`).get()).get("tokens") as number[];
  assert.equal(log.length, 1, "only the slot that was used is counted");
});
