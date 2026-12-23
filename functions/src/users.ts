/**
 * User-facing callables: registration, the access grant and profile edits.
 * These are the only functions the mobile app calls, and both sensitive
 * ones require App Check so only a genuine app build can reach them.
 */
import { logger } from "firebase-functions";
import { onCall } from "firebase-functions/https";
import { getAuth } from "firebase-admin/auth";
import { Timestamp } from "firebase-admin/firestore";
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { db, deviceDoc, userDoc } from "./db";
import { Errors } from "./errors";
import { clientIp, requireUser } from "./auth";
import { buildAuditEntry } from "./audit";
import { GRANT_TTL_HOURS, LAST_LOGIN_WRITE_INTERVAL_MS, REGION, DAY_MS, TRIAL_DAYS } from "./config";
import { evaluateAccess, emptyAccess } from "./accessPolicy";
import { signGrant } from "./grant";
import {
  toMs,
  type AccessDecision,
  type AuditAction,
  type DenyReason,
  type DeviceInfo,
  type DeviceRecord,
  type GrantPayload,
  type RegisteredDevice,
  type UserRecord,
} from "./types";
import {
  ADDRESS_MAX,
  parseDeviceInfo,
  phoneToAuthEmail,
  requirePhone,
  requireString,
} from "./validation";

const GRANT_TTL_MS = GRANT_TTL_HOURS * 60 * 60 * 1000;

// ---------------------------------------------------------------------------
// registerAccount
// ---------------------------------------------------------------------------

export interface RegisterInput {
  fullName: string;
  phone: string;
  address: string;
  device: DeviceInfo;
}

export interface RegisterResult {
  status: "created" | "already-registered";
}

/**
 * Completes sign-up after the app created the Firebase Auth account.
 *
 * Runs in one transaction so the device lock is atomic: if the device is
 * already bound to another account the registration is refused AND the
 * freshly created Auth account is deleted, so the sign-up is blocked
 * server-side, not just hidden in the UI.
 */
export const registerAccount = onCall<RegisterInput>(
  { region: REGION, enforceAppCheck: true, timeoutSeconds: 30 },
  async (request) => {
    const authData = requireUser(request);
    const uid = authData.uid;
    const data = request.data ?? ({} as RegisterInput);
    const fullName = requireString(data.fullName, "fullName");
    const phone = requirePhone(data.phone);
    const address = requireString(data.address, "address", { min: 3, max: ADDRESS_MAX });
    const device = parseDeviceInfo(data.device);
    const ip = clientIp(request);
    const actor = { uid, email: authData.token.email ?? null };

    const outcome = await db.runTransaction(async (t) => {
      const userRef = userDoc(uid);
      const deviceRef = deviceDoc(device.id);
      const snaps = await t.getAll(userRef, deviceRef);
      const userSnap = snaps[0];
      const deviceSnap = snaps[1];
      if (!userSnap || !deviceSnap) throw Errors.invalid("Transaction failed.", "tx");
      const existing = userSnap.data() as UserRecord | undefined;

      if (existing) {
        if (existing.device?.id === device.id) return { kind: "already-registered" } as const;
        if (existing.status === "blocked") return { kind: "blocked" } as const;
        return { kind: "device-mismatch" } as const;
      }

      const owner = deviceSnap.data() as DeviceRecord | undefined;
      if (owner && owner.status === "active") {
        return { kind: "device-taken" } as const;
      }

      const now = Date.now();
      // Trial fields are Firestore Timestamps so the security rules can
      // pin them to request.time when a client self-registers.
      const user: UserRecord = {
        uid,
        role: "user",
        status: "active",
        fullName,
        phone,
        address,
        authEmail: phoneToAuthEmail(phone),
        createdAt: now,
        updatedAt: now,
        lastLoginAt: now,
        trialStartAt: Timestamp.fromMillis(now),
        trialEndAt: Timestamp.fromMillis(now + TRIAL_DAYS * DAY_MS),
        access: emptyAccess(),
        subscription: null,
        device: { ...device, registeredAt: now },
        pendingDevice: null,
        blockedAt: null,
        blockedBy: null,
        blockReason: null,
      };
      t.set(userRef, user);
      t.set(deviceRef, deviceRecordFor(uid, device, now));
      t.set(db.collection("audit_log").doc(), auditDoc(actor, "account_registered", uid, fullName, { phone, deviceId: device.id, platform: device.platform }, ip));
      return { kind: "created" } as const;
    });

    switch (outcome.kind) {
      case "created":
        return { status: "created" } satisfies RegisterResult;
      case "already-registered":
        return { status: "already-registered" } satisfies RegisterResult;
      case "device-taken":
        // Undo the Auth account the app just created, then tell the user why.
        await getAuth().deleteUser(uid).catch((error) => {
          logger.error("failed to delete auth account after blocked sign-up", { uid, error });
        });
        await db.collection("audit_log").add(auditDoc(null, "signup_blocked_device_in_use", null, device.id, { attemptedUid: uid, phone, deviceId: device.id }, ip));
        throw Errors.deviceAlreadyRegistered();
      case "device-mismatch":
        throw Errors.deviceMismatch();
      case "blocked":
        throw Errors.blocked();
    }
  },
);

function deviceRecordFor(uid: string, device: DeviceInfo, now: number): DeviceRecord {
  return {
    ...device,
    uid,
    registeredAt: now,
    status: "active",
    releasedAt: null,
    releasedBy: null,
  };
}

function auditDoc(
  actor: { uid: string; email: string | null } | null,
  action: AuditAction,
  targetUid: string | null,
  target: string,
  details: Record<string, unknown>,
  ip: string | null,
) {
  return { ...buildAuditEntry({ actor, action, targetUid, target, details, ip }), ip };
}

// ---------------------------------------------------------------------------
// getAccessGrant
// ---------------------------------------------------------------------------

export interface GrantInput {
  device: DeviceInfo;
}

export interface GrantResponse extends GrantPayload {
  /** "<base64url payload>.<base64url signature>" — verify before trusting offline. */
  token: string;
  user: {
    uid: string;
    fullName: string;
    phone: string;
    address: string;
    role: string;
    daysRemaining: number | null;
  };
}

/**
 * The single enforcement point for trial, subscription, device lock and
 * blocking. Called on every app start and periodically afterwards.
 */
export const getAccessGrant = onCall<GrantInput>(
  { region: REGION, enforceAppCheck: true },
  async (request) => {
    const authData = requireUser(request);
    const uid = authData.uid;
    const device = parseDeviceInfo((request.data ?? ({} as GrantInput)).device);
    const now = Date.now();

    const outcome = await db.runTransaction(async (t) => {
      const snap = await t.get(userDoc(uid));
      if (!snap.exists) return { kind: "unregistered" } as const;
      const user = snap.data() as UserRecord;

      if (user.status === "blocked") {
        return { kind: "decision", user, decision: deny("blocked") } as const;
      }

      let patch: Record<string, unknown> | null = null;
      let auditAction: AuditAction | null = null;

      if (!user.device) {
        // No binding (fresh account or admin reset): bind this device unless
        // another account still owns it.
        const deviceSnap = await t.get(deviceDoc(device.id));
        const owner = deviceSnap.data() as DeviceRecord | undefined;
        if (owner && owner.status === "active" && owner.uid !== uid) {
          return { kind: "decision", user, decision: deny("device_in_use") } as const;
        }
        const registered: RegisteredDevice = { ...device, registeredAt: now };
        t.set(deviceDoc(device.id), deviceRecordFor(uid, device, now));
        patch = { device: registered, pendingDevice: null, lastLoginAt: now };
        auditAction = "device_bound";
      } else if (user.device.id !== device.id) {
        // Login from an unknown device: never granted, but remembered so the
        // admin can approve the change from the dashboard.
        if (user.pendingDevice?.id !== device.id) {
          patch = { pendingDevice: { ...device, requestedAt: now } };
          auditAction = "device_change_requested";
        }
        const updated = { ...user, pendingDevice: { ...device, requestedAt: now } };
        if (patch) {
          t.update(userDoc(uid), { ...patch, updatedAt: now });
          t.set(db.collection("audit_log").doc(), auditDoc({ uid, email: authData.token.email ?? null }, "device_change_requested", uid, device.id, { model: device.model, platform: device.platform }, clientIp(request)));
        }
        return { kind: "decision", user: updated, decision: deny("device_pending") } as const;
      } else {
        const stale: Record<string, unknown> = {};
        if (user.pendingDevice) stale.pendingDevice = null;
        if (!user.lastLoginAt || now - user.lastLoginAt > LAST_LOGIN_WRITE_INTERVAL_MS) {
          stale.lastLoginAt = now;
        }
        if (Object.keys(stale).length > 0) patch = stale;
      }

      if (patch) t.update(userDoc(uid), { ...patch, updatedAt: now });
      if (auditAction === "device_bound") {
        t.set(db.collection("audit_log").doc(), auditDoc({ uid, email: authData.token.email ?? null }, auditAction, uid, device.id, { model: device.model, platform: device.platform }, clientIp(request)));
      }
      return { kind: "decision", user, decision: evaluateAccess(user, now) } as const;
    });

    if (outcome.kind === "unregistered") throw Errors.notRegistered();

    const { user, decision } = outcome;
    const allowed = decision.allowed;
    const unlimited = allowed && decision.accessEndAt === null;
    const expiresAt = !allowed
      ? now
      : unlimited
        ? now + GRANT_TTL_MS
        : Math.min(now + GRANT_TTL_MS, decision.accessEndAt ?? now);

    const payload: GrantPayload = {
      v: 1,
      uid,
      deviceId: device.id,
      allowed,
      reason: decision.reason,
      issuedAt: now,
      expiresAt,
      accessEndAt: decision.accessEndAt,
      trialEndAt: toMs(user.trialEndAt),
      subscriptionEndAt: user.subscription?.endAt ?? null,
      source: decision.source,
    };

    return {
      ...payload,
      token: signGrant(payload),
      user: {
        uid,
        fullName: user.fullName,
        phone: user.phone,
        address: user.address,
        role: user.role,
        daysRemaining: decision.accessEndAt === null ? (allowed ? null : 0) : Math.max(0, Math.ceil((decision.accessEndAt - now) / DAY_MS)),
      },
    } satisfies GrantResponse;
  },
);

function deny(reason: DenyReason): AccessDecision {
  return { allowed: false, reason, accessEndAt: null, source: null };
}

// ---------------------------------------------------------------------------
// device credentials (biometric login without storing passwords)
// ---------------------------------------------------------------------------

function hashSecret(secret: string): string {
  return createHash("sha256").update(secret, "utf8").digest("hex");
}

export interface EnrollDeviceSecretInput {
  device: DeviceInfo;
}

export interface EnrollDeviceSecretResult {
  deviceId: string;
  /** Plaintext credential — shown once, stored only in device secure storage. */
  secret: string;
}

/**
 * Issues (rotates) the credential secret for the caller's bound device.
 * Requires an authenticated session AND that the request comes from the
 * device currently bound to the account, so a stolen session on another
 * device cannot mint a biometric credential for the real one. The secret
 * itself never touches Firestore — only its SHA-256 hash is stored.
 */
export const enrollDeviceSecret = onCall<EnrollDeviceSecretInput>(
  { region: REGION },
  async (request) => {
    const authData = requireUser(request);
    const uid = authData.uid;
    const device = parseDeviceInfo((request.data ?? ({} as EnrollDeviceSecretInput)).device);

    const userSnap = await userDoc(uid).get();
    if (!userSnap.exists) throw Errors.notRegistered();
    const user = userSnap.data() as UserRecord;
    if (user.device?.id !== device.id) {
      throw Errors.deviceMismatch();
    }
    const deviceSnap = await deviceDoc(device.id).get();
    const record = deviceSnap.data() as DeviceRecord | undefined;
    if (!record || record.status !== "active" || record.uid !== uid) {
      throw Errors.deviceMismatch();
    }

    const secret = randomBytes(32).toString("hex");
    await deviceDoc(device.id).update({ secretHash: hashSecret(secret) });
    await db.collection("audit_log").add(
      auditDoc(
        { uid, email: authData.token.email ?? null },
        "device_secret_enrolled",
        uid,
        device.id,
        { platform: device.platform },
        clientIp(request),
      ),
    );
    return { deviceId: device.id, secret } satisfies EnrollDeviceSecretResult;
  },
);

export interface IssueDeviceTokenInput {
  deviceId: string;
  secret: string;
}

/**
 * Exchanges a device credential for a Firebase custom token. This is the
 * biometric-login path: the app proves possession of the enrolled device
 * secret (protected by the OS biometric gate) and receives a normal
 * Firebase session — backend authentication is NOT bypassed, the usual
 * access/device checks still run on the resulting session.
 *
 * No Firebase Auth session is required here by design (the user is
 * signed out); the 256-bit secret is the credential. Only the SHA-256
 * hash is stored, compared in constant time.
 */
export const issueDeviceToken = onCall<IssueDeviceTokenInput>(
  { region: REGION },
  async (request) => {
    const data = request.data ?? ({} as IssueDeviceTokenInput);
    const deviceId =
      typeof data.deviceId === "string" && /^[A-Za-z0-9._:-]{8,128}$/.test(data.deviceId)
        ? data.deviceId
        : null;
    const secret =
      typeof data.secret === "string" && /^[0-9a-f]{64}$/.test(data.secret)
        ? data.secret
        : null;
    if (!deviceId || !secret) {
      throw Errors.invalid("Device credential is invalid.", "invalid-device-credential");
    }

    const deviceSnap = await deviceDoc(deviceId).get();
    const device = deviceSnap.data() as DeviceRecord | undefined;
    if (!device || device.status !== "active" || !device.secretHash) {
      throw Errors.invalid("Device credential is invalid.", "invalid-device-credential");
    }
    const expected = Buffer.from(device.secretHash, "hex");
    const actual = Buffer.from(hashSecret(secret), "hex");
    if (expected.length !== actual.length || !timingSafeEqual(expected, actual)) {
      throw Errors.invalid("Device credential is invalid.", "invalid-device-credential");
    }

    const userSnap = await userDoc(device.uid).get();
    if (!userSnap.exists) throw Errors.notRegistered();
    const user = userSnap.data() as UserRecord;
    if (user.status !== "active" || user.device?.id !== deviceId) {
      throw Errors.deviceMismatch();
    }

    const token = await getAuth().createCustomToken(device.uid, { deviceId });
    await db.collection("audit_log").add(
      auditDoc(
        null,
        "device_token_issued",
        device.uid,
        deviceId,
        { platform: device.platform },
        clientIp(request),
      ),
    );
    return { token };
  },
);

export interface CompletePasswordChangeResult {
  ok: boolean;
}

/**
 * Called by the app after the user successfully changed their password
 * (Firebase Auth re-authenticate + updatePassword happen client-side).
 * Clears the admin-set mustChangePassword flag. The flag is only a UX
 * gate — a modified client could clear it early, which only weakens the
 * user's own account security, never anyone else's.
 */
export const completePasswordChange = onCall<Record<string, never>>(
  { region: REGION },
  async (request) => {
    const authData = requireUser(request);
    const uid = authData.uid;
    const snap = await userDoc(uid).get();
    if (!snap.exists) throw Errors.notRegistered();
    if (snap.data()!.mustChangePassword === true) {
      await userDoc(uid).update({ mustChangePassword: false, updatedAt: Date.now() });
      await db.collection("audit_log").add(
        auditDoc(
          { uid, email: authData.token.email ?? null },
          "password_changed",
          uid,
          snap.data()!.fullName,
          {},
          clientIp(request),
        ),
      );
    }
    return { ok: true } satisfies CompletePasswordChangeResult;
  },
);

// ---------------------------------------------------------------------------
// updateMyProfile
// ---------------------------------------------------------------------------

export interface ProfileInput {
  fullName?: string;
  address?: string;
}

/** Lets a signed-in user edit only their own name and address. */
export const updateMyProfile = onCall<ProfileInput>({ region: REGION, enforceAppCheck: true }, async (request) => {
  const authData = requireUser(request);
  const uid = authData.uid;
  const data = request.data ?? {};
  const patch: Record<string, unknown> = {};
  if (data.fullName !== undefined) patch.fullName = requireString(data.fullName, "fullName");
  if (data.address !== undefined) patch.address = requireString(data.address, "address", { min: 3, max: ADDRESS_MAX });
  if (Object.keys(patch).length === 0) {
    throw Errors.invalid("Nothing to update.", "empty-update");
  }
  const snap = await userDoc(uid).get();
  if (!snap.exists) throw Errors.notRegistered();
  patch.updatedAt = Date.now();
  await userDoc(uid).update(patch);
  await db.collection("audit_log").add(
    auditDoc({ uid, email: authData.token.email ?? null }, "profile_updated", uid, snap.data()!.fullName, { fields: Object.keys(patch).filter((k) => k !== "updatedAt") }, clientIp(request)),
  );
  return { ok: true };
});
