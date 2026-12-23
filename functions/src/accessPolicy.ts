/**
 * Pure access policy. Everything here is computed from server-side state
 * and a server clock, so a client can neither change its entitlements nor
 * influence the result by altering its own clock.
 */
import { DAY_MS, TRIAL_DAYS } from "./config";
import { toMs } from "./types";
import type {
  AccessDecision,
  AccessSource,
  DenyReason,
  UserRecord,
} from "./types";

type PolicyInput = Pick<
  UserRecord,
  "status" | "access" | "subscription" | "trialEndAt"
>;

export function emptyAccess(): UserRecord["access"] {
  return {
    approved: false,
    approvedAt: null,
    approvedBy: null,
    approvedUntil: null,
    revoked: false,
    revokedAt: null,
    revokedBy: null,
    revokedReason: null,
  };
}

export function trialWindow(now: number): { startAt: number; endAt: number } {
  return { startAt: now, endAt: now + TRIAL_DAYS * DAY_MS };
}

/**
 * Decides whether a user may use the app at time `now`.
 *
 * Allowed while ANY of these holds: the trial is running, a subscription is
 * paid and not yet expired, or an admin granted approval that has not been
 * revoked and has not run out. A block or a revocation always wins.
 */
export function evaluateAccess(user: PolicyInput, now: number): AccessDecision {
  if (user.status === "blocked") {
    return deny("blocked");
  }
  if (user.access.revoked) {
    return deny("revoked");
  }

  const active: Array<{ source: AccessSource; endAt: number | null }> = [];

  const trialEnd = toMs(user.trialEndAt);
  if (trialEnd !== null && now < trialEnd) {
    active.push({ source: "trial", endAt: trialEnd });
  }

  const sub = user.subscription;
  if (sub && sub.paymentStatus === "paid" && now < sub.endAt) {
    active.push({ source: "subscription", endAt: sub.endAt });
  }

  const access = user.access;
  if (
    access.approved &&
    (access.approvedUntil === null ||
      access.approvedUntil === undefined ||
      now < access.approvedUntil)
  ) {
    active.push({ source: "approved", endAt: access.approvedUntil ?? null });
  }

  if (active.length === 0) {
    return deny("expired");
  }

  // Prefer the entitlement with the latest end so the grant is not cut
  // short by a trial that ends before a subscription does.
  const ordered = [...active].sort((a, b) => rank(a.endAt) - rank(b.endAt));
  const best = ordered[ordered.length - 1];
  if (!best) return deny("expired");
  return {
    allowed: true,
    reason: null,
    accessEndAt: best.endAt,
    source: best.source,
  };
}

/** Unlimited entitlements sort after every dated one. */
function rank(endAt: number | null): number {
  return endAt === null ? Number.MAX_SAFE_INTEGER : endAt;
}

function deny(reason: DenyReason): AccessDecision {
  return { allowed: false, reason, accessEndAt: null, source: null };
}

export function subscriptionWindow(startAt: number, durationDays: number): {
  startAt: number;
  endAt: number;
} {
  return { startAt, endAt: startAt + durationDays * DAY_MS };
}

export function extendedTrialEnd(currentEndAt: number | null, now: number, extraDays: number): number {
  const base = Math.max(now, currentEndAt ?? now);
  return base + extraDays * DAY_MS;
}

export function approvalEnd(currentUntil: number | null, now: number, days: number | null): number | null {
  if (days === null) return null;
  // Extending stacks on whatever is still left, never on time already used.
  const base = Math.max(now, currentUntil ?? now);
  return base + days * DAY_MS;
}
