/**
 * Audit log. Every privileged action appends one entry describing who did
 * what, to which record, when, and from where. Writes are best effort for
 * actions that already succeeded: a failed audit write is logged loudly
 * but never rolls the action back.
 */
import { logger } from "firebase-functions";
import { AUDIT_LOG, db } from "./db";
import type { AuditAction, AuditEntry } from "./types";

export interface AuditInput {
  actor: { uid: string; email: string | null } | null;
  action: AuditAction;
  targetUid?: string | null;
  target: string;
  details?: Record<string, unknown>;
  ip?: string | null;
}

/** Strip values that must never be stored (passwords, tokens). */
const SENSITIVE_KEYS = /password|secret|token|credential/i;

export function sanitizeDetails(details: Record<string, unknown> = {}): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(details)) {
    if (SENSITIVE_KEYS.test(key)) {
      out[key] = "[redacted]";
    } else {
      out[key] = value;
    }
  }
  return out;
}

export function buildAuditEntry(input: AuditInput, at = Date.now()): AuditEntry {
  return {
    at,
    actorUid: input.actor?.uid ?? null,
    actorEmail: input.actor?.email ?? null,
    action: input.action,
    targetUid: input.targetUid ?? null,
    target: input.target,
    details: sanitizeDetails(input.details),
  };
}

export async function audit(input: AuditInput): Promise<void> {
  const entry = buildAuditEntry(input);
  try {
    await db.collection(AUDIT_LOG).add({ ...entry, ip: input.ip ?? null });
  } catch (error) {
    logger.error("audit write failed", { action: input.action, target: input.target, error });
  }
}
