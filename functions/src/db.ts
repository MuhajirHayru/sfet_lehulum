/** Admin SDK singletons. Rules are bypassed here, which is exactly why only this code may write user state. */
import { initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";

initializeApp();

export const db = getFirestore();
export const auth = getAuth();

export const USERS = "users";
export const DEVICES = "devices";
export const PLANS = "plans";
export const PAYMENTS = "payments";
export const AUDIT_LOG = "audit_log";

export const userDoc = (uid: string) => db.collection(USERS).doc(uid);
export const deviceDoc = (deviceId: string) => db.collection(DEVICES).doc(deviceId);
export const planDoc = (planId: string) => db.collection(PLANS).doc(planId);
