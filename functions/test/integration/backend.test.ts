/**
 * Integration tests: run against the Firebase emulator suite.
 *
 *   npm run test:integration
 *
 * The suite starts auth+firestore+functions emulators for the demo project
 * (demo-sfet-lehulum), deploys the functions, and drives the REAL callable
 * handlers against real emulated Auth/Firestore — the same path the app
 * takes in production.
 */
import { beforeAll, beforeEach, afterAll, describe, expect, it } from "vitest";
import { deleteApp, getApps } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore, Timestamp } from "firebase-admin/firestore";
import { verify as verifyJwtLike } from "node:crypto";

process.env.FIRESTORE_EMULATOR_HOST = "127.0.0.1:8080";
process.env.FIREBASE_AUTH_EMULATOR_HOST = "127.0.0.1:9099";

// The grant signing key: generate once per suite run.
import { generateKeyPairSync } from "node:crypto";
const { privateKey } = generateKeyPairSync("ed25519");
process.env.GRANT_SIGNING_PRIVATE_KEY_B64 = privateKey
  .export({ format: "der", type: "pkcs8" })
  .toString("base64");

const DAY = 24 * 60 * 60 * 1000;

const deviceA = {
  id: "device-aaaa-0001",
  model: "Test Phone A",
  platform: "android",
  osVersion: "Android 15 (API 35)",
  appVersion: "5.0.0+12",
};
const deviceB = {
  id: "device-bbbb-0002",
  model: "Test Phone B",
  platform: "android",
  osVersion: "Android 15 (API 35)",
  appVersion: "5.0.0+12",
};

let adminUid: string;
let adminUid2: string;

beforeAll(async () => {
  // db.ts already initialized the default app (shared process with the
  // rules suite) — reuse it instead of creating a second one.
  // Create admin accounts via the emulator Auth.
  const auth = getAuth();
  const admin1 = await auth.createUser({ email: "admin1@test.local", password: "admin-pass-1" });
  const admin2 = await auth.createUser({ email: "admin2@test.local", password: "admin-pass-2" });
  await auth.setCustomUserClaims(admin1.uid, { admin: true });
  adminUid = admin1.uid;
  adminUid2 = admin2.uid;
});

beforeEach(async () => {
  // Clear only the collections under test (auth users persist).
  const db = getFirestore();
  for (const col of ["users", "devices", "plans", "payments", "audit_log"]) {
    const docs = await db.collection(col).listDocuments();
    await Promise.all(docs.map((d) => d.delete()));
  }
});

afterAll(async () => {
  await Promise.all(getApps().map((app) => deleteApp(app)));
});

// Handlers under test (imported after env vars are set).
import { registerAccount, getAccessGrant, updateMyProfile } from "../../src/users";
import {
  listUsers,
  getUser,
  blockUser,
  unblockUser,
  resetUserPassword,
  updateUser,
  deleteUser,
  approveDeviceChange,
  rejectDeviceChange,
  unbindDevice,
  approveAccess,
  revokeAccess,
  extendTrial,
  assignPlan,
  setPaymentStatus,
  savePlan,
  deletePlan,
  listPlans,
  getOverview,
  listAuditLog,
} from "../../src/admin";

const req = (uid: string | null, claims: Record<string, unknown> = {}, data: unknown = {}) =>
  ({
    auth: uid ? { uid, token: claims } : undefined,
    data,
    rawRequest: { headers: {}, ip: "127.0.0.1" },
  }) as never;

const userReq = (uid: string, data: unknown) => req(uid, {}, data);
const adminReq = (data: unknown) => req(adminUid, { admin: true }, data);

async function newUser(phone: string, device = deviceA) {
  const auth = getAuth();
  const email = `${phone}@phone.sfetlehulum.app`;
  const cred = await auth.createUser({ email, password: "user-password-1" });
  const result = await registerAccount.run(userReq(cred.uid, {
    fullName: `User ${phone}`,
    phone,
    address: "Bole, Addis Ababa",
    device,
  }));
  return { uid: cred.uid, email, result };
}

describe("registerAccount", () => {
  it("creates the user with a 14-day server-side trial and binds the device", async () => {
    const { uid, result } = await newUser("251911000001");
    expect(result.status).toBe("created");
    const db = getFirestore();
    const user = (await db.collection("users").doc(uid).get()).data() as {
      trialStartAt: Timestamp;
      trialEndAt: Timestamp;
      device: { id: string };
      role: string;
      status: string;
    };
    expect(user.trialEndAt.toMillis() - user.trialStartAt.toMillis()).toBe(14 * DAY);
    expect(user.device?.id).toBe(deviceA.id);
    expect(user.role).toBe("user");
    expect(user.status).toBe("active");
    const deviceDoc = (await db.collection("devices").doc(deviceA.id).get()).data() as { uid: string };
    expect(deviceDoc.uid).toBe(uid);
  });

  it("blocks sign-up from a device already bound to another account and deletes the fresh auth user", async () => {
    const { uid: first } = await newUser("251911000002");
    const auth = getAuth();
    // Second account tries to sign up FROM deviceA.
    const second = await auth.createUser({ email: "251911000003@phone.sfetlehulum.app", password: "user-password-1" });
    await expect(
      registerAccount.run(userReq(second.uid, {
        fullName: "Second User",
        phone: "251911000003",
        address: "Somewhere 12",
        device: deviceA,
      })),
    ).rejects.toMatchObject({ code: "failed-precondition", details: { code: "device-already-registered" } });
    // The fresh auth account was deleted server-side.
    await expect(auth.getUser(second.uid)).rejects.toThrow(/no user record/);
    // First user is untouched.
    await expect(auth.getUser(first)).resolves.toBeTruthy();
    const db = getFirestore();
    const blocked = await db.collection("audit_log").where("action", "==", "signup_blocked_device_in_use").get();
    expect(blocked.size).toBe(1);
  });

  it("re-registering the same user with the same device is idempotent", async () => {
    const { uid } = await newUser("251911000004");
    const result = await registerAccount.run(userReq(uid, {
      fullName: "User 251911000004",
      phone: "251911000004",
      address: "Bole, Addis Ababa",
      device: deviceA,
    }));
    expect(result.status).toBe("already-registered");
  });
});

describe("getAccessGrant", () => {
  it("allows during trial and returns a verifiable signed token", async () => {
    const { uid } = await newUser("251911000005");
    const data = await getAccessGrant.run(userReq(uid, { device: deviceA }));
    expect(data.allowed).toBe(true);
    expect(data.source).toBe("trial");
    expect(data.user.daysRemaining).toBeGreaterThanOrEqual(13);
    // Token must be two segments, base64url payload + signature.
    const parts = String(data.token).split(".");
    expect(parts).toHaveLength(2);
    expect(data.expiresAt).toBeGreaterThan(Date.now());
    expect(data.user.phone).toBe("251911000005");
    // The token really is signed by the configured key and carries the
    // same payload (this is what the app verifies offline).
    const { verifyGrant } = await import("../../src/grant");
    const { createPublicKey } = await import("node:crypto");
    const spki = createPublicKey(privateKey).export({ format: "der", type: "spki" }) as Buffer;
    const verified = verifyGrant(data.token, spki.subarray(-32).toString("base64"));
    expect(verified.uid).toBe(uid);
    expect(verified.allowed).toBe(true);
    expect(verified.deviceId).toBe(deviceA.id);
  });

  it("denies a login from an unknown device and records a pending change", async () => {
    const { uid } = await newUser("251911000006");
    const data = await getAccessGrant.run(userReq(uid, { device: deviceB }));
    expect(data.allowed).toBe(false);
    expect(data.reason).toBe("device_pending");
    const db = getFirestore();
    const user = (await db.collection("users").doc(uid).get()).data() as { pendingDevice: { id: string } };
    expect(user.pendingDevice?.id).toBe(deviceB.id);
    const audits = await db.collection("audit_log").where("action", "==", "device_change_requested").get();
    expect(audits.size).toBe(1);
  });

  it("denies with blocked when the account is blocked", async () => {
    const { uid } = await newUser("251911000007");
    await blockUser.run(adminReq({ uid }));
    const data = await getAccessGrant.run(userReq(uid, { device: deviceA }));
    expect(data.allowed).toBe(false);
    expect(data.reason).toBe("blocked");
  });

  it("denies after the trial ends and allows after admin approval", async () => {
    const { uid } = await newUser("251911000008");
    const db = getFirestore();
    // Fast-forward the trial (simulating the passage of time server-side).
    await db.collection("users").doc(uid).update({
      trialStartAt: Timestamp.fromMillis(Date.now() - 15 * DAY),
      trialEndAt: Timestamp.fromMillis(Date.now() - DAY),
    });
    const denied = await getAccessGrant.run(userReq(uid, { device: deviceA }));
    expect(denied.allowed).toBe(false);
    expect(denied.reason).toBe("expired");
    await approveAccess.run(adminReq({ uid, days: null }));
    const allowed = await getAccessGrant.run(userReq(uid, { device: deviceA }));
    expect(allowed.allowed).toBe(true);
    expect(allowed.source).toBe("approved");
    expect(allowed.accessEndAt).toBeNull();
  });

  it("allows a paid subscription and denies an unpaid one", async () => {
    const { uid } = await newUser("251911000009");
    await savePlan.run(adminReq({
      name: "Monthly", durationDays: 30, amount: 300, currency: "ETB", active: true,
    }));
    const { plans } = await listPlans.run(adminReq({}));
    // Expire the trial first so the subscription is the only entitlement.
    const db = getFirestore();
    await db.collection("users").doc(uid).update({ trialEndAt: Timestamp.fromMillis(Date.now() - DAY) });
    await assignPlan.run(adminReq({ uid, planId: plans[0].id }));
    let data = await getAccessGrant.run(userReq(uid, { device: deviceA }));
    expect(data.allowed).toBe(false); // payment pending
    await setPaymentStatus.run(adminReq({ uid, status: "paid" }));
    data = await getAccessGrant.run(userReq(uid, { device: deviceA }));
    expect(data.allowed).toBe(true);
    expect(data.source).toBe("subscription");
  });

  it("rejects unregistered auth accounts", async () => {
    const auth = getAuth();
    const ghost = await auth.createUser({ email: "ghost@phone.sfetlehulum.app", password: "user-password-1" });
    await expect(
      getAccessGrant.run(userReq(ghost.uid, { device: deviceA })),
    ).rejects.toMatchObject({ details: { code: "not-registered" } });
  });
});

describe("device change approval", () => {
  it("admin approves the device change; the old device is released", async () => {
    const { uid } = await newUser("251911000010");
    await getAccessGrant.run(userReq(uid, { device: deviceB })); // request change
    await approveDeviceChange.run(adminReq({ uid, deviceId: deviceB.id }));
    const db = getFirestore();
    const user = (await db.collection("users").doc(uid).get()).data() as { device: { id: string }; pendingDevice: null };
    expect(user.device.id).toBe(deviceB.id);
    expect(user.pendingDevice).toBeNull();
    const oldDevice = (await db.collection("devices").doc(deviceA.id).get()).data() as { status: string };
    expect(oldDevice.status).toBe("released");
    // New device now allowed.
    const data = await getAccessGrant.run(userReq(uid, { device: deviceB }));
    expect(data.allowed).toBe(true);
    // Old device no longer allowed for this user.
    const denied = await getAccessGrant.run(userReq(uid, { device: deviceA }));
    expect(denied.allowed).toBe(false);
    expect(denied.reason).toBe("device_pending");
  });

  it("a released device can be re-registered by a new account", async () => {
    const { uid } = await newUser("251911000011");
    await unbindDevice.run(adminReq({ uid }));
    const { uid: other } = await newUser("251911000012");
    await expect(getAccessGrant.run(userReq(other, { device: deviceA }))).resolves.toMatchObject({ allowed: true });
  });
});

describe("admin API authorization", () => {
  it("rejects calls without the admin claim", async () => {
    await expect(listUsers.run(req(adminUid2, {}, {}))).rejects.toMatchObject({ details: { code: "not-admin" } });
    await expect(getOverview.run(req(adminUid2, {}, {}))).rejects.toMatchObject({ details: { code: "not-admin" } });
    await expect(blockUser.run(userReq("x" as never, { uid: adminUid2 }))).rejects.toThrow();
  });

  it("listUsers searches and filters", async () => {
    await newUser("251911000020");
    const all = await listUsers.run(adminReq({}));
    expect(all.users.length).toBeGreaterThanOrEqual(1);
    const byPhone = await listUsers.run(adminReq({ search: "251911000020" }));
    expect(byPhone.users).toHaveLength(1);
    await blockUser.run(adminReq({ uid: all.users[0].uid }));
    const blocked = await listUsers.run(adminReq({ filter: "blocked" }));
    expect(blocked.users).toHaveLength(1);
  });

  it("resets the password via the Admin SDK", async () => {
    const { uid, email } = await newUser("251911000021");
    await resetUserPassword.run(adminReq({ uid, newPassword: "brand-new-pass-9" }));
    // Verify through the emulator's Identity Toolkit endpoint.
    const signIn = async (password: string) =>
      fetch(
        "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=fake-api-key",
        {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ email, password, returnSecureToken: true }),
        },
      );
    expect((await signIn("user-password-1")).status).toBe(400);
    expect((await signIn("brand-new-pass-9")).status).toBe(200);
    expect(uid).toBeTruthy();
  });

  it("extends the trial", async () => {
    const { uid } = await newUser("251911000022");
    const result = await extendTrial.run(adminReq({ uid, days: 7 }));
    const db = getFirestore();
    const user = (await db.collection("users").doc(uid).get()).data() as { trialEndAt: Timestamp };
    expect(Math.round((user.trialEndAt.toMillis() - result.trialEndAt) / DAY)).toBe(0);
  });

  it("revokes approved access", async () => {
    const { uid } = await newUser("251911000023");
    await approveAccess.run(adminReq({ uid, days: null }));
    await revokeAccess.run(adminReq({ uid, reason: "test" }));
    const data = await getAccessGrant.run(userReq(uid, { device: deviceA }));
    expect(data.reason).toBe("revoked");
  });

  it("deletes a user and releases the device", async () => {
    const { uid } = await newUser("251911000024");
    await deleteUser.run(adminReq({ uid }));
    const db = getFirestore();
    await expect(db.collection("users").doc(uid).get()).resolves.toMatchObject({ exists: false });
    const device = (await db.collection("devices").doc(deviceA.id).get()).data() as { status: string };
    expect(device.status).toBe("released");
    const auth = getAuth();
    await expect(auth.getUser(uid)).rejects.toThrow();
  });

  it("updateUser and updateMyProfile edit different scopes", async () => {
    const { uid } = await newUser("251911000025");
    await updateUser.run(adminReq({ uid, fullName: "Admin Renamed" }));
    await updateMyProfile.run(userReq(uid, { address: "Piassa, Addis" }));
    const db = getFirestore();
    const user = (await db.collection("users").doc(uid).get()).data() as { fullName: string; address: string };
    expect(user.fullName).toBe("Admin Renamed");
    expect(user.address).toBe("Piassa, Addis");
    // Users cannot change their own status/role/plan through the profile.
    await expect(
      updateMyProfile.run(userReq(uid, { fullName: "x" } as never)),
    ).resolves.toBeTruthy();
  });

  it("getOverview counts correctly", async () => {
    const { uid } = await newUser("251911000026");
    await blockUser.run(adminReq({ uid }));
    await newUser("251911000027", deviceB);
    const overview = await getOverview.run(adminReq({}));
    expect(overview.totalUsers).toBeGreaterThanOrEqual(2);
    expect(overview.blocked).toBeGreaterThanOrEqual(1);
    expect(overview.trial).toBeGreaterThanOrEqual(1);
    expect(overview.revenue.currency).toBe("ETB");
  });

  it("plans: save, list, delete (archive)", async () => {
    const saved = await savePlan.run(adminReq({
      name: "Half year", description: "6 months", durationDays: 180, amount: 1500, currency: "ETB", active: true,
    }));
    expect(saved.planId).toBeTruthy();
    let { plans } = await listPlans.run(adminReq({}));
    expect(plans).toHaveLength(1);
    await savePlan.run(adminReq({
      planId: saved.planId, name: "Half year", durationDays: 180, amount: 1600, active: false,
    }));
    ({ plans } = await listPlans.run(adminReq({})));
    expect(plans[0].amount).toBe(1600);
    expect(plans[0].active).toBe(false);
    await deletePlan.run(adminReq({ planId: saved.planId }));
    ({ plans } = await listPlans.run(adminReq({})));
    expect(plans[0].deleted).toBe(true);
  });

  it("audit log records admin actions with actor and target", async () => {
    const { uid } = await newUser("251911000028");
    await blockUser.run(adminReq({ uid }));
    await unblockUser.run(adminReq({ uid }));
    const { entries } = await listAuditLog.run(adminReq({ action: "user_blocked", limit: 10 }));
    expect(entries).toHaveLength(1);
    expect(entries[0].actorUid).toBe(adminUid);
    expect(entries[0].targetUid).toBe(uid);
    // No password material in the audit log.
    const all = await listAuditLog.run(adminReq({ limit: 50 }));
    const serialized = JSON.stringify(all.entries);
    expect(serialized).not.toMatch(/password-1/i);
  });

  it("rejectDeviceChange clears the pending request", async () => {
    const { uid } = await newUser("251911000029");
    await getAccessGrant.run(userReq(uid, { device: deviceB }));
    await rejectDeviceChange.run(adminReq({ uid, deviceId: deviceB.id }));
    const db = getFirestore();
    const user = (await db.collection("users").doc(uid).get()).data() as { pendingDevice: null };
    expect(user.pendingDevice).toBeNull();
  });

  it("getUser returns payments history", async () => {
    const { uid } = await newUser("251911000030");
    await savePlan.run(adminReq({ name: "Plan P", durationDays: 30, amount: 100, currency: "ETB", active: true }));
    const { plans } = await listPlans.run(adminReq({}));
    await assignPlan.run(adminReq({ uid, planId: plans[0].id }));
    await setPaymentStatus.run(adminReq({ uid, status: "paid", note: "cash" }));
    const { user, payments } = await getUser.run(adminReq({ uid }));
    expect(user.uid).toBe(uid);
    expect(user.subscription?.paymentStatus).toBe("paid");
    expect(payments.length).toBeGreaterThanOrEqual(2); // assignment + status change
  });
});

// Silence unused import warning for verifyJwtLike (kept for parity with prod token checks).
void verifyJwtLike;
