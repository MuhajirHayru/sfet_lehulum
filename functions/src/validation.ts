/**
 * Input validation. Every callable validates its input with these helpers
 * before touching Firestore or Auth, so malformed or oversized values are
 * rejected with a clear error and never stored.
 */
import { HttpsError } from "firebase-functions/v2/https";
import {
  AUTH_EMAIL_DOMAIN,
  MAX_ADDRESS_LENGTH,
  MAX_NAME_LENGTH,
} from "./config";
import type { DeviceInfo } from "./types";

/** thrown as HttpsError("invalid-argument") */
export function invalid(message: string, code: string): HttpsError {
  return new HttpsError("invalid-argument", message, { code });
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/**
 * Normalizes a phone number to digits only in international form without
 * "+".
 *
 * Ethiopian numbers may be written 09xxxxxxxxx, 9xxxxxxxx, 2519xxxxxxxxx or
 * +2519xxxxxxxxx and all map to 2519xxxxxxxx. Other international numbers
 * are accepted as 8-15 digits. Returns null when the value is not a usable
 * phone number.
 *
 * Must behave exactly like `normalizePhone` in lib/core/phone.dart.
 */
export function normalizePhone(raw: string): string | null {
  let digits = raw.replace(/\D/g, "");
  if (digits.startsWith("00")) digits = digits.slice(2);
  if (digits.startsWith("0")) {
    // Local form: must be exactly 10 digits (09xxxxxxxxx / 07xxxxxxxxx).
    if (digits.length !== 10) return null;
    digits = "251" + digits.slice(1);
  } else if (digits.length === 9 && digits.startsWith("9")) {
    digits = "251" + digits;
  }
  if (digits.startsWith("251")) {
    return /^251[79]\d{8}$/.test(digits) ? digits : null;
  }
  return digits.length >= 8 && digits.length <= 15 ? digits : null;
}

export function phoneToAuthEmail(phone: string): string {
  return `${phone}@${AUTH_EMAIL_DOMAIN}`;
}

export function requireString(
  value: unknown,
  field: string,
  { min = 1, max = MAX_NAME_LENGTH }: { min?: number; max?: number } = {},
): string {
  if (typeof value !== "string") {
    throw invalid(`${field} is required.`, "invalid-" + field);
  }
  const trimmed = value.trim();
  if (trimmed.length < min || trimmed.length > max) {
    throw invalid(
      `${field} must be between ${min} and ${max} characters.`,
      "invalid-" + field,
    );
  }
  // Reject control characters (they break logs and the admin UI).
  if (/[\u0000-\u001f\u007f]/.test(trimmed)) {
    throw invalid(`${field} contains invalid characters.`, "invalid-" + field);
  }
  return trimmed;
}

export function optionalString(
  value: unknown,
  field: string,
  max: number,
): string | undefined {
  if (value === undefined || value === null) return undefined;
  if (typeof value !== "string") {
    throw invalid(`${field} must be text.`, "invalid-" + field);
  }
  const trimmed = value.trim();
  if (trimmed.length > max) {
    throw invalid(`${field} must be at most ${max} characters.`, "invalid-" + field);
  }
  return trimmed;
}

export function requirePhone(value: unknown, field = "phone"): string {
  if (typeof value !== "string") {
    throw invalid(`${field} is required.`, "invalid-" + field);
  }
  const phone = normalizePhone(value);
  if (!phone) {
    throw invalid("Enter a valid phone number.", "invalid-" + field);
  }
  return phone;
}

export function requireUid(value: unknown): string {
  if (typeof value !== "string" || !/^[A-Za-z0-9]{20,128}$/.test(value)) {
    throw invalid("A valid user id is required.", "invalid-uid");
  }
  return value;
}

export function requireDocumentId(value: unknown, field: string): string {
  if (
    typeof value !== "string" ||
    value.length === 0 ||
    value.length > 128 ||
    value === "." ||
    value === ".." ||
    value.includes("/")
  ) {
    throw invalid(`${field} is not a valid id.`, "invalid-" + field);
  }
  return value;
}

/**
 * Device identifiers: ANDROID_ID (16 hex chars) or a UUID, plus a little
 * slack for future platforms. Never contains a "/" so it is safe as a
 * Firestore document id.
 */
export function isValidDeviceId(id: string): boolean {
  return /^[A-Za-z0-9._:-]{8,128}$/.test(id) && id !== "." && id !== "..";
}

export function parseDeviceInfo(value: unknown): DeviceInfo {
  if (!isRecord(value)) {
    throw invalid("Device information is required.", "invalid-device");
  }
  const id = value.id;
  if (typeof id !== "string" || !isValidDeviceId(id)) {
    throw invalid("Device information is missing or invalid.", "invalid-device");
  }
  const text = (v: unknown, max: number) =>
    typeof v === "string" ? v.replace(/[\u0000-\u001f\u007f]/g, "").slice(0, max) : "";
  return {
    id,
    model: text(value.model, 80),
    platform: text(value.platform, 40),
    osVersion: text(value.osVersion, 40),
    appVersion: text(value.appVersion, 40),
  };
}

export function requireInt(
  value: unknown,
  field: string,
  min: number,
  max: number,
): number {
  if (typeof value !== "number" || !Number.isInteger(value) || value < min || value > max) {
    throw invalid(`${field} must be a whole number between ${min} and ${max}.`, "invalid-" + field);
  }
  return value;
}

export function requireNumber(
  value: unknown,
  field: string,
  min: number,
  max: number,
): number {
  if (typeof value !== "number" || !Number.isFinite(value) || value < min || value > max) {
    throw invalid(`${field} must be a number between ${min} and ${max}.`, "invalid-" + field);
  }
  return Math.round(value * 100) / 100;
}

export function requireBoolean(value: unknown, field: string): boolean {
  if (typeof value !== "boolean") {
    throw invalid(`${field} must be true or false.`, "invalid-" + field);
  }
  return value;
}

/** Timestamp in ms; must be within the given window around "now". */
export function requireTimestamp(
  value: unknown,
  field: string,
  now: number,
  pastMs: number,
  futureMs: number,
): number {
  if (
    typeof value !== "number" ||
    !Number.isInteger(value) ||
    value < now - pastMs ||
    value > now + futureMs
  ) {
    throw invalid(`${field} is out of range.`, "invalid-" + field);
  }
  return value;
}

export function requirePassword(value: unknown): string {
  if (typeof value !== "string") {
    throw invalid("Password is required.", "invalid-password");
  }
  // Firebase Auth rejects passwords longer than 72 bytes; keep well below.
  if (Buffer.byteLength(value, "utf8") < 8 || Buffer.byteLength(value, "utf8") > 128) {
    throw invalid("Password must be between 8 and 128 bytes.", "invalid-password");
  }
  return value;
}

export const ADDRESS_MAX = MAX_ADDRESS_LENGTH;
