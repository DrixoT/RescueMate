import { timingSafeEqual } from "node:crypto";
import type { Request } from "firebase-functions/v2/https";
import type { Response } from "express";
import { logger } from "firebase-functions/v2";
import twilio from "twilio";
import type { AttemptStatus, EmergencyPrivateDocument } from "./contract";
import { applyEvidence, inFlight } from "./dispatch";
import {
  alertTwiml, endedTwiml, goodbyeTwiml, messageTwiml, replyAmbiguousText, replyThanksText, respondingTwiml,
} from "./messages";
import { callStatusFrom, failureReason, messageStatusFrom, raise, settled } from "./state";
import {
  Deps, SmsRoute, StoredAttempt, StoredEmergency, attemptRef, emergencyRef, privateRef, sha256, smsRoutesFrom, ts,
} from "./store";
import { isEmergencyId, isUid } from "./validation";

// Twilio webhooks. Each one checks X-Twilio-Signature against the URL we
// gave Twilio (rebuilt from our own base URL, never from the Host header),
// then binds the request to one attempt by the unguessable token in that
// URL. Every effect is a monotonic, idempotent update, so replays are
// no-ops.

export interface WebhookDeps extends Deps {
  authToken: string;
  baseUrl: string;
}

type Handler = (d: WebhookDeps, req: Request, res: Response) => Promise<void>;

function verified(d: WebhookDeps, req: Request, fn: string): boolean {
  const signature = req.get("X-Twilio-Signature");
  if (req.method !== "POST" || !signature) return false;
  const query = req.originalUrl.indexOf("?");
  const url = `${d.baseUrl}/${fn}${query < 0 ? "" : req.originalUrl.slice(query)}`;
  return twilio.validateRequest(d.authToken, signature, url, (req.body ?? {}) as Record<string, unknown>);
}

function param(source: unknown, key: string): string | undefined {
  const value = (source as Record<string, unknown> | undefined)?.[key];
  return typeof value === "string" ? value : undefined;
}

interface Bound {
  uid: string;
  id: string;
  attemptId: string;
  token: string;
  attempt: StoredAttempt;
}

const ATTEMPT_ID = /^(call|sms|push|clear)-[0-4]$|^ack$/;

/** The attempt this request is for, or undefined if anything does not match. */
async function bind(d: WebhookDeps, req: Request, fn: string, channel: "call" | "sms"): Promise<Bound | undefined> {
  if (!verified(d, req, fn)) return undefined;
  const uid = param(req.query, "u");
  const id = param(req.query, "e");
  const attemptId = param(req.query, "a");
  const token = param(req.query, "t");
  if (!isUid(uid) || !isEmergencyId(id) || !attemptId || !ATTEMPT_ID.test(attemptId) || !token) return undefined;
  const snap = await attemptRef(emergencyRef(d.db, uid, id), attemptId).get();
  const attempt = snap.data() as StoredAttempt | undefined;
  if (!attempt || attempt.channel !== channel) return undefined;
  const actual = Buffer.from(sha256(token), "hex");
  const matches = [attempt.tokenHash, ...(attempt.priorTokenHashes ?? [])].some((hash) => {
    const expected = Buffer.from(hash, "hex");
    return expected.length === actual.length && timingSafeEqual(expected, actual);
  });
  return matches ? { uid, id, attemptId, token, attempt } : undefined;
}

function forbidden(res: Response): void {
  res.status(403).send("Forbidden");
}

function twiml(res: Response, body: string): void {
  res.status(200).type("text/xml").send(body);
}

/**
 * Records provider evidence on the attempt. When the attempt becomes
 * settled, or `respond` marks a first response, the dispatcher runs again.
 */
async function evidence(d: WebhookDeps, bound: Bound, status: AttemptStatus, providerSid?: string,
  errorCode?: string): Promise<{ changed: boolean; firstResponse: boolean }> {
  const emergency = emergencyRef(d.db, bound.uid, bound.id);
  const ref = attemptRef(emergency, bound.attemptId);
  const outcome = await d.db.runTransaction(async (tx) => {
    const [attemptSnap, emergencySnap] = await tx.getAll(ref, emergency);
    const current = attemptSnap!.data() as StoredAttempt | undefined;
    const owner = emergencySnap!.data() as StoredEmergency | undefined;
    if (!current || !owner) return { changed: false, firstResponse: false };
    // A callback for some other call or message on this URL is not evidence about ours.
    if (providerSid && current.providerSid && providerSid !== current.providerSid) {
      return { changed: false, firstResponse: false };
    }
    const now = d.now();
    const firstResponse = status === "reached" && owner.status === "alerting" && !owner.firstResponseAt &&
      current.purpose === "alert";
    const respond = () => {
      if (!firstResponse) return;
      tx.update(emergency, {
        firstResponseAt: ts(now), respondingContactIndex: current.contactIndex, updatedAt: ts(now), nextCheckAt: now,
      });
    };
    // A callback for an earlier claim of this attempt (its token is one of the prior ones) while a newer claim's
    // request may still be on its way: it proves only that an earlier send reached the provider. It keeps that
    // ("may have reached them", for the all-clear) but leaves the newer claim unanswered, so nothing that waits
    // for it (an all-clear) goes before it. Once the newer claim is answered, callbacks apply as usual.
    const earlier = bound.token !== "" && sha256(bound.token) !== current.tokenHash;
    if (earlier && inFlight(current, now)) {
      tx.update(ref, {
        uncertain: true, updatedAt: ts(now),
        // Monotonic: a later, lower callback (a completed call after its press 1) never erases a response.
        earlierEvidence: {
          status: raise(current.earlierEvidence?.status ?? "queued", status),
          ...(providerSid ?? current.earlierEvidence?.providerSid
            ? { providerSid: providerSid ?? current.earlierEvidence?.providerSid } : {}),
          at: ts(now),
        },
      });
      respond();
      return { changed: false, firstResponse };
    }
    const patch = applyEvidence(current, {
      status, providerSid, submitted: true,
      ...(errorCode ? { failureReason: failureReason(current.channel, errorCode) } : {}),
    }, now);
    const changed = patch.status !== current.status || (!!providerSid && !current.providerSid);
    if (changed) tx.update(ref, patch);
    respond();
    return { changed, firstResponse };
  });
  if (outcome.firstResponse || (outcome.changed && settled(bound.attempt.channel, status))) {
    await d.schedule({ uid: bound.uid, id: bound.id }, `${bound.attemptId}-${status}`);
  }
  return outcome;
}

const TEXT_CONFIRMED = new Set<AttemptStatus>(["texted", "delivered", "reached"]);

/** TwiML for an answered alert call, and its keypad menu. */
export const voiceWebhook: Handler = async (d, req, res) => {
  const bound = await bind(d, req, "twilioVoice", "call");
  if (!bound) return forbidden(res);
  const ref = emergencyRef(d.db, bound.uid, bound.id);
  const [emergencySnap, dispatchSnap, smsSnap] =
    await d.db.getAll(ref, privateRef(ref), attemptRef(ref, `sms-${bound.attempt.contactIndex}`));
  const emergency = emergencySnap!.data() as StoredEmergency | undefined;
  const dispatch = dispatchSnap!.data() as EmergencyPrivateDocument | undefined;
  const contact = dispatch?.contacts[bound.attempt.contactIndex];
  if (!emergency || !dispatch || !contact) return twiml(res, endedTwiml());
  // Say the location was texted only on the carrier's word for this contact's text.
  const texted = TEXT_CONFIRMED.has((smsSnap!.data() as StoredAttempt | undefined)?.status ?? "queued");
  const where = { location: emergency.location, texted };
  if (emergency.status !== "alerting") {
    return twiml(res, endedTwiml(emergency.status === "resolved" ? emergency.person.name : undefined));
  }
  const repeats = Number(param(req.query, "r") ?? "0") || 0;
  if (param(req.query, "s") === "g") {
    const digits = param(req.body, "Digits");
    if (digits === "1") {
      await evidence(d, bound, "reached");
      logger.info("contact responding", { id: bound.id, attemptId: bound.attemptId, via: "call" });
      return twiml(res, respondingTwiml(emergency.person.name, where));
    }
    if (repeats >= 4 || (!digits && repeats >= 3)) return twiml(res, goodbyeTwiml(where));
  }
  const query = new URLSearchParams({
    u: bound.uid, e: bound.id, a: bound.attemptId, t: bound.token, s: "g", r: String(repeats + 1),
  });
  twiml(res, alertTwiml({
    contactName: contact.name, person: emergency.person.name, trigger: emergency.trigger,
    medical: dispatch.medical, ...where,
  }, `${d.baseUrl}/twilioVoice?${query}`));
};

export const callStatusWebhook: Handler = async (d, req, res) => {
  const bound = await bind(d, req, "twilioCallStatus", "call");
  if (!bound) return forbidden(res);
  const status = callStatusFrom(param(req.body, "CallStatus") ?? "");
  if (status) {
    const code = status === "failed" ? param(req.body, "ErrorCode") : undefined;
    await evidence(d, bound, status, param(req.body, "CallSid"), code);
  }
  res.status(204).send();
};

export const messageStatusWebhook: Handler = async (d, req, res) => {
  const bound = await bind(d, req, "twilioMessageStatus", "sms");
  if (!bound) return forbidden(res);
  const status = messageStatusFrom(param(req.body, "MessageStatus") ?? "");
  if (status) {
    const code = status === "failed" ? param(req.body, "ErrorCode") : undefined;
    await evidence(d, bound, status, param(req.body, "MessageSid"), code);
  }
  res.status(204).send();
};

// Twilio answers these keywords itself (opt-out and help); they are not a response.
const KEYWORDS = new Set([
  "STOP", "STOPALL", "UNSUBSCRIBE", "CANCEL", "END", "QUIT", "REVOKE", "OPTOUT",
  "START", "UNSTOP", "YES", "HELP", "INFO",
]);

/** The emergency a route points at, if it is still alerting and that contact really has this phone. */
async function liveRoute(d: WebhookDeps, route: SmsRoute, from: string) {
  const ref = emergencyRef(d.db, route.uid, route.emergencyId);
  const attemptId = `sms-${route.contactIndex}`;
  const [emergencySnap, dispatchSnap, attemptSnap] = await d.db.getAll(ref, privateRef(ref), attemptRef(ref, attemptId));
  const emergency = emergencySnap!.data() as StoredEmergency | undefined;
  const dispatch = dispatchSnap!.data() as EmergencyPrivateDocument | undefined;
  const attempt = attemptSnap!.data() as StoredAttempt | undefined;
  if (!emergency || emergency.status !== "alerting" || !attempt ||
      dispatch?.contacts[route.contactIndex]?.phone !== from) return undefined;
  return { emergency, bound: { uid: route.uid, id: route.emergencyId, attemptId, token: "", attempt } as Bound };
}

/**
 * An inbound text to our number. It cannot carry a per-attempt token, so it
 * is bound by the Twilio-signed From number to the emergencies whose alert
 * text Twilio accepted for that phone in the last day. It is applied only
 * when exactly one such route exists and its emergency is alerting: which
 * others have ended says nothing about which text the person answered.
 * Otherwise nobody is told, every call chain keeps going, and the contact is
 * asked to call directly. Its only effect is marking that contact reached.
 */
export const smsReplyWebhook: Handler = async (d, req, res) => {
  if (!verified(d, req, "twilioSmsReply")) return forbidden(res);
  const from = param(req.body, "From") ?? "";
  const body = (param(req.body, "Body") ?? "").trim().toUpperCase();
  if (!/^\+[1-9]\d{6,14}$/.test(from) || KEYWORDS.has(body)) return twiml(res, messageTwiml());
  const routes = (await smsRoutesFrom(d.db, from, d.now()).get()).docs.map((doc) => doc.data() as SmsRoute);
  if (routes.length > 1) return twiml(res, messageTwiml(replyAmbiguousText()));
  const only = routes[0] && await liveRoute(d, routes[0], from);
  if (!only) return twiml(res, messageTwiml());
  const { changed } = await evidence(d, only.bound, "reached");
  if (changed) logger.info("contact responding", { id: only.bound.id, attemptId: only.bound.attemptId, via: "sms" });
  twiml(res, messageTwiml(changed ? replyThanksText(only.emergency.person.name) : undefined));
};
