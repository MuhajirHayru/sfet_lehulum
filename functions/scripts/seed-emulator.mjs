#!/usr/bin/env node
/**
 * Seeds the LOCAL emulator suite with demo data for manual testing of the
 * admin dashboard and the app. Never run against a real project: it exits
 * immediately unless the emulator env vars are set.
 *
 *   firebase emulators:start --import/--export-dir ...
 *   FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 \
 *     node scripts/seed-emulator.mjs
 */
import { getApps, initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore, Timestamp } from "firebase-admin/firestore";

if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_AUTH_EMULATOR_HOST) {
  console.error("Refusing to run: emulator env vars are not set (this would hit a real project).");
  process.exit(1);
}
const app = getApps().length ? getApps()[0] : initializeApp({ projectId: "demo-sfet-lehulum" });
const auth = getAuth(app);
const db = getFirestore(app);
const DAY = 86400000;
const now = Date.now();

async function ensureUser(email, password, claims = {}) {
  let user;
  try { user = await auth.getUserByEmail(email); } catch {
    user = await auth.createUser({ email, password });
  }
  if (Object.keys(claims).length) await auth.setCustomUserClaims(user.uid, claims);
  return user;
}

const admin = await ensureUser("admin@demo.local", "demo-admin-pass", { admin: true });
await db.collection("users").doc(admin.uid).set({
  uid: admin.uid, role: "admin", status: "active", fullName: "Demo Admin",
  phone: "", address: "", authEmail: "admin@demo.local",
  createdAt: now, updatedAt: now, lastLoginAt: now,
  trialStartAt: Timestamp.fromMillis(now), trialEndAt: Timestamp.fromMillis(now),
  access: { approved: true, approvedAt: now, approvedBy: "system", approvedUntil: null, revoked: false, revokedAt: null, revokedBy: null, revokedReason: null },
  subscription: null, device: null, pendingDevice: null,
  blockedAt: null, blockedBy: null, blockReason: null,
}, { merge: true });

const planIds = {};
for (const p of [
  { name: "Monthly", durationDays: 30, amount: 300, description: "1 month" },
  { name: "Quarterly", durationDays: 90, amount: 800, description: "3 months" },
  { name: "Half year", durationDays: 180, amount: 1500, description: "6 months" },
]) {
  const ref = db.collection("plans").doc();
  await ref.set({ ...p, currency: "ETB", active: true, createdAt: now, updatedAt: now });
  planIds[p.name] = ref.id;
}

const samples = [
  ["Abebe Kebede", "0911223344", "Bole, Addis Ababa", "trial", {}],
  ["Sara Ahmed", "0922334455", "Piassa, Addis Ababa", "paid", { plan: "Quarterly" }],
  ["Dawit Tesfaye", "0933445566", "Hawassa", "expired", {}],
  ["Hanna Girma", "0944556677", "Bahir Dar", "blocked", {}],
  ["Yonas Bekele", "0955667711", "Mekelle", "approved", {}],
  ["Meron Alemu", "0966778822", "Adama", "pending", { plan: "Monthly" }],
];
let i = 0;
for (const [name, phone, address, kind, extra] of samples) {
  i += 1;
  const digits = `251${phone.slice(1)}`;
  const user = await ensureUser(`${digits}@phone.sfetlehulum.app`, "user-pass-123");
  const uid = user.uid;
  const start = now - (10 + i * 3) * DAY;
  const u = {
    uid, role: "user", status: kind === "blocked" ? "blocked" : "active",
    fullName: name, phone: digits, address, authEmail: `${digits}@phone.sfetlehulum.app`,
    createdAt: start, updatedAt: now, lastLoginAt: now - i * DAY,
    trialStartAt: Timestamp.fromMillis(start), trialEndAt: Timestamp.fromMillis(start + 14 * DAY),
    access: { approved: kind === "approved", approvedAt: kind === "approved" ? now : null, approvedBy: kind === "approved" ? admin.uid : null, approvedUntil: null, revoked: false, revokedAt: null, revokedBy: null, revokedReason: null },
    subscription: extra.plan ? {
      planId: planIds[extra.plan], planName: extra.plan, durationDays: extra.plan === "Monthly" ? 30 : 90,
      amount: extra.plan === "Monthly" ? 300 : 800, currency: "ETB",
      paymentStatus: kind === "paid" ? "paid" : "pending",
      startAt: now - 5 * DAY, endAt: now + (extra.plan === "Monthly" ? 25 : 85) * DAY,
      assignedAt: now - 5 * DAY, assignedBy: admin.uid, paidAt: kind === "paid" ? now - 4 * DAY : null,
    } : null,
    device: { id: `demo-device-${String(i).padStart(4, "0")}`, model: `Demo Phone ${i}`, platform: "android", osVersion: "Android 15", appVersion: "5.0.0+12", registeredAt: start },
    pendingDevice: i === 5 ? { id: "demo-device-new-0005", model: "New Phone 5", platform: "android", osVersion: "Android 15", appVersion: "5.0.0+12", requestedAt: now - DAY } : null,
    blockedAt: kind === "blocked" ? now - 2 * DAY : null, blockedBy: kind === "blocked" ? admin.uid : null, blockReason: kind === "blocked" ? "Test block" : null,
  };
  await db.collection("users").doc(uid).set(u);
  await db.collection("devices").doc(u.device.id).set({ ...u.device, uid, status: "active", releasedAt: null, releasedBy: null });
  await db.collection("audit_log").add({
    at: start, actorUid: null, actorEmail: "seed", action: "account_registered", targetUid: uid, target: name, details: { phone: digits }, ip: null,
  });
}
console.log("Seeded: 1 admin (admin@demo.local / demo-admin-pass), 3 plans, 6 users.");
await app.delete();
