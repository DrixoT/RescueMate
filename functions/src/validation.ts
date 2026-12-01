import { FunctionsErrorCode, HttpsError } from "firebase-functions/v2/https";
// The "max" metadata is the only build that can tell premium-rate and
// shared-cost numbers from ordinary ones, country by country.
import { parsePhoneNumberFromString } from "libphonenumber-js/max";
import type {
  ErrorDetails, ErrorReason, ArmEmergencyRequest, EmergencyContact, EmergencyLocation, EmergencyMedical, EmergencyPerson,
  RegisterDeviceRequest, ResolveEmergencyRequest,
} from "./contract";
import { MINUTE } from "./state";

/** Every refusal carries a reason from the contract's closed set. */
export function refuse(code: FunctionsErrorCode, reason: ErrorReason, message: string,
  extra: Omit<ErrorDetails, "reason"> = {}): never {
  throw new HttpsError(code, message, { reason, ...extra } satisfies ErrorDetails);
}

export function invalid(field: string): never {
  refuse("invalid-argument", "invalid", `Invalid ${field}.`);
}

export function object(value: unknown, field: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) invalid(field);
  return value as Record<string, unknown>;
}

function text(value: unknown, max: number, field: string): string {
  if (typeof value !== "string") invalid(field);
  const trimmed = value.trim();
  // Control characters and lone surrogates are not valid XML or SMS text.
  if (!trimmed || trimmed.length > max || /[\p{Cc}\p{Cs}￾￿]/u.test(trimmed)) invalid(field);
  return trimmed;
}

const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

export function isEmergencyId(value: unknown): value is string {
  return typeof value === "string" && UUID_V4.test(value);
}

export function idFrom(value: unknown): string {
  const { id } = object(value, "request");
  if (!isEmergencyId(id)) invalid("id");
  return id;
}

/**
 * Refuses a request the phone meant for another account: the Firebase SDK
 * fetches its credential after the app checked who is signed in, so a switch
 * in between would otherwise act as the wrong person. Absent (older apps):
 * nothing to check.
 */
export function requireOwner(value: unknown, uid: string,
  message = "This emergency belongs to another account. Sign in with that account to send it."): void {
  const { ownerUid } = object(value, "request");
  if (ownerUid === undefined) return;
  if (typeof ownerUid !== "string") invalid("ownerUid");
  if (ownerUid !== uid) refuse("failed-precondition", "wrong-account", message);
}

export function isUid(value: unknown): value is string {
  return typeof value === "string" && value.length > 0 && value.length <= 128 &&
    !/[/\p{Cc}]/u.test(value) && value !== "." && value !== ".." && !/^__.*__$/.test(value);
}

const DIALABLE = new Set(["FIXED_LINE", "MOBILE", "FIXED_LINE_OR_MOBILE", "VOIP"]);

/** E.164 for a dialable personal number; premium, toll-free and short codes fail. */
export function isDialable(value: unknown): value is string {
  if (typeof value !== "string" || !/^\+[1-9]\d{6,14}$/.test(value)) return false;
  const phone = parsePhoneNumberFromString(value);
  const type = phone?.getType();
  return phone?.number === value && phone.isValid() && type !== undefined && DIALABLE.has(type);
}

function coordinate(value: unknown, limit: number): number | undefined {
  return typeof value === "number" && Number.isFinite(value) && Math.abs(value) <= limit ? value : undefined;
}

/** A usable location, or undefined for sensor junk (NaN, 0,0, iOS's negative accuracy). */
function usableLocation(value: unknown): EmergencyLocation | undefined {
  if (!value || typeof value !== "object") return undefined;
  const input = value as Record<string, unknown>;
  const latitude = coordinate(input.latitude, 90);
  const longitude = coordinate(input.longitude, 180);
  if (latitude === undefined || longitude === undefined || (latitude === 0 && longitude === 0)) return undefined;
  const accuracy = coordinate(input.accuracy, 100_000);
  let address: string | undefined;
  try {
    address = input.address === undefined ? undefined : text(input.address, 180, "address");
  } catch {
    address = undefined;
  }
  return {
    latitude, longitude,
    ...(address === undefined ? {} : { address }),
    ...(accuracy === undefined || accuracy < 0 ? {} : { accuracy }),
  };
}

export function locationFrom(value: unknown): EmergencyLocation {
  return usableLocation(value) ?? invalid("location");
}

/** A saved contact. An undialable phone is kept in its place and refused per contact when alerting. */
function contactFrom(value: unknown): EmergencyContact {
  const input = object(value, "contact");
  const phone = text(input.phone, 32, "contact phone");
  if (input.uid !== undefined && !isUid(input.uid)) invalid("linked contact uid");
  return {
    name: text(input.name, 100, "contact name"),
    phone,
    relationship: text(input.relationship, 80, "relationship"),
    ...(input.uid === undefined ? {} : { uid: input.uid }),
  };
}

function personFrom(value: unknown): EmergencyPerson {
  const input = object(value, "person");
  const name = text(input.name, 100, "person name");
  if (input.medical === undefined) return { name };
  const medical = object(input.medical, "medical summary");
  const result: EmergencyMedical = {};
  if (medical.bloodType !== undefined) result.bloodType = text(medical.bloodType, 12, "blood type");
  for (const field of ["conditions", "medications", "allergies"] as const) {
    const entries = medical[field];
    if (entries === undefined) continue;
    if (!Array.isArray(entries) || entries.length > 4) invalid(field);
    result[field] = entries.map((entry) => text(entry, 45, field));
  }
  return { name, medical: result };
}

export function armFrom(value: unknown, now: number): ArmEmergencyRequest {
  const id = idFrom(value);
  const input = object(value, "request");
  const { trigger, deadline } = input;
  if (trigger !== "sos" && trigger !== "fall" && trigger !== "heartRate") invalid("trigger");
  // How far in the past is judged when the emergency is created, so a retry
  // of an existing one is never refused for its age.
  if (typeof deadline !== "number" || !Number.isSafeInteger(deadline) || deadline > now + 15 * MINUTE) {
    invalid("deadline");
  }
  if (!Array.isArray(input.contacts) || input.contacts.length < 1 || input.contacts.length > 5) invalid("contacts");
  const contacts = input.contacts.map(contactFrom);
  if (new Set(contacts.map(({ phone }) => phone)).size !== contacts.length) invalid("contacts: duplicate phone");
  // One unusable saved number must not silence the rest of the circle.
  if (!contacts.some(({ phone }) => isDialable(phone))) invalid("contact phone");
  const locale = localeFrom(input.locale);
  const location = usableLocation(input.location);
  return {
    id, trigger, deadline, contacts, person: personFrom(input.person), locale,
    ...(location ? { location } : {}),
  };
}

const DEFAULT_LOCALE = "en-US";

/**
 * The language and region of the phone's locale, for the call and text copy. Never a reason to refuse an
 * emergency: missing, overlong or unparseable becomes the default; extensions (calendar, hour cycle, units)
 * are dropped.
 */
export function localeFrom(value: unknown): string {
  if (typeof value !== "string" || !value.trim() || value.length > 200) return DEFAULT_LOCALE;
  try {
    const locale = new Intl.Locale(value.trim());
    const tag = locale.region ? `${locale.language}-${locale.region}` : locale.language;
    return /^[a-z]{2,3}(-[A-Z]{2}|-\d{3})?$/.test(tag) ? tag : DEFAULT_LOCALE;
  } catch {
    return DEFAULT_LOCALE;
  }
}

export function resolveFrom(value: unknown): ResolveEmergencyRequest {
  const id = idFrom(value);
  if (object(value, "request").outcome !== "safe") invalid("outcome");
  return { id, outcome: "safe" };
}

export function deviceFrom(value: unknown): RegisterDeviceRequest {
  const { platform, token, session, ownerUid } = object(value, "request");
  if (platform !== "ios" && platform !== "android") invalid("platform");
  if (typeof token !== "string" || !/^[A-Za-z0-9_:-]{20,4096}$/.test(token)) invalid("device token");
  if (session !== undefined && (typeof session !== "string" || !/^[A-Za-z0-9_-]{16,64}$/.test(session))) {
    invalid("session");
  }
  // Apps that send a session are new enough to say whose sign-in it is.
  if (session !== undefined && typeof ownerUid !== "string") invalid("ownerUid");
  return { platform, token, ...(session === undefined ? {} : { session }) };
}

export function requireEmpty(value: unknown): void {
  if (value == null) return;
  if (Object.keys(object(value, "request")).length !== 0) invalid("request");
}
