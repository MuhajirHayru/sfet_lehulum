/**
 * Constants shared by the Cloud Functions. Anything the mobile app or the
 * admin dashboard also needs is noted next to the constant.
 */

/** Region for every callable. Must match `functionsRegion` in the app and dashboard. */
export const REGION = "africa-south1";

/** Length of the free trial, counted from the registration instant (server time). */
export const TRIAL_DAYS = 14;
export const DAY_MS = 24 * 60 * 60 * 1000;

/**
 * How long a signed access grant may be used offline. The app re-checks
 * online whenever it can and only falls back to the cached grant when the
 * network is unavailable, so this bounds how long a lock-out (block,
 * expiry, revocation) can be delayed by being offline.
 */
export const GRANT_TTL_HOURS = intFromEnv("GRANT_TTL_HOURS", 72);

/**
 * Phone numbers are mapped to a Firebase Auth identity of the form
 * `<digits>@<domain>` so phone + password login works without SMS.
 * Must equal `authEmailDomain` in lib/core/phone.dart.
 */
export const AUTH_EMAIL_DOMAIN = "phone.sfetlehulum.app";

export const MAX_NAME_LENGTH = 80;
export const MAX_ADDRESS_LENGTH = 300;
export const MIN_PASSWORD_LENGTH = 8;
export const MAX_PASSWORD_LENGTH = 128;

/** Upper bounds for list endpoints (keeps a single dashboard load cheap). */
export const USERS_LIST_LIMIT = 1000;
export const AUDIT_PAGE_SIZE = 50;
export const AUDIT_PAGE_MAX = 200;
export const PAYMENTS_HISTORY_LIMIT = 50;

/** Do not rewrite lastLoginAt more often than this. */
export const LAST_LOGIN_WRITE_INTERVAL_MS = 15 * 60 * 1000;

/** Auth accounts that never finished registration are deleted after this. */
export const UNREGISTERED_GRACE_MS = DAY_MS;

export const PLAN_MIN_DURATION_DAYS = 1;
export const PLAN_MAX_DURATION_DAYS = 3650;
export const PLAN_MAX_AMOUNT = 1_000_000_000;

function intFromEnv(name: string, fallback: number): number {
  const raw = process.env[name];
  if (!raw) return fallback;
  const value = Number.parseInt(raw, 10);
  return Number.isFinite(value) && value > 0 ? value : fallback;
}
