#!/usr/bin/env node
/**
 * Seeds the subscription plans and the customer-facing payment
 * instructions for the direct-payment (manual verification) system.
 *
 * Creates/updates:
 *   plans/{planId}            — Free + Starter/Professional/Business,
 *                               monthly and yearly variants
 *   config/payment_methods    — the bank / Telebirr / Apollo details the
 *                               app shows after the customer picks a plan
 *
 * Idempotent: re-running updates the same documents (stable ids).
 *
 * Usage (run from functions/):
 *   GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json \
 *     node scripts/seed-plans.mjs
 *
 * Or against the emulators:
 *   FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 GCLOUD_PROJECT=demo-x \
 *     node scripts/seed-plans.mjs
 */
import { initializeApp, applicationDefault } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";

const useEmulator = !!process.env.FIRESTORE_EMULATOR_HOST;
initializeApp({
  credential: useEmulator ? undefined : applicationDefault(),
  projectId: process.env.GCLOUD_PROJECT || "sfet-lehulum",
});
const db = getFirestore();
const now = Date.now();

const PLANS = [
  { id: "free", name: "Free", description: "Complimentary plan — admin approval still required.", durationDays: 30, amount: 0 },
  { id: "starter-monthly", name: "Starter Monthly", description: "For small tailor shops.", durationDays: 30, amount: 199 },
  { id: "starter-yearly", name: "Starter Yearly", description: "Starter, billed yearly (2 months free).", durationDays: 365, amount: 1990 },
  { id: "professional-monthly", name: "Professional Monthly", description: "For growing shops with staff.", durationDays: 30, amount: 399 },
  { id: "professional-yearly", name: "Professional Yearly", description: "Professional, billed yearly (2 months free).", durationDays: 365, amount: 3990 },
  { id: "business-monthly", name: "Business Monthly", description: "For multi-branch operations.", durationDays: 30, amount: 799 },
  { id: "business-yearly", name: "Business Yearly", description: "Business, billed yearly (2 months free).", durationDays: 365, amount: 7990 },
];

const PAYMENT_METHODS = {
  methods: [
    {
      id: "cbe",
      name: "Commercial Bank of Ethiopia (CBE)",
      account: "1000714055317",
      note: "Account holder: Muhajir Hayru Arebu",
    },
    {
      id: "telebirr",
      name: "Telebirr",
      account: "0931843475",
      note: "Send to this Telebirr number, then submit the transaction code.",
    },
    {
      id: "abyssinia",
      name: "Bank of Abyssinia",
      account: "135731382",
      note: "Bank transfer — use your full name as the sender.",
    },
    {
      id: "apollo",
      name: "Apollo",
      account: "0931843475",
      note: "Apollo investment / payment number.",
    },
  ],
  updatedAt: now,
  updatedBy: "seed-plans",
};

for (const p of PLANS) {
  await db.collection("plans").doc(p.id).set({
    name: p.name,
    description: p.description,
    durationDays: p.durationDays,
    amount: p.amount,
    currency: "ETB",
    active: true,
    createdAt: now,
    updatedAt: now,
  }, { merge: true });
  console.log(`plan ${p.id}: ${p.name} — ${p.amount} ETB / ${p.durationDays}d`);
}

await db.collection("config").doc("payment_methods").set(PAYMENT_METHODS);
console.log("config/payment_methods written");
console.log("Done.");
process.exit(0);
