import { toPassages } from "@/lib/read-aloud-text";

describe("toPassages", () => {
  it("joins the lines of a paragraph and the words that a line break hyphenated", () => {
    expect(toPassages("Every morning the gar-\nden\r\nwakes up\nslowly.")).toEqual([
      "Every morning the garden wakes up slowly.",
    ]);
  });

  it("keeps the hyphen of a compound that is not split over two lines", () => {
    expect(toPassages("A well-known self-\nHelp book.")).toEqual(["A well-known self- Help book."]);
  });

  it("has nothing to read on a page with no letters or digits", () => {
    expect(toPassages("")).toEqual([]);
    expect(toPassages(" \n • — \n")).toEqual([]);
  });

  it("starts a new passage at a sentence end and loses no words", () => {
    const sentence = "The quick brown fox jumps over the lazy dog near the quiet river bank today.";
    const text = Array(12).fill(sentence).join(" ");
    const passages = toPassages(text);
    expect(passages.length).toBeGreaterThan(1);
    expect(passages.every((passage) => passage.endsWith("today."))).toBe(true);
    expect(passages.join(" ")).toBe(text);
  });

  it("splits text without sentence ends below the phone's speech limit", () => {
    const spaced = Array(1000).fill("word").join(" ");
    expect(Math.max(...toPassages(spaced).map((passage) => passage.length))).toBeLessThanOrEqual(600);
    expect(toPassages(spaced).join(" ")).toBe(spaced);
    expect(toPassages("字".repeat(5000)).join("")).toBe("字".repeat(5000));
  });

  it("keeps passages findable in text that has no spaces between sentences", () => {
    const text = "これは短い文です。次の文も短いです。".repeat(30);
    expect(toPassages(text).length).toBeGreaterThan(1);
    expect(toPassages(text).join("")).toBe(text);
  });
});
