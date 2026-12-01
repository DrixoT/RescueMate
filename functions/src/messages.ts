import twilio from "twilio";
import type { EmergencyLocation, EmergencyMedical, EmergencyTrigger } from "./contract";

// Everything a contact reads or hears. All user text reaches TwiML through
// the Twilio builders, which escape it, so a name cannot inject markup.

const VOICE = { voice: "Polly.Joanna-Neural", language: "en-US" } as const;

const happened: Record<EmergencyTrigger, string> = {
  sos: "pressed their emergency SOS button",
  fall: "may have fallen and did not respond to a check",
  heartRate: "had a dangerous heart rate reading and did not respond to a check",
};

export function mapsLink({ latitude, longitude }: EmergencyLocation): string {
  return `https://maps.google.com/?q=${latitude.toFixed(5)},${longitude.toFixed(5)}`;
}

export function alertText(person: string, trigger: EmergencyTrigger, location?: EmergencyLocation): string {
  const where = location
    ? `Location: ${mapsLink(location)}${location.accuracy ? ` (within about ${Math.round(location.accuracy)} m)` : ""}`
    : "Their location is not available.";
  return `RescueMate emergency: ${person} ${happened[trigger]}. ${where}\n` +
    "Call them now. If you cannot reach them, call local emergency services. " +
    "Reply to this text or press 1 on our call to tell them you are responding.";
}

export function allClearText(person: string): string {
  return `RescueMate: ${person} has marked themselves safe. No further action is needed. Thank you.`;
}

export function replyThanksText(person: string): string {
  return `Thank you. ${person} has been told you are responding.`;
}

/** When more than one alert to this phone is live, a reply cannot say which: no names, nobody told. */
export function replyAmbiguousText(): string {
  return "RescueMate: more than one alert was sent to this number, so we could not tell which one you answered. " +
    "Please call the person directly.";
}

function list(label: string, entries?: string[]): string {
  return entries?.length ? `${label}: ${entries.join(", ")}.` : "";
}

export function medicalSpeech(medical?: EmergencyMedical): string {
  if (!medical) return "";
  const parts = [
    medical.bloodType ? `Blood type: ${medical.bloodType}.` : "",
    list("Conditions", medical.conditions),
    list("Medications", medical.medications),
    list("Allergies", medical.allergies),
  ].filter(Boolean);
  return parts.length ? `Medical information they chose to share. ${parts.join(" ")}` : "";
}

/**
 * Where the person is, as the call can honestly put it. `texted` is true only
 * when the carrier confirmed this contact's alert text (texted, delivered or
 * replied to); otherwise the call speaks the location itself.
 */
export interface Whereabouts {
  location?: EmergencyLocation;
  texted: boolean;
}

function spokenLocation({ location, texted }: Whereabouts): string {
  if (location?.address) return `Their last known location is ${location.address}.`;
  if (location && texted) return "Their location has been sent to you by text message.";
  if (location) {
    return `Their last known location is latitude ${location.latitude.toFixed(4)}, ` +
      `longitude ${location.longitude.toFixed(4)}.`;
  }
  return "Their location is not available.";
}

export interface CallScript extends Whereabouts {
  contactName: string;
  person: string;
  trigger: EmergencyTrigger;
  medical?: EmergencyMedical;
}

/** The alert itself, wrapped in a one-digit Gather posting to `action`. */
export function alertTwiml(script: CallScript, action: string): string {
  const response = new twilio.twiml.VoiceResponse();
  const gather = response.gather({ numDigits: 1, timeout: 8, action, method: "POST", actionOnEmptyResult: true });
  gather.say(VOICE, `This is an emergency call from RescueMate for ${script.contactName}.`);
  gather.pause({ length: 1 });
  gather.say(VOICE, `${script.person} ${happened[script.trigger]}. ${spokenLocation(script)} ${medicalSpeech(script.medical)}`);
  gather.say(VOICE, "Press 1 if you are responding. Press 9 to hear this again.");
  return response.toString();
}

export function respondingTwiml(person: string, where: Whereabouts): string {
  const response = new twilio.twiml.VoiceResponse();
  const location = where.texted && where.location && !where.location.address
    ? "Their location is in the text message we sent you." : spokenLocation(where);
  response.say(VOICE, `Thank you. ${person} will be told you are responding. ${location} Goodbye.`);
  response.hangup();
  return response.toString();
}

export function goodbyeTwiml(where: Whereabouts): string {
  const response = new twilio.twiml.VoiceResponse();
  response.say(VOICE, where.texted ? "We have sent you the details by text message. Goodbye." : `${spokenLocation(where)} Goodbye.`);
  response.hangup();
  return response.toString();
}

export function endedTwiml(person?: string): string {
  const response = new twilio.twiml.VoiceResponse();
  response.say(VOICE, person
    ? `This is RescueMate. ${person} has marked themselves safe. No action is needed. Goodbye.`
    : "This RescueMate alert has ended. Goodbye.");
  response.hangup();
  return response.toString();
}

export function messageTwiml(body?: string): string {
  const response = new twilio.twiml.MessagingResponse();
  if (body) response.message(body);
  return response.toString();
}

export const alertPush = (person: string) => ({
  title: "Emergency alert",
  body: `${person} may need help. Open RescueMate to see where they are.`,
});

export const responsePush = (contactName: string) => ({
  title: "Help is on the way",
  body: `${contactName} is responding to your alert.`,
});
