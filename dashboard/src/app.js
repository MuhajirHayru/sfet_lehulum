/**
 * sfet_lehulum admin dashboard.
 *
 * Firebase Auth (email+password) + the `admin` custom claim gate every
 * screen; all privileged work goes through the Cloud Functions admin API —
 * the dashboard never talks to Firestore directly, so the security rules
 * can stay strict.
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
  getFunctions,
  httpsCallable,
  connectFunctionsEmulator,
} from 'https://www.gstatic.com/firebasejs/13.5.1/firebase-functions.js';
import { Chart } from 'https://cdn.jsdelivr.net/npm/chart.js@4.6.3/+esm';

const app = initializeApp(window.FIREBASE_CONFIG);
const auth = getAuth(app);
const functions = getFunctions(app, 'africa-south1');
// Talk to the local emulator suite only when the page itself is served
// locally (Hosting emulator / localhost); production never matches.
const isLocalHost = ['127.0.0.1', 'localhost', '[::1]'].includes(window.location.hostname);
if (window.USE_EMULATORS || (isLocalHost && window.location.port === '5000')) {
  connectAuthEmulator(auth, 'http://127.0.0.1:9099', { disableWarnings: true });
  connectFunctionsEmulator(functions, '127.0.0.1', 5001);
}

const $ = (id) => document.getElementById(id);
const fn = (name) => httpsCallable(functions, name);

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

function fmtDate(ms) {
  if (!ms) return '—';
  const d = new Date(ms);
  return d.toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' });
}
function fmtDateTime(ms) {
  if (!ms) return '—';
  const d = new Date(ms);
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
function daysLeft(endMs) {
  return Math.max(0, Math.ceil((endMs - Date.now()) / 86400000));
}

/** Wraps a callable with error decoding + busy handling. */
async function call(name, input, { silent = false } = {}) {
  try {
    const result = await fn(name)(input ?? {});
    return result.data;
  } catch (error) {
    const detail = error?.details?.code ?? error?.code ?? 'unknown';
    const message = error?.message ?? 'Request failed';
    console.error('[call]', name, error);
    window.__lastCallError = { name, code: error?.code, msg: message, details: error?.details, stack: String(error?.stack ?? '').slice(0, 300) };
    if (!silent) toast(`${message}`, true);
    const wrapped = new Error(message);
    wrapped.detailCode = String(detail);
    throw wrapped;
  }
}

function confirmDialog(text) {
  return window.confirm(text);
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
  tbody.innerHTML = '<tr><td colspan="8" class="muted">Loading…</td></tr>';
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
  if (sub && sub.paymentStatus === 'paid' && now < sub.endAt) {
    return chip(`Plan · ${daysLeft(sub.endAt)}d`, 'ok');
  }
  if (now < user.trialEndAt) return chip(`Trial · ${daysLeft(user.trialEndAt)}d`, 'warn');
  return chip('Expired', 'err');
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
        <td>${fmtDate(user.createdAt)}</td>
        <td class="actions"><button class="btn small" data-open-user="${user.uid}">Open</button></td>
      </tr>`;
    })
    .join('');
}

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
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
  'profile_updated', 'unregistered_account_deleted',
];

document.addEventListener('click', async (event) => {
  const openButton = event.target.closest('[data-open-user]');
  if (openButton) {
    await openUser(openButton.dataset.openUser);
    return;
  }
  const closeButton = event.target.closest('[data-close]');
  if (closeButton) closeButton.closest('dialog')?.close();
});

async function openUser(uid) {
  try {
    const { user, payments } = await call('getUser', { uid });
    currentUser = user;
    $('user-detail').innerHTML = renderUserDetail(user, payments);
    userDialog.showModal();
  } catch { /* toast already shown */ }
}

function renderUserDetail(user, payments) {
  const now = Date.now();
  const sub = user.subscription;
  const subHtml = sub
    ? `<dl class="kv">
        <dt>Plan</dt><dd>${escapeHtml(sub.planName)} (${fmtMoney(sub.amount, sub.currency)})</dd>
        <dt>Payment</dt><dd>${chip(sub.paymentStatus, sub.paymentStatus === 'paid' ? 'ok' : sub.paymentStatus === 'pending' ? 'warn' : 'err')}</dd>
        <dt>Period</dt><dd>${fmtDate(sub.startAt)} → ${fmtDate(sub.endAt)} (${daysLeft(sub.endAt)}d left)</dd>
       </dl>`
    : '<p class="muted">No plan assigned.</p>';

  const trialLeft = Math.max(0, Math.ceil((user.trialEndAt - now) / 86400000));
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
    <h3>${escapeHtml(user.fullName)} <span class="muted">${escapeHtml(user.phone)}</span></h3>
    <dl class="kv">
      <dt>Address</dt><dd>${escapeHtml(user.address)}</dd>
      <dt>Status</dt><dd>${user.blocked ? chip('Blocked', 'err') : chip('Active', 'ok')}</dd>
      <dt>Role</dt><dd>${user.role}</dd>
      <dt>Registered</dt><dd>${fmtDateTime(user.createdAt)}</dd>
      <dt>Last login</dt><dd>${fmtDateTime(user.lastLoginAt)}</dd>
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
        <button class="btn small" data-act="reset-password">Reset password</button>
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
        if (!confirmDialog('Block this account? They will be signed out and locked out immediately.')) return;
        await call('blockUser', { uid, reason: 'Blocked from dashboard' });
        toast('User blocked');
        break;
      case 'unblock':
        await call('unblockUser', { uid });
        toast('User unblocked');
        break;
      case 'reset-password': {
        const newPassword = window.prompt('New password (min 8 characters):');
        if (!newPassword) return;
        if (newPassword.length < 8) return toast('Password must be at least 8 characters.', true);
        await call('resetUserPassword', { uid, newPassword });
        toast('Password updated');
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
        if (!confirmDialog('Delete this user permanently? Their device binding is released and the auth account is removed.')) return;
        await call('deleteUser', { uid });
        toast('User deleted');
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
        if (!confirmDialog('Revoke access? The user loses approved access immediately.')) return;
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

// Populate the plan dropdown whenever the dialog opens.
const observer = new MutationObserver(() => {
  if (!userDialog.open) return;
  const select = $('assign-plan-select');
  if (!select || select.options.length > 0) return;
  call('listPlans', {}, { silent: true })
    .then(({ plans }) => {
      select.innerHTML = plans
        .filter((p) => p.active)
        .map((p) => `<option value="${p.id}">${escapeHtml(p.name)} · ${p.durationDays}d · ${fmtMoney(p.amount, p.currency)}</option>`)
        .join('');
      if (!select.options.length) select.innerHTML = '<option value="">No active plans</option>';
    })
    .catch(() => {});
});
observer.observe(userDialog, { attributes: true, attributeFilter: ['open'] });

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
let auditCursor = null;

async function loadAudit(reset = true) {
  const tbody = $('audit-body');
  if (reset) {
    auditCursor = null;
    tbody.innerHTML = '<tr><td colspan="5" class="muted">Loading…</td></tr>';
  }
  try {
    const data = await call('listAuditLog', {
      startAfter: auditCursor ?? undefined,
      action: $('audit-action').value || undefined,
      limit: 50,
    });
    if (reset) tbody.innerHTML = '';
    if (data.entries.length === 0 && reset) {
      tbody.innerHTML = '<tr><td colspan="5" class="muted">No entries.</td></tr>';
    }
    tbody.insertAdjacentHTML(
      'beforeend',
      data.entries
        .map((e) => `
          <tr>
            <td>${fmtDateTime(e.at)}</td>
            <td>${escapeHtml(e.actorEmail ?? e.actorUid ?? 'system')}</td>
            <td>${chip(prettyAction(e.action), 'plain')}</td>
            <td>${escapeHtml(e.target)}</td>
            <td class="muted" style="white-space:normal">${escapeHtml(JSON.stringify(e.details ?? {}))}</td>
          </tr>`)
        .join(''),
    );
    auditCursor = data.cursor;
    $('audit-more').classList.toggle('hidden', !data.cursor);
  } catch { /* toast already shown */ }
}

function prettyAction(action) {
  return String(action ?? '').replaceAll('_', ' ');
}

$('audit-refresh').addEventListener('click', () => loadAudit(true));
$('audit-more').addEventListener('click', () => loadAudit(false));

// Populate the action filter.
(function populateAuditActions() {
  const select = $('audit-action');
  for (const action of ALL_ACTIONS) {
    const option = document.createElement('option');
    option.value = action;
    option.textContent = prettyAction(action);
    select.appendChild(option);
  }
  select.addEventListener('change', () => loadAudit(true));
})();
