import { HttpsError, type FunctionsErrorCode } from "firebase-functions/https";

/** Raised when the grant signing key is missing or unusable. Callables must fail closed. */
export class GrantKeyError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "GrantKeyError";
  }
}

/**
 * Builds an HttpsError that carries a machine-readable `code` in `details`,
 * so clients can show a specific message without parsing English text.
 */
export function fail(
  httpCode: FunctionsErrorCode,
  message: string,
  code: string,
  extra: Record<string, unknown> = {},
): HttpsError {
  return new HttpsError(httpCode, message, { code, ...extra });
}

export const Errors = {
  unauthenticated: () =>
    fail("unauthenticated", "Sign in required.", "unauthenticated"),
  notRegistered: () =>
    fail(
      "failed-precondition",
      "This account has not finished registration.",
      "not-registered",
    ),
  blocked: () =>
    fail(
      "permission-denied",
      "This account has been blocked. Contact the admin.",
      "account-blocked",
    ),
  deviceAlreadyRegistered: () =>
    fail(
      "failed-precondition",
      "This device is already registered to another account. Contact the admin.",
      "device-already-registered",
    ),
  deviceMismatch: () =>
    fail(
      "failed-precondition",
      "This account is locked to another device. Contact the admin to change devices.",
      "device-mismatch",
    ),
  notAdmin: () =>
    fail("permission-denied", "Admin role required.", "not-admin"),
  notFound: (what: string) =>
    fail("not-found", `${what} was not found.`, "not-found"),
  invalid: (message: string, code: string) =>
    fail("invalid-argument", message, code),
  /** Wrong phone/password at login. Deliberately vague: no account enumeration. */
  /** Deliberately vague: no account enumeration. */
  badCredentials: () =>
    fail("unauthenticated", "Phone number or password is incorrect.", "bad-credentials"),
  tooManyAttempts: (retryAfterSec: number) =>
    fail(
      "resource-exhausted",
      `Too many attempts. Try again in ${retryAfterSec} seconds.`,
      "too-many-attempts",
      { retryAfterSec },
    ),
};
