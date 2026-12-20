/** Authentication guards for callables. */
import type { CallableRequest } from "firebase-functions/https";
import { Errors } from "./errors";

/** The verified auth context attached to a callable request. */
export type AuthData = NonNullable<CallableRequest["auth"]>;

/** Requires a signed-in user (Firebase Auth verified the id token). */
export function requireUser(request: CallableRequest): AuthData {
  if (!request.auth) {
    throw Errors.unauthenticated();
  }
  return request.auth;
}

/**
 * Requires the `admin` custom claim. Claims can only be set server-side
 * (see scripts/setup-admin.js), so a user can never promote themselves.
 */
export function requireAdmin(request: CallableRequest): AuthData {
  const authData = requireUser(request);
  if (authData.token.admin !== true) {
    throw Errors.notAdmin();
  }
  return authData;
}

export interface Actor {
  uid: string;
  email: string | null;
}

export function actorOf(authData: AuthData): Actor {
  const email = authData.token.email;
  return { uid: authData.uid, email: typeof email === "string" ? email : null };
}

/** Best-effort client IP for the audit log. */
export function clientIp(request: CallableRequest): string | null {
  const header = request.rawRequest.headers["x-forwarded-for"];
  if (typeof header === "string" && header.length > 0) {
    return header.split(",")[0]?.trim() || null;
  }
  return request.rawRequest.ip || null;
}
