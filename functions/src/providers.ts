import { getMessaging } from "firebase-admin/messaging";
import { HttpsError } from "firebase-functions/v2/https";
import twilio from "twilio";
import type { AttemptStatus } from "./contract";
import type { Push, SendResult, Telephony } from "./dispatch";
import { callStatusFrom, messageStatusFrom } from "./state";

// The real providers behind the Telephony and Push seams. Nothing here is
// exercised by the tests; keep it thin.

/** Which provider errors prove a request was not accepted, and which leave it unknown. */
export function classify(error: unknown): SendResult {
  const { status, code } = (error ?? {}) as { status?: unknown; code?: unknown };
  if (typeof status === "number") {
    const twilioCode = typeof code === "number" ? code : undefined;
    if (status === 429 || status === 503) return { ok: false, kind: "retryable", code: twilioCode };
    if (status >= 400 && status < 500) return { ok: false, kind: "rejected", code: twilioCode };
    return { ok: false, kind: "ambiguous", code: twilioCode };
  }
  // These fail before a byte reaches Twilio; anything else might have landed.
  if (code === "ECONNREFUSED" || code === "ENOTFOUND" || code === "EAI_AGAIN") return { ok: false, kind: "retryable" };
  return { ok: false, kind: "ambiguous" };
}

async function attempt(send: () => Promise<{ sid: string; status: AttemptStatus }>): Promise<SendResult> {
  try {
    return { ok: true, ...(await send()) };
  } catch (error) {
    return classify(error);
  }
}

export function twilioTelephony(accountSid: string, authToken: string, from: string): Telephony {
  const client = twilio(accountSid, authToken, { timeout: 15_000, autoRetry: false });
  return {
    call: (to, urls) => attempt(async () => {
      const call = await client.calls.create({
        to, from, url: urls.voice, method: "POST",
        statusCallback: urls.status, statusCallbackMethod: "POST",
        timeout: 30, timeLimit: 300,
      });
      return { sid: call.sid, status: callStatusFrom(call.status) ?? "calling" };
    }),
    sms: (to, body, statusUrl) => attempt(async () => {
      const message = await client.messages.create({ to, from, body, statusCallback: statusUrl });
      return { sid: message.sid, status: messageStatusFrom(message.status) ?? "queued" };
    }),
    async lookup(channel, { to, since, sid }) {
      if (channel === "call") {
        const calls = sid ? [await client.calls(sid).fetch()] : await client.calls.list({ to, from, limit: 20 });
        const hit = calls.find((call) => sid || call.dateCreated.getTime() >= since);
        return hit ? { sid: hit.sid, status: callStatusFrom(hit.status) ?? "calling" } : null;
      }
      const messages = sid ? [await client.messages(sid).fetch()] : await client.messages.list({ to, from, limit: 20 });
      const hit = messages.find((message) => sid || message.dateCreated.getTime() >= since);
      return hit ? { sid: hit.sid, status: messageStatusFrom(hit.status) ?? "queued" } : null;
    },
  };
}

const DEAD_TOKEN = new Set([
  "messaging/registration-token-not-registered", "messaging/invalid-registration-token", "messaging/invalid-argument",
]);

export function fcmPush(): Push {
  return {
    async send(tokens, { data, title, body }) {
      const result = await getMessaging().sendEachForMulticast({
        tokens,
        data: { ...data },
        notification: { title, body },
        android: { priority: "high" },
        apns: {
          headers: { "apns-priority": "10" },
          payload: { aps: { sound: "default", "interruption-level": "time-sensitive" } },
        },
      });
      const invalid = result.responses.flatMap((response, i) =>
        !response.success && DEAD_TOKEN.has(response.error?.code ?? "") ? [tokens[i]!] : []);
      return { sent: result.successCount, invalid };
    },
  };
}

export async function elevenLabsToken(apiKey: string, agentId: string): Promise<string> {
  const url = `https://api.elevenlabs.io/v1/convai/conversation/token?agent_id=${encodeURIComponent(agentId)}`;
  let token: unknown;
  try {
    const response = await fetch(url, { headers: { "xi-api-key": apiKey }, signal: AbortSignal.timeout(10_000) });
    token = response.ok ? ((await response.json()) as { token?: unknown }).token : undefined;
  } catch {
    token = undefined;
  }
  if (typeof token !== "string" || !token) {
    throw new HttpsError("unavailable", "The voice assistant is unavailable right now. Try again shortly.");
  }
  return token;
}
