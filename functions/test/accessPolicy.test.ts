import { describe, expect, it } from "vitest";
import {
  approvalEnd,
  evaluateAccess,
  extendedTrialEnd,
  subscriptionWindow,
  trialWindow,
} from "../src/accessPolicy";
import { TRIAL_DAYS } from "../src/config";
import type { UserRecord } from "../src/types";

const DAY = 24 * 60 * 60 * 1000;
const NOW = 1_800_000_000_000; // fixed server time

function user(overrides: Partial<UserRecord> = {}): UserRecord {
  return {
    uid: "u1",
    role: "user",
    status: "active",
    fullName: "Test User",
    phone: "251911223344",
    address: "Addis Ababa",
    authEmail: "251911223344@phone.sfetlehulum.app",
    createdAt: NOW - DAY,
    updatedAt: NOW - DAY,
    lastLoginAt: NOW - DAY,
    trialStartAt: NOW - DAY,
    trialEndAt: NOW - DAY + TRIAL_DAYS * DAY,
    access: {
      approved: false,
      approvedAt: null,
      approvedBy: null,
      approvedUntil: null,
      revoked: false,
      revokedAt: null,
      revokedBy: null,
      revokedReason: null,
    },
    subscription: null,
    device: null,
    pendingDevice: null,
    blockedAt: null,
    blockedBy: null,
    blockReason: null,
    ...overrides,
  };
}

describe("trial window", () => {
  it("is 14 days from now", () => {
    const w = trialWindow(NOW);
    expect(w.endAt - w.startAt).toBe(TRIAL_DAYS * DAY);
    expect(TRIAL_DAYS).toBe(14);
  });
});

/** A user whose 14-day trial has already ended (subscription-only state). */
function afterTrial(overrides: Partial<UserRecord> = {}): UserRecord {
  return user({
    trialStartAt: NOW - 15 * DAY,
    trialEndAt: NOW - DAY,
    ...overrides,
  });
}

describe("evaluateAccess", () => {
  it("allows during the trial", () => {
    const u = user();
    const decision = evaluateAccess(u, NOW);
    expect(decision.allowed).toBe(true);
    expect(decision.source).toBe("trial");
    expect(decision.accessEndAt).toBe(u.trialEndAt);
  });

  it("denies after the trial with reason expired", () => {
    const u = user();
    const decision = evaluateAccess(u, u.trialEndAt + 1);
    expect(decision.allowed).toBe(false);
    expect(decision.reason).toBe("expired");
  });

  it("allows a paid, unexpired subscription after the trial", () => {
    const u = afterTrial({
      subscription: {
        planId: "p1",
        planName: "Monthly",
        durationDays: 30,
        amount: 300,
        currency: "ETB",
        paymentStatus: "paid",
        startAt: NOW,
        endAt: NOW + 30 * DAY,
        assignedAt: NOW,
        assignedBy: "admin",
        paidAt: NOW,
      },
    });
    const decision = evaluateAccess(u, u.trialEndAt + 1);
    expect(decision.allowed).toBe(true);
    expect(decision.source).toBe("subscription");
  });

  it("denies an unpaid subscription even before expiry", () => {
    const u = afterTrial({
      subscription: {
        planId: "p1",
        planName: "Monthly",
        durationDays: 30,
        amount: 300,
        currency: "ETB",
        paymentStatus: "pending",
        startAt: NOW,
        endAt: NOW + 30 * DAY,
        assignedAt: NOW,
        assignedBy: "admin",
        paidAt: null,
      },
    });
    expect(evaluateAccess(u, NOW).allowed).toBe(false);
  });

  it("denies a paid but expired subscription", () => {
    const u = afterTrial({
      subscription: {
        planId: "p1",
        planName: "Monthly",
        durationDays: 30,
        amount: 300,
        currency: "ETB",
        paymentStatus: "paid",
        startAt: NOW - 31 * DAY,
        endAt: NOW - DAY,
        assignedAt: NOW - 31 * DAY,
        assignedBy: "admin",
        paidAt: NOW - 31 * DAY,
      },
    });
    expect(evaluateAccess(u, NOW)).toMatchObject({ allowed: false, reason: "expired" });
  });

  it("admin approval grants access after the trial", () => {
    const u = afterTrial({
      access: {
        approved: true,
        approvedAt: NOW,
        approvedBy: "admin",
        approvedUntil: null,
        revoked: false,
        revokedAt: null,
        revokedBy: null,
        revokedReason: null,
      },
    });
    const decision = evaluateAccess(u, u.trialEndAt + DAY);
    expect(decision.allowed).toBe(true);
    expect(decision.source).toBe("approved");
    expect(decision.accessEndAt).toBeNull();
  });

  it("a dated approval expires", () => {
    const u = afterTrial({
      access: {
        approved: true,
        approvedAt: NOW - 10 * DAY,
        approvedBy: "admin",
        approvedUntil: NOW - DAY,
        revoked: false,
        revokedAt: null,
        revokedBy: null,
        revokedReason: null,
      },
    });
    expect(evaluateAccess(u, NOW)).toMatchObject({ allowed: false, reason: "expired" });
  });

  it("a block always wins, even with an active subscription", () => {
    const u = afterTrial({
      status: "blocked",
      subscription: {
        planId: "p1",
        planName: "Monthly",
        durationDays: 30,
        amount: 300,
        currency: "ETB",
        paymentStatus: "paid",
        startAt: NOW,
        endAt: NOW + 30 * DAY,
        assignedAt: NOW,
        assignedBy: "admin",
        paidAt: NOW,
      },
    });
    expect(evaluateAccess(u, NOW)).toMatchObject({ allowed: false, reason: "blocked" });
  });

  it("a revocation always wins", () => {
    const u = afterTrial({
      access: {
        approved: true,
        approvedAt: NOW,
        approvedBy: "admin",
        approvedUntil: null,
        revoked: true,
        revokedAt: NOW,
        revokedBy: "admin",
        revokedReason: "abuse",
      },
    });
    expect(evaluateAccess(u, NOW)).toMatchObject({ allowed: false, reason: "revoked" });
  });

  it("uses the longest entitlement end", () => {
    const u = afterTrial({
      subscription: {
        planId: "p1",
        planName: "Half year",
        durationDays: 180,
        amount: 1500,
        currency: "ETB",
        paymentStatus: "paid",
        startAt: NOW,
        endAt: NOW + 180 * DAY,
        assignedAt: NOW,
        assignedBy: "admin",
        paidAt: NOW,
      },
    });
    const decision = evaluateAccess(u, NOW);
    expect(decision.accessEndAt).toBe(NOW + 180 * DAY);
    expect(decision.source).toBe("subscription");
  });
});

describe("window helpers", () => {
  it("subscriptionWindow spans durationDays", () => {
    const w = subscriptionWindow(NOW, 90);
    expect(w.endAt - w.startAt).toBe(90 * DAY);
  });

  it("extendedTrialEnd stacks on remaining trial time", () => {
    const currentEnd = NOW + 5 * DAY;
    expect(extendedTrialEnd(currentEnd, NOW, 7)).toBe(currentEnd + 7 * DAY);
  });

  it("extendedTrialEnd uses now when the trial already ended", () => {
    expect(extendedTrialEnd(NOW - DAY, NOW, 7)).toBe(NOW + 7 * DAY);
  });

  it("approvalEnd stacks on remaining approval time", () => {
    const until = NOW + 3 * DAY;
    expect(approvalEnd(until, NOW, 10)).toBe(until + 10 * DAY);
  });

  it("approvalEnd returns null for unlimited", () => {
    expect(approvalEnd(NOW, NOW, null)).toBeNull();
  });
});
