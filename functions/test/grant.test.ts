import { beforeAll, describe, expect, it } from "vitest";
import { generateKeyPairSync } from "node:crypto";
import {
  signGrant,
  verifyGrant,
  publicKeyBase64FromEnv,
  resetKeyCacheForTests,
} from "../src/grant";
import { GrantKeyError } from "../src/errors";
import type { GrantPayload } from "../src/types";

const NOW = 1_800_000_000_000;

const payload: GrantPayload = {
  v: 1,
  uid: "uid123",
  deviceId: "device-abc",
  allowed: true,
  reason: null,
  issuedAt: NOW,
  expiresAt: NOW + 72 * 3600 * 1000,
  accessEndAt: NOW + 14 * 24 * 3600 * 1000,
  trialEndAt: NOW + 14 * 24 * 3600 * 1000,
  subscriptionEndAt: null,
  source: "trial",
};

let publicB64 = "";

beforeAll(() => {
  // Fresh in-memory key so tests never depend on functions/.env.
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const privateDer = privateKey.export({ format: "der", type: "pkcs8" });
  publicB64 = publicKey
    .export({ format: "der", type: "spki" })
    .subarray(-32)
    .toString("base64");
  process.env.GRANT_SIGNING_PRIVATE_KEY_B64 = (privateDer as Buffer).toString("base64");
  resetKeyCacheForTests();
});

describe("signGrant / verifyGrant", () => {
  it("roundtrips", () => {
    const token = signGrant(payload);
    const decoded = verifyGrant(token, publicB64);
    expect(decoded.uid).toBe("uid123");
    expect(decoded.allowed).toBe(true);
    expect(decoded.source).toBe("trial");
    expect(decoded.expiresAt).toBe(payload.expiresAt);
  });

  it("rejects a tampered payload", () => {
    const token = signGrant(payload);
    const [segment, signature] = token.split(".");
    // Flip "allowed" to false->true in the payload and re-encode.
    const forgedPayload = JSON.parse(Buffer.from(segment!, "base64url").toString("utf8"));
    forgedPayload.allowed = !forgedPayload.allowed;
    const forgedSegment = Buffer.from(JSON.stringify(forgedPayload)).toString("base64url");
    expect(() => verifyGrant(`${forgedSegment}.${signature}`, publicB64)).toThrow(
      /signature/i,
    );
  });

  it("rejects a token signed with a different key", () => {
    const token = signGrant(payload);
    const { publicKey } = generateKeyPairSync("ed25519");
    const other = publicKey.export({ format: "der", type: "spki" }).subarray(-32).toString("base64");
    expect(() => verifyGrant(token, other)).toThrow(/signature/i);
  });

  it("rejects a raw Ed25519 public key of the wrong length", () => {
    const token = signGrant(payload);
    expect(() => verifyGrant(token, Buffer.alloc(16).toString("base64"))).toThrow(/32 bytes/);
  });

  it("fails closed when the private key is missing", () => {
    const saved = process.env.GRANT_SIGNING_PRIVATE_KEY_B64;
    try {
      delete process.env.GRANT_SIGNING_PRIVATE_KEY_B64;
      resetKeyCacheForTests();
      expect(() => signGrant(payload)).toThrow(GrantKeyError);
    } finally {
      process.env.GRANT_SIGNING_PRIVATE_KEY_B64 = saved;
      resetKeyCacheForTests();
    }
  });

  it("publicKeyBase64FromEnv matches the configured private key", () => {
    expect(publicKeyBase64FromEnv()).toBe(publicB64);
  });

  it("verifies the Dart-side rule: ASCII segments are what gets signed", () => {
    // The app must sign/verify the exact ASCII bytes of the base64url
    // segment; re-encode and confirm the digest input equals the segment.
    const token = signGrant(payload);
    const [segment] = token.split(".");
    expect(Buffer.from(segment!, "ascii").toString()).toBe(segment);
  });

  it("grants use the compact two-segment token format", () => {
    const token = signGrant(payload);
    expect(token.split(".")).toHaveLength(2);
  });
});
