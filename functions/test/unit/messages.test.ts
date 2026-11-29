import assert from "node:assert/strict";
import { test } from "node:test";
import { alertText, alertTwiml, messageTwiml, respondingTwiml } from "../../src/messages";

const hostile = `Eve</Say><Dial>+19005551234</Dial><Say>"&'`;

test("TwiML escapes hostile names, addresses and medical text", () => {
  const xml = alertTwiml({
    contactName: hostile, person: hostile, trigger: "fall", texted: false,
    location: { latitude: 1, longitude: 2, address: `<Redirect>https://evil.example</Redirect>` },
    medical: { allergies: [`]]><Hangup/>`], bloodType: "O+" },
  }, "https://example.test/twilioVoice?u=a&e=b&t=c&s=g&r=1");
  assert.equal(xml.match(/<Dial/g), null);
  assert.equal(xml.match(/<Redirect/g), null);
  assert.equal(xml.match(/<Hangup/g), null);
  assert.equal(xml.match(/<Say/g)?.length, 3);
  assert.ok(xml.includes("Eve&lt;/Say&gt;&lt;Dial&gt;"));
  assert.ok(xml.includes('action="https://example.test/twilioVoice?u=a&amp;e=b&amp;t=c&amp;s=g&amp;r=1"'));
  assert.ok(xml.includes('numDigits="1"'));
  assert.ok(xml.includes("Press 1 if you are responding. Press 9 to hear this again."));
  assert.equal(respondingTwiml(hostile, { texted: false }).match(/<Dial/g), null);
  assert.equal(messageTwiml(hostile).match(/<Dial/g), null);
});

test("the alert text has who, what, where and how to respond, and no medical data", () => {
  const body = alertText("Sam", "sos", { latitude: 37.774929, longitude: -122.419416, accuracy: 8.4 });
  assert.match(body, /Sam pressed their emergency SOS button/);
  assert.match(body, /https:\/\/maps\.google\.com\/\?q=37\.77493,-122\.41942 \(within about 8 m\)/);
  assert.match(body, /Reply to this text or press 1/);
  assert.match(alertText("Sam", "fall"), /location is not available/);
});
