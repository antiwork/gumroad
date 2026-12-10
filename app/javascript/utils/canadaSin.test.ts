import { describe, expect, it } from "vitest";

import {
  CANADA_SIN_DIGITS,
  CANADA_SIN_ERROR_MESSAGE,
  CANADA_SIN_HELP_TEXT,
  isValidCanadaSin,
} from "$app/utils/canadaSin";

describe("isValidCanadaSin", () => {
  it("accepts a 9-digit SIN", () => {
    expect(isValidCanadaSin("571118000")).toBe(true);
  });

  it("accepts a SIN entered the way the card is printed, with dashes or spaces", () => {
    expect(isValidCanadaSin("571-118-000")).toBe(true);
    expect(isValidCanadaSin("571 118 000")).toBe(true);
  });

  it("accepts a SIN pasted with a non-breaking space, a BOM or NEL", () => {
    for (const value of [
      " 571-118-000",
      "571-118-000\u00a0",
      "\u00a0571118000 ",
      "\uFEFF571-118-000",
      "571-118-000\u0085",
      "571\u202f118\u202f000",
    ]) {
      expect(isValidCanadaSin(value)).toBe(true);
    }
  });

  it("rejects the 9-character value a grouped SIN was truncated to", () => {
    // "571 118 0" is 9 characters, so the old 9-character cap let it through while it holds only
    // 7 digits. The digit count is the bound, not the character count.
    expect(isValidCanadaSin("571 118 0")).toBe(false);
    expect("571 118 0").toHaveLength(CANADA_SIN_DIGITS);
    expect(isValidCanadaSin("5711180")).toBe(false);
  });

  it("rejects a SIN that is too short or too long", () => {
    expect(isValidCanadaSin("57111800")).toBe(false);
    expect(isValidCanadaSin("5711180000")).toBe(false);
    expect(isValidCanadaSin("571-118-0001")).toBe(false);
  });

  it("rejects letters or separators other than the printed ones, even around 9 digits", () => {
    for (const value of [
      "A571118000",
      "571118000A",
      "571_118_000",
      "571.118.000",
      "5711-18-000",
      "571--118-000",
      "571\u200b-118-000",
      "５７１１１８０００",
    ]) {
      expect(isValidCanadaSin(value)).toBe(false);
    }
  });

  it("rejects an empty value rather than treating it as valid", () => {
    expect(isValidCanadaSin("")).toBe(false);
    expect(isValidCanadaSin("   ")).toBe(false);
  });

  it("states the digit count and the dashed example in the error message", () => {
    expect(CANADA_SIN_ERROR_MESSAGE).toContain(`${CANADA_SIN_DIGITS} digits`);
    expect(CANADA_SIN_ERROR_MESSAGE).toContain("123-456-789");
    expect(CANADA_SIN_ERROR_MESSAGE).toContain("Spaces and dashes are optional");
  });

  it("keeps the persistent help text in step with the digit count", () => {
    expect(CANADA_SIN_HELP_TEXT).toBe(`${CANADA_SIN_DIGITS} digits, spaces and dashes optional`);
  });
});
