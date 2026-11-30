import { readFileSync } from "node:fs";
import { after, before, test } from "node:test";
import { RulesTestEnvironment, assertFails, assertSucceeds, initializeTestEnvironment } from "@firebase/rules-unit-testing";
import {
  Timestamp, collection, deleteDoc, doc, getDoc, getDocs, serverTimestamp, setDoc, updateDoc,
} from "firebase/firestore";

let env: RulesTestEnvironment;
const [host, port] = process.env.FIRESTORE_EMULATOR_HOST!.split(":");

before(async () => {
  env = await initializeTestEnvironment({
    projectId: "demo-rescuemate-rules",
    firestore: { rules: readFileSync(`${__dirname}/../../../../firestore.rules`, "utf8"), host, port: Number(port) },
  });
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    const later = Timestamp.fromMillis(Date.now() + 86_400_000);
    await setDoc(doc(db, "users/owner/emergencies/e1"), {
      status: "alerting", linkedUids: ["friend"], location: { latitude: 1, longitude: 2 }, expiresAt: later,
    });
    // Alerting for longer than its retention: what it shares is no longer readable, even before TTL removes it.
    await setDoc(doc(db, "users/owner/emergencies/stale"), {
      status: "alerting", linkedUids: ["friend"], expiresAt: Timestamp.fromMillis(Date.now() - 1000),
    });
    await setDoc(doc(db, "users/owner/emergencies/stale/shared/medical"), { bloodType: "O+" });
    // Written before alerting started to carry a retention deadline.
    await setDoc(doc(db, "users/owner/emergencies/undated"), { status: "alerting", linkedUids: ["friend"] });
    await setDoc(doc(db, "users/owner/emergencies/undated/shared/medical"), { bloodType: "O+" });
    await setDoc(doc(db, "users/owner/emergencies/e2"), { status: "armed", linkedUids: ["friend"] });
    await setDoc(doc(db, "users/owner/emergencies/e1/attempts/sms-0"), { status: "queued" });
    await setDoc(doc(db, "users/owner/emergencies/e1/private/dispatch"), { contacts: [] });
    await setDoc(doc(db, "users/owner/emergencies/e1/shared/medical"), { bloodType: "O+" });
    await setDoc(doc(db, "users/owner/emergencies/e2/shared/medical"), { bloodType: "O+" });
    await setDoc(doc(db, "users/owner/emergencies/ended"), { status: "resolved", linkedUids: ["friend"] });
    await setDoc(doc(db, "users/owner/emergencies/ended/shared/medical"), { bloodType: "O+" });
    await setDoc(doc(db, "users/owner/emergencies/unreached"), { status: "failed", linkedUids: ["friend"], expiresAt: later });
    await setDoc(doc(db, "users/owner/emergencies/unreached/shared/medical"), { bloodType: "O+" });
    await setDoc(doc(db, "users/owner/private/limits"), { arms: [] });
    await setDoc(doc(db, "users/owner/devices/d1"), { token: "t" });
    await setDoc(doc(db, "smsRoutes/abc"), { uid: "owner" });
    await setDoc(doc(db, "limits/owner"), { arms: [] });
    await setDoc(doc(db, "deletedUsers/owner"), { at: 1 });
  });
});

after(async () => {
  await env.cleanup();
});

test("owners read and write their own profile, contacts, medical info and logs", async () => {
  const db = env.authenticatedContext("owner").firestore();
  await assertSucceeds(setDoc(doc(db, "users/owner"), { name: "Sam" }));
  await assertSucceeds(setDoc(doc(db, "users/owner/contacts/c1"), { name: "Ana" }));
  await assertSucceeds(setDoc(doc(db, "users/owner/medical_info/default"), { bloodType: "O+" }));
  await assertSucceeds(setDoc(doc(db, "users/owner/logs/l1"), { summary: "x" }));
  await assertFails(setDoc(doc(db, "users/owner/medical_info/other"), { bloodType: "O+" }));
});

test("nobody reads or writes another user's data", async () => {
  const db = env.authenticatedContext("stranger").firestore();
  await assertFails(getDoc(doc(db, "users/owner")));
  await assertFails(getDoc(doc(db, "users/owner/contacts/c1")));
  await assertFails(getDoc(doc(db, "users/owner/medical_info/default")));
  await assertFails(getDoc(doc(db, "users/owner/emergencies/e1")));
  await assertFails(setDoc(doc(db, "users/owner/contacts/c2"), { name: "x" }));
  const anon = env.unauthenticatedContext().firestore();
  await assertFails(getDoc(doc(anon, "users/owner/emergencies/e1")));
});

test("emergencies and attempts are owner-readable and client-unwritable", async () => {
  const db = env.authenticatedContext("owner").firestore();
  await assertSucceeds(getDoc(doc(db, "users/owner/emergencies/e1")));
  await assertSucceeds(getDocs(collection(db, "users/owner/emergencies")));
  await assertSucceeds(getDoc(doc(db, "users/owner/emergencies/e1/attempts/sms-0")));
  await assertSucceeds(getDoc(doc(db, "users/owner/emergencies/e1/private/dispatch")));
  await assertFails(setDoc(doc(db, "users/owner/emergencies/e1"), { status: "resolved" }));
  await assertFails(setDoc(doc(db, "users/owner/emergencies/e3"), { status: "armed" }));
  await assertFails(setDoc(doc(db, "users/owner/emergencies/e1/attempts/sms-0"), { status: "reached" }));
});

test("rate limits, reply routes and device registration are server-only", async () => {
  const db = env.authenticatedContext("owner").firestore();
  await assertFails(getDoc(doc(db, "users/owner/private/limits")));
  await assertFails(setDoc(doc(db, "users/owner/private/limits"), { arms: [] }));
  await assertFails(getDoc(doc(db, "smsRoutes/abc")));
  await assertFails(setDoc(doc(db, "users/owner/devices/d2"), { token: "t" }));
  await assertSucceeds(getDoc(doc(db, "users/owner/devices/d1")));
  await assertSucceeds(deleteDoc(doc(db, "users/owner/devices/d1")));
});

test("a linked contact may get the alerting emergency by path, and nothing else", async () => {
  const db = env.authenticatedContext("friend").firestore();
  await assertSucceeds(getDoc(doc(db, "users/owner/emergencies/e1")));
  await assertFails(getDoc(doc(db, "users/owner/emergencies/e2"))); // only armed
  await assertFails(getDocs(collection(db, "users/owner/emergencies")));
  await assertFails(getDoc(doc(db, "users/owner/emergencies/e1/attempts/sms-0")));
  await assertFails(getDoc(doc(db, "users/owner/emergencies/e1/private/dispatch")));
  await assertFails(getDoc(doc(db, "users/owner")));
});

test("a linked contact reads the shared medical details only while the owner still needs help", async () => {
  const friend = env.authenticatedContext("friend").firestore();
  await assertSucceeds(getDoc(doc(friend, "users/owner/emergencies/e1/shared/medical")));
  await assertSucceeds(getDoc(doc(friend, "users/owner/emergencies/unreached/shared/medical"))); // nobody else was reached
  await assertFails(getDoc(doc(friend, "users/owner/emergencies/e2/shared/medical"))); // only armed
  await assertSucceeds(getDoc(doc(friend, "users/owner/emergencies/ended"))); // may see that it ended
  await assertFails(getDoc(doc(friend, "users/owner/emergencies/ended/shared/medical"))); // but no longer the details
  await assertFails(getDoc(doc(friend, "users/owner/emergencies/stale/shared/medical"))); // past its retention
  await assertFails(getDoc(doc(friend, "users/owner/emergencies/undated/shared/medical"))); // no retention deadline
  await assertFails(getDocs(collection(friend, "users/owner/emergencies/e1/shared")));
  await assertFails(setDoc(doc(friend, "users/owner/emergencies/e1/shared/medical"), { bloodType: "A-" }));
  const stranger = env.authenticatedContext("stranger").firestore();
  await assertFails(getDoc(doc(stranger, "users/owner/emergencies/e1/shared/medical")));
  await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), "users/owner/emergencies/e1/shared/medical")));
  const owner = env.authenticatedContext("owner").firestore();
  await assertSucceeds(getDoc(doc(owner, "users/owner/emergencies/ended/shared/medical")));
  await assertFails(setDoc(doc(owner, "users/owner/emergencies/e1/shared/medical"), { bloodType: "A-" }));
});

test("an owner cannot read, reset or delete their own rate limits", async () => {
  const db = env.authenticatedContext("owner").firestore();
  for (const path of ["limits/owner", "deletedUsers/owner"]) {
    await assertFails(getDoc(doc(db, path)));
    await assertFails(setDoc(doc(db, path), { arms: [] }));
    await assertFails(deleteDoc(doc(db, path)));
  }
  await assertFails(getDoc(doc(db, "users/owner/private/limits")));
  await assertFails(setDoc(doc(db, "users/owner/private/limits"), { arms: [], tokens: [] }));
  await assertFails(updateDoc(doc(db, "users/owner/private/limits"), { arms: [] }));
  await assertFails(deleteDoc(doc(db, "users/owner/private/limits")));
  await assertFails(setDoc(doc(db, "users/owner/private/other"), { x: 1 }));
});

test("no client creates, changes or deletes anything under emergencies/**", async () => {
  for (const who of ["owner", "friend"]) {
    const db = env.authenticatedContext(who).firestore();
    await assertFails(setDoc(doc(db, "users/owner/emergencies/new"), { status: "armed", linkedUids: [] }));
    await assertFails(updateDoc(doc(db, "users/owner/emergencies/e1"), { status: "resolved" }));
    await assertFails(updateDoc(doc(db, "users/owner/emergencies/e1"), { location: { latitude: 0, longitude: 0 } }));
    await assertFails(deleteDoc(doc(db, "users/owner/emergencies/e1")));
    await assertFails(setDoc(doc(db, "users/owner/emergencies/e1/attempts/call-0"), { status: "reached" }));
    await assertFails(updateDoc(doc(db, "users/owner/emergencies/e1/attempts/sms-0"), { status: "delivered" }));
    await assertFails(deleteDoc(doc(db, "users/owner/emergencies/e1/attempts/sms-0")));
    await assertFails(setDoc(doc(db, "users/owner/emergencies/e1/private/dispatch"), { contacts: [] }));
    await assertFails(setDoc(doc(db, "users/owner/emergencies/e1/anything/x"), { a: 1 }));
  }
});

test("the owner may only record a signed-out session, exactly as the app writes it", async () => {
  const db = env.authenticatedContext("owner").firestore();
  const at = serverTimestamp();
  const expiresAt = Timestamp.fromMillis(Date.now() + 86_400_000);
  const path = (session: string) => doc(db, `users/owner/signedOutSessions/${session}`);
  await assertSucceeds(setDoc(path("session_0000000001"), { at, expiresAt }));
  await assertFails(setDoc(path("session_0000000001"), { at, expiresAt })); // no overwrite
  await assertFails(updateDoc(path("session_0000000001"), { expiresAt }));
  await assertFails(getDoc(path("session_0000000001")));
  await assertFails(deleteDoc(path("session_0000000001")));
  await assertFails(setDoc(path("session_0000000002"), { at, expiresAt, extra: 1 }));
  await assertFails(setDoc(path("session_0000000003"), { at }));
  await assertFails(setDoc(path("session_0000000004"), { at: Timestamp.fromMillis(1), expiresAt })); // at is the server time
  await assertFails(setDoc(path("session_0000000005"), { at, expiresAt: "later" }));
  await assertFails(setDoc(path("bad id"), { at, expiresAt }));
  const stranger = env.authenticatedContext("stranger").firestore();
  await assertFails(setDoc(doc(stranger, "users/owner/signedOutSessions/session_0000000006"), { at, expiresAt }));
});
