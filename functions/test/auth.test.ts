import { describe, expect, it } from "vitest";
import { Errors, GrantKeyError } from "../src/errors";
import { requireAdmin, requireUser } from "../src/auth";

/** Minimal CallableRequest stand-in: the guards only look at `auth`. */
function request(auth?: { uid: string; token: Record<string, unknown> }) {
  return auth === undefined
    ? { auth: undefined }
    : { auth: { uid: auth.uid, token: auth.token } };
}

describe("auth guards", () => {
  it("requireUser rejects unauthenticated calls", () => {
    expect(() => requireUser(request())).toThrow();
    try {
      requireUser(request());
    } catch (error) {
      expect((error as { code: string }).code).toBe("unauthenticated");
    }
  });

  it("requireUser accepts any signed-in user", () => {
    expect(() => requireUser(request({ uid: "u1", token: {} }))).not.toThrow();
  });

  it("requireAdmin rejects a user without the admin claim", () => {
    expect(() => requireAdmin(request({ uid: "u1", token: {} }))).toThrow();
    try {
      requireAdmin(request({ uid: "u1", token: {} }));
      expect.unreachable("should have thrown");
    } catch (error) {
      const httpsError = error as { code: string; details?: { code?: string } };
      expect(httpsError.code).toBe("permission-denied");
      expect(httpsError.details?.code).toBe("not-admin");
    }
  });

  it("requireAdmin rejects a falsy admin claim (client-forged tokens cannot pass)", () => {
    expect(() => requireAdmin(request({ uid: "u1", token: { admin: false } }))).toThrow();
    expect(() => requireAdmin(request({ uid: "u1", token: { admin: "yes" } }))).toThrow();
    expect(() => requireAdmin(request({ uid: "u1", token: { admin: 1 } }))).toThrow();
  });

  it("requireAdmin accepts admin === true", () => {
    expect(() => requireAdmin(request({ uid: "a1", token: { admin: true } }))).not.toThrow();
  });
});

describe("error catalog", () => {
  it("carries machine-readable codes", () => {
    expect(Errors.deviceAlreadyRegistered().details).toMatchObject({
      code: "device-already-registered",
    });
    expect(Errors.badCredentials().code).toBe("unauthenticated");
    expect(Errors.tooManyAttempts(30).details).toMatchObject({
      code: "too-many-attempts",
      retryAfterSec: 30,
    });
  });

  it("GrantKeyError is an Error", () => {
    expect(new GrantKeyError("x")).toBeInstanceOf(Error);
  });
});
