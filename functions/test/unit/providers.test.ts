import assert from "node:assert/strict";
import { test } from "node:test";
import { twilioTelephony } from "../../src/providers";

// The real adapter, over a fake client that records every request.
function fakeClient(found: Record<string, string>) {
  const asked: string[] = [];
  const resource = (kind: string) => Object.assign(
    (sid: string) => ({
      fetch: async () => {
        asked.push(`${kind} ${sid}`);
        if (!(sid in found)) throw Object.assign(new Error("not found"), { status: 404 });
        return { sid, status: found[sid] };
      },
    }),
    { list: async () => { asked.push(`${kind} list`); return []; } },
  );
  return { asked, client: { calls: resource("call"), messages: resource("message") } };
}

test("recoveryDoesNotAdoptAnotherEmergencyOrAllClearToTheSamePhone: the adapter looks up by SID, never by number", async () => {
  const { asked, client } = fakeClient({ SMalice: "delivered", CAalice: "in-progress" });
  const telephony = twilioTelephony("AC", "token", "+15005550006", client as never);
  assert.deepEqual(await telephony.lookup("sms", "SMalice"), { sid: "SMalice", status: "delivered" });
  assert.deepEqual(await telephony.lookup("call", "CAalice"), { sid: "CAalice", status: "calling" });
  assert.equal(await telephony.lookup("sms", "SMunknown"), null);
  assert.deepEqual(asked, ["message SMalice", "call CAalice", "message SMunknown"], "no search by destination");
});
