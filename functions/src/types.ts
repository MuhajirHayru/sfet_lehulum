/** Wire and storage types shared by the functions. All timestamps are epoch milliseconds (server time). */

export type Role = "user" | "admin";
export type UserStatus = "active" | "blocked";
export type PaymentStatus = "paid" | "unpaid" | "pending";

export interface DeviceInfo {
  id: string;
  model: string;
  platform: string;
  osVersion: string;
  appVersion: string;
}

export interface RegisteredDevice extends DeviceInfo {
  registeredAt: number;
}

export interface PendingDevice extends DeviceInfo {
  requestedAt: number;
}

export interface AccessRecord {
  approved: boolean;
  approvedAt: number | null;
  approvedBy: string | null;
  /** End of an open-ended approval; null = no time limit. */
  approvedUntil: number | null;
  revoked: boolean;
  revokedAt: number | null;
  revokedBy: string | null;
  revokedReason: string | null;
}

export interface Subscription {
  planId: string;
  planName: string;
  durationDays: number;
  amount: number;
  currency: string;
  paymentStatus: PaymentStatus;
  startAt: number;
  endAt: number;
  assignedAt: number;
  assignedBy: string;
  paidAt: number | null;
}

export interface UserRecord {
  uid: string;
  role: Role;
  status: UserStatus;
  fullName: string;
  /** Normalized digits only, e.g. 251912345678. */
  phone: string;
  address: string;
  authEmail: string;
  createdAt: number;
  updatedAt: number;
  lastLoginAt: number | null;
  trialStartAt: number;
  trialEndAt: number;
  access: AccessRecord;
  subscription: Subscription | null;
  device: RegisteredDevice | null;
  pendingDevice: PendingDevice | null;
  blockedAt: number | null;
  blockedBy: string | null;
  blockReason: string | null;
}

export interface Plan {
  name: string;
  description: string;
  durationDays: number;
  amount: number;
  currency: string;
  active: boolean;
  createdAt: number;
  updatedAt: number;
}

export interface DeviceRecord extends DeviceInfo {
  uid: string;
  registeredAt: number;
  status: "active" | "released";
  releasedAt: number | null;
  releasedBy: string | null;
}

export interface PaymentRecord {
  uid: string;
  userName: string;
  planId: string;
  planName: string;
  amount: number;
  currency: string;
  status: PaymentStatus;
  periodStart: number;
  periodEnd: number;
  /** "assignment" = plan given, "status_change" = payment status edited. */
  kind: "assignment" | "status_change";
  previousStatus: PaymentStatus | null;
  note: string;
  createdAt: number;
  createdBy: string;
}

export type AuditAction =
  | "account_registered"
  | "signup_blocked_device_in_use"
  | "device_bound"
  | "device_change_requested"
  | "user_blocked"
  | "user_unblocked"
  | "password_reset"
  | "user_updated"
  | "user_deleted"
  | "device_change_approved"
  | "device_change_rejected"
  | "device_unbound"
  | "access_approved"
  | "access_revoked"
  | "trial_extended"
  | "plan_assigned"
  | "payment_status_changed"
  | "plan_saved"
  | "plan_deleted"
  | "profile_updated"
  | "unregistered_account_deleted";

export interface AuditEntry {
  at: number;
  actorUid: string | null;
  actorEmail: string | null;
  action: AuditAction;
  targetUid: string | null;
  target: string;
  details: Record<string, unknown>;
}

export type DenyReason =
  | "blocked"
  | "revoked"
  | "expired"
  | "device_pending"
  | "device_in_use";

export type AccessSource = "trial" | "subscription" | "approved";

export interface AccessDecision {
  allowed: boolean;
  reason: DenyReason | null;
  /** When the longest active entitlement ends; null when unlimited. */
  accessEndAt: number | null;
  source: AccessSource | null;
}

/** Signed payload returned by getAccessGrant. Verified by the app offline. */
export interface GrantPayload {
  v: 1;
  uid: string;
  deviceId: string;
  allowed: boolean;
  reason: DenyReason | null;
  /** Server time when the grant was issued. */
  issuedAt: number;
  /** Server time after which the grant must not be accepted. */
  expiresAt: number;
  accessEndAt: number | null;
  trialEndAt: number | null;
  subscriptionEndAt: number | null;
  source: AccessSource | null;
}
