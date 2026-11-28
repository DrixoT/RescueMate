import { FieldValue } from "firebase-admin/firestore";
import { logger } from "firebase-functions/v2";
import { HttpsError } from "firebase-functions/v2/https";
import type {
  DeleteMyDataResponse, EmergencyPrivateDocument, EmergencyResponse, EmergencyStatus, RegisterDeviceResponse,
} from "./contract";
import {
  ARM_LIMITS, EmergencyAction, Limit, RETENTION, TOKEN_LIMITS, admit, transition,
} from "./state";
import { Deps, StoredEmergency, emergencyRef, limitsRef, privateRef, sha256, ts } from "./store";
import { armFrom, deviceFrom, idFrom, locationFrom, requireEmpty, resolveFrom } from "./validation";

// The logic behind each callable. `uid` is always the verified Auth uid.

function response(emergency: StoredEmergency): EmergencyResponse {
  return {
    id: emergency.id,
    status: emergency.status,
    deadline: emergency.deadline.toMillis(),
    ...(emergency.outcome ? { outcome: emergency.outcome } : {}),
  };
}

/** Schedules the dispatcher; a durable `nextCheckAt` already covers a failure here. */
async function kick(d: Deps, uid: string, id: string, name: string, at?: number): Promise<void> {
  try {
    await d.schedule({ uid, id }, name, at);
  } catch (error) {
    logger.error("schedule failed; the sweeper will pick it up", { id, name });
  }
}

async function takeSlot(d: Deps, uid: string, field: "arms" | "tokens", limits: Limit[], message: string) {
  const ref = limitsRef(d.db, uid);
  await d.db.runTransaction(async (tx) => {
    const times = ((await tx.get(ref)).get(field) as number[] | undefined) ?? [];
    const next = admit(times, d.now(), limits);
    if (!next) throw new HttpsError("resource-exhausted", message);
    tx.set(ref, { [field]: next }, { merge: true });
  });
}

export async function armEmergency(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  const now = d.now();
  const request = armFrom(data, now);
  const ref = emergencyRef(d.db, uid, request.id);
  const limits = limitsRef(d.db, uid);
  const emergency = await d.db.runTransaction(async (tx) => {
    const [existing, limitSnap] = await tx.getAll(ref, limits);
    if (existing!.exists) return existing!.data() as StoredEmergency;
    const arms = admit((limitSnap!.get("arms") as number[] | undefined) ?? [], now, ARM_LIMITS);
    if (!arms) {
      throw new HttpsError("resource-exhausted",
        "Too many emergencies in a short time. Call your contacts or local emergency services directly.");
    }
    const linkedUids = [...new Set(request.contacts.flatMap(({ uid: linked }) => linked && linked !== uid ? [linked] : []))];
    const created: StoredEmergency = {
      id: request.id, ownerUid: uid, trigger: request.trigger, status: "armed",
      person: { name: request.person.name }, linkedUids,
      deadline: ts(request.deadline), createdAt: ts(now), updatedAt: ts(now),
      ...(request.location ? { location: request.location } : {}),
      nextCheckAt: request.deadline,
    };
    const dispatch: EmergencyPrivateDocument = {
      contacts: request.contacts, locale: request.locale,
      ...(request.person.medical ? { medical: request.person.medical } : {}),
    };
    tx.set(limits, { arms }, { merge: true });
    tx.create(ref, created);
    tx.create(privateRef(ref), dispatch);
    logger.info("emergency armed", { id: request.id, trigger: request.trigger, contacts: request.contacts.length });
    return created;
  });
  if (emergency.status === "armed") await kick(d, uid, emergency.id, "deadline", emergency.deadline.toMillis());
  return response(emergency);
}

const refusals: Partial<Record<EmergencyAction, Partial<Record<EmergencyStatus, string>>>> = {
  cancel: {
    alerting: "Your contacts are already being alerted. Tell them you are safe instead.",
    resolved: "This emergency has already ended.",
    failed: "This emergency has already ended.",
  },
  alert: { cancelled: "This emergency was cancelled. Start a new one." },
  resolve: {
    armed: "Contacts have not been alerted. Cancel the countdown instead.",
    cancelled: "This emergency was cancelled.",
    failed: "No contact was reached, so there is nobody to tell.",
  },
  locate: { cancelled: "This emergency has ended.", resolved: "This emergency has ended.", failed: "This emergency has ended." },
};

/** One state-machine step in a transaction. Repeats are no-ops; illegal moves are refused. */
async function step(d: Deps, uid: string, id: string, action: EmergencyAction,
  patch: (now: number) => Record<string, unknown>): Promise<{ emergency: StoredEmergency; moved: boolean }> {
  const ref = emergencyRef(d.db, uid, id);
  return d.db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) throw new HttpsError("not-found", "No such emergency.");
    const emergency = snap.data() as StoredEmergency;
    const next = transition(emergency.status, action);
    if (!next) {
      throw new HttpsError("failed-precondition", refusals[action]?.[emergency.status] ?? "Not allowed now.",
        { status: emergency.status });
    }
    if (next === emergency.status && action !== "locate") return { emergency, moved: false };
    const now = d.now();
    const fields = { ...patch(now), status: next, updatedAt: ts(now) };
    tx.update(ref, fields);
    return { emergency: { ...emergency, status: next }, moved: true };
  });
}

export async function cancelEmergency(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  const id = idFrom(data);
  const { emergency, moved } = await step(d, uid, id, "cancel", (now) => ({
    expiresAt: ts(now + RETENTION), nextCheckAt: FieldValue.delete(),
  }));
  if (moved) logger.info("emergency cancelled", { id });
  return response(emergency);
}

export async function alertNow(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  const id = idFrom(data);
  const { emergency, moved } = await step(d, uid, id, "alert", (now) => ({ alertingAt: ts(now), nextCheckAt: now }));
  if (moved) {
    logger.info("emergency alerting", { id, via: "alertNow" });
    await kick(d, uid, id, "now");
  }
  return response(emergency);
}

export async function updateEmergencyLocation(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  const id = idFrom(data);
  const location = locationFrom((data as { location?: unknown }).location);
  return response((await step(d, uid, id, "locate", () => ({ location }))).emergency);
}

export async function resolveEmergency(d: Deps, uid: string, data: unknown): Promise<EmergencyResponse> {
  const { id, outcome } = resolveFrom(data);
  const { emergency, moved } = await step(d, uid, id, "resolve", (now) => ({
    outcome, resolvedAt: ts(now), expiresAt: ts(now + RETENTION), nextCheckAt: now,
  }));
  if (moved) {
    logger.info("emergency resolved", { id });
    await kick(d, uid, id, "resolved");
  }
  return response({ ...emergency, outcome });
}

export async function registerDevice(d: Deps, uid: string, data: unknown): Promise<RegisterDeviceResponse> {
  const { platform, token } = deviceFrom(data);
  const deviceId = sha256(token).slice(0, 40);
  const mine = d.db.doc(`users/${uid}/devices/${deviceId}`);
  // A token belongs to one install; drop it from any account it was on before.
  const elsewhere = await d.db.collectionGroup("devices").where("token", "==", token).get();
  const batch = d.db.batch();
  for (const doc of elsewhere.docs) if (doc.ref.path !== mine.path) batch.delete(doc.ref);
  batch.set(mine, { platform, token, updatedAt: ts(d.now()) });
  await batch.commit();
  return { deviceId };
}

/** Firestore part of account deletion; index.ts also removes the photo and the Auth user. */
export async function deleteUserData(d: Deps, uid: string, data: unknown): Promise<DeleteMyDataResponse> {
  requireEmpty(data);
  await d.db.recursiveDelete(d.db.doc(`users/${uid}`));
  const routes = await d.db.collection("smsRoutes").where("uid", "==", uid).get();
  await Promise.all(routes.docs.map((doc) => doc.ref.delete()));
  logger.info("user data deleted");
  return { deleted: true };
}

export async function takeConversationSlot(d: Deps, uid: string, data: unknown): Promise<void> {
  requireEmpty(data);
  await takeSlot(d, uid, "tokens", TOKEN_LIMITS, "Voice assistant limit reached. Try again later.");
}
