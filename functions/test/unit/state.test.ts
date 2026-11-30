import assert from "node:assert/strict";
import { test } from "node:test";
import type { EmergencyStatus } from "../../src/contract";
import {
  ARM_LIMITS, DAY, EmergencyAction, HOUR, MINUTE, accountIsLive, admit, callStatusFrom, messageStatusFrom, raise, transition,
} from "../../src/state";

const statuses: EmergencyStatus[] = ["armed", "alerting", "resolved", "cancelled", "failed"];
const actions: EmergencyAction[] = ["alert", "cancel", "resolve", "fail", "locate"];

test("every transition and every illegal transition", () => {
  const legal: Record<string, EmergencyStatus> = {
    "armed/alert": "alerting", "armed/cancel": "cancelled", "armed/locate": "armed",
    "alerting/alert": "alerting", "alerting/resolve": "resolved", "alerting/fail": "failed", "alerting/locate": "alerting",
    "cancelled/cancel": "cancelled",
    "resolved/alert": "resolved", "resolved/resolve": "resolved",
    "failed/alert": "failed", "failed/fail": "failed", "failed/resolve": "resolved",
  };
  for (const status of statuses) {
    for (const action of actions) {
      assert.equal(transition(status, action), legal[`${status}/${action}`], `${status} + ${action}`);
    }
  }
});

test("nothing leaves a final state except as an idempotent repeat, or failed to resolved", () => {
  for (const status of ["resolved", "cancelled", "failed"] as const) {
    for (const action of actions) {
      const next = transition(status, action);
      assert.ok(next === undefined || next === status || (status === "failed" && next === "resolved"), `${status} + ${action}`);
    }
  }
});

test("arm limits: 3 per rolling hour", () => {
  const now = 10 * DAY;
  const two = [now - 50 * MINUTE, now - 10 * MINUTE];
  assert.deepEqual(admit(two, now, ARM_LIMITS), [...two, now]);
  const three = [...two, now - MINUTE];
  assert.equal(admit(three, now, ARM_LIMITS), undefined);
  // The oldest leaves the window one millisecond after the hour.
  const edge = [now - HOUR, now - 10 * MINUTE, now - MINUTE];
  assert.ok(admit(edge, now, ARM_LIMITS));
  assert.equal(admit([now - HOUR + 1, now - 10 * MINUTE, now - MINUTE], now, ARM_LIMITS), undefined);
});

test("arm limits: 10 per rolling day, and old events are dropped", () => {
  const now = 10 * DAY;
  const spaced = Array.from({ length: 9 }, (_, i) => now - 2 * HOUR * (i + 1));
  assert.equal(admit(spaced, now, ARM_LIMITS)?.length, 10);
  const ten = [...spaced, now - 23.5 * HOUR];
  assert.equal(admit(ten, now, ARM_LIMITS), undefined);
  const stale = [now - DAY - 1, now - 2 * DAY];
  assert.deepEqual(admit(stale, now, ARM_LIMITS), [now]);
});

test("attempt status only moves up", () => {
  assert.equal(raise("queued", "calling"), "calling");
  assert.equal(raise("calling", "noAnswer"), "noAnswer");
  assert.equal(raise("reached", "noAnswer"), "reached");
  assert.equal(raise("delivered", "texted"), "delivered");
  assert.equal(raise("failed", "texted"), "failed");
  assert.equal(raise("delivered", "reached"), "reached");
});

test("Twilio statuses map only to evidence they prove", () => {
  assert.equal(callStatusFrom("queued"), "calling");
  assert.equal(callStatusFrom("in-progress"), "calling");
  assert.equal(callStatusFrom("completed"), "noAnswer");
  assert.equal(callStatusFrom("busy"), "noAnswer");
  assert.equal(callStatusFrom("failed"), "failed");
  assert.equal(callStatusFrom("bogus"), undefined);
  assert.equal(messageStatusFrom("queued"), "queued");
  assert.equal(messageStatusFrom("sent"), "texted");
  assert.equal(messageStatusFrom("delivered"), "delivered");
  assert.equal(messageStatusFrom("undelivered"), "failed");
});

test("deletedOrDisabledUserCannotSpendWithAnUnexpiredJWT: the account rule matches Admin's revocation check", () => {
  const signedIn = 1_700_000_000; // auth_time, seconds
  assert.equal(accountIsLive({ disabled: false }, signedIn), true);
  assert.equal(accountIsLive({ disabled: true }, signedIn), false);
  assert.equal(accountIsLive({ disabled: false, tokensValidAfterTime: new Date((signedIn + 60) * 1000).toUTCString() }, signedIn),
    false, "tokens issued before a revocation are refused");
  assert.equal(accountIsLive({ disabled: false, tokensValidAfterTime: new Date(signedIn * 1000).toUTCString() }, signedIn), true);
  assert.equal(accountIsLive({ disabled: false }, undefined), true, "no auth_time, no revocation to compare");
});
