/**
 * Firestore security rules, exercised through the client SDK against the
 * emulator exactly as a (possibly modified) app would talk to Firestore.
 *
 *   npm run test:integration   (same emulator run as backend.test.ts)
 */
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { initializeApp, deleteApp, getApps } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";
import { initializeApp as initClient } from "firebase/app";
import {
  getAuth as getClientAuth,
  signInWithEmailAndPassword,
  connectAuthEmulator,
} from "firebase/auth";
import {
  getFirestore as getClientDb,
  doc,
  getDoc,
  setDoc,
  updateDoc,
  collection,
  getDocs,
  deleteDoc,
  connectFirestoreEmulator,
  Timestamp,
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

let aliceUid: string;
let bobUid: string;

async function signIn(email: string, password: string) {
  const cred = await signInWithEmailAndPassword(clientAuth, email, password);
  return cred.user.uid;
}

const profile = (uid: string, name: string) => ({
  uid,
  role: "user",
  status: "active",
  fullName: name,
  phone: `2519100000${uid.length % 10}${uid.charCodeAt(0) % 10}`,
  address: "Addis Ababa",
  authEmail: "",
  createdAt: Date.now(),
  updatedAt: Date.now(),
  lastLoginAt: null,
  trialStartAt: Date.now(),
  trialEndAt: Date.now() + 14 * 86400000,
  access: {
    approved: false, approvedAt: null, approvedBy: null, approvedUntil: null,
    revoked: false, revokedAt: null, revokedBy: null, revokedReason: null,
  },
  subscription: null,
  device: { id: "dev-alice", model: "M", platform: "android", osVersion: "", appVersion: "", registeredAt: Date.now() },
  pendingDevice: null,
  blockedAt: null,
  blockedBy: null,
  blockReason: null,
});

beforeAll(async () => {
  // The backend suite runs in the same process and already created the
  // default Admin SDK app; reuse it.
  if (getApps().length === 0) initializeApp({ projectId: PROJECT });
  const auth = getAuth();
  const db = getFirestore();
  const mk = async (email: string, password: string) => {
    try { return await auth.getUserByEmail(email); } catch { return auth.createUser({ email, password }); }
  };
  const alice = await mk("alice@rules.test", "password-1");
  const bob = await mk("bob@rules.test", "password-1");
  const admin = await mk("admin@rules.test", "password-1");
  await auth.setCustomUserClaims(admin.uid, { admin: true });
  aliceUid = alice.uid; bobUid = bob.uid; void admin;

  for (const col of ["users", "devices", "payments", "audit_log", "plans"]) {
    const docs = await db.collection(col).listDocuments();
    await Promise.all(docs.map((d) => d.delete()));
  }
  await db.collection("users").doc(aliceUid).set(profile(aliceUid, "Alice"));
  await db.collection("users").doc(bobUid).set(profile(bobUid, "Bob"));
  await db.collection("devices").doc("dev-alice").set({ uid: aliceUid, status: "active" });
  await db.collection("payments").doc("p1").set({ uid: aliceUid, amount: 1 });
  await db.collection("audit_log").doc("a1").set({ at: 1, action: "x" });
  await db.collection("plans").doc("plan1").set({ name: "Monthly", durationDays: 30, amount: 300, currency: "ETB", active: true });
});

afterAll(async () => {
  // The Admin SDK default app belongs to the backend suite (shared
  // process); it tears it down. Only the client app is ours.
  await deleteApp(clientApp);
});

describe("as a signed-in user", () => {
  beforeAll(async () => { await signIn("alice@rules.test", "password-1"); });

  it("can read own profile", async () => {
    const db = clientDb();
    const snap = await getDoc(doc(db, "users", aliceUid));
    expect(snap.data()?.fullName).toBe("Alice");
  });

  it("cannot read another user's profile", async () => {
    const db = clientDb();
    await expect(getDoc(doc(db, "users", bobUid))).rejects.toMatchObject({ code: "permission-denied" });
  });

  it("cannot list users", async () => {
    const db = clientDb();
    await expect(getDocs(collection(db, "users"))).rejects.toMatchObject({ code: "permission-denied" });
  });

  it("can sync own shop records but not another user's records", async () => {
    const db = clientDb();
    const own = doc(db, "users", aliceUid, "data", "customers", "records", "customer-1");
    const other = doc(db, "users", bobUid, "data", "customers", "records", "customer-1");
    const record = {
      v: 1,
      deleted: false,
      data: { id: "customer-1", name: "Customer" },
      updatedAt: Timestamp.now(),
    };

    await setDoc(own, record);
    expect((await getDoc(own)).data()?.data.name).toBe("Customer");
    await expect(setDoc(other, record)).rejects.toMatchObject({ code: "permission-denied" });
    await expect(
      setDoc(doc(db, "users", aliceUid, "data", "customers", "records", "wrong-id"), record),
    ).rejects.toMatchObject({ code: "permission-denied" });
  });

  it("can edit own name and address", async () => {
    const db = clientDb();
    await updateDoc(doc(db, "users", aliceUid), { fullName: "Alice A.", address: "Bole", updatedAt: Date.now() });
    expect((await getDoc(doc(db, "users", aliceUid))).data()?.address).toBe("Bole");
  });

  for (const [label, patch] of [
    ["role -> admin", { role: "admin" }],
    ["status -> blocked/unblocked", { status: "blocked" }],
    ["subscription (plan)", { subscription: { planId: "x", paymentStatus: "paid", endAt: 9e15 } }],
    ["trial end", { trialEndAt: 9e15 }],
    ["access approval", { access: { approved: true, revoked: false } }],
    ["device binding", { device: null }],
    ["phone", { phone: "251999999999" }],
    ["createdAt", { createdAt: 1 }],
  ] as const) {
    it(`cannot change ${label}`, async () => {
      const db = clientDb();
      await expect(updateDoc(doc(db, "users", aliceUid), patch as never)).rejects.toMatchObject({ code: "permission-denied" });
    });
  }

  it("cannot smuggle a sensitive field alongside a valid name edit", async () => {
    const db = clientDb();
    await expect(
      updateDoc(doc(db, "users", aliceUid), { fullName: "Alice B.", role: "admin" } as never),
    ).rejects.toMatchObject({ code: "permission-denied" });
  });

  it("cannot set an invalid profile (empty name / too-long address)", async () => {
    const db = clientDb();
    await expect(updateDoc(doc(db, "users", aliceUid), { fullName: "" })).rejects.toMatchObject({ code: "permission-denied" });
    await expect(updateDoc(doc(db, "users", aliceUid), { address: "x".repeat(301) })).rejects.toMatchObject({ code: "permission-denied" });
  });

  it("cannot create a user document", async () => {
    const db = clientDb();
    await expect(setDoc(doc(db, "users", "forged"), profile("forged", "Fake"))).rejects.toMatchObject({ code: "permission-denied" });
    // (Reading someone else's doc is denied too, so confirm via Admin SDK.)
    expect((await getFirestore().collection("users").doc("forged").get()).exists).toBe(false);
  });

  it("cannot delete or overwrite (replace) a user document", async () => {
    const db = clientDb();
    await expect(deleteDoc(doc(db, "users", aliceUid))).rejects.toMatchObject({ code: "permission-denied" });
    // A full replace with a payload missing role/status/trial is an
    // attempt to wipe those fields via the allowed update path.
    await expect(
      updateDoc(doc(db, "users", aliceUid), { fullName: "Alice", address: "Addis", role: "admin", trialEndAt: 9e15 }),
    ).rejects.toMatchObject({ code: "permission-denied" });
    expect((await getDoc(doc(db, "users", aliceUid))).data()?.role).toBe("user");
  });

  it("cannot read devices, payments or the audit log, nor write devices", async () => {
    const db = clientDb();
    await expect(getDoc(doc(db, "devices", "dev-alice"))).rejects.toMatchObject({ code: "permission-denied" });
    await expect(getDoc(doc(db, "payments", "p1"))).rejects.toMatchObject({ code: "permission-denied" });
    await expect(getDoc(doc(db, "audit_log", "a1"))).rejects.toMatchObject({ code: "permission-denied" });
    await expect(setDoc(doc(db, "devices", "dev-new"), { uid: aliceUid, status: "active" })).rejects.toMatchObject({ code: "permission-denied" });
  });

  it("cannot write the audit log", async () => {
    const db = clientDb();
    await expect(setDoc(doc(db, "audit_log", "forged"), { at: 1, action: "user_blocked" })).rejects.toMatchObject({ code: "permission-denied" });
  });
});

describe("as an admin", () => {
  beforeAll(async () => { await signIn("admin@rules.test", "password-1"); });

  it("can read any user and list users", async () => {
    const db = clientDb();
    expect((await getDoc(doc(db, "users", bobUid))).data()?.fullName).toBe("Bob");
    expect((await getDocs(collection(db, "users"))).size).toBeGreaterThanOrEqual(2);
  });

  it("can read devices, payments, audit log and plans", async () => {
    const db = clientDb();
    await expect(getDoc(doc(db, "devices", "dev-alice"))).resolves.toBeTruthy();
    await expect(getDoc(doc(db, "payments", "p1"))).resolves.toBeTruthy();
    await expect(getDoc(doc(db, "audit_log", "a1"))).resolves.toBeTruthy();
    await expect(getDoc(doc(db, "plans", "plan1"))).resolves.toBeTruthy();
  });

  it("cannot write a user's shop records", async () => {
    const db = clientDb();
    await expect(
      setDoc(doc(db, "users", aliceUid, "data", "customers", "records", "admin-write"), {
        v: 1,
        deleted: false,
        data: { id: "admin-write", name: "Customer" },
        updatedAt: Timestamp.now(),
      }),
    ).rejects.toMatchObject({ code: "permission-denied" });
  });

  it("can manage plans", async () => {
    const db = clientDb();
    await setDoc(doc(db, "plans", "plan2"), { name: "Yearly", durationDays: 365, amount: 3000, currency: "ETB", active: true });
    expect((await getDoc(doc(db, "plans", "plan2"))).exists()).toBe(true);
  });

  it("cannot change a user's identity keys", async () => {
    const db = clientDb();
    await expect(updateDoc(doc(db, "users", bobUid), { phone: "251900000000" })).rejects.toMatchObject({ code: "permission-denied" });
    await expect(updateDoc(doc(db, "users", bobUid), { createdAt: 1 })).rejects.toMatchObject({ code: "permission-denied" });
  });
});

describe("as nobody", () => {
  beforeAll(async () => {
    const { signOut } = await import("firebase/auth");
    await signOut(clientAuth);
  });

  it("is denied everywhere", async () => {
    const db = clientDb();
    await expect(getDoc(doc(db, "users", aliceUid))).rejects.toMatchObject({ code: "permission-denied" });
    await expect(getDoc(doc(db, "plans", "plan1"))).rejects.toMatchObject({ code: "permission-denied" });
    await expect(getDocs(collection(db, "audit_log"))).rejects.toMatchObject({ code: "permission-denied" });
    await expect(setDoc(doc(db, "plans", "plan9"), { name: "X" })).rejects.toMatchObject({ code: "permission-denied" });
  });
});
