import { getMessaging } from "firebase-admin/messaging";
import { refuse } from "./validation";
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

export function twilioTelephony(accountSid: string, authToken: string, from: string,
  client = twilio(accountSid, authToken, { timeout: 15_000, autoRetry: false })): Telephony {
  return {
    call: (to, urls) => attempt(async () => {
      const call = await client.calls.create({
        to, from, url: urls.voice, method: "POST",
        // Every stage, so a call whose create() timed out is confirmed by its own callback within seconds.
        statusCallback: urls.status, statusCallbackMethod: "POST",
        statusCallbackEvent: ["initiated", "ringing", "answered", "completed"],
        timeout: 30, timeLimit: 300,
      });
      return { sid: call.sid, status: callStatusFrom(call.status) ?? "calling" };
    }),
    sms: (to, body, statusUrl) => attempt(async () => {
      const message = await client.messages.create({ to, from, body, statusCallback: statusUrl });
      return { sid: message.sid, status: messageStatusFrom(message.status) ?? "queued" };
    }),
    // By SID only: a search by number would also find other people's alerts to the same contact.
    async lookup(channel, sid) {
      try {
        if (channel === "call") {
          const call = await client.calls(sid).fetch();
          return { sid: call.sid, status: callStatusFrom(call.status) ?? "calling" };
        }
        const message = await client.messages(sid).fetch();
        return { sid: message.sid, status: messageStatusFrom(message.status) ?? "queued" };
      } catch (error) {
        if ((error as { status?: unknown }).status === 404) return null;
        throw error;
      }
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
    refuse("unavailable", "unavailable", "The voice assistant is unavailable right now. Try again shortly.");
  }
  return token;
}
