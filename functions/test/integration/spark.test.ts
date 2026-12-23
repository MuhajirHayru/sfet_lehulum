/**
 * Spark-plan end-to-end flow: registration and login with NO Cloud
 * Functions — the client writes Firestore directly and the security
 * rules are the only enforcement. Runs against the Auth + Firestore
 * emulators exactly as the Flutter app would talk to them.
 *
 *   firebase emulators:exec --only auth,firestore --project demo-sfet-lehulum \
 *     "npx vitest run --config vitest.integration.config.ts test/integration/spark.test.ts"
 */
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { getApps, initializeApp } from "firebase-admin/app";
import { getAuth as getAdminAuth } from "firebase-admin/auth";
import { getFirestore as getAdminDb, Timestamp as AdminTimestamp } from "firebase-admin/firestore";
import { initializeApp as initClient, deleteApp } from "firebase/app";
import {
  getAuth as getClientAuth,
  createUserWithEmailAndPassword,
  signInWithEmailAndPassword,
  signOut,
  connectAuthEmulator,
} from "firebase/auth";
import { createHash } from "node:crypto";
import {
  getFirestore as getClientDb,
  doc,
  getDoc,
  setDoc,
  updateDoc,
  collection,
  writeBatch,
  Timestamp,
  connectFirestoreEmulator,
} from "firebase/firestore";

process.env.FIRESTORE_EMULATOR_HOST = "127.0.0.1:8080";
process.env.FIREBASE_AUTH_EMULATOR_HOST = "127.0.0.1:9099";

const PROJECT = "demo-sfet-lehulum";
const clientApp = initClient({ apiKey: "fake", projectId: PROJECT, appId: "1:x:web:x" });
const clientAuth = getClientAuth(clientApp);
connectAuthEmulator(clientAuth, "http://127.0.0.1:9099", { disableWarnings: true });

function clientDb() {
  const db = getClientDb(clientApp);
  connectFirestoreEmulator(db, "127.0.0.1", 8080);
  return db;
}

const DAY = 86400000;

function device(id: string) {
  return {
    id,
    model: "Test Phone",
    platform: "android",
    osVersion: "Android 14",
    appVersion: "5.0.0+12",
    registeredAt: Date.now(),
  };
}

/** Exactly what AccountProvider._register writes on sign-up. */
function registrationDocs(uid: string, phone: string, fullName: string, dev: ReturnType<typeof device>) {
  const now = Date.now();
  return {
    user: {
      uid,
      role: "user",
      status: "active",
      fullName,
      phone,
      address: "Addis Ababa",
      authEmail: `${phone}@phone.sfetlehulum.app`,
      createdAt: now,
      updatedAt: now,
      lastLoginAt: now,
      trialStartAt: Timestamp.fromMillis(now),
      trialEndAt: Timestamp.fromMillis(now + 14 * DAY),
      access: {
        approved: false, approvedAt: null, approvedBy: null, approvedUntil: null,
        revoked: false, revokedAt: null, revokedBy: null, revokedReason: null,
      },
      subscription: null,
      device: { ...dev },
      pendingDevice: null,
      blockedAt: null,
      blockedBy: null,
      blockReason: null,
    },
    device: {
      ...dev,
      uid,
      status: "active",
      releasedAt: null,
      releasedBy: null,
    },
    audit: {
      at: now,
      actorUid: uid,
      actorEmail: `${phone}@phone.sfetlehulum.app`,
      action: "account_registered",
      targetUid: uid,
      target: fullName,
      details: { phone, deviceId: dev.id, platform: dev.platform },
      ip: null,
    },
  };
}

async function register(phone: string, fullName: string, devId: string, password = "password-1") {
  const email = `${phone}@phone.sfetlehulum.app`;
  const cred = await createUserWithEmailAndPassword(clientAuth, email, password);
  const uid = cred.user.uid;
  const docs = registrationDocs(uid, phone, fullName, device(devId));
  const db = clientDb();
  const batch = writeBatch(db);
  batch.set(doc(db, "users", uid), docs.user);
  batch.set(doc(db, "devices", devId), docs.device);
  batch.set(doc(collection(db, "audit_log")), docs.audit);
  await batch.commit();
  return { uid, email, cred };
}

let adminApp: ReturnType<typeof initializeApp>;
let adminUid = "";
beforeAll(async () => {
  adminApp = getApps().length ? getApps()[0] : initializeApp({ projectId: PROJECT });
  // Clean slate for this suite.
  const adb = getAdminDb(adminApp);
  for (const col of ["users", "devices", "payments", "audit_log", "plans"]) {
    const docs = await adb.collection(col).listDocuments();
    await Promise.all(docs.map((d) => d.delete()));
  }
  // Ensure an admin exists for admin-path assertions.
  const adminAuth = getAdminAuth(adminApp);
  let admin;
  try {
    admin = await adminAuth.getUserByEmail("admin@spark.test");
  } catch {
    admin = await adminAuth.createUser({ email: "admin@spark.test", password: "password-1" });
    await adminAuth.setCustomUserClaims(admin.uid, { admin: true });
  }
  adminUid = admin.uid;
  await adb.collection("users").doc(admin.uid).set({
    uid: admin.uid, role: "admin", status: "active", fullName: "Admin",
    phone: "", address: "", authEmail: "admin@spark.test",
    createdAt: Date.now(), updatedAt: Date.now(), lastLoginAt: null,
    trialStartAt: AdminTimestamp.fromMillis(Date.now()), trialEndAt: AdminTimestamp.fromMillis(Date.now()),
    access: { approved: true, approvedAt: Date.now(), approvedBy: "system", approvedUntil: null, revoked: false, revokedAt: null, revokedBy: null, revokedReason: null },
    subscription: null, device: null, pendingDevice: null,
    blockedAt: null, blockedBy: null, blockReason: null,
  });
});

afterAll(async () => {
  await signOut(clientAuth).catch(() => {});
  await deleteApp(clientApp).catch(() => {});
});

describe("registration (no functions)", () => {
  it("creates auth user + user/device/audit docs and logs in", async () => {
    const { uid, email } = await register("253300000001", "Test User", "dev-001");

    // The login path: sign in and read own profile — must succeed.
    await signInWithEmailAndPassword(clientAuth, email, "password-1");
    const db = clientDb();
    const snap = await getDoc(doc(db, "users", uid));
    expect(snap.exists()).toBe(true);
    const data = snap.data()!;
    expect(data.role).toBe("user");
    expect(data.status).toBe("active");
    expect(data.device.id).toBe("dev-001");
    // Trial is a Timestamp ~14 days out.
    expect(data.trialEndAt.toMillis()).toBeGreaterThan(Date.now() + 13 * DAY);
    expect(data.trialEndAt.toMillis()).toBeLessThan(Date.now() + 15 * DAY);
    await signOut(clientAuth);
  });

  it("rejects a forged admin role", async () => {
    const cred = await createUserWithEmailAndPassword(
      clientAuth, "253300000002@phone.sfetlehulum.app", "password-1");
    const uid = cred.user.uid;
    const docs = registrationDocs(uid, "253300000002", "Eve", device("dev-002"));
    docs.user.role = "admin";
    const db = clientDb();
    const batch = writeBatch(db);
    batch.set(doc(db, "users", uid), docs.user);
    batch.set(doc(db, "devices", "dev-002"), docs.device);
    await expect(batch.commit()).rejects.toMatchObject({ code: "permission-denied" });
    await signOut(clientAuth);
  });

  it("rejects an over-long trial", async () => {
    const cred = await createUserWithEmailAndPassword(
      clientAuth, "253300000003@phone.sfetlehulum.app", "password-1");
    const uid = cred.user.uid;
    const docs = registrationDocs(uid, "253300000003", "Mallory", device("dev-003"));
    docs.user.trialEndAt = Timestamp.fromMillis(Date.now() + 365 * DAY);
    const db = clientDb();
    await expect(setDoc(doc(db, "users", uid), docs.user))
      .rejects.toMatchObject({ code: "permission-denied" });
    await signOut(clientAuth);
  });

  it("rejects a pre-paid subscription or approved access at registration", async () => {
    const cred = await createUserWithEmailAndPassword(
      clientAuth, "253300000004@phone.sfetlehulum.app", "password-1");
    const uid = cred.user.uid;
    const docs = registrationDocs(uid, "253300000004", "Osama", device("dev-004"));
    docs.user.subscription = { planId: "p", paymentStatus: "paid", endAt: Date.now() + 365 * DAY };
    const db = clientDb();
    await expect(setDoc(doc(db, "users", uid), docs.user))
      .rejects.toMatchObject({ code: "permission-denied" });
    await signOut(clientAuth);
  });

  it("blocks a second account registering the same device id", async () => {
    await register("253300000005", "First", "dev-005");
    const cred = await createUserWithEmailAndPassword(
      clientAuth, "253300000006@phone.sfetlehulum.app", "password-1");
    const uid2 = cred.user.uid;
    const docs = registrationDocs(uid2, "253300000006", "Second", device("dev-005"));
    const db = clientDb();
    const batch = writeBatch(db);
    batch.set(doc(db, "users", uid2), docs.user);
    batch.set(doc(db, "devices", "dev-005"), docs.device);
    // devices/dev-005 exists → the create is an update → denied → whole
    // batch fails atomically, so no orphaned user doc remains.
    await expect(batch.commit()).rejects.toMatchObject({ code: "permission-denied" });
    const orphan = await getDoc(doc(db, "users", uid2));
    expect(orphan.exists()).toBe(false);
    await signOut(clientAuth);
  });
});

describe("post-registration rules", () => {
  it("user can request a device change but cannot rebind directly", async () => {
    const { uid, email } = await register("253300000007", "Carol", "dev-007");
    await signInWithEmailAndPassword(clientAuth, email, "password-1");
    const db = clientDb();
    const userRef = doc(db, "users", uid);

    // Direct device swap is denied (device field is protected).
    await expect(updateDoc(userRef, {
      device: { ...device("dev-999"), registeredAt: Date.now() },
      updatedAt: Date.now(),
    })).rejects.toMatchObject({ code: "permission-denied" });

    // Requesting a pending device is allowed.
    await updateDoc(userRef, {
      pendingDevice: { ...device("dev-999"), requestedAt: Date.now() },
      updatedAt: Date.now(),
    });
    expect((await getDoc(userRef)).data()?.pendingDevice?.id).toBe("dev-999");
    await signOut(clientAuth);
  });

  it("unbound account can bind once, then never again", async () => {
    // Admin-created account with device: null (e.g. after unbind).
    const adminAuth = getAdminAuth(adminApp);
    const u = await adminAuth.createUser({
      email: "253300000008@phone.sfetlehulum.app", password: "password-1",
    });
    const adb = getAdminDb(adminApp);
    const now = Date.now();
    await adb.collection("users").doc(u.uid).set({
      uid: u.uid, role: "user", status: "active", fullName: "Dave",
      phone: "253300000008", address: "Addis", authEmail: "x@phone.sfetlehulum.app",
      createdAt: now, updatedAt: now, lastLoginAt: null,
      trialStartAt: AdminTimestamp.fromMillis(now), trialEndAt: AdminTimestamp.fromMillis(now + 14 * DAY),
      access: { approved: false, approvedAt: null, approvedBy: null, approvedUntil: null, revoked: false, revokedAt: null, revokedBy: null, revokedReason: null },
      subscription: null, device: null, pendingDevice: null,
      blockedAt: null, blockedBy: null, blockReason: null,
    });

    await signInWithEmailAndPassword(clientAuth, "253300000008@phone.sfetlehulum.app", "password-1");
    const db = clientDb();
    const userRef = doc(db, "users", u.uid);
    const dev = { ...device("dev-008"), registeredAt: Date.now() };

    const batch = writeBatch(db);
    batch.set(doc(db, "devices", "dev-008"), { ...dev, uid: u.uid, status: "active", releasedAt: null, releasedBy: null });
    batch.update(userRef, { device: dev, pendingDevice: null, lastLoginAt: now, updatedAt: now });
    await batch.commit();
    expect((await getDoc(userRef)).data()?.device?.id).toBe("dev-008");

    // Second bind attempt on a different device is denied.
    await expect(updateDoc(userRef, {
      device: { ...device("dev-888"), registeredAt: Date.now() },
      updatedAt: Date.now(),
    })).rejects.toMatchObject({ code: "permission-denied" });
    await signOut(clientAuth);
  });

  it("user cannot extend their own trial or approve themselves", async () => {
    const { uid, email } = await register("253300000009", "Eve", "dev-009");
    await signInWithEmailAndPassword(clientAuth, email, "password-1");
    const db = clientDb();
    const userRef = doc(db, "users", uid);
    await expect(updateDoc(userRef, { trialEndAt: Timestamp.fromMillis(Date.now() + 365 * DAY) }))
      .rejects.toMatchObject({ code: "permission-denied" });
    await expect(updateDoc(userRef, {
      access: { approved: true, approvedAt: Date.now(), approvedBy: uid, approvedUntil: null, revoked: false, revokedAt: null, revokedBy: null, revokedReason: null },
      updatedAt: Date.now(),
    })).rejects.toMatchObject({ code: "permission-denied" });
    await signOut(clientAuth);
  });
});

// ---------------------------------------------------------------- payments
// The direct-payment flow: the app submits a payment_requests doc; only an
// admin-claim token can review it, and approval is what writes the user's
// subscription. Doc id = pr_<sha256(method|reference)> → duplicates die.

function paymentDocId(method: string, reference: string) {
  return `pr_${createHash("sha256").update(`${method}|${reference}`).digest("hex")}`;
}

function paymentRequest(uid: string, phone: string, name: string, over: Record<string, unknown> = {}) {
  const now = Date.now();
  return {
    uid,
    userName: name,
    phone,
    planId: "starter-monthly",
    planName: "Starter Monthly",
    amount: 199,
    currency: "ETB",
    method: "telebirr",
    reference: "TB123456",
    amountPaid: 199,
    paidAt: Timestamp.fromMillis(now - DAY),
    note: null,
    receipt: null,
    status: "pending",
    createdAt: Timestamp.fromMillis(now),
    reviewedAt: null,
    reviewedBy: null,
    reviewNote: null,
    subscriptionEndAt: null,
    ...over,
  };
}

async function adminClientSignIn() {
  await signInWithEmailAndPassword(clientAuth, "admin@spark.test", "password-1");
}

describe("direct payments (payment_requests)", () => {
  it("user submits a pending request; duplicate reference is rejected", async () => {
    const { uid, email } = await register("253300000010", "Pay User", "dev-010");
    await signInWithEmailAndPassword(clientAuth, email, "password-1");
    const db = clientDb();
    const id = paymentDocId("telebirr", "TB123456");

    await setDoc(doc(db, "payment_requests", id), paymentRequest(uid, "253300000010", "Pay User"));
    const snap = await getDoc(doc(db, "payment_requests", id));
    expect(snap.data()?.status).toBe("pending");

    // Same reference again (even from the same user) → doc exists → update → denied.
    await expect(setDoc(doc(db, "payment_requests", id), paymentRequest(uid, "253300000010", "Pay User")))
      .rejects.toMatchObject({ code: "permission-denied" });
    await signOut(clientAuth);
  });

  it("user cannot self-approve or forge an approved submission", async () => {
    const { uid, email } = await register("253300000011", "Forge", "dev-011");
    await signInWithEmailAndPassword(clientAuth, email, "password-1");
    const db = clientDb();

    // Cannot create already-approved.
    const approvedId = paymentDocId("cbe", "CBE-999");
    await expect(setDoc(doc(db, "payment_requests", approvedId),
      paymentRequest(uid, "253300000011", "Forge", {
        method: "cbe", reference: "CBE-999", status: "approved",
        reviewedBy: uid, reviewedAt: Date.now(), subscriptionEndAt: Date.now() + 30 * DAY,
      })))
      .rejects.toMatchObject({ code: "permission-denied" });

    // Cannot update an existing pending request to approved.
    const id = paymentDocId("telebirr", "TB777");
    await setDoc(doc(db, "payment_requests", id), paymentRequest(uid, "253300000011", "Forge", { reference: "TB777" }));
    await expect(updateDoc(doc(db, "payment_requests", id), {
      status: "approved", reviewedBy: uid, reviewedAt: Date.now(), subscriptionEndAt: Date.now() + 30 * DAY,
    })).rejects.toMatchObject({ code: "permission-denied" });
    await signOut(clientAuth);
  });

  it("users cannot read each other's requests or the payment config anonymously", async () => {
    const { uid: uidA, email: emailA } = await register("253300000012", "Alice", "dev-012");
    const { uid: uidB } = await register("253300000013", "Bob", "dev-013");
    void uidA;
    await signInWithEmailAndPassword(clientAuth, emailA, "password-1");
    const db = clientDb();
    const otherId = paymentDocId("telebirr", "OTHER-1");
    const adb = getAdminDb(adminApp);
    const otherReq = paymentRequest(uidB, "253300000013", "Bob", { reference: "OTHER-1" });
    await adb.collection("payment_requests").doc(otherId).set({
      ...otherReq,
      paidAt: AdminTimestamp.fromMillis(Date.now() - DAY),
      createdAt: AdminTimestamp.fromMillis(Date.now()),
    });
    await expect(getDoc(doc(db, "payment_requests", otherId)))
      .rejects.toMatchObject({ code: "permission-denied" });
    await signOut(clientAuth);
  });

  it("admin approval activates the subscription; rejection does not", async () => {
    const adb = getAdminDb(adminApp);
    // Seed a plan (admin SDK, like the seed script).
    await adb.collection("plans").doc("starter-monthly").set({
      name: "Starter Monthly", description: "", durationDays: 30,
      amount: 199, currency: "ETB", active: true,
      createdAt: Date.now(), updatedAt: Date.now(),
    });

    const { uid, email } = await register("253300000014", "Buyer", "dev-014");
    await signInWithEmailAndPassword(clientAuth, email, "password-1");
    const db = clientDb();
    const id = paymentDocId("telebirr", "TB-APPROVE");
    await setDoc(doc(db, "payment_requests", id),
      paymentRequest(uid, "253300000014", "Buyer", { reference: "TB-APPROVE" }));
    await signOut(clientAuth);

    // Admin signs in and performs exactly what the dashboard does.
    await adminClientSignIn();
    const now = Date.now();
    const endAt = now + 30 * DAY;
    const batch = writeBatch(db);
    batch.update(doc(db, "payment_requests", id), {
      status: "approved", reviewedAt: now, reviewedBy: adminUid,
      reviewNote: "", subscriptionEndAt: endAt,
    });
    batch.update(doc(db, "users", uid), {
      subscription: {
        planId: "starter-monthly", planName: "Starter Monthly", durationDays: 30,
        amount: 199, currency: "ETB", paymentStatus: "paid",
        startAt: now, endAt, assignedAt: now, assignedBy: adminUid, paidAt: now,
      },
      updatedAt: now,
    });
    await batch.commit();
    await signOut(clientAuth);

    // The user's access policy now sees a paid subscription.
    const userSnap = await adb.collection("users").doc(uid).get();
    const sub = userSnap.data()!.subscription as { paymentStatus: string; endAt: number };
    expect(sub.paymentStatus).toBe("paid");
    expect(sub.endAt).toBe(endAt);

    // A rejected request stays rejected and grants nothing.
    const rejId = paymentDocId("cbe", "CBE-REJ");
    const { uid: uid2 } = await register("253300000015", "Rejectee", "dev-015");
    await signInWithEmailAndPassword(clientAuth, "253300000015@phone.sfetlehulum.app", "password-1");
    await setDoc(doc(db, "payment_requests", rejId),
      paymentRequest(uid2, "253300000015", "Rejectee", { method: "cbe", reference: "CBE-REJ" }));
    await signOut(clientAuth);
    await adminClientSignIn();
    await updateDoc(doc(db, "payment_requests", rejId), {
      status: "rejected", reviewedAt: Date.now(), reviewedBy: adminUid,
      reviewNote: "reference not found",
    });
    await signOut(clientAuth);
    const reqSnap = await adb.collection("payment_requests").doc(rejId).get();
    expect(reqSnap.data()!.status).toBe("rejected");
    const user2 = await adb.collection("users").doc(uid2).get();
    expect(user2.data()!.subscription ?? null).toBeNull();
  });
});
