#!/usr/bin/env node
/**
 * Creates or promotes the first admin account.
 *
 * Usage (run from functions/):
 *   node scripts/setup-admin.mjs <admin-email> [--password <password>]
 *
 * Requires admin credentials via one of:
 *   - GOOGLE_APPLICATION_CREDENTIALS pointing at a service-account JSON
 *   - `firebase login` + a default service account (gcloud ADC)
 *
 * What it does:
 *   1. Creates the Auth user if the email does not exist yet
 *      (--password sets the initial password; omit to let Firebase email
 *      reset handle it)
 *   2. Sets the `admin` custom claim — the ONLY way to gain dashboard
 *      access; there is no code path that lets a user self-promote
 *   3. Records the grant in the audit log
 *
 * The password/credentials are passed at run time and never committed.
 */
import { initializeApp, applicationDefault } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore, Timestamp } from "firebase-admin/firestore";

const args = process.argv.slice(2);
const email = args[0];
const passwordIndex = args.indexOf("--password");
const password = passwordIndex >= 0 ? args[passwordIndex + 1] : undefined;

if (!email || !email.includes("@")) {
  console.error("Usage: node scripts/setup-admin.mjs <admin-email> [--password <password>]");
  console.error("Set GOOGLE_APPLICATION_CREDENTIALS to a service-account JSON first.");
  process.exit(1);
}

initializeApp({ credential: applicationDefault() });
const auth = getAuth();
const db = getFirestore();

async function main() {
  let user;
  try {
    user = await auth.getUserByEmail(email);
    console.log(`Existing user found: ${user.uid}`);
  } catch {
    user = await auth.createUser({
      email,
      emailVerified: true,
      password,
      displayName: email.split("@")[0],
    });
    console.log(`Created auth user: ${user.uid}`);
  }

  await auth.setCustomUserClaims(user.uid, { admin: true });
  console.log(`Admin claim set for ${email}`);

  // Also create the users/{uid} profile row so the dashboard renders them.
  const now = Date.now();
  await db.collection("users").doc(user.uid).set(
    {
      uid: user.uid,
      role: "admin",
      status: "active",
      fullName: user.displayName ?? email.split("@")[0],
      phone: "",
      address: "",
      authEmail: email,
      createdAt: now,
      updatedAt: now,
      lastLoginAt: null,
      trialStartAt: Timestamp.fromMillis(now),
      trialEndAt: Timestamp.fromMillis(now),
      access: {
        approved: true,
        approvedAt: now,
        approvedBy: "system",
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
    },
    { merge: true },
  );

  await db.collection("audit_log").add({
    at: now,
    actorUid: null,
    actorEmail: "setup-script",
    action: "account_registered",
    targetUid: user.uid,
    target: email,
    details: { role: "admin", via: "setup-admin.mjs" },
    ip: null,
  });

  console.log("Done. This account can now sign in to the admin dashboard.");
}

main().catch((error) => {
  console.error("setup-admin failed:", error.message);
  process.exit(1);
});
