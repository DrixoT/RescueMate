import { initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";
import { getFunctions } from "firebase-admin/functions";
import { getStorage } from "firebase-admin/storage";
import { logger, setGlobalOptions } from "firebase-functions/v2";
import { onDocumentDeleted } from "firebase-functions/v2/firestore";
import { Request, onCall, onRequest } from "firebase-functions/v2/https";
import { defineBoolean, defineSecret } from "firebase-functions/params";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { onTaskDispatched } from "firebase-functions/v2/tasks";
import type { Response } from "express";
import * as callables from "./callables";
import { DispatchDeps, TASK_TIMEOUT, TICK, advance } from "./dispatch";
import { elevenLabsToken, fcmPush, twilioTelephony } from "./providers";
import { SECOND, accountIsLive } from "./state";
import { Deps, Schedule, Task, taskId } from "./store";
import { isEmergencyId, isUid } from "./validation";
import {
  WebhookDeps, callStatusWebhook, messageStatusWebhook, smsReplyWebhook, voiceWebhook,
} from "./webhooks";

initializeApp();

const REGION = "us-central1";
setGlobalOptions({ region: REGION, maxInstances: 20 });

const ENFORCE_APP_CHECK = defineBoolean("ENFORCE_APP_CHECK", { default: true });
const TWILIO_ACCOUNT_SID = defineSecret("TWILIO_ACCOUNT_SID");
const TWILIO_AUTH_TOKEN = defineSecret("TWILIO_AUTH_TOKEN");
const TWILIO_FROM_NUMBER = defineSecret("TWILIO_FROM_NUMBER");
const ELEVENLABS_API_KEY = defineSecret("ELEVENLABS_API_KEY");
const ELEVENLABS_AGENT_ID = defineSecret("ELEVENLABS_AGENT_ID");

// The URL prefix Twilio is given and signs. Built from the project id, never
// from a request's Host header.
const baseUrl = () => `https://${REGION}-${process.env.GCLOUD_PROJECT}.cloudfunctions.net`;

const schedule: Schedule = async (task, name, at) => {
  try {
    await getFunctions().taskQueue<Task>(`locations/${REGION}/functions/dispatchEmergency`).enqueue(task, {
      id: taskId(task, name),
      ...(at !== undefined && at > Date.now() ? { scheduleTime: new Date(at) } : {}),
    });
  } catch (error) {
    if ((error as { code?: string }).code === "functions/task-already-exists") return;
    throw error;
  }
};

const deps = (): Deps => ({ db: getFirestore(), now: Date.now, schedule });

const dispatchDeps = (): DispatchDeps => ({
  ...deps(),
  telephony: twilioTelephony(TWILIO_ACCOUNT_SID.value(), TWILIO_AUTH_TOKEN.value(), TWILIO_FROM_NUMBER.value()),
  push: fcmPush(),
  baseUrl: baseUrl(),
  sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
});

const webhookDeps = (): WebhookDeps => ({ ...deps(), authToken: TWILIO_AUTH_TOKEN.value(), baseUrl: baseUrl() });

/** The account check the callable runtime skips: the user exists, is enabled and has not revoked this token. */
const live: callables.AccountCheck = async (uid, authTime) => {
  try {
    return accountIsLive(await getAuth().getUser(uid), authTime);
  } catch (error) {
    if ((error as { code?: string }).code === "auth/user-not-found") return false;
    throw error;
  }
};

/**
 * Auth, App Check and error hygiene shared by every callable. `spends`
 * callables (provider cost, devices, deletion) also need a live account;
 * only an `alarm` goes through while Auth cannot answer. Cancel, resolve and
 * location only stop, calm or update the caller's own emergency, so they
 * never wait on that check.
 */
function callable<T>(handler: (uid: string, data: unknown) => Promise<T>,
  { secrets = [], spends = false, alarm = false }:
    { secrets?: ReturnType<typeof defineSecret>[]; spends?: boolean; alarm?: boolean } = {}) {
  // App Check is checked in the handler rather than the options so the parameter can turn it off at runtime.
  return onCall({ secrets, enforceAppCheck: false },
    (request) => callables.guarded(request, ENFORCE_APP_CHECK.value(), handler, spends ? live : undefined, alarm));
}

const alarm = { spends: true, alarm: true };
export const armEmergency = callable((uid, data) => callables.armEmergency(deps(), uid, data), alarm);
export const cancelEmergency = callable((uid, data) => callables.cancelEmergency(deps(), uid, data));
export const alertNow = callable((uid, data) => callables.alertNow(deps(), uid, data), alarm);
export const updateEmergencyLocation = callable((uid, data) => callables.updateEmergencyLocation(deps(), uid, data));
export const resolveEmergency = callable((uid, data) => callables.resolveEmergency(deps(), uid, data));
export const registerDevice = callable((uid, data) => callables.registerDevice(deps(), uid, data), { spends: true });

export const getConversationToken = callable(async (uid, data) => {
  const slot = await callables.takeConversationSlot(deps(), uid, data);
  try {
    return { token: await elevenLabsToken(ELEVENLABS_API_KEY.value(), ELEVENLABS_AGENT_ID.value()) };
  } catch (error) {
    await callables.giveBackConversationSlot(deps(), uid, slot).catch(() => undefined);
    throw error;
  }
}, { secrets: [ELEVENLABS_API_KEY, ELEVENLABS_AGENT_ID], spends: true });

export const deleteMyData = callable(async (uid, data) => {
  const result = await callables.deleteUserData(deps(), uid, data);
  await getStorage().bucket().file(`profile_photos/${uid}.jpg`).delete({ ignoreNotFound: true });
  await getAuth().deleteUser(uid).catch((error: { code?: string }) => {
    if (error.code !== "auth/user-not-found") throw error;
  });
  return result;
}, { spends: true });

/** The dead-man switch and everything after it. Cloud Tasks retries a crashed run. */
export const dispatchEmergency = onTaskDispatched<Task>({
  retryConfig: { maxAttempts: 20, minBackoffSeconds: 5, maxBackoffSeconds: 60 },
  rateLimits: { maxConcurrentDispatches: 100 },
  timeoutSeconds: TASK_TIMEOUT / SECOND,
  secrets: [TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN, TWILIO_FROM_NUMBER],
}, async (request) => {
  const { uid, id } = request.data ?? {};
  if (!isUid(uid) || !isEmergencyId(id)) {
    logger.error("dispatch task with a bad payload");
    return;
  }
  await advance(dispatchDeps(), { uid, id });
});

/**
 * Backstop for lost or never-enqueued tasks: anything whose nextCheckAt is
 * more than a minute overdue is dispatched again.
 */
export const sweepEmergencies = onSchedule({ schedule: "every 1 minutes", timeoutSeconds: 120 }, async () => {
  const now = Date.now();
  const overdue = await getFirestore().collectionGroup("emergencies")
    .where("nextCheckAt", "<=", now - TICK).limit(200).get();
  for (const doc of overdue.docs) {
    const uid = doc.ref.parent.parent?.id;
    if (!uid) continue;
    await schedule({ uid, id: doc.id }, `sweep-${Math.floor(now / TICK)}`);
  }
  if (!overdue.empty) logger.warn("swept overdue emergencies", { count: overdue.size });
});

/** TTL removes the emergency document; its attempts and private snapshot go with it. */
export const cleanUpEmergency = onDocumentDeleted("users/{uid}/emergencies/{id}", async (event) => {
  if (event.data) await getFirestore().recursiveDelete(event.data.ref);
});

function webhook(handler: (d: WebhookDeps, req: Request, res: Response) => Promise<void>) {
  return onRequest({ secrets: [TWILIO_AUTH_TOKEN], invoker: "public" }, async (req, res) => {
    try {
      await handler(webhookDeps(), req, res);
    } catch (error) {
      logger.error("webhook failed", { code: (error as { code?: unknown }).code ?? "unknown" });
      // A 5xx lets Twilio's own retry policy (where enabled) try again.
      if (!res.headersSent) res.status(500).send("Error");
    }
  });
}

export const twilioVoice = webhook(voiceWebhook);
export const twilioCallStatus = webhook(callStatusWebhook);
export const twilioMessageStatus = webhook(messageStatusWebhook);
export const twilioSmsReply = webhook(smsReplyWebhook);
