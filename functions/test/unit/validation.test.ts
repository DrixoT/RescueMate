import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { MINUTE } from "../../src/state";
import { armFrom, deviceFrom, isDialable, locationFrom } from "../../src/validation";

const now = 1_800_000_000_000;
const base = () => ({
  id: "3f2b8c1e-5d4a-4b6c-9e8f-0a1b2c3d4e5f",
  trigger: "sos",
  deadline: now + MINUTE,
  contacts: [{ name: "Ana", phone: "+14155552671", relationship: "Sister" }],
  person: { name: "Sam" },
  locale: "en-US",
});

test("E.164 personal numbers pass", () => {
  for (const phone of ["+14155552671", "+61491570156", "+919876543210", "+33612345678"]) {
    assert.ok(isDialable(phone), phone);
  }
});

test("non-E.164, premium-rate, toll-free, personal and short codes fail", () => {
  for (const phone of [
    "4155552671", "+1 415 555 2671", "+014155552671", "+1415555267100000",
    "+19005551234", "+448712345678", // premium rate
    "+18005551234", // toll free
    "+447012345678", // UK personal number
    "+12345", "72345", "+1911", // short codes
    "", 14155552671, null,
  ]) {
    assert.equal(isDialable(phone), false, String(phone));
  }
});

test("arm accepts a well-formed request", () => {
  const request = armFrom({ ...base(), location: { latitude: 37.7, longitude: -122.4, accuracy: 12 } }, now);
  assert.equal(request.contacts.length, 1);
  assert.deepEqual(request.location, { latitude: 37.7, longitude: -122.4, accuracy: 12 });
});

test("arm rejects bad ids, deadlines, contact counts and duplicates", () => {
  const cases: Record<string, unknown>[] = [
    { id: "not-a-uuid" },
    { id: "3F2B8C1E-5D4A-4B6C-9E8F-0A1B2C3D4E5F" },
    { deadline: now + 16 * MINUTE },
    { deadline: now + 0.5 },
    { contacts: [] },
    { contacts: Array.from({ length: 6 }, (_, i) => ({ name: `C${i}`, phone: `+1415555267${i}`, relationship: "x" })) },
    { contacts: [base().contacts[0], base().contacts[0]] },
    { contacts: [{ name: "Ana", phone: "+19005551234", relationship: "Sister" }] },
    { trigger: "boom" },
    { person: { name: "" } },
    { person: { name: "Sam\u0007" } },
  ];
  for (const patch of cases) {
    assert.throws(() => armFrom({ ...base(), ...patch }, now), /Invalid/, JSON.stringify(patch));
  }
});

test("a past deadline passes validation; its age is judged when the emergency is created", () => {
  assert.equal(armFrom({ ...base(), deadline: now - 7 * 60 * MINUTE }, now).deadline, now - 7 * 60 * MINUTE);
});

test("validation refusals carry the invalid reason", () => {
  assert.throws(() => armFrom({ ...base(), id: "x" }, now), { code: "invalid-argument", details: { reason: "invalid" } });
});

test("arm drops unusable sensor locations instead of failing the alarm", () => {
  for (const location of [
    { latitude: Number.NaN, longitude: 1 }, { latitude: 0, longitude: 0 }, { latitude: 91, longitude: 0 }, "x",
  ]) {
    assert.equal(armFrom({ ...base(), location }, now).location, undefined);
  }
  const negative = armFrom({ ...base(), location: { latitude: 1, longitude: 2, accuracy: -1 } }, now);
  assert.deepEqual(negative.location, { latitude: 1, longitude: 2 });
  assert.throws(() => locationFrom({ latitude: 0, longitude: 0 }), /Invalid location/);
});

test("device tokens are bounded and platform is closed", () => {
  assert.deepEqual(deviceFrom({ platform: "ios", token: "a".repeat(40) }), { platform: "ios", token: "a".repeat(40) });
  assert.throws(() => deviceFrom({ platform: "web", token: "a".repeat(40) }));
  assert.throws(() => deviceFrom({ platform: "ios", token: "a".repeat(40), session: "s".repeat(16) }), "a session needs its owner");
  assert.deepEqual(deviceFrom({ platform: "ios", token: "a".repeat(40), session: "s".repeat(16), ownerUid: "u" }),
    { platform: "ios", token: "a".repeat(40), session: "s".repeat(16) });
  assert.throws(() => deviceFrom({ platform: "ios", token: "short" }));
  assert.throws(() => deviceFrom({ platform: "ios", token: "a".repeat(30) + "<x>" }));
});

test("the shared phone fixture: the app and the backend agree on dialable and North American refusals", () => {
  const fixture = JSON.parse(readFileSync(join(__dirname, "../../../test/fixtures/phones.json"), "utf8")) as
    Record<"dialable" | "notDialable" | "serverOnly", string[]>;
  for (const phone of fixture.dialable) assert.equal(isDialable(phone), true, phone);
  for (const phone of [...fixture.notDialable, ...fixture.serverOnly]) assert.equal(isDialable(phone), false, phone);
});

test("a phone's locale never refuses an arm: language and region are kept, anything unusable becomes en-US", () => {
  const cases: [unknown, string][] = [
    ["en-GB", "en-GB"],
    ["de-DE-u-ca-gregory-hc-h23-ms-metric-nu-latn-fw-mon", "de-DE"], // what iOS's bcp47 identifier can carry
    ["fr", "fr"],
    ["not a locale!", "en-US"],
    ["", "en-US"],
    [undefined, "en-US"],
    [42, "en-US"],
    ["x".repeat(400), "en-US"],
  ];
  for (const [locale, expected] of cases) {
    assert.equal(armFrom({ ...base(), locale }, now).locale, expected, JSON.stringify(locale));
  }
});

test("the shared text fixture: what the app sends for a long name or medical entry is accepted at its limit", () => {
  const fixture = JSON.parse(readFileSync(join(__dirname, "../../../test/fixtures/texts.json"), "utf8")) as
    { cases: { input: string; limit: number; clipped: string }[] };
  for (const { input, limit, clipped } of fixture.cases) {
    assert.ok(clipped.length <= limit && clipped.length > 0, `${limit}: ${clipped}`);
    const person = limit === 100 ? { name: clipped } : { name: "Sam", medical: { allergies: [clipped] } };
    assert.doesNotThrow(() => armFrom({ ...base(), person }, now), `${limit}: ${clipped}`);
    if (input.trim().length > limit) {
      const raw = limit === 100 ? { name: input } : { name: "Sam", medical: { allergies: [input] } };
      assert.throws(() => armFrom({ ...base(), person: raw }, now), /Invalid/, "the unclipped text is over the limit");
    }
  }
});
