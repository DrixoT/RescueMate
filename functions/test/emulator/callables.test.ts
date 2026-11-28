import assert from "node:assert/strict";
import { test } from "node:test";
import * as callables from "../../src/callables";
import { advance } from "../../src/dispatch";
import { HOUR, MINUTE } from "../../src/state";
import { armRequest, db, emergency, uid, world } from "./helpers";

test("arm is idempotent: same id returns the same emergency and schedules nothing new", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  const first = await callables.armEmergency(w.deps, owner, request);
  assert.deepEqual(first, { id: request.id, status: "armed", deadline: request.deadline });
  const again = await callables.armEmergency(w.deps, owner, { ...request, deadline: request.deadline + MINUTE });
  assert.deepEqual(again, first);
  const limits = (await db.doc(`users/${owner}/private/limits`).get()).data();
  assert.equal(limits?.arms.length, 1, "a repeat does not count against the limit");
  assert.equal(w.scheduled.filter((s) => s.name === "deadline").length, 2, "repeat re-enqueues; Cloud Tasks dedupes by id");
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.status, "armed");
  assert.equal(stored?.nextCheckAt, request.deadline);
  assert.equal("contacts" in (stored ?? {}), false, "contacts stay in the private document");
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
  await assert.rejects(callables.armEmergency(w.deps, owner, armRequest(w.clock)), { code: "resource-exhausted" });
  let armed = 3;
  while (armed < 10) {
    w.clock.tick(HOUR + 1);
    for (let i = 0; i < 3 && armed < 10; i++, armed++) await callables.armEmergency(w.deps, owner, armRequest(w.clock));
  }
  w.clock.tick(HOUR + 1);
  await assert.rejects(callables.armEmergency(w.deps, owner, armRequest(w.clock)), { code: "resource-exhausted" });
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
  await assert.rejects(callables.cancelEmergency(w.deps, owner, { id: request.id }), {
    code: "failed-precondition", message: /already being alerted/,
  });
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
      assert.equal((cancel.reason as { code?: string }).code, "failed-precondition");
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
  await assert.rejects(callables.alertNow(w.deps, owner, { id: other.id }), { code: "failed-precondition" });
});

test("unknown or foreign emergencies are not-found", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  await assert.rejects(callables.cancelEmergency(w.deps, uid(), { id: request.id }), { code: "not-found" });
});

test("location updates while armed or alerting, not after", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  const location = { latitude: 40.7128, longitude: -74.006 };
  await callables.updateEmergencyLocation(w.deps, owner, { id: request.id, location });
  assert.deepEqual((await emergency(owner, request.id))?.location, location);
  await assert.rejects(
    callables.updateEmergencyLocation(w.deps, owner, { id: request.id, location: { latitude: 0, longitude: 0 } }),
    { code: "invalid-argument" });
  await callables.cancelEmergency(w.deps, owner, { id: request.id });
  await assert.rejects(callables.updateEmergencyLocation(w.deps, owner, { id: request.id, location }),
    { code: "failed-precondition" });
});

test("resolve needs alerting, and sends one all-clear per alerted contact", async () => {
  const w = world();
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  await assert.rejects(callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" }),
    { code: "failed-precondition" });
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
  await assert.rejects(callables.deleteUserData(w.deps, b, { anything: 1 }), { code: "invalid-argument" });
  assert.deepEqual(await callables.deleteUserData(w.deps, b, {}), { deleted: true });
  assert.equal((await db.collection(`users/${b}/emergencies`).get()).size, 0);
  assert.equal((await db.collection(`users/${b}/devices`).get()).size, 0);
  assert.equal((await db.collection("smsRoutes").where("uid", "==", b).get()).size, 0);
});

test("conversation tokens are rate limited per user", async () => {
  const w = world();
  const owner = uid();
  for (let i = 0; i < 10; i++) await callables.takeConversationSlot(w.deps, owner, undefined);
  await assert.rejects(callables.takeConversationSlot(w.deps, owner, {}), { code: "resource-exhausted" });
  await assert.rejects(callables.takeConversationSlot(w.deps, uid(), { agentId: "x" }), { code: "invalid-argument" });
});
