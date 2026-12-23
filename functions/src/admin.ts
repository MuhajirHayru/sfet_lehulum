/**
 * Admin API. Every function requires the `admin` custom claim, validates
 * its input, writes with the Admin SDK (bypassing security rules) and
 * appends to the audit log.
 */
import { onCall } from "firebase-functions/https";
import { getAuth } from "firebase-admin/auth";
import { Timestamp } from "firebase-admin/firestore";
import { createHash, randomBytes } from "node:crypto";
import { db, deviceDoc, planDoc, userDoc, USERS, PAYMENTS } from "./db";
import { Errors } from "./errors";
import { actorOf, clientIp, requireAdmin, type Actor } from "./auth";
import { audit } from "./audit";
import {
  AUDIT_PAGE_MAX,
  AUDIT_PAGE_SIZE,
  DAY_MS,
  MAX_NAME_LENGTH,
  PAYMENTS_HISTORY_LIMIT,
  PLAN_MAX_AMOUNT,
  PLAN_MAX_DURATION_DAYS,
  PLAN_MIN_DURATION_DAYS,
  REGION,
  USERS_LIST_LIMIT,
} from "./config";
import {
  approvalEnd,
  emptyAccess,
  extendedTrialEnd,
  subscriptionWindow,
} from "./accessPolicy";
import {
  toMs,
  type AuditAction,
  PaymentRecord,
  PaymentStatus,
  Plan,
  Subscription,
  UserRecord,
} from "./types";
import {
  ADDRESS_MAX,
  optionalString,
  requireDocumentId,
  requireInt,
  requireNumber,
  requirePassword,
  requireString,
  requireUid,
} from "./validation";

// ---------------------------------------------------------------------------
// reads
// ---------------------------------------------------------------------------

export interface ListUsersInput {
  search?: string;
  /** "all" | "trial" | "active" | "expired" | "blocked" | "unapproved" | "pending_device" */
  filter?: string;
  /** Firestore doc id to start after (pagination). */
  startAfter?: string;
  limit?: number;
}

export interface AdminUserSummary {
  uid: string;
  fullName: string;
  phone: string;
  address: string;
  status: string;
  role: string;
  createdAt: number;
  lastLoginAt: number | null;
  trialEndAt: number;
  subscription: Subscription | null;
  accessApproved: boolean;
  accessRevoked: boolean;
  blocked: boolean;
  device: { id: string; model: string; platform: string; registeredAt: number } | null;
  pendingDevice: { id: string; model: string; platform: string; requestedAt: number } | null;
}

export const listUsers = onCall<ListUsersInput>({ region: REGION, timeoutSeconds: 30 }, async (request) => {
  requireAdmin(request);
  const input = request.data ?? {};
  const limit = Math.min(
    Math.max(input.limit ?? USERS_LIST_LIMIT, 1),
    USERS_LIST_LIMIT,
  );

  let query = db.collection(USERS).orderBy("createdAt", "desc").limit(limit);
  if (input.startAfter) {
    const startDoc = requireDocumentId(input.startAfter, "startAfter");
    query = query.startAfter(startDoc);
  }
  const search = normalizeSearch(input.search);
  const snap = await query.get();

  const now = Date.now();
  let users = snap.docs.map((doc) => summarize(doc.data() as UserRecord));

  if (search) {
    const s = search.toLowerCase();
    users = users.filter(
      (u) =>
        u.fullName.toLowerCase().includes(s) ||
        u.phone.includes(s) ||
        u.address.toLowerCase().includes(s) ||
        u.uid === search,
    );
  }
  users = applyFilter(users, input.filter ?? "all", now);

  return {
    users,
    cursor: snap.docs.length === limit ? snap.docs[snap.docs.length - 1]?.id ?? null : null,
  };
});

function normalizeSearch(raw: unknown): string | null {
  const value = optionalString(raw, "search", 120);
  return value && value.length > 0 ? value : null;
}

function applyFilter(users: AdminUserSummary[], filter: string, now: number): AdminUserSummary[] {
  switch (filter) {
    case "blocked":
      return users.filter((u) => u.blocked);
    case "trial":
      return users.filter((u) => !u.blocked && now < u.trialEndAt && u.subscription === null);
    case "expired":
      return users.filter(
        (u) =>
          !u.blocked &&
          now >= u.trialEndAt &&
          !u.accessApproved &&
          (u.subscription === null || u.subscription.endAt <= now || u.subscription.paymentStatus !== "paid"),
      );
    case "active":
      return users.filter((u) => !u.blocked && isEntitled(u, now));
    case "unapproved":
      return users.filter((u) => !u.blocked && !u.accessApproved && now >= u.trialEndAt);
    case "pending_device":
      return users.filter((u) => u.pendingDevice !== null);
    default:
      return users;
  }
}

function isEntitled(u: AdminUserSummary, now: number): boolean {
  if (u.accessApproved) return true;
  const sub = u.subscription;
  return sub !== null && sub.paymentStatus === "paid" && now < sub.endAt;
}

function summarize(user: UserRecord): AdminUserSummary {
  return {
    uid: user.uid,
    fullName: user.fullName,
    phone: user.phone,
    address: user.address,
    status: user.status,
    role: user.role,
    createdAt: user.createdAt,
    lastLoginAt: user.lastLoginAt ?? null,
    trialEndAt: toMs(user.trialEndAt) ?? 0,
    subscription: user.subscription ?? null,
    accessApproved: user.access?.approved === true && user.access?.revoked !== true,
    accessRevoked: user.access?.revoked === true,
    blocked: user.status === "blocked",
    device: user.device
      ? {
          id: user.device.id,
          model: user.device.model,
          platform: user.device.platform,
          registeredAt: user.device.registeredAt,
        }
      : null,
    pendingDevice: user.pendingDevice
      ? {
          id: user.pendingDevice.id,
          model: user.pendingDevice.model,
          platform: user.pendingDevice.platform,
          requestedAt: user.pendingDevice.requestedAt,
        }
      : null,
  };
}

export interface GetUserInput {
  uid: string;
}

export interface GetUserResult {
  user: AdminUserSummary & {
    authEmail: string;
    trialStartAt: number;
    access: UserRecord["access"];
    mustChangePassword: boolean;
    blockReason: string | null;
    blockedAt: number | null;
    blockedBy: string | null;
  };
  payments: PaymentRecord[];
}

export const getUser = onCall<GetUserInput>({ region: REGION }, async (request) => {
  requireAdmin(request);
  const uid = requireUid(request.data?.uid);
  const snap = await userDoc(uid).get();
  if (!snap.exists) throw Errors.notFound("User");
  const user = snap.data() as UserRecord;
  const payments = (
    await db
      .collection(PAYMENTS)
      .where("uid", "==", uid)
      .orderBy("createdAt", "desc")
      .limit(PAYMENTS_HISTORY_LIMIT)
      .get()
  ).docs.map((d) => d.data() as PaymentRecord);
  const summary = summarize(user);
  return {
    user: {
      ...summary,
      authEmail: user.authEmail,
      trialStartAt: toMs(user.trialStartAt) ?? 0,
      access: user.access ?? emptyAccess(),
      mustChangePassword: user.mustChangePassword === true,
      blockReason: user.blockReason ?? null,
      blockedAt: user.blockedAt ?? null,
      blockedBy: user.blockedBy ?? null,
    },
    payments,
  } satisfies GetUserResult;
});

// ---------------------------------------------------------------------------
// account control
// ---------------------------------------------------------------------------

export interface BlockInput {
  uid: string;
  reason?: string;
}

/** Blocks an account instantly. The next grant check denies access everywhere. */
export const blockUser = onCall<BlockInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const reason = optionalString(request.data?.reason, "reason", 300) ?? "";
  const user = await requireUserDoc(uid);
  await userDoc(uid).update({
    status: "blocked",
    blockedAt: Date.now(),
    blockedBy: actor.uid,
    blockReason: reason,
    updatedAt: Date.now(),
  });
  await auditAction(actor, "user_blocked", uid, user.fullName, { reason }, request);
  return { ok: true };
});

export const unblockUser = onCall<{ uid: string }>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const user = await requireUserDoc(uid);
  await userDoc(uid).update({
    status: "active",
    blockedAt: null,
    blockedBy: null,
    blockReason: null,
    updatedAt: Date.now(),
  });
  await auditAction(actor, "user_unblocked", uid, user.fullName, {}, request);
  return { ok: true };
});

export interface ResetPasswordInput {
  uid: string;
  /**
   * Optional. When omitted the account is set to the temporary default
   * password and the user is forced to choose a new one at next login.
   */
  newPassword?: string;
}

/** Temporary password assigned by an admin reset (spec-mandated default). */
export const TEMP_PASSWORD = "Test1234";

/**
 * Admin password reset through the Admin SDK. The new password is never
 * stored or logged. Also: revokes every existing refresh token, marks the
 * account mustChangePassword, and rotates away the device credential so
 * biometric logins stop working until the user signs in with the new
 * password and re-enrolls.
 */
export const resetUserPassword = onCall<ResetPasswordInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const raw = request.data?.newPassword;
  const newPassword =
    raw === undefined || raw === null || raw === ""
      ? TEMP_PASSWORD
      : requirePassword(raw);
  const user = await requireUserDoc(uid);
  const now = Date.now();
  await getAuth().updateUser(uid, { password: newPassword });
  await getAuth().revokeRefreshTokens(uid);
  const deviceId = user.device?.id ?? null;
  const batch = db.batch();
  batch.update(userDoc(uid), { mustChangePassword: true, updatedAt: now });
  if (deviceId) {
    // Invalidate the biometric device credential: overwrite the stored
    // hash with a random value so the old secret can never match again.
    batch.update(deviceDoc(deviceId), { secretHash: createHash("sha256").update(randomBytes(32)).digest("hex") });
  }
  await batch.commit();
  await auditAction(actor, "password_reset", uid, user.fullName, { forcedChange: true, deviceId }, request);
  return { ok: true, temporaryPassword: newPassword === TEMP_PASSWORD ? TEMP_PASSWORD : null };
});

export interface UpdateUserInput {
  uid: string;
  fullName?: string;
  address?: string;
}

export const updateUser = onCall<UpdateUserInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const patch: Record<string, unknown> = {};
  if (request.data?.fullName !== undefined) {
    patch.fullName = requireString(request.data.fullName, "fullName", { min: 2, max: MAX_NAME_LENGTH });
  }
  if (request.data?.address !== undefined) {
    patch.address = requireString(request.data.address, "address", { min: 3, max: ADDRESS_MAX });
  }
  if (Object.keys(patch).length === 0) throw Errors.invalid("Nothing to update.", "empty-update");
  const user = await requireUserDoc(uid);
  patch.updatedAt = Date.now();
  await userDoc(uid).update(patch);
  await auditAction(actor, "user_updated", uid, user.fullName, { fields: Object.keys(patch).filter((k) => k !== "updatedAt") }, request);
  return { ok: true };
});

export const deleteUser = onCall<{ uid: string }>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  if (uid === actor.uid) throw Errors.invalid("You cannot delete your own account.", "self-delete");
  const user = await requireUserDoc(uid);
  const deviceId = user.device?.id ?? null;
  await db.runTransaction(async (t) => {
    t.delete(userDoc(uid));
    if (deviceId) {
      t.update(deviceDoc(deviceId), {
        status: "released",
        releasedAt: Date.now(),
        releasedBy: actor.uid,
      });
    }
  });
  await getAuth().deleteUser(uid).catch(() => undefined);
  await auditAction(actor, "user_deleted", uid, user.fullName, { deviceId }, request);
  return { ok: true };
});

// ---------------------------------------------------------------------------
// device control
// ---------------------------------------------------------------------------

export interface DeviceDecisionInput {
  uid: string;
  /** Approve the pending device with this id. */
  deviceId?: string;
}

export const approveDeviceChange = onCall<DeviceDecisionInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const deviceId = requireDocumentId(request.data?.deviceId, "deviceId");
  const user = await requireUserDoc(uid);
  if (user.pendingDevice?.id !== deviceId) {
    throw Errors.notFound("Pending device request");
  }
  const now = Date.now();
  const oldDeviceId = user.device?.id ?? null;
  const pending = user.pendingDevice;
  await db.runTransaction(async (t) => {
    t.update(userDoc(uid), {
      device: pending === undefined ? null : { ...pending, registeredAt: now },
      pendingDevice: null,
      updatedAt: now,
    });
    t.set(deviceDoc(deviceId), {
      id: deviceId,
      uid,
      model: pending?.model ?? "",
      platform: pending?.platform ?? "",
      osVersion: pending?.osVersion ?? "",
      appVersion: pending?.appVersion ?? "",
      registeredAt: now,
      status: "active",
      releasedAt: null,
      releasedBy: null,
    });
    if (oldDeviceId && oldDeviceId !== deviceId) {
      t.update(deviceDoc(oldDeviceId), {
        status: "released",
        releasedAt: now,
        releasedBy: actor.uid,
      });
    }
  });
  await auditAction(actor, "device_change_approved", uid, user.fullName, { from: oldDeviceId, to: deviceId }, request);
  return { ok: true };
});

export const rejectDeviceChange = onCall<DeviceDecisionInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const deviceId = requireDocumentId(request.data?.deviceId, "deviceId");
  const user = await requireUserDoc(uid);
  if (user.pendingDevice?.id !== deviceId) {
    throw Errors.notFound("Pending device request");
  }
  await userDoc(uid).update({ pendingDevice: null, updatedAt: Date.now() });
  await auditAction(actor, "device_change_rejected", uid, user.fullName, { deviceId }, request);
  return { ok: true };
});

/** Clears the device binding entirely (lets the user register any device next login). */
export const unbindDevice = onCall<{ uid: string }>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const user = await requireUserDoc(uid);
  const deviceId = user.device?.id ?? null;
  await db.runTransaction(async (t) => {
    t.update(userDoc(uid), { device: null, pendingDevice: null, updatedAt: Date.now() });
    if (deviceId) {
      t.update(deviceDoc(deviceId), {
        status: "released",
        releasedAt: Date.now(),
        releasedBy: actor.uid,
      });
    }
  });
  await auditAction(actor, "device_unbound", uid, user.fullName, { deviceId }, request);
  return { ok: true };
});

// ---------------------------------------------------------------------------
// access & subscription control
// ---------------------------------------------------------------------------

export interface ApproveAccessInput {
  uid: string;
  /** Days to approve; null/omitted = unlimited until revoked. */
  days?: number | null;
}

export const approveAccess = onCall<ApproveAccessInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const days =
    request.data?.days === null || request.data?.days === undefined
      ? null
      : requireInt(request.data.days, "days", 1, 3650);
  const user = await requireUserDoc(uid);
  const now = Date.now();
  const access = user.access ?? emptyAccess();
  const approvedUntil = approvalEnd(access.approvedUntil ?? null, now, days);
  await userDoc(uid).update({
    access: {
      approved: true,
      approvedAt: now,
      approvedBy: actor.uid,
      approvedUntil,
      revoked: false,
      revokedAt: null,
      revokedBy: null,
      revokedReason: null,
    },
    updatedAt: now,
  });
  await auditAction(actor, "access_approved", uid, user.fullName, { days, approvedUntil }, request);
  return { ok: true };
});

export const revokeAccess = onCall<{ uid: string; reason?: string }>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const reason = optionalString(request.data?.reason, "reason", 300) ?? "";
  const user = await requireUserDoc(uid);
  const now = Date.now();
  const access = user.access ?? emptyAccess();
  await userDoc(uid).update({
    access: {
      ...access,
      approved: false,
      revoked: true,
      revokedAt: now,
      revokedBy: actor.uid,
      revokedReason: reason,
    },
    updatedAt: now,
  });
  await auditAction(actor, "access_revoked", uid, user.fullName, { reason }, request);
  return { ok: true };
});

export interface ExtendTrialInput {
  uid: string;
  days: number;
}

export const extendTrial = onCall<ExtendTrialInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const days = requireInt(request.data?.days, "days", 1, 3650);
  const user = await requireUserDoc(uid);
  const now = Date.now();
  const newEnd = extendedTrialEnd(toMs(user.trialEndAt), now, days);
  await userDoc(uid).update({ trialEndAt: Timestamp.fromMillis(newEnd), updatedAt: now });
  await auditAction(actor, "trial_extended", uid, user.fullName, { days, newEnd }, request);
  return { ok: true, trialEndAt: newEnd };
});

export interface AssignPlanInput {
  uid: string;
  planId: string;
}

/** Assigns a plan: computes start/end from server time and records a payment entry. */
export const assignPlan = onCall<AssignPlanInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const planId = requireDocumentId(request.data?.planId, "planId");
  const [user, planSnap] = await Promise.all([requireUserDoc(uid), planDoc(planId).get()]);
  if (!planSnap.exists) throw Errors.notFound("Plan");
  const plan = planSnap.data() as Plan;
  if (!plan.active) throw Errors.invalid("This plan is inactive.", "plan-inactive");

  const now = Date.now();
  const window = subscriptionWindow(now, plan.durationDays);
  const subscription: Subscription = {
    planId,
    planName: plan.name,
    durationDays: plan.durationDays,
    amount: plan.amount,
    currency: plan.currency,
    paymentStatus: "pending",
    startAt: window.startAt,
    endAt: window.endAt,
    assignedAt: now,
    assignedBy: actor.uid,
    paidAt: null,
  };
  await userDoc(uid).update({ subscription, updatedAt: now });
  const payment: PaymentRecord = {
    uid,
    userName: user.fullName,
    planId,
    planName: plan.name,
    amount: plan.amount,
    currency: plan.currency,
    status: "pending",
    periodStart: window.startAt,
    periodEnd: window.endAt,
    kind: "assignment",
    previousStatus: null,
    note: "",
    createdAt: now,
    createdBy: actor.uid,
  };
  await db.collection(PAYMENTS).add(payment);
  await auditAction(actor, "plan_assigned", uid, user.fullName, { planId, planName: plan.name, endAt: window.endAt }, request);
  return { ok: true, subscription };
});

export interface SetPaymentStatusInput {
  uid: string;
  status: PaymentStatus;
  note?: string;
}

export const setPaymentStatus = onCall<SetPaymentStatusInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const uid = requireUid(request.data?.uid);
  const status = request.data?.status;
  if (status !== "paid" && status !== "unpaid" && status !== "pending") {
    throw Errors.invalid("status must be paid, unpaid or pending.", "invalid-status");
  }
  const note = optionalString(request.data?.note, "note", 300) ?? "";
  const user = await requireUserDoc(uid);
  if (!user.subscription) throw Errors.invalid("This user has no subscription assigned.", "no-subscription");
  const now = Date.now();
  const previousStatus = user.subscription.paymentStatus;
  await userDoc(uid).update({
    "subscription.paymentStatus": status,
    "subscription.paidAt": status === "paid" ? now : null,
    updatedAt: now,
  });
  const payment: PaymentRecord = {
    uid,
    userName: user.fullName,
    planId: user.subscription.planId,
    planName: user.subscription.planName,
    amount: user.subscription.amount,
    currency: user.subscription.currency,
    status,
    periodStart: user.subscription.startAt,
    periodEnd: user.subscription.endAt,
    kind: "status_change",
    previousStatus,
    note,
    createdAt: now,
    createdBy: actor.uid,
  };
  await db.collection(PAYMENTS).add(payment);
  await auditAction(actor, "payment_status_changed", uid, user.fullName, { from: previousStatus, to: status, planId: user.subscription.planId }, request);
  return { ok: true };
});

// ---------------------------------------------------------------------------
// plan management
// ---------------------------------------------------------------------------

export interface PlanInput {
  planId?: string;
  name: string;
  description?: string;
  durationDays: number;
  amount: number;
  currency?: string;
  active?: boolean;
}

export interface SavePlanResult {
  planId: string;
}

export const savePlan = onCall<PlanInput>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const data = request.data ?? ({} as PlanInput);
  const name = requireString(data.name, "name", { min: 2, max: MAX_NAME_LENGTH });
  const description = optionalString(data.description, "description", 300) ?? "";
  const durationDays = requireInt(data.durationDays, "durationDays", PLAN_MIN_DURATION_DAYS, PLAN_MAX_DURATION_DAYS);
  const amount = requireNumber(data.amount, "amount", 0, PLAN_MAX_AMOUNT);
  const currency = optionalString(data.currency, "currency", 8) ?? "ETB";
  const active = data.active ?? true;

  let planId: string;
  const now = Date.now();
  if (data.planId === undefined || data.planId === null || data.planId === "") {
    planId = db.collection("plans").doc().id;
    await planDoc(planId).set({
      name,
      description,
      durationDays,
      amount,
      currency,
      active,
      createdAt: now,
      updatedAt: now,
    } satisfies Plan);
  } else {
    planId = requireDocumentId(data.planId, "planId");
    const existing = await planDoc(planId).get();
    if (!existing.exists) throw Errors.notFound("Plan");
    await planDoc(planId).update({
      name,
      description,
      durationDays,
      amount,
      currency,
      active,
      updatedAt: now,
    });
  }
  await auditAction(actor, "plan_saved", null, name, { planId, durationDays, amount, active }, request);
  return { planId };
});

export const deletePlan = onCall<{ planId: string }>({ region: REGION }, async (request) => {
  const actor = actorOf(requireAdmin(request));
  const planId = requireDocumentId(request.data?.planId, "planId");
  const snap = await planDoc(planId).get();
  if (!snap.exists) throw Errors.notFound("Plan");
  const plan = snap.data() as Plan;
  // Plans referenced by subscriptions are archived (deactivated), not
  // hard-deleted, so history stays readable.
  await planDoc(planId).update({ active: false, updatedAt: Date.now(), deleted: true });
  await auditAction(actor, "plan_deleted", null, plan.name, { planId }, request);
  return { ok: true };
});

export interface ListPlansResult {
  plans: Array<Plan & { id: string }>;
}

export const listPlans = onCall<Record<string, never>>({ region: REGION }, async (request) => {
  requireAdmin(request);
  const snap = await db.collection("plans").orderBy("createdAt", "asc").get();
  return {
    plans: snap.docs.map((d) => ({ id: d.id, ...(d.data() as Plan) })),
  };
});

// ---------------------------------------------------------------------------
// overview & audit log
// ---------------------------------------------------------------------------

export interface OverviewResult {
  totalUsers: number;
  blocked: number;
  trial: number;
  active: number;
  expired: number;
  pendingDevice: number;
  newSignups7d: number;
  revenue: {
    collected: number;
    pending: number;
    currency: string;
    activeSubscriptions: number;
  };
}

export const getOverview = onCall<Record<string, never>>({ region: REGION, timeoutSeconds: 30 }, async (request) => {
  requireAdmin(request);
  const now = Date.now();
  const weekAgo = now - 7 * DAY_MS;

  const usersSnap = await db.collection(USERS).get();
  const subs = await db.collection(PAYMENTS).orderBy("createdAt", "desc").limit(500).get();

  let blocked = 0;
  let trial = 0;
  let active = 0;
  let expired = 0;
  let pendingDevice = 0;
  let newSignups7d = 0;

  for (const doc of usersSnap.docs) {
    const u = doc.data() as UserRecord;
    if (u.createdAt >= weekAgo) newSignups7d++;
    if (u.status === "blocked") {
      blocked++;
      continue;
    }
    if (u.pendingDevice) pendingDevice++;
    const approved = u.access?.approved === true && u.access?.revoked !== true;
    const subPaid =
      u.subscription !== null &&
      u.subscription.paymentStatus === "paid" &&
      now < u.subscription.endAt;
    if (approved || subPaid) {
      active++;
    } else if (now < (toMs(u.trialEndAt) ?? 0)) {
      trial++;
    } else {
      expired++;
    }
  }

  // Revenue: one entry per assignment (avoid double counting status edits).
  const collected = new Map<string, number>();
  const pendingAmount = new Map<string, number>();
  let currency = "ETB";
  for (const doc of subs.docs) {
    const p = doc.data() as PaymentRecord;
    if (p.kind !== "assignment") continue;
    currency = p.currency;
    if (p.status === "paid") {
      collected.set(p.uid, p.amount);
    } else if (p.status === "pending") {
      pendingAmount.set(p.uid, p.amount);
    }
  }
  const activeSubscriptions = [...collected.keys()].length;
  return {
    totalUsers: usersSnap.size,
    blocked,
    trial,
    active,
    expired,
    pendingDevice,
    newSignups7d,
    revenue: {
      collected: sumMap(collected),
      pending: sumMap(pendingAmount),
      currency,
      activeSubscriptions,
    },
  } satisfies OverviewResult;
});

function sumMap(map: Map<string, number>): number {
  let total = 0;
  for (const value of map.values()) total += value;
  return total;
}

export interface AuditQueryInput {
  startAfter?: string;
  limit?: number;
  action?: string;
}

export interface AuditQueryResult {
  entries: Array<{ id: string } & Record<string, unknown>>;
  cursor: string | null;
}

export const listAuditLog = onCall<AuditQueryInput>({ region: REGION }, async (request) => {
  requireAdmin(request);
  const limit = Math.min(Math.max(request.data?.limit ?? AUDIT_PAGE_SIZE, 1), AUDIT_PAGE_MAX);
  let query = db.collection("audit_log").orderBy("at", "desc").limit(limit);
  if (request.data?.action) {
    query = query.where("action", "==", requireString(request.data.action, "action", { min: 3, max: 60 }));
  }
  if (request.data?.startAfter) {
    query = query.startAfter(requireDocumentId(request.data.startAfter, "startAfter"));
  }
  const snap = await query.get();
  return {
    entries: snap.docs.map((d) => ({ id: d.id, ...d.data() })),
    cursor: snap.docs.length === limit ? snap.docs[snap.docs.length - 1]?.id ?? null : null,
  };
});

// ---------------------------------------------------------------------------
// helpers
// ---------------------------------------------------------------------------

async function requireUserDoc(uid: string): Promise<UserRecord & { id: string }> {
  const snap = await userDoc(uid).get();
  if (!snap.exists) throw Errors.notFound("User");
  return { id: snap.id, ...(snap.data() as UserRecord) };
}

function auditAction(
  actor: Actor,
  action: AuditAction,
  targetUid: string | null,
  target: string,
  details: Record<string, unknown>,
  request: Parameters<typeof clientIp>[0],
): ReturnType<typeof audit> {
  return audit({ actor, action, targetUid, target, details, ip: clientIp(request) });
}
