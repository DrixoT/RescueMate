import assert from "node:assert/strict";
import { test } from "node:test";
import * as callables from "../../src/callables";
import { advance } from "../../src/dispatch";
import { HOUR, MINUTE } from "../../src/state";
import { sha256, ts } from "../../src/store";
import { callStatusWebhook, messageStatusWebhook, smsReplyWebhook, voiceWebhook } from "../../src/webhooks";
import {
  BASE_URL, PHONES, armRequest, attempts, db, emergency, emergencyId, forgetReplyRoutes, twilioRequest, uid, withQuery, world,
} from "./helpers";

async function started() {
  const w = world();
  const owner = uid();
  await db.doc(`users/${owner}/devices/phone`).set({ platform: "ios", token: "owner-token-000000000000" });
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  await callables.alertNow(w.deps, owner, { id: request.id });
  await advance(w.deps, { uid: owner, id: request.id });
  const call = w.telephony.sent.find((s) => s.channel === "call")!;
  const sms = w.telephony.sent.find((s) => s.channel === "sms" && s.to === PHONES[1])!;
  return { w, owner, request, call, voiceUrl: call.urls[0]!, callStatusUrl: call.urls[1]!, smsStatusUrl: sms.urls[0]!, sms };
}

test("a bad or missing signature is rejected before anything is read", async () => {
  const { w, owner, request, voiceUrl, callStatusUrl } = await started();
  for (const [handler, url] of [[voiceWebhook, voiceUrl], [callStatusWebhook, callStatusUrl]] as const) {
    const { req, res, out } = twilioRequest(url, { CallStatus: "completed" }, "bm90IGEgc2lnbmF0dXJl");
    await handler(w.webhooks, req, res);
    assert.equal(out.statusCode, 403);
  }
  // Signed for one URL, replayed against another.
  const signedElsewhere = twilioRequest(`${BASE_URL}/twilioCallStatus?x=1`, { CallStatus: "completed" });
  const { req, res, out } = twilioRequest(callStatusUrl, { CallStatus: "completed" },
    signedElsewhere.req.get("X-Twilio-Signature"));
  await callStatusWebhook(w.webhooks, req, res);
  assert.equal(out.statusCode, 403);
  assert.equal((await attempts(owner, request.id))["call-0"]?.status, "calling");
});

test("a correctly signed request with the wrong token or attempt is rejected", async () => {
  const { w, owner, request, callStatusUrl } = await started();
  for (const patch of <Record<string, string>[]>[
    { t: "A".repeat(32) }, { a: "call-1" }, { a: "sms-0" }, { e: "00000000-0000-4000-8000-000000000000" }, { u: uid() },
  ]) {
    const { req, res, out } = twilioRequest(withQuery(callStatusUrl, patch), { CallStatus: "completed", CallSid: "CAx" });
    await callStatusWebhook(w.webhooks, req, res);
    assert.equal(out.statusCode, 403, JSON.stringify(patch));
  }
  assert.equal((await attempts(owner, request.id))["call-0"]?.status, "calling");
});

test("pressing 1 marks the contact reached, pushes the owner once, and never resolves", async () => {
  const { w, owner, request, voiceUrl } = await started();
  const answered = twilioRequest(voiceUrl, { CallSid: "x", From: "+15005550006" });
  await voiceWebhook(w.webhooks, answered.req, answered.res);
  assert.equal(answered.out.contentType, "text/xml");
  assert.match(answered.out.body, /<Gather[^>]*numDigits="1"/);
  assert.match(answered.out.body, /Penicillin/, "the shared medical details are spoken");
  const action = /action="([^"]+)"/.exec(answered.out.body)![1]!.replace(/&amp;/g, "&");

  for (let i = 0; i < 2; i++) {
    const press = twilioRequest(action, { Digits: "1" });
    await voiceWebhook(w.webhooks, press.req, press.res);
    assert.match(press.out.body, /will be told you are responding/);
  }
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.status, "alerting", "only the owner can resolve");
  assert.equal(stored?.respondingContactIndex, 0);
  assert.equal((await attempts(owner, request.id))["call-0"]?.status, "reached");
  assert.equal(w.scheduled.filter((s) => s.name === "call-0-reached").length, 1, "a replay is a no-op");

  await advance(w.deps, { uid: owner, id: request.id });
  await advance(w.deps, { uid: owner, id: request.id });
  assert.equal(w.push.sent.filter((p) => p.message.data.kind === "emergencyResponse").length, 1);

  // The call ending afterwards cannot undo "reached"; nobody else is called.
  const done = twilioRequest(withQuery(voiceUrl, {}).replace("twilioVoice", "twilioCallStatus"),
    { CallStatus: "completed", CallSid: w.telephony.sent.find((s) => s.channel === "call")!.sid });
  await callStatusWebhook(w.webhooks, done.req, done.res);
  assert.equal((await attempts(owner, request.id))["call-0"]?.status, "reached");
  w.clock.tick(2 * MINUTE);
  await advance(w.deps, { uid: owner, id: request.id });
  assert.equal(w.telephony.sent.filter((s) => s.channel === "call").length, 1);
});

test("9 repeats the message; after two silent repeats the call says goodbye", async () => {
  const { w, voiceUrl } = await started();
  const nine = twilioRequest(withQuery(voiceUrl, { s: "g", r: "1" }), { Digits: "9" });
  await voiceWebhook(w.webhooks, nine.req, nine.res);
  assert.match(nine.out.body, /<Gather/);
  const quiet = twilioRequest(withQuery(voiceUrl, { s: "g", r: "2" }), {});
  await voiceWebhook(w.webhooks, quiet.req, quiet.res);
  assert.match(quiet.out.body, /<Gather/);
  const done = twilioRequest(withQuery(voiceUrl, { s: "g", r: "3" }), {});
  await voiceWebhook(w.webhooks, done.req, done.res);
  assert.match(done.out.body, /<Hangup/);
});

test("message status moves only forward and replays are no-ops", async () => {
  const { w, owner, request, smsStatusUrl, sms } = await started();
  const post = async (MessageStatus: string, extra: Record<string, string> = {}) => {
    const { req, res, out } = twilioRequest(smsStatusUrl, { MessageSid: sms.sid, MessageStatus, ...extra });
    await messageStatusWebhook(w.webhooks, req, res);
    return out.statusCode;
  };
  assert.equal(await post("sent"), 204);
  assert.equal((await attempts(owner, request.id))["sms-1"]?.status, "texted");
  await post("delivered");
  await post("delivered");
  await post("sent");
  assert.equal((await attempts(owner, request.id))["sms-1"]?.status, "delivered");
  // A callback naming a different message on this URL is ignored.
  await post("failed", { MessageSid: "SMother", ErrorCode: "30003" });
  assert.equal((await attempts(owner, request.id))["sms-1"]?.status, "delivered");
});

test("an undelivered text records a safe reason", async () => {
  const { w, owner, request, smsStatusUrl, sms } = await started();
  const { req, res } = twilioRequest(smsStatusUrl, { MessageSid: sms.sid, MessageStatus: "undelivered", ErrorCode: "30006" });
  await messageStatusWebhook(w.webhooks, req, res);
  const a = (await attempts(owner, request.id))["sms-1"];
  assert.equal(a?.status, "failed");
  assert.equal(a?.failureReason, "This number cannot receive texts.");
});

test("an SMS reply from the contact marks them reached; strangers and STOP do nothing", async () => {
  await forgetReplyRoutes();
  const { w, owner, request } = await started();
  const url = `${BASE_URL}/twilioSmsReply`;
  const reply = async (From: string, Body: string) => {
    const { req, res, out } = twilioRequest(url, { From, Body, MessageSid: "SMin" });
    await smsReplyWebhook(w.webhooks, req, res);
    return out;
  };
  const stranger = await reply("+12125550123", "on my way");
  assert.doesNotMatch(stranger.body, /<Message/);
  const stop = await reply(PHONES[2]!, "STOP");
  assert.doesNotMatch(stop.body, /<Message/);
  assert.equal((await attempts(owner, request.id))["sms-2"]?.status, "queued");

  const first = await reply(PHONES[2]!, "On my way!");
  assert.match(first.body, /<Message>Thank you\. Sam has been told you are responding\.<\/Message>/);
  const again = await reply(PHONES[2]!, "On my way!");
  assert.doesNotMatch(again.body, /<Message/, "a replay does not text back again");
  assert.equal((await attempts(owner, request.id))["sms-2"]?.status, "reached");
  const stored = await emergency(owner, request.id);
  assert.equal(stored?.respondingContactIndex, 2);
  assert.equal(stored?.status, "alerting");

  const unsigned = twilioRequest(url, { From: PHONES[1]!, Body: "hi" }, "bm9wZQ==");
  await smsReplyWebhook(w.webhooks, unsigned.req, unsigned.res);
  assert.equal(unsigned.out.statusCode, 403);
});

test("a call answered after the owner is safe says so and offers nothing", async () => {
  const { w, owner, request, voiceUrl } = await started();
  await callables.resolveEmergency(w.deps, owner, { id: request.id, outcome: "safe" });
  const { req, res, out } = twilioRequest(voiceUrl, {});
  await voiceWebhook(w.webhooks, req, res);
  assert.match(out.body, /marked themselves safe/);
  assert.doesNotMatch(out.body, /<Gather/);
  w.clock.tick(MINUTE);
});

test("sharedContactReplyCannotAcknowledgeTheWrongConcurrentEmergency", async () => {
  await forgetReplyRoutes();
  const w = world();
  const shared = [{ name: "Ana", phone: PHONES[0], relationship: "Friend" }];
  const alerting = async (name: string) => {
    const owner = uid();
    const request = armRequest(w.clock, { contacts: shared, person: { name }, deadline: w.clock.now - MINUTE });
    await callables.armEmergency(w.deps, owner, request);
    await advance(w.deps, { uid: owner, id: request.id });
    return { owner, id: request.id };
  };
  const reply = async () => {
    const { req, res, out } = twilioRequest(`${BASE_URL}/twilioSmsReply`, { From: PHONES[0]!, Body: "On my way", MessageSid: "SMin" });
    await smsReplyWebhook(w.webhooks, req, res);
    return out.body;
  };
  const responded = async (e: { owner: string; id: string }) => (await emergency(e.owner, e.id))?.firstResponseAt !== undefined;

  // Bob's text to the shared contact was refused: it cannot take Alice's reply.
  const alice = await alerting("Alice");
  w.telephony.script = (channel) => (channel === "sms" ? { ok: false, kind: "rejected", code: 21610 } : undefined);
  const bob = await alerting("Bob");
  w.telephony.script = undefined;
  assert.match(await reply(), /Alice has been told/);
  assert.equal(await responded(alice), true);
  assert.equal(await responded(bob), false);

  // Two live alerts to one phone: a reply cannot say which, so it acknowledges nobody.
  const carol = await alerting("Carol");
  const dave = await alerting("Dave");
  const answer = await reply();
  assert.match(answer, /call the person directly/);
  assert.doesNotMatch(answer, /Carol|Dave|Alice|Bob/, "no names in an ambiguous reply");
  assert.equal(await responded(carol), false);
  assert.equal(await responded(dave), false, "an ambiguous reply never stops a call chain");

  // The others ending proves nothing about which text the person answered: still nobody is acknowledged.
  await callables.resolveEmergency(w.deps, carol.owner, { id: carol.id, outcome: "safe" });
  await callables.resolveEmergency(w.deps, alice.owner, { id: alice.id, outcome: "safe" });
  assert.match(await reply(), /call the person directly/);
  assert.equal(await responded(dave), false, "Dave's call chain keeps going");
  await advance(w.deps, { uid: dave.owner, id: dave.id });
  assert.equal((await attempts(dave.owner, dave.id))["call-0"]?.status, "calling");

  // Routes that have expired do not count; a route list too long to read in full is ambiguous.
  await forgetReplyRoutes();
  const erin = await alerting("Erin");
  const junk = (expiresAt: number) => db.collection("smsRoutes").doc().set({
    phoneHash: sha256(PHONES[0]!), uid: uid(), emergencyId: emergencyId(), contactIndex: 0, expiresAt: ts(expiresAt),
  });
  await Promise.all(Array.from({ length: 50 }, () => junk(w.clock.now + HOUR)));
  assert.match(await reply(), /call the person directly/, "51 routes: the reply cannot be placed");
  assert.equal(await responded(erin), false);
  await forgetReplyRoutes();
  await alerting("Erin's twin"); // a fresh route, then make it stale
  await Promise.all((await db.collection("smsRoutes").get()).docs.map((doc) => doc.ref.update({ expiresAt: ts(w.clock.now - 1) })));
  const fay = await alerting("Fay");
  await Promise.all(Array.from({ length: 60 }, () => junk(w.clock.now - MINUTE)));
  assert.match(await reply(), /Fay has been told/, "only Fay's route is unexpired");
  assert.equal(await responded(fay), true);
});

test("voiceProvidesLocationAndDoesNotClaimTextDeliveryWhenSMSFailed", async () => {
  const w = world();
  // Contact 0 is a landline: the text is refused, the call goes through.
  w.telephony.script = (channel, to) =>
    channel === "sms" && to === PHONES[0] ? { ok: false, kind: "rejected", code: 21614 } : undefined;
  const owner = uid();
  const request = armRequest(w.clock);
  await callables.armEmergency(w.deps, owner, request);
  await callables.alertNow(w.deps, owner, { id: request.id });
  await advance(w.deps, { uid: owner, id: request.id });
  const voiceUrl = w.telephony.sent.find((s) => s.channel === "call")!.urls[0]!;
  const speak = async (url: string, body: Record<string, string> = {}) => {
    const { req, res, out } = twilioRequest(url, body);
    await voiceWebhook(w.webhooks, req, res);
    return out.body;
  };
  const answered = await speak(voiceUrl);
  assert.doesNotMatch(answered, /text message/i, "the text was never confirmed");
  assert.match(answered, /latitude 37\.7749, longitude -122\.4194/, "so the location itself is spoken");
  const goodbye = await speak(withQuery(voiceUrl, { s: "g", r: "3" }));
  assert.match(goodbye, /<Hangup/);
  assert.doesNotMatch(goodbye, /text message/i);
  assert.match(goodbye, /latitude 37\.7749/);
  const pressed = await speak(withQuery(voiceUrl, { s: "g", r: "1" }), { Digits: "1" });
  assert.match(pressed, /will be told you are responding/);
  assert.doesNotMatch(pressed, /text message/i);
  assert.match(pressed, /latitude 37\.7749/);

  // Once the carrier confirms that contact's text, the call may say so.
  const { w: v, voiceUrl: confirmedUrl } = await started();
  const sms = v.telephony.to(PHONES[0]!, "sms")[0]!;
  const delivered = twilioRequest(sms.urls[0]!, { MessageSid: sms.sid, MessageStatus: "delivered" });
  await messageStatusWebhook(v.webhooks, delivered.req, delivered.res);
  const { req, res, out } = twilioRequest(confirmedUrl, {});
  await voiceWebhook(v.webhooks, req, res);
  assert.match(out.body, /sent to you by text message/);
});
