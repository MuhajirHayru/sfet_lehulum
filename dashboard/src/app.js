/**
 * sfet_lehulum admin dashboard — Spark-plan edition.
 *
 * Firebase Auth (email+password) + the `admin` custom claim gate every
 * screen. There are no Cloud Functions on the free plan, so the dashboard
 * reads and writes Firestore directly; firestore.rules enforce that only
 * admin-claim tokens can touch users/plans/payments/audit_log.
 *
 * Operations that genuinely need the Admin SDK (delete the Auth account,
 * reset a user's password, grant the admin claim) cannot run in a browser
 * — they live in functions/scripts/ and run locally with a service-account
 * key.
 */
import { initializeApp } from 'https://www.gstatic.com/firebasejs/13.5.1/firebase-app.js';
import {
  getAuth,
  signInWithEmailAndPassword,
  signOut,
  onAuthStateChanged,
  connectAuthEmulator,
} from 'https://www.gstatic.com/firebasejs/13.5.1/firebase-auth.js';
import {
  getFirestore,
  doc,
  getDoc,
  setDoc,
  updateDoc,
  deleteDoc,
  collection,
  getDocs,
  getCountFromServer,
  query,
  where,
  orderBy,
  limit,
  startAfter,
  writeBatch,
  Timestamp,
  connectFirestoreEmulator,
} from 'https://www.gstatic.com/firebasejs/13.5.1/firebase-firestore.js';
import { Chart } from 'https://cdn.jsdelivr.net/npm/chart.js@4.6.3/+esm';

const app = initializeApp(window.FIREBASE_CONFIG);
const auth = getAuth(app);
const db = getFirestore(app);
// Talk to the local emulator suite only when the page itself is served
// locally (Hosting emulator / localhost); production never matches.
const isLocalHost = ['127.0.0.1', 'localhost', '[::1]'].includes(window.location.hostname);
if (window.USE_EMULATORS || (isLocalHost && window.location.port === '5000')) {
  connectAuthEmulator(auth, 'http://127.0.0.1:9099', { disableWarnings: true });
  connectFirestoreEmulator(db, '127.0.0.1', 8080);
}

const $ = (id) => document.getElementById(id);
const DAY_MS = 86400000;
const USERS_LIMIT = 1000;
const PAYMENTS_LIMIT = 50;
const AUDIT_PAGE_SIZE = 50;

// Timestamps may be Firestore Timestamps (trial fields) or epoch-ms
// numbers (everything else). Normalize to ms for display/comparison.
function ms(v) {
  if (v == null) return null;
  if (typeof v === 'object' && typeof v.toMillis === 'function') return v.toMillis();
  if (typeof v?.toDate === 'function') return v.toDate().getTime();
  return typeof v === 'number' ? v : null;
}
function ts(msValue) { return Timestamp.fromMillis(msValue); }

function nowMs() { return Date.now(); }

// ------------------------------------------------------------------ utils
let toastTimer;
function toast(message, isError = false) {
  const el = $('toast');
  el.textContent = message;
  el.classList.toggle('err', isError);
  el.classList.remove('hidden');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.add('hidden'), 3500);
}

function fmtDate(msVal) {
  const t = ms(msVal);
  if (!t) return '—';
  const d = new Date(t);
  return d.toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' });
}
function fmtDateTime(msVal) {
  const t = ms(msVal);
  if (!t) return '—';
  const d = new Date(t);
  return d.toLocaleString(undefined, {
    year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit',
  });
}
function fmtMoney(amount, currency) {
  return `${amount ?? 0} ${currency ?? 'ETB'}`;
}
function chip(text, cls) {
  return `<span class="chip ${cls}">${text}</span>`;
}
function daysLeft(endVal) {
  const end = ms(endVal);
  if (end == null) return null;
  return Math.max(0, Math.ceil((end - Date.now()) / DAY_MS));
}

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
}

function confirmDialog(text) {
  return window.confirm(text);
}

// ------------------------------------------------------------------ audit
// Every privileged action appends an audit entry, same shape the Cloud
// Functions used to write. actorUid must equal the caller (rules enforce).
async function audit(action, targetUid, target, details = {}) {
  const user = auth.currentUser;
  await setDoc(doc(collection(db, 'audit_log')), {
    at: nowMs(),
    actorUid: user?.uid ?? null,
    actorEmail: user?.email ?? null,
    action,
    targetUid: targetUid ?? null,
    target: String(target ?? ''),
    details,
    ip: null,
  });
}

function actorUid() { return auth.currentUser?.uid ?? 'unknown'; }

// ------------------------------------------------------------------ data API
// Same call(name, input) contract the UI was built against, implemented
// directly on Firestore. Shapes mirror the old callable responses.

async function call(name, input = {}, { silent = false } = {}) {
  try {
    return await dispatch(name, input ?? {});
  } catch (error) {
    console.error('[call]', name, error);
    window.__lastCallError = { name, code: error?.code, msg: error?.message };
    if (!silent) toast(error?.message ?? 'Request failed', true);
    throw error;
  }
}

async function dispatch(name, input) {
  switch (name) {
    case 'getOverview': return apiOverview();
    case 'listUsers': return apiListUsers(input);
    case 'getUser': return apiGetUser(input);
    case 'blockUser': return apiBlockUser(input);
    case 'unblockUser': return apiUnblockUser(input);
    case 'updateUser': return apiUpdateUser(input);
    case 'deleteUser': return apiDeleteUser(input);
    case 'approveDeviceChange': return apiApproveDeviceChange(input);
    case 'rejectDeviceChange': return apiRejectDeviceChange(input);
    case 'unbindDevice': return apiUnbindDevice(input);
    case 'approveAccess': return apiApproveAccess(input);
    case 'revokeAccess': return apiRevokeAccess(input);
    case 'extendTrial': return apiExtendTrial(input);
    case 'assignPlan': return apiAssignPlan(input);
    case 'setPaymentStatus': return apiSetPaymentStatus(input);
    case 'listPlans': return apiListPlans();
    case 'savePlan': return apiSavePlan(input);
    case 'deletePlan': return apiDeletePlan(input);
    case 'listAuditLog': return apiListAuditLog(input);
    case 'listPaymentRequests': return apiListPaymentRequests(input);
    case 'approvePaymentRequest': return apiApprovePaymentRequest(input);
    case 'rejectPaymentRequest': return apiRejectPaymentRequest(input);
    case 'getPaymentConfig': return apiGetPaymentConfig();
    case 'savePaymentConfig': return apiSavePaymentConfig(input);
    case 'requirePasswordChange': return apiRequirePasswordChange(input);
    default:
      throw new Error(`Unknown action ${name}`);
  }
}

// ------------------------------------------------------------------ reads

async function apiOverview() {
  const [usersSnap, paymentsSnap] = await Promise.all([
    getDocs(collection(db, 'users')),
    getDocs(query(collection(db, 'payments'), orderBy('createdAt', 'desc'), limit(500))),
  ]);
  const now = nowMs();
  const weekAgo = now - 7 * DAY_MS;
  let blocked = 0, trial = 0, active = 0, expired = 0, pendingDevice = 0, newSignups7d = 0;

  for (const d of usersSnap.docs) {
    const u = d.data();
    if ((u.createdAt ?? 0) >= weekAgo) newSignups7d++;
    if (u.status === 'blocked') { blocked++; continue; }
    if (u.pendingDevice) pendingDevice++;
    const approved = u.access?.approved === true && u.access?.revoked !== true;
    const sub = u.subscription;
    const subPaid = sub != null && sub.paymentStatus === 'paid' && now < (ms(sub.endAt) ?? 0);
    const trialEnd = ms(u.trialEndAt) ?? 0;
    if (approved || subPaid) active++;
    else if (now < trialEnd) trial++;
    else expired++;
  }

  // Revenue: one entry per assignment (avoid double counting status edits).
  const collected = new Map();
  const pendingAmount = new Map();
  let currency = 'ETB';
  for (const d of paymentsSnap.docs) {
    const p = d.data();
    if (p.kind !== 'assignment') continue;
    currency = p.currency ?? currency;
    if (p.status === 'paid') collected.set(p.uid, p.amount);
    else if (p.status === 'pending') pendingAmount.set(p.uid, p.amount);
  }
  const sumMap = (m) => [...m.values()].reduce((a, b) => a + b, 0);
  return {
    totalUsers: usersSnap.size,
    blocked, trial, active, expired, pendingDevice, newSignups7d,
    revenue: {
      collected: sumMap(collected),
      pending: sumMap(pendingAmount),
      currency,
      activeSubscriptions: collected.size,
    },
  };
}

function summarizeUser(user) {
  const trialEnd = ms(user.trialEndAt) ?? 0;
  return {
    uid: user.uid,
    fullName: user.fullName ?? '',
    phone: user.phone ?? '',
    address: user.address ?? '',
    status: user.status,
    role: user.role,
    createdAt: user.createdAt,
    lastLoginAt: user.lastLoginAt ?? null,
    trialEndAt: trialEnd,
    subscription: user.subscription ?? null,
    accessApproved: user.access?.approved === true && user.access?.revoked !== true,
    accessRevoked: user.access?.revoked === true,
    blocked: user.status === 'blocked',
    device: user.device
      ? { id: user.device.id, model: user.device.model, platform: user.device.platform, registeredAt: user.device.registeredAt }
      : null,
    pendingDevice: user.pendingDevice
      ? { id: user.pendingDevice.id, model: user.pendingDevice.model, platform: user.pendingDevice.platform, requestedAt: user.pendingDevice.requestedAt }
      : null,
  };
}

/**
 * Number of customers a user has registered in the app. The app syncs each
 * record to users/{uid}/data/customers/records; a count aggregation costs a
 * fraction of a read per 1,000 indexed documents, far cheaper than pulling
 * the documents. Soft-deleted records are excluded.
 * Returns null when the count cannot be read (never blocks the user list).
 */
async function customerCount(uid) {
  try {
    const records = collection(db, 'users', uid, 'data', 'customers', 'records');
    const snap = await getCountFromServer(query(records, where('deleted', '==', false)));
    return snap.data().count;
  } catch {
    return null;
  }
}

async function customerCounts(uids) {
  const out = {};
  // Small concurrency window so a long user list does not fan out at once.
  const CONCURRENCY = 8;
  for (let i = 0; i < uids.length; i += CONCURRENCY) {
    const slice = uids.slice(i, i + CONCURRENCY);
    const counts = await Promise.all(slice.map(customerCount));
    slice.forEach((uid, j) => { out[uid] = counts[j]; });
  }
  return out;
}

async function apiListUsers({ search, filter = 'all' } = {}) {
  const snap = await getDocs(
    query(collection(db, 'users'), orderBy('createdAt', 'desc'), limit(USERS_LIMIT)),
  );
  const now = nowMs();
  let users = snap.docs.map((d) => summarizeUser(d.data()));

  const counts = await customerCounts(users.map((u) => u.uid));
  for (const u of users) u.customerCount = counts[u.uid] ?? null;

  const s = (search ?? '').trim().toLowerCase();
  if (s) {
    users = users.filter((u) =>
      u.fullName.toLowerCase().includes(s) ||
      u.phone.includes(s) ||
      u.address.toLowerCase().includes(s) ||
      u.uid === search);
  }

  switch (filter) {
    case 'blocked':
      users = users.filter((u) => u.blocked); break;
    case 'trial':
      users = users.filter((u) => !u.blocked && now < u.trialEndAt && u.subscription === null); break;
    case 'expired':
      users = users.filter((u) =>
        !u.blocked && now >= u.trialEndAt && !u.accessApproved &&
        (u.subscription === null || ms(u.subscription.endAt) <= now || u.subscription.paymentStatus !== 'paid')); break;
    case 'active':
      users = users.filter((u) => !u.blocked && isEntitled(u, now)); break;
    case 'unapproved':
      users = users.filter((u) => !u.blocked && !u.accessApproved && now >= u.trialEndAt); break;
    case 'pending_device':
      users = users.filter((u) => u.pendingDevice !== null); break;
  }
  return { users, cursor: null };
}

function isEntitled(u, now) {
  if (u.accessApproved) return true;
  const sub = u.subscription;
  return sub != null && sub.paymentStatus === 'paid' && now < (ms(sub.endAt) ?? 0);
}

async function apiGetUser({ uid }) {
  const [userSnap, paymentsSnap] = await Promise.all([
    getDoc(doc(db, 'users', uid)),
    getDocs(query(
      collection(db, 'payments'),
      where('uid', '==', uid),
      orderBy('createdAt', 'desc'),
      limit(PAYMENTS_LIMIT),
    )),
  ]);
  if (!userSnap.exists()) throw new Error('User not found');
  const user = userSnap.data();
  const summary = summarizeUser(user);
  summary.customerCount = await customerCount(uid);
  const trialEnd = ms(user.trialEndAt) ?? 0;
  return {
    user: {
      ...summary,
      authEmail: user.authEmail ?? '',
      trialStartAt: ms(user.trialStartAt) ?? trialEnd,
      trialEndAt: trialEnd,
      access: user.access ?? null,
      mustChangePassword: user.mustChangePassword === true,
      blockReason: user.blockReason ?? null,
      blockedAt: user.blockedAt ?? null,
      blockedBy: user.blockedBy ?? null,
    },
    payments: paymentsSnap.docs.map((d) => d.data()),
  };
}

async function apiListAuditLog({ action, limit: lim = AUDIT_PAGE_SIZE } = {}) {
  let q = query(collection(db, 'audit_log'), orderBy('at', 'desc'), limit(lim));
  if (action) q = query(collection(db, 'audit_log'), where('action', '==', action), orderBy('at', 'desc'), limit(lim));
  const snap = await getDocs(q);
  return {
    entries: snap.docs.map((d) => ({ id: d.id, ...d.data() })),
    cursor: null,
  };
}

// ------------------------------------------------------------------ account control

async function requireUserDoc(uid) {
  const snap = await getDoc(doc(db, 'users', uid));
  if (!snap.exists()) throw new Error('User not found');
  return { id: snap.id, ref: snap.ref, ...snap.data() };
}

async function apiBlockUser({ uid, reason = '' }) {
  const user = await requireUserDoc(uid);
  const now = nowMs();
  await updateDoc(user.ref, {
    status: 'blocked', blockedAt: now, blockedBy: actorUid(),
    blockReason: reason, updatedAt: now,
  });
  await audit('user_blocked', uid, user.fullName, { reason });
  return { ok: true };
}

async function apiUnblockUser({ uid }) {
  const user = await requireUserDoc(uid);
  const now = nowMs();
  await updateDoc(user.ref, {
    status: 'active', blockedAt: null, blockedBy: null,
    blockReason: null, updatedAt: now,
  });
  await audit('user_unblocked', uid, user.fullName, {});
  return { ok: true };
}

async function apiUpdateUser({ uid, fullName, address }) {
  const user = await requireUserDoc(uid);
  const patch = {};
  if (fullName !== undefined) patch.fullName = fullName;
  if (address !== undefined) patch.address = address;
  if (Object.keys(patch).length === 0) throw new Error('Nothing to update.');
  patch.updatedAt = nowMs();
  await updateDoc(user.ref, patch);
  await audit('user_updated', uid, user.fullName, { fields: Object.keys(patch).filter((k) => k !== 'updatedAt') });
  return { ok: true };
}

// A browser client cannot change another user's Firebase Auth password.
// Mark the profile so the user must change their existing password at the
// next sign-in; never invent or display a temporary password.
async function apiRequirePasswordChange({ uid }) {
  const user = await requireUserDoc(uid);
  const now = nowMs();
  await updateDoc(user.ref, {
    mustChangePassword: true,
    updatedAt: now,
  });
  await audit('password_change_required', uid, user.fullName, { via: 'direct' });
  return { ok: true };
}

async function apiDeleteUser({ uid }) {
  if (uid === actorUid()) throw new Error('You cannot delete your own account.');
  const user = await requireUserDoc(uid);
  const deviceId = user.device?.id ?? null;
  const batch = writeBatch(db);
  batch.delete(user.ref);
  if (deviceId) {
    batch.update(doc(db, 'devices', deviceId), {
      status: 'released', releasedAt: nowMs(), releasedBy: actorUid(),
    });
  }
  await batch.commit();
  // The Firebase Auth account itself cannot be deleted from a browser;
  // run functions/scripts/admin-user.mjs delete-user <uid> for full cleanup.
  await audit('user_deleted', uid, user.fullName, { deviceId, authCleanup: 'pending-script' });
  return { ok: true };
}

// ------------------------------------------------------------------ device control

async function apiApproveDeviceChange({ uid, deviceId }) {
  const user = await requireUserDoc(uid);
  if (user.pendingDevice?.id !== deviceId) throw new Error('Pending device request not found');
  const now = nowMs();
  const oldDeviceId = user.device?.id ?? null;
  const pending = user.pendingDevice;
  const batch = writeBatch(db);
  batch.update(user.ref, {
    device: { ...pending, registeredAt: now },
    pendingDevice: null,
    updatedAt: now,
  });
  batch.set(doc(db, 'devices', deviceId), {
    id: deviceId,
    uid,
    model: pending?.model ?? '',
    platform: pending?.platform ?? '',
    osVersion: pending?.osVersion ?? '',
    appVersion: pending?.appVersion ?? '',
    registeredAt: now,
    status: 'active',
    releasedAt: null,
    releasedBy: null,
  });
  if (oldDeviceId && oldDeviceId !== deviceId) {
    batch.update(doc(db, 'devices', oldDeviceId), {
      status: 'released', releasedAt: now, releasedBy: actorUid(),
    });
  }
  await batch.commit();
  await audit('device_change_approved', uid, user.fullName, { from: oldDeviceId, to: deviceId });
  return { ok: true };
}

async function apiRejectDeviceChange({ uid, deviceId }) {
  const user = await requireUserDoc(uid);
  if (user.pendingDevice?.id !== deviceId) throw new Error('Pending device request not found');
  await updateDoc(user.ref, { pendingDevice: null, updatedAt: nowMs() });
  await audit('device_change_rejected', uid, user.fullName, { deviceId });
  return { ok: true };
}

async function apiUnbindDevice({ uid }) {
  const user = await requireUserDoc(uid);
  const deviceId = user.device?.id ?? null;
  const batch = writeBatch(db);
  batch.update(user.ref, { device: null, pendingDevice: null, updatedAt: nowMs() });
  if (deviceId) {
    batch.update(doc(db, 'devices', deviceId), {
      status: 'released', releasedAt: nowMs(), releasedBy: actorUid(),
    });
  }
  await batch.commit();
  await audit('device_unbound', uid, user.fullName, { deviceId });
  return { ok: true };
}

// ------------------------------------------------------------------ access & subscription

async function apiApproveAccess({ uid, days = null }) {
  const user = await requireUserDoc(uid);
  const now = nowMs();
  const access = user.access ?? {};
  let approvedUntil = null;
  if (days !== null && days !== undefined) {
    const base = Math.max(now, ms(access.approvedUntil) ?? now);
    approvedUntil = base + days * DAY_MS;
  }
  await updateDoc(user.ref, {
    access: {
      approved: true,
      approvedAt: now,
      approvedBy: actorUid(),
      approvedUntil,
      revoked: false,
      revokedAt: null,
      revokedBy: null,
      revokedReason: null,
    },
    updatedAt: now,
  });
  await audit('access_approved', uid, user.fullName, { days, approvedUntil });
  return { ok: true };
}

async function apiRevokeAccess({ uid, reason = '' }) {
  const user = await requireUserDoc(uid);
  const now = nowMs();
  const access = user.access ?? {};
  await updateDoc(user.ref, {
    access: {
      ...access,
      approved: false,
      revoked: true,
      revokedAt: now,
      revokedBy: actorUid(),
      revokedReason: reason,
    },
    updatedAt: now,
  });
  await audit('access_revoked', uid, user.fullName, { reason });
  return { ok: true };
}

async function apiExtendTrial({ uid, days }) {
  const user = await requireUserDoc(uid);
  const now = nowMs();
  const currentEnd = ms(user.trialEndAt) ?? now;
  const newEnd = Math.max(now, currentEnd) + days * DAY_MS;
  // trialEndAt is a Firestore Timestamp so rules can pin it to request.time.
  await updateDoc(user.ref, { trialEndAt: ts(newEnd), updatedAt: now });
  await audit('trial_extended', uid, user.fullName, { days, newEnd });
  return { ok: true, trialEndAt: newEnd };
}

async function apiAssignPlan({ uid, planId }) {
  const [user, planSnap] = await Promise.all([
    requireUserDoc(uid),
    getDoc(doc(db, 'plans', planId)),
  ]);
  if (!planSnap.exists()) throw new Error('Plan not found');
  const plan = planSnap.data();
  if (!plan.active) throw new Error('This plan is inactive.');
  const now = nowMs();
  const endAt = now + plan.durationDays * DAY_MS;
  const subscription = {
    planId,
    planName: plan.name,
    durationDays: plan.durationDays,
    amount: plan.amount,
    currency: plan.currency ?? 'ETB',
    paymentStatus: 'pending',
    startAt: now,
    endAt,
    assignedAt: now,
    assignedBy: actorUid(),
    paidAt: null,
  };
  const payment = {
    uid,
    userName: user.fullName,
    planId,
    planName: plan.name,
    amount: plan.amount,
    currency: plan.currency ?? 'ETB',
    status: 'pending',
    periodStart: now,
    periodEnd: endAt,
    kind: 'assignment',
    previousStatus: null,
    note: '',
    createdAt: now,
    createdBy: actorUid(),
  };
  const batch = writeBatch(db);
  batch.update(user.ref, { subscription, updatedAt: now });
  batch.set(doc(collection(db, 'payments')), payment);
  await batch.commit();
  await audit('plan_assigned', uid, user.fullName, { planId, planName: plan.name, endAt });
  return { ok: true, subscription };
}

async function apiSetPaymentStatus({ uid, status, note = '' }) {
  if (!['paid', 'unpaid', 'pending'].includes(status)) {
    throw new Error('status must be paid, unpaid or pending.');
  }
  const user = await requireUserDoc(uid);
  if (!user.subscription) throw new Error('This user has no subscription assigned.');
  const now = nowMs();
  const previousStatus = user.subscription.paymentStatus;
  const payment = {
    uid,
    userName: user.fullName,
    planId: user.subscription.planId,
    planName: user.subscription.planName,
    amount: user.subscription.amount,
    currency: user.subscription.currency,
    status,
    periodStart: user.subscription.startAt,
    periodEnd: user.subscription.endAt,
    kind: 'status_change',
    previousStatus,
    note,
    createdAt: now,
    createdBy: actorUid(),
  };
  const batch = writeBatch(db);
  batch.update(user.ref, {
    'subscription.paymentStatus': status,
    'subscription.paidAt': status === 'paid' ? now : null,
    updatedAt: now,
  });
  batch.set(doc(collection(db, 'payments')), payment);
  await batch.commit();
  await audit('payment_status_changed', uid, user.fullName, {
    from: previousStatus, to: status, planId: user.subscription.planId,
  });
  return { ok: true };
}

// ------------------------------------------------------------------ plans

async function apiListPlans() {
  const snap = await getDocs(query(collection(db, 'plans'), orderBy('createdAt', 'asc')));
  return { plans: snap.docs.map((d) => ({ id: d.id, ...d.data() })) };
}

async function apiSavePlan({ planId, name, description = '', durationDays, amount, currency = 'ETB', active = true }) {
  const now = nowMs();
  const data = { name, description, durationDays, amount, currency, active, updatedAt: now };
  let id = planId;
  if (!id) {
    id = doc(collection(db, 'plans')).id;
    await setDoc(doc(db, 'plans', id), { ...data, createdAt: now });
  } else {
    const ref = doc(db, 'plans', id);
    const existing = await getDoc(ref);
    if (!existing.exists()) throw new Error('Plan not found');
    await updateDoc(ref, data);
  }
  await audit('plan_saved', null, name, { planId: id, durationDays, amount, active });
  return { planId: id };
}

async function apiDeletePlan({ planId }) {
  const ref = doc(db, 'plans', planId);
  const snap = await getDoc(ref);
  if (!snap.exists()) throw new Error('Plan not found');
  // Plans referenced by subscriptions are archived, not hard-deleted.
  await updateDoc(ref, { active: false, updatedAt: nowMs(), deleted: true });
  await audit('plan_deleted', null, snap.data().name, { planId });
  return { ok: true };
}

// ------------------------------------------------------------------ payments
// Direct bank/Telebirr payments submitted by customers from the app.
// The doc id is a hash of method+reference so duplicates are impossible;
// approval here is the ONLY path that activates a subscription.

const PAYMENT_METHOD_IDS = ['cbe', 'telebirr', 'abyssinia', 'apollo'];

async function apiListPaymentRequests({ limit: lim = 500 } = {}) {
  const snap = await getDocs(query(
    collection(db, 'payment_requests'),
    orderBy('createdAt', 'desc'),
    limit(lim),
  ));
  return { requests: snap.docs.map((d) => ({ id: d.id, ...d.data() })) };
}

async function apiApprovePaymentRequest({ id, note = '' }) {
  const ref = doc(db, 'payment_requests', id);
  const snap = await getDoc(ref);
  if (!snap.exists()) throw new Error('Payment request not found');
  const request = snap.data();
  if (request.status !== 'pending') throw new Error('This payment was already reviewed.');

  const [user, planSnap] = await Promise.all([
    requireUserDoc(request.uid),
    getDoc(doc(db, 'plans', request.planId)),
  ]);
  if (!planSnap.exists()) throw new Error('Plan not found');
  const plan = planSnap.data();
  if (!plan.active) throw new Error('This plan is inactive.');

  const now = nowMs();
  // Renewals stack: extend from the later of now / current paid period end.
  const currentSub = user.subscription;
  const currentEnd = currentSub?.paymentStatus === 'paid' ? (ms(currentSub.endAt) ?? 0) : 0;
  const endAt = Math.max(now, currentEnd) + plan.durationDays * DAY_MS;
  const subscription = {
    planId: planSnap.id,
    planName: plan.name,
    durationDays: plan.durationDays,
    amount: plan.amount,
    currency: plan.currency ?? 'ETB',
    paymentStatus: 'paid',
    startAt: now,
    endAt,
    assignedAt: now,
    assignedBy: actorUid(),
    paidAt: now,
  };
  const batch = writeBatch(db);
  batch.update(ref, {
    status: 'approved',
    reviewedAt: now,
    reviewedBy: actorUid(),
    reviewNote: note,
    subscriptionEndAt: endAt,
  });
  batch.update(user.ref, { subscription, updatedAt: now });
  await batch.commit();
  await audit('payment_approved', request.uid, user.fullName, {
    planId: planSnap.id, planName: plan.name, endAt,
    method: request.method, reference: request.reference,
    amountPaid: request.amountPaid, note,
  });
  return { ok: true, endAt };
}

async function apiRejectPaymentRequest({ id, reason = '' }) {
  const ref = doc(db, 'payment_requests', id);
  const snap = await getDoc(ref);
  if (!snap.exists()) throw new Error('Payment request not found');
  const request = snap.data();
  if (request.status !== 'pending') throw new Error('This payment was already reviewed.');
  const now = nowMs();
  await updateDoc(ref, {
    status: 'rejected',
    reviewedAt: now,
    reviewedBy: actorUid(),
    reviewNote: reason,
  });
  await audit('payment_rejected', request.uid, request.userName ?? request.uid, {
    method: request.method, reference: request.reference, reason,
  });
  return { ok: true };
}

async function apiGetPaymentConfig() {
  const snap = await getDoc(doc(db, 'config', 'payment_methods'));
  const data = snap.exists() ? snap.data() : null;
  return { methods: data?.methods ?? [] };
}

async function apiSavePaymentConfig({ methods }) {
  if (!Array.isArray(methods)) throw new Error('Invalid methods payload.');
  const cleaned = [];
  for (const m of methods) {
    if (!PAYMENT_METHOD_IDS.includes(m?.id)) throw new Error(`Unknown method id: ${m?.id}`);
    cleaned.push({
      id: m.id,
      name: String(m.name ?? '').slice(0, 80),
      account: String(m.account ?? '').slice(0, 80),
      note: String(m.note ?? '').slice(0, 200),
    });
  }
  await setDoc(doc(db, 'config', 'payment_methods'), {
    methods: cleaned,
    updatedAt: nowMs(),
    updatedBy: actorUid(),
  });
  await audit('user_updated', null, 'payment_methods', { count: cleaned.length });
  return { ok: true };
}

// ------------------------------------------------------------------ auth
let isAdmin = false;
let statesChart = null;

onAuthStateChanged(auth, async (user) => {
  if (!user) {
    isAdmin = false;
    showLogin();
    return;
  }
  try {
    const token = await user.getIdTokenResult();
    isAdmin = token.claims.admin === true;
  } catch {
    isAdmin = false;
  }
  if (!isAdmin) {
    await signOut(auth);
    loginError('This account does not have admin access.');
    return;
  }
  showApp();
});

function showLogin() {
  $('login-view').classList.remove('hidden');
  $('app-view').classList.add('hidden');
}
function showApp() {
  $('login-view').classList.add('hidden');
  $('app-view').classList.remove('hidden');
  loadOverview();
  loadUsers();
  loadPlans();
  loadPayments();
  loadAudit();
}

$('login-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  $('login-error').classList.add('hidden');
  const btn = $('login-btn');
  btn.disabled = true;
  try {
    await signInWithEmailAndPassword(auth, $('login-email').value.trim(), $('login-password').value);
  } catch (error) {
    loginError(
      error?.code === 'auth/invalid-credential'
        ? 'Wrong email or password.'
        : error?.message ?? 'Sign-in failed.',
    );
  } finally {
    btn.disabled = false;
  }
});

function loginError(message) {
  const el = $('login-error');
  el.textContent = message;
  el.classList.remove('hidden');
}

$('logout-btn').addEventListener('click', () => signOut(auth));

// ------------------------------------------------------------------ tabs
document.querySelectorAll('#tabs .tab').forEach((button) => {
  button.addEventListener('click', () => {
    document.querySelectorAll('#tabs .tab').forEach((b) => b.classList.toggle('active', b === button));
    document.querySelectorAll('.tab-panel').forEach((p) => p.classList.add('hidden'));
    $(`tab-${button.dataset.tab}`).classList.remove('hidden');
  });
});

// ------------------------------------------------------------------ overview
async function loadOverview() {
  try {
    const data = await call('getOverview', {});
    $('st-total').textContent = data.totalUsers;
    $('st-active').textContent = data.active;
    $('st-trial').textContent = data.trial;
    $('st-expired').textContent = data.expired;
    $('st-blocked').textContent = data.blocked;
    $('st-new').textContent = data.newSignups7d;
    $('st-pending-dev').textContent = data.pendingDevice;
    $('rev-collected').textContent = fmtMoney(data.revenue.collected, data.revenue.currency);
    $('rev-pending').textContent = fmtMoney(data.revenue.pending, data.revenue.currency);
    $('rev-subs').textContent = data.revenue.activeSubscriptions;
    $('rev-new').textContent = data.newSignups7d;

    const ctx = $('chart-states');
    const chartData = {
      labels: ['Active', 'Trial', 'Expired', 'Blocked'],
      datasets: [{
        data: [data.active, data.trial, data.expired, data.blocked],
        backgroundColor: ['#218b55', '#e6a12c', '#d64a4a', '#766d7c'],
      }],
    };
    if (statesChart) {
      statesChart.data = chartData;
      statesChart.update();
    } else {
      statesChart = new Chart(ctx, {
        type: 'doughnut',
        data: chartData,
        options: { plugins: { legend: { position: 'bottom' } } },
      });
    }
  } catch { /* toast already shown */ }
}

// ------------------------------------------------------------------ users
let usersCache = [];

async function loadUsers() {
  const tbody = $('users-body');
  tbody.innerHTML = '<tr><td colspan="9" class="muted">Loading…</td></tr>';
  try {
    const data = await call('listUsers', {
      search: $('user-search').value.trim() || undefined,
      filter: $('user-filter').value,
    });
    usersCache = data.users;
    renderUsers();
  } catch { /* toast already shown */ }
}

function userStatusChip(user) {
  const now = Date.now();
  if (user.blocked) return chip('Blocked', 'err');
  if (user.pendingDevice) return chip('Device pending', 'warn');
  if (user.accessApproved) return chip('Approved', 'ok');
  const sub = user.subscription;
  const subEnd = ms(sub?.endAt);
  if (sub && sub.paymentStatus === 'paid' && subEnd != null && now < subEnd) {
    return chip(`Plan · ${daysLeft(sub.endAt)}d`, 'ok');
  }
  if (now < user.trialEndAt) return chip(`Trial · ${daysLeft(user.trialEndAt)}d`, 'warn');
  return chip('Expired', 'err');
}

function customerCountText(count) {
  if (count === null || count === undefined) return '<span class="muted" title="Could not read this user\'s records">—</span>';
  return String(count);
}

function renderUsers() {
  const tbody = $('users-body');
  if (usersCache.length === 0) {
    tbody.innerHTML = '';
    $('users-empty').classList.remove('hidden');
    return;
  }
  $('users-empty').classList.add('hidden');
  tbody.innerHTML = usersCache
    .map((user) => {
      const device = user.pendingDevice
        ? chip(`new: ${escapeHtml(user.pendingDevice.model || user.pendingDevice.id.slice(0, 12))}`, 'warn')
        : user.device
          ? escapeHtml(user.device.model || user.device.id.slice(0, 16))
          : '—';
      return `
      <tr data-uid="${user.uid}">
        <td>${escapeHtml(user.fullName)}</td>
        <td>${escapeHtml(user.phone)}</td>
        <td>${userStatusChip(user)}</td>
        <td>${user.subscription ? escapeHtml(user.subscription.planName) : '—'}</td>
        <td>${user.blocked ? chip('locked', 'err') : chip('open', 'ok')}</td>
        <td>${device}</td>
        <td class="num" title="Customers registered in the app">${customerCountText(user.customerCount)}</td>
        <td>${fmtDate(user.createdAt)}</td>
        <td class="actions"><button class="btn small" data-open-user="${user.uid}">Open</button></td>
      </tr>`;
    })
    .join('');
}

$('user-search').addEventListener('input', debounce(loadUsers, 350));
$('user-filter').addEventListener('change', loadUsers);
$('user-refresh').addEventListener('click', () => { loadUsers(); loadOverview(); });

function debounce(fn, wait) {
  let timer;
  return (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => fn(...args), wait);
  };
}

// ------------------------------------------------------------------ user detail
const userDialog = $('user-dialog');
let currentUser = null;
const ALL_ACTIONS = [
  'account_registered', 'signup_blocked_device_in_use', 'device_bound',
  'device_change_requested', 'user_blocked', 'user_unblocked', 'password_reset',
  'user_updated', 'user_deleted', 'device_change_approved', 'device_change_rejected',
  'device_unbound', 'access_approved', 'access_revoked', 'trial_extended',
  'plan_assigned', 'payment_status_changed', 'plan_saved', 'plan_deleted',
  'profile_updated', 'payment_submitted', 'payment_approved',
  'payment_rejected', 'unregistered_account_deleted',
];

document.addEventListener('click', async (event) => {
  const openButton = event.target.closest('[data-open-user]');
  if (openButton) {
    await openUser(openButton.dataset.openUser);
    return;
  }
  const closeButton = event.target.closest('[data-close]');
  if (closeButton) {
    const dialog = closeButton.closest('dialog');
    if (dialog) dialog.close();
  }
});

async function openUser(uid) {
  try {
    const { user, payments } = await call('getUser', { uid });
    const selectedPlanId = $('assign-plan-select')?.value;
    currentUser = user;
    $('user-detail').innerHTML = renderUserDetail(user, payments);
    if (!userDialog.open) userDialog.showModal();
    await populatePlanDropdown(selectedPlanId);
  } catch { /* toast already shown */ }
}

async function populatePlanDropdown(selectedPlanId = '') {
  const select = $('assign-plan-select');
  if (!select) return;

  const { plans } = await call('listPlans');
  if (!select.isConnected) return;

  const activePlans = plans.filter((plan) => plan.active);
  select.innerHTML = activePlans
    .map((plan) => `<option value="${plan.id}">${escapeHtml(plan.name)} · ${plan.durationDays}d · ${fmtMoney(plan.amount, plan.currency)}</option>`)
    .join('');
  if (activePlans.length === 0) {
    select.innerHTML = '<option value="">No active plans</option>';
  } else if (activePlans.some((plan) => plan.id === selectedPlanId)) {
    select.value = selectedPlanId;
  }
}

function renderUserDetail(user, payments) {
  const now = Date.now();
  const sub = user.subscription;
  const subEnd = ms(sub?.endAt);
  const subHtml = sub
    ? `<dl class="kv">
        <dt>Plan</dt><dd>${escapeHtml(sub.planName)} (${fmtMoney(sub.amount, sub.currency)})</dd>
        <dt>Payment</dt><dd>${chip(sub.paymentStatus, sub.paymentStatus === 'paid' ? 'ok' : sub.paymentStatus === 'pending' ? 'warn' : 'err')}</dd>
        <dt>Period</dt><dd>${fmtDate(sub.startAt)} → ${fmtDate(sub.endAt)} (${daysLeft(sub.endAt)}d left)</dd>
       </dl>`
    : '<p class="muted">No plan assigned.</p>';

  const trialLeft = Math.max(0, Math.ceil(((ms(user.trialEndAt) ?? 0) - now) / DAY_MS));
  const deviceHtml = user.device
    ? `<dl class="kv">
        <dt>Device</dt><dd>${escapeHtml(user.device.model)} (${escapeHtml(user.device.platform)})</dd>
        <dt>Device ID</dt><dd><code>${escapeHtml(user.device.id)}</code></dd>
        <dt>Bound</dt><dd>${fmtDate(user.device.registeredAt)}</dd>
       </dl>`
    : '<p class="muted">No device bound.</p>';
  const pendingHtml = user.pendingDevice
    ? `<div class="section">
        <h3>Pending device change</h3>
        <dl class="kv">
          <dt>Requested</dt><dd>${escapeHtml(user.pendingDevice.model)} (${escapeHtml(user.pendingDevice.platform)}) · ${fmtDateTime(user.pendingDevice.requestedAt)}</dd>
          <dt>Device ID</dt><dd><code>${escapeHtml(user.pendingDevice.id)}</code></dd>
        </dl>
        <div class="action-grid">
          <button class="btn primary small" data-act="approve-device">Approve</button>
          <button class="btn small" data-act="reject-device">Reject</button>
        </div>
       </div>`
    : '';

  const paymentsHtml = payments.length === 0
    ? '<p class="muted">No payment history.</p>'
    : `<table><thead><tr><th>When</th><th>Plan</th><th>Amount</th><th>Status</th><th>Kind</th></tr></thead><tbody>${
        payments.map((p) => `<tr><td>${fmtDateTime(p.createdAt)}</td><td>${escapeHtml(p.planName)}</td><td>${fmtMoney(p.amount, p.currency)}</td><td>${chip(p.status, p.status === 'paid' ? 'ok' : p.status === 'pending' ? 'warn' : 'err')}</td><td>${p.kind}</td></tr>`).join('')
      }</tbody></table>`;

  return `
    <div class="dialog-backbar">
      <button type="button" class="btn small" data-close>&larr; Back to users</button>
    </div>
    <h3>${escapeHtml(user.fullName)} <span class="muted">${escapeHtml(user.phone)}</span></h3>
    <dl class="kv">
      <dt>Address</dt><dd>${escapeHtml(user.address)}</dd>
      <dt>Status</dt><dd>${user.blocked ? chip('Blocked', 'err') : chip('Active', 'ok')}${user.mustChangePassword ? ' ' + chip('Must change password', 'warn') : ''}</dd>
      <dt>Role</dt><dd>${user.role}</dd>
      <dt>Registered</dt><dd>${fmtDateTime(user.createdAt)}</dd>
      <dt>Last login</dt><dd>${fmtDateTime(user.lastLoginAt)}</dd>
      <dt>Customers</dt><dd>${customerCountText(user.customerCount)}</dd>
      <dt>Trial</dt><dd>${fmtDate(user.trialStartAt)} → ${fmtDate(user.trialEndAt)} (${trialLeft}d left)</dd>
      <dt>Approval</dt><dd>${user.accessApproved ? chip('Approved', 'ok') : user.accessRevoked ? chip('Revoked', 'err') : chip('None', 'plain')}</dd>
      ${user.blockReason ? `<dt>Block reason</dt><dd>${escapeHtml(user.blockReason)}</dd>` : ''}
    </dl>

    <div class="section">
      <h3>Subscription</h3>
      ${subHtml}
    </div>

    <div class="section">
      <h3>Device</h3>
      ${deviceHtml}
      ${pendingHtml}
    </div>

    <div class="section">
      <h3>Account control</h3>
      <div class="action-grid">
        ${user.blocked
          ? `<button class="btn primary small" data-act="unblock">Unblock</button>`
          : `<button class="btn danger small" data-act="block">Block</button>`}
        <button class="btn small" data-act="require-password-change">Require password change</button>
        <button class="btn small" data-act="edit">Edit details</button>
        <button class="btn danger small" data-act="delete">Delete user</button>
      </div>
    </div>

    <div class="section">
      <h3>Access & subscription</h3>
      <div class="action-grid">
        <button class="btn small" data-act="approve-access">Approve access</button>
        <button class="btn small" data-act="approve-access-30">Approve 30 days</button>
        <button class="btn small" data-act="revoke-access">Revoke access</button>
        <button class="btn small" data-act="extend-trial">Extend trial +14d</button>
      </div>
      <div class="action-grid" style="margin-top:8px">
        <select id="assign-plan-select" style="flex:1"></select>
        <button class="btn primary small" data-act="assign-plan">Assign plan</button>
      </div>
      <div class="action-grid" style="margin-top:8px">
        <button class="btn small" data-act="pay-paid">Mark paid</button>
        <button class="btn small" data-act="pay-pending">Mark pending</button>
        <button class="btn small" data-act="pay-unpaid">Mark unpaid</button>
      </div>
    </div>

    <div class="section">
      <h3>Payment history</h3>
      ${paymentsHtml}
    </div>
  `;
}

$('user-detail').addEventListener('click', onUserAction);
$('user-detail').addEventListener('change', onUserAction);

async function onUserAction(event) {
  const act = event.target.closest('[data-act]')?.dataset.act;
  if (!act || !currentUser) return;
  const uid = currentUser.uid;
  try {
    switch (act) {
      case 'block':
        if (!confirmDialog('Block this account? They will be signed out and locked out on their next access check.')) return;
        await call('blockUser', { uid, reason: 'Blocked from dashboard' });
        toast('User blocked');
        break;
      case 'unblock':
        await call('unblockUser', { uid });
        toast('User unblocked');
        break;
      case 'require-password-change': {
        if (!confirmDialog(
          'Require this user to change their current password at next login? ' +
          'Their existing password will not be reset.',
        )) return;
        await call('requirePasswordChange', { uid });
        toast('Password change required at next login. The current password was not reset.');
        break;
      }
      case 'edit': {
        const fullName = window.prompt('Full name:', currentUser.fullName);
        if (fullName === null) return;
        const address = window.prompt('Address:', currentUser.address);
        if (address === null) return;
        await call('updateUser', { uid, fullName, address });
        toast('User updated');
        break;
      }
      case 'delete':
        if (!confirmDialog('Delete this user profile? The sign-in account must also be removed with the admin script.')) return;
        await call('deleteUser', { uid });
        toast('User profile deleted (auth cleanup via script pending)');
        userDialog.close();
        break;
      case 'approve-device':
        await call('approveDeviceChange', { uid, deviceId: currentUser.pendingDevice.id });
        toast('Device approved');
        break;
      case 'reject-device':
        await call('rejectDeviceChange', { uid, deviceId: currentUser.pendingDevice.id });
        toast('Device change rejected');
        break;
      case 'approve-access': {
        const daysInput = window.prompt('Approve for how many days? Leave empty for unlimited until revoked:', '');
        const days = daysInput?.trim() ? Number.parseInt(daysInput, 10) : null;
        await call('approveAccess', { uid, days });
        toast('Access approved');
        break;
      }
      case 'approve-access-30':
        await call('approveAccess', { uid, days: 30 });
        toast('Access approved for 30 days');
        break;
      case 'revoke-access':
        if (!confirmDialog('Revoke access? The user loses approved access on their next access check.')) return;
        await call('revokeAccess', { uid, reason: 'Revoked from dashboard' });
        toast('Access revoked');
        break;
      case 'extend-trial':
        await call('extendTrial', { uid, days: 14 });
        toast('Trial extended by 14 days');
        break;
      case 'assign-plan': {
        const planId = $('assign-plan-select')?.value;
        if (!planId) return toast('Create a plan first.', true);
        await call('assignPlan', { uid, planId });
        toast('Plan assigned (payment pending)');
        break;
      }
      case 'pay-paid':
        await call('setPaymentStatus', { uid, status: 'paid' });
        toast('Marked as paid');
        break;
      case 'pay-pending':
        await call('setPaymentStatus', { uid, status: 'pending' });
        toast('Marked as pending');
        break;
      case 'pay-unpaid':
        await call('setPaymentStatus', { uid, status: 'unpaid' });
        toast('Marked as unpaid');
        break;
      default:
        return;
    }
    await openUser(uid); // refresh the dialog
    loadUsers();
    loadOverview();
  } catch { /* toast already shown */ }
}

// ------------------------------------------------------------------ plans
async function loadPlans() {
  const tbody = $('plans-body');
  tbody.innerHTML = '<tr><td colspan="5" class="muted">Loading…</td></tr>';
  try {
    const { plans } = await call('listPlans', {});
    tbody.innerHTML = plans.length === 0
      ? '<tr><td colspan="5" class="muted">No plans yet. Create one.</td></tr>'
      : plans
          .map((p) => `
            <tr>
              <td>${escapeHtml(p.name)}<br /><span class="muted">${escapeHtml(p.description ?? '')}</span></td>
              <td>${p.durationDays} days</td>
              <td>${fmtMoney(p.amount, p.currency)}</td>
              <td>${p.active ? chip('Active', 'ok') : chip('Inactive', 'plain')}</td>
              <td class="actions">
                <button class="btn small" data-edit-plan="${p.id}" data-plan='${escapeHtml(JSON.stringify(p))}'>Edit</button>
                <button class="btn danger small" data-delete-plan="${p.id}" data-plan-name="${escapeHtml(p.name)}">Delete</button>
              </td>
            </tr>`)
          .join('');
  } catch { /* toast already shown */ }
}

$('plan-new').addEventListener('click', () => {
  $('plan-dialog-title').textContent = 'New plan';
  $('plan-form').reset();
  $('plan-id').value = '';
  $('plan-currency').value = 'ETB';
  $('plan-active').checked = true;
  $('plan-error').classList.add('hidden');
  $('plan-dialog').showModal();
});

$('plans-table').addEventListener('click', (event) => {
  const editButton = event.target.closest('[data-edit-plan]');
  if (editButton) {
    const plan = JSON.parse(editButton.dataset.plan);
    $('plan-dialog-title').textContent = 'Edit plan';
    $('plan-id').value = plan.id;
    $('plan-name').value = plan.name;
    $('plan-desc').value = plan.description ?? '';
    $('plan-duration').value = plan.durationDays;
    $('plan-amount').value = plan.amount;
    $('plan-currency').value = plan.currency ?? 'ETB';
    $('plan-active').checked = plan.active;
    $('plan-error').classList.add('hidden');
    $('plan-dialog').showModal();
    return;
  }
  const deleteButton = event.target.closest('[data-delete-plan]');
  if (deleteButton && confirmDialog(`Delete plan "${deleteButton.dataset.planName}"?`)) {
    call('deletePlan', { planId: deleteButton.dataset.deletePlan })
      .then(() => { toast('Plan deleted'); loadPlans(); })
      .catch(() => {});
  }
});

$('plan-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  $('plan-error').classList.add('hidden');
  try {
    await call('savePlan', {
      planId: $('plan-id').value || undefined,
      name: $('plan-name').value,
      description: $('plan-desc').value,
      durationDays: Number.parseInt($('plan-duration').value, 10),
      amount: Number.parseFloat($('plan-amount').value),
      currency: $('plan-currency').value.trim() || 'ETB',
      active: $('plan-active').checked,
    });
    toast('Plan saved');
    $('plan-dialog').close();
    loadPlans();
  } catch (error) {
    $('plan-error').textContent = error.message;
    $('plan-error').classList.remove('hidden');
  }
});

// ------------------------------------------------------------------ audit log
async function loadAudit() {
  const tbody = $('audit-body');
  tbody.innerHTML = '<tr><td colspan="5" class="muted">Loading…</td></tr>';
  try {
    const data = await call('listAuditLog', {
      action: $('audit-action').value || undefined,
      limit: 50,
    });
    tbody.innerHTML = data.entries.length === 0
      ? '<tr><td colspan="5" class="muted">No entries.</td></tr>'
      : data.entries
          .map((e) => `
            <tr>
              <td>${fmtDateTime(e.at)}</td>
              <td>${escapeHtml(e.actorEmail ?? e.actorUid ?? 'system')}</td>
              <td>${chip(prettyAction(e.action), 'plain')}</td>
              <td>${escapeHtml(e.target)}</td>
              <td class="muted" style="white-space:normal">${escapeHtml(JSON.stringify(e.details ?? {}))}</td>
            </tr>`)
          .join('');
    $('audit-more').classList.add('hidden');
  } catch { /* toast already shown */ }
}

function prettyAction(action) {
  return String(action ?? '').replaceAll('_', ' ');
}

$('audit-refresh').addEventListener('click', () => loadAudit());

// Populate the action filter.
(function populateAuditActions() {
  const select = $('audit-action');
  for (const action of ALL_ACTIONS) {
    const option = document.createElement('option');
    option.value = action;
    option.textContent = prettyAction(action);
    select.appendChild(option);
  }
  select.addEventListener('change', () => loadAudit());
})();

// ------------------------------------------------------------------ payments UI
let paymentsCache = [];
let currentPayment = null;
const paymentDialog = $('payment-dialog');

async function loadPayments() {
  const tbody = $('payments-body');
  tbody.innerHTML = '<tr><td colspan="8" class="muted">Loading…</td></tr>';
  try {
    const { requests } = await call('listPaymentRequests', {}, { silent: true });
    paymentsCache = requests;
    renderPaymentStats(requests);
    renderPayments();
  } catch {
    tbody.innerHTML = '<tr><td colspan="8" class="muted">Could not load payments.</td></tr>';
  }
}

function renderPaymentStats(requests) {
  const now = Date.now();
  let collected = 0, pendingSum = 0;
  for (const p of requests) {
    if (p.status === 'approved') collected += p.amountPaid ?? p.amount ?? 0;
    else if (p.status === 'pending') pendingSum += p.amountPaid ?? p.amount ?? 0;
  }
  $('pay-collected').textContent = `${collected} ETB`;
  $('pay-pending-sum').textContent = `${pendingSum} ETB`;
  $('pay-count').textContent = String(requests.length);
}

function renderPayments() {
  const filter = $('pay-filter').value;
  const rows = paymentsCache.filter((p) => filter === 'all' || p.status === filter);
  const tbody = $('payments-body');
  if (rows.length === 0) {
    tbody.innerHTML = '<tr><td colspan="8" class="muted">No payments in this view.</td></tr>';
    return;
  }
  const methodName = (id) => ({
    cbe: 'CBE', telebirr: 'Telebirr', abyssinia: 'BoA', apollo: 'Apollo',
  }[id] ?? id ?? '—');
  tbody.innerHTML = rows
    .map((p) => `
      <tr data-pay-id="${p.id}">
        <td>${fmtDateTime(p.createdAt)}</td>
        <td>${escapeHtml(p.userName ?? '')}<br /><span class="muted">${escapeHtml(p.phone ?? '')}</span></td>
        <td>${escapeHtml(p.planName)}</td>
        <td>${fmtMoney(p.amount, p.currency)}${p.amountPaid != null && p.amountPaid !== p.amount ? `<br /><span class="muted">paid ${p.amountPaid}</span>` : ''}</td>
        <td>${methodName(p.method)}</td>
        <td><code>${escapeHtml(p.reference)}</code></td>
        <td>${chip(p.status, p.status === 'approved' ? 'ok' : p.status === 'pending' ? 'warn' : 'err')}</td>
        <td class="actions"><button class="btn small" data-open-payment="${p.id}">Review</button></td>
      </tr>`)
    .join('');
}

$('pay-filter').addEventListener('change', renderPayments);
$('pay-refresh').addEventListener('click', loadPayments);

$('payments-body').addEventListener('click', (event) => {
  const btn = event.target.closest('[data-open-payment]');
  if (btn) openPayment(btn.dataset.openPayment);
});

function openPayment(id) {
  currentPayment = paymentsCache.find((p) => p.id === id) ?? null;
  if (!currentPayment) return;
  const p = currentPayment;
  const receiptHtml = p.receipt
    ? `<h3>Receipt</h3><img src="data:image/jpeg;base64,${escapeHtml(p.receipt)}" alt="receipt" style="max-width:100%;border:1px solid #ddd;border-radius:8px" />`
    : '<p class="muted">No receipt attached.</p>';
  const reviewHtml = p.status === 'pending'
    ? `<div class="section">
        <h3>Review</h3>
        <label>Note / rejection reason
          <input id="pay-review-note" maxlength="300" placeholder="Optional — shown to the customer on rejection" />
        </label>
        <div class="action-grid">
          <button class="btn primary small" data-pay-act="approve">Approve &amp; activate</button>
          <button class="btn danger small" data-pay-act="reject">Reject</button>
        </div>
       </div>`
    : `<p class="muted">Reviewed ${fmtDateTime(p.reviewedAt)} by ${escapeHtml(p.reviewedBy ?? '?')}${p.reviewNote ? ` — ${escapeHtml(p.reviewNote)}` : ''}</p>
       ${p.subscriptionEndAt ? `<p>Subscription active until <strong>${fmtDate(p.subscriptionEndAt)}</strong>.</p>` : ''}`;
  $('payment-detail').innerHTML = `
    <h3>Payment from ${escapeHtml(p.userName ?? '')} <span class="muted">${escapeHtml(p.phone ?? '')}</span></h3>
    <dl class="kv">
      <dt>Plan</dt><dd>${escapeHtml(p.planName)} — ${fmtMoney(p.amount, p.currency)}</dd>
      <dt>Method</dt><dd>${escapeHtml(p.method)}</dd>
      <dt>Reference</dt><dd><code>${escapeHtml(p.reference)}</code></dd>
      <dt>Amount paid</dt><dd>${fmtMoney(p.amountPaid, p.currency)}</dd>
      <dt>Paid at</dt><dd>${fmtDateTime(p.paidAt)}</dd>
      <dt>Submitted</dt><dd>${fmtDateTime(p.createdAt)}</dd>
      ${p.note ? `<dt>Note</dt><dd>${escapeHtml(p.note)}</dd>` : ''}
      <dt>Status</dt><dd>${chip(p.status, p.status === 'approved' ? 'ok' : p.status === 'pending' ? 'warn' : 'err')}</dd>
    </dl>
    ${receiptHtml}
    ${reviewHtml}
  `;
  paymentDialog.showModal();
}

$('payment-detail').addEventListener('click', async (event) => {
  const btn = event.target.closest('[data-pay-act]');
  if (!btn || !currentPayment) return;
  const act = btn.dataset.payAct;
  const note = $('pay-review-note')?.value ?? '';
  try {
    if (act === 'approve') {
      if (!confirmDialog(`Approve ${fmtMoney(currentPayment.amountPaid, currentPayment.currency)} and activate ${currentPayment.planName}?`)) return;
      await call('approvePaymentRequest', { id: currentPayment.id, note });
      toast('Payment approved — subscription activated');
    } else {
      const typed = note.trim();
      const prompted = typed ? typed : window.prompt('Rejection reason (shown to the customer):', '');
      if (prompted === null) return;
      const reason = prompted.trim();
      await call('rejectPaymentRequest', { id: currentPayment.id, reason });
      toast('Payment rejected');
    }
    paymentDialog.close();
    await loadPayments();
    loadOverview();
    loadUsers();
  } catch { /* toast already shown */ }
});

// CSV export of the currently filtered view.
$('pay-export').addEventListener('click', () => {
  const filter = $('pay-filter').value;
  const rows = paymentsCache.filter((p) => filter === 'all' || p.status === filter);
  const esc = (v) => `"${String(v ?? '').replaceAll('"', '""')}"`;
  const csv = [
    ['submitted', 'user', 'phone', 'plan', 'amount', 'amount_paid', 'method', 'reference', 'paid_at', 'status', 'reviewed_at', 'review_note', 'subscription_end']
      .join(','),
    ...rows.map((p) => [
      new Date(ms(p.createdAt) ?? 0).toISOString(),
      p.userName, p.phone, p.planName, p.amount, p.amountPaid,
      p.method, p.reference,
      new Date(ms(p.paidAt) ?? 0).toISOString(),
      p.status, p.reviewedAt ? new Date(p.reviewedAt).toISOString() : '',
      p.reviewNote, p.subscriptionEndAt ? new Date(p.subscriptionEndAt).toISOString() : '',
    ].map(esc).join(',')),
  ].join('\n');
  const blob = new Blob([csv], { type: 'text/csv' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = `payments-${new Date().toISOString().slice(0, 10)}.csv`;
  a.click();
  URL.revokeObjectURL(a.href);
});

// ------------------------------------------------------- payment methods
const methodsDialog = $('methods-dialog');

$('pay-methods').addEventListener('click', async () => {
  try {
    const { methods } = await call('getPaymentConfig', {}, { silent: true });
    const byId = Object.fromEntries((methods ?? []).map((m) => [m.id, m]));
    $('methods-fields').innerHTML = PAYMENT_METHOD_IDS
      .map((id) => {
        const m = byId[id] ?? { name: id, account: '', note: '' };
        return `
        <fieldset style="border:1px solid #ddd;border-radius:8px;margin-bottom:12px;padding:10px">
          <legend><strong>${escapeHtml(m.name || id)}</strong> <code>${id}</code></legend>
          <label>Display name<input data-m="${id}" data-f="name" value="${escapeHtml(m.name)}" maxlength="80" /></label>
          <label>Account / number<input data-m="${id}" data-f="account" value="${escapeHtml(m.account)}" maxlength="80" /></label>
          <label>Note<input data-m="${id}" data-f="note" value="${escapeHtml(m.note)}" maxlength="200" /></label>
        </fieldset>`;
      })
      .join('');
    $('methods-error').classList.add('hidden');
    methodsDialog.showModal();
  } catch { /* toast already shown */ }
});

$('methods-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  $('methods-error').classList.add('hidden');
  const methods = PAYMENT_METHOD_IDS.map((id) => ({
    id,
    name: document.querySelector(`[data-m="${id}"][data-f="name"]`)?.value ?? '',
    account: document.querySelector(`[data-m="${id}"][data-f="account"]`)?.value ?? '',
    note: document.querySelector(`[data-m="${id}"][data-f="note"]`)?.value ?? '',
  }));
  try {
    await call('savePaymentConfig', { methods });
    toast('Payment methods saved');
    methodsDialog.close();
  } catch (error) {
    $('methods-error').textContent = error.message;
    $('methods-error').classList.remove('hidden');
  }
});
