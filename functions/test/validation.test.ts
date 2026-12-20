import { describe, expect, it } from "vitest";
import { normalizePhone, isValidDeviceId } from "../src/validation";

describe("normalizePhone", () => {
  it("maps Ethiopian local formats to 251xxxxxxxxx", () => {
    expect(normalizePhone("0911234567")).toBe("251911234567");
    expect(normalizePhone("911234567")).toBe("251911234567");
    expect(normalizePhone("+251911234567")).toBe("251911234567");
    expect(normalizePhone("251911234567")).toBe("251911234567");
    expect(normalizePhone("00 251 91 123 4567")).toBe("251911234567");
    expect(normalizePhone("(0911) 234-567")).toBe("251911234567");
    expect(normalizePhone("0711234567")).toBe("251711234567");
  });

  it("accepts other international numbers as 8-15 digits", () => {
    expect(normalizePhone("+14155552671")).toBe("14155552671");
    expect(normalizePhone("14155552671")).toBe("14155552671");
    expect(normalizePhone("+971501234567")).toBe("971501234567");
  });

  it("rejects malformed numbers", () => {
    expect(normalizePhone("")).toBeNull();
    expect(normalizePhone("abc")).toBeNull();
    expect(normalizePhone("123")).toBeNull();
    expect(normalizePhone("091123456")).toBeNull(); // 9 digits after strip, not valid local
    expect(normalizePhone("09112345678")).toBeNull(); // 11-digit local form
    expect(normalizePhone("251811234567")).toBeNull(); // invalid prefix 8
    expect(normalizePhone("12345678901234567890")).toBeNull();
    expect(normalizePhone("25191123456")).toBeNull(); // too short
    expect(normalizePhone("0")).toBeNull();
    expect(normalizePhone("09")).toBeNull();
  });

  it("is exactly the rule the Dart client uses (spot checks)", () => {
    // Mirrors lib/core/phone.dart tests; kept in sync by review.
    for (const raw of ["0911234567", "911234567", "+251911234567"]) {
      expect(normalizePhone(raw)).toBe("251911234567");
    }
  });
});

describe("isValidDeviceId", () => {
  it("accepts ANDROID_ID hex and UUID forms", () => {
    expect(isValidDeviceId("a1b2c3d4e5f60718")).toBe(true);
    expect(isValidDeviceId("550e8400-e29b-41d4-a716-446655440000")).toBe(true);
    expect(isValidDeviceId("android_id:abc123")).toBe(true);
  });

  it("rejects path-like or tiny ids", () => {
    expect(isValidDeviceId("")).toBe(false);
    expect(isValidDeviceId("short")).toBe(false);
    expect(isValidDeviceId("has/slash")).toBe(false);
    expect(isValidDeviceId(".")).toBe(false);
    expect(isValidDeviceId("..")).toBe(false);
  });
});
