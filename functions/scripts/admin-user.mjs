#!/usr/bin/env node
/**
 * Privileged account operations that CANNOT run from a browser or from
 * Firestore rules — they need the Firebase Admin SDK:
 *
 *   - set-password   : reset a user's password (auth emails are fake
 *                      phone-mapped domains, so password-reset email
 *                      never arrives; the admin sets it directly)
 *   - delete-user    : delete the Firebase Auth account itself (the
 *                      dashboard only removes the Firestore profile)
 *   - make-admin     : grant the `admin` custom claim to an auth email
 *   - revoke-admin   : remove the `admin` custom claim
 *
 * Usage (run from functions/):
 *   GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json \
 *     node scripts/admin-user.mjs <command> <email-or-uid> [extra]
 *
 *   node scripts/admin-user.mjs set-password user@x.com 'NewPass123!'
 *   node scripts/admin-user.mjs set-password <uid> 'NewPass123!'
 *   node scripts/admin-user.mjs delete-user <uid>
 *   node scripts/admin-user.mjs make-admin admin@x.com
 *   node scripts/admin-user.mjs revoke-admin admin@x.com
 *
 * Get a service-account key: Firebase console → Project settings →
 * Service accounts → Generate new private key (free, Spark plan OK).
 * The key file is git-ignored — never commit it.
 */
import { initializeApp, applicationDefault } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";

const [command, target, extra] = process.argv.slice(2);

if (!command || !target) {
  console.error("Usage: node scripts/admin-user.mjs <command> <email-or-uid> [extra]");
  console.error("Commands: set-password <pw> | delete-user | make-admin | revoke-admin");
  process.exit(1);
}

initializeApp({ credential: applicationDefault() });
const auth = getAuth();
const db = getFirestore();

async function findUser(t) {
  if (t.includes("@")) return auth.getUserByEmail(t);
  return auth.getUser(t);
}

async function main() {
  const user = await findUser(target);
  console.log(`User: ${user.email ?? "(no email)"} uid=${user.uid}`);

  switch (command) {
    case "set-password": {
      if (!extra || extra.length < 8) {
        console.error("set-password needs a password of at least 8 characters.");
        process.exit(1);
      }
      await auth.updateUser(user.uid, { password: extra });
      console.log("Password updated.");
      break;
    }
    case "delete-user": {
      // Remove the Firestore profile + release the device first so no
      // orphaned binding remains, then delete the Auth account.
      const snap = await db.collection("users").doc(user.uid).get();
      const data = snap.data();
      const now = Date.now();
      if (snap.exists) {
        const batch = db.batch();
        batch.delete(snap.ref);
        if (data?.device?.id) {
          batch.update(db.collection("devices").doc(data.device.id), {
            status: "released",
            releasedAt: now,
            releasedBy: "admin-script",
          });
        }
        await batch.commit();
      }
      await auth.deleteUser(user.uid);
      await db.collection("audit_log").add({
        at: now,
        actorUid: null,
        actorEmail: "admin-script",
        action: "user_deleted",
        targetUid: user.uid,
        target: user.email ?? user.uid,
        details: { via: "admin-user.mjs" },
        ip: null,
      });
      console.log("Auth account and profile deleted.");
      break;
    }
    case "make-admin":
    case "revoke-admin": {
      const claims = { ...(user.customClaims ?? {}) };
      if (command === "make-admin") claims.admin = true;
      else delete claims.admin;
      await auth.setCustomUserClaims(user.uid, claims);
      console.log(`admin claim ${command === "make-admin" ? "granted" : "removed"}.`);
      break;
    }
    default:
      console.error(`Unknown command: ${command}`);
      process.exit(1);
  }
}

main().catch((error) => {
  console.error("admin-user failed:", error.message);
  process.exit(1);
});
