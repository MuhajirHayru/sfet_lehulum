/**
 * Signed access grants.
 *
 * `getAccessGrant` returns a short-lived statement of the user's access
 * ("allowed until X") signed with an Ed25519 key. The app verifies the
 * signature before trusting a cached grant while offline, so the grant
 * stored on the phone cannot be edited to extend access, and its
 * `issuedAt` / `expiresAt` are server times rather than device times.
 *
 * Keys live in `functions/.env` (private, never committed) and
 * `lib/core/grant_key.dart` (public). Generate both with
 * `npm run grant-key:generate`.
 */
import {
  createPrivateKey,
  createPublicKey,
  sign,
  verify,
  type KeyObject,
} from "node:crypto";
import { GrantKeyError } from "./errors";
import type { GrantPayload } from "./types";

export const PRIVATE_KEY_ENV = "GRANT_SIGNING_PRIVATE_KEY_B64";
/** DER prefix of an Ed25519 SubjectPublicKeyInfo (RFC 8410), followed by the 32 raw key bytes. */
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");

let cachedKey: KeyObject | null = null;

/** Test hook: drops the cached key so env changes take effect again. */
export function resetKeyCacheForTests(): void {
  cachedKey = null;
}

function loadPrivateKey(): KeyObject {
  if (cachedKey) return cachedKey;
  const b64 = process.env[PRIVATE_KEY_ENV];
  if (!b64) {
    throw new GrantKeyError(
      `${PRIVATE_KEY_ENV} is not set. Run "npm run grant-key:generate" in functions/ first.`,
    );
  }
  try {
    const key = createPrivateKey({
      key: Buffer.from(b64, "base64"),
      format: "der",
      type: "pkcs8",
    });
    if (key.asymmetricKeyType !== "ed25519") {
      throw new Error("wrong key type");
    }
    cachedKey = key;
    return key;
  } catch {
    throw new GrantKeyError(
      `${PRIVATE_KEY_ENV} is not a valid Ed25519 private key (PKCS#8, base64).`,
    );
  }
}

/** Throws GrantKeyError when the key is missing: the function must fail closed, never issue unsigned grants. */
export function signGrant(payload: GrantPayload): string {
  const key = loadPrivateKey();
  const segment = Buffer.from(JSON.stringify(payload), "utf8").toString("base64url");
  const signature = sign(null, Buffer.from(segment, "ascii"), key);
  return `${segment}.${signature.toString("base64url")}`;
}

/** Verifies a grant against the raw 32-byte public key (base64). Used by tests and tooling. */
export function verifyGrant(token: string, publicKeyBase64: string): GrantPayload {
  const parts = token.split(".");
  if (parts.length !== 2 || parts[0] === "" || parts[1] === "") {
    throw new Error("Malformed grant.");
  }
  const [segment, signature] = parts as [string, string];
  const raw = Buffer.from(publicKeyBase64, "base64");
  if (raw.length !== 32) {
    throw new Error("Ed25519 public key must be 32 bytes.");
  }
  const key = createPublicKey({
    key: Buffer.concat([ED25519_SPKI_PREFIX, raw]),
    format: "der",
    type: "spki",
  });
  const ok = verify(
    null,
    Buffer.from(segment, "ascii"),
    key,
    Buffer.from(signature, "base64url"),
  );
  if (!ok) {
    throw new Error("Grant signature is invalid.");
  }
  return JSON.parse(Buffer.from(segment, "base64url").toString("utf8")) as GrantPayload;
}

/** Public key (raw 32 bytes, base64) matching the configured private key. */
export function publicKeyBase64FromEnv(): string {
  const der = createPublicKey(loadPrivateKey()).export({
    format: "der",
    type: "spki",
  }) as Buffer;
  return der.subarray(der.length - 32).toString("base64");
}
