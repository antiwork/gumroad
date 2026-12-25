import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

import { toWebVtt } from "$app/utils/webVtt";

// The cases of spec/services/subtitle_to_vtt_service_spec.rb, which this module ports, on the same
// fixtures: the editor's player and the buyer's captions.vtt must read a file the same way.
const fixture = (name: string) => readFileSync(resolve(__dirname, "../../../spec/support/fixtures", name), "utf8");

describe("toWebVtt", () => {
  describe("SRT input", () => {
    it("converts a simple SRT file to WebVTT with centered cue settings", () => {
      const srt = [
        "1",
        "00:00:01,000 --> 00:00:04,000",
        "Hello there!",
        "",
        "2",
        "00:00:05,500 --> 00:00:07,250",
        "Second cue line one",
        "Second cue line two",
        "",
      ].join("\n");

      expect(toWebVtt(srt)).toBe(
        [
          "WEBVTT",
          "",
          "00:00:01.000 --> 00:00:04.000 align:center position:50%",
          "Hello there!",
          "",
          "00:00:05.500 --> 00:00:07.250 align:center position:50%",
          "Second cue line one",
          "Second cue line two",
          "",
        ].join("\n"),
      );
    });

    it("converts the repo's sample SRT fixture", () => {
      expect(toWebVtt(fixture("sample.srt"))).toBe(
        [
          "WEBVTT",
          "",
          "01:20:45.138 --> 01:20:48.164 align:center position:50%",
          "You'd say anything now",
          "to get what you want.",
          "",
        ].join("\n"),
      );
    });

    it("handles CRLF line endings", () => {
      const result = toWebVtt(fixture("subtitles/crlf.srt"));

      expect(result).toContain("00:00:01.000 --> 00:00:04.000 align:center position:50%\nHello there!");
      expect(result).toContain(
        "00:00:05.500 --> 00:00:07.250 align:center position:50%\nSecond cue line one\nSecond cue line two",
      );
      expect(result).not.toContain("\r");
    });

    it("handles old Mac line endings", () => {
      const result = toWebVtt("1\r00:00:01,000 --> 00:00:02,000\rCarriage returns only\r");

      expect(result).toBe("WEBVTT\n\n00:00:01.000 --> 00:00:02.000 align:center position:50%\nCarriage returns only\n");
    });

    it("strips a UTF-8 BOM", () => {
      expect(toWebVtt(fixture("subtitles/bom.srt"))).toBe(
        "WEBVTT\n\n00:00:01.000 --> 00:00:02.000 align:center position:50%\nBOM cue\n",
      );
    });

    it("pads sloppy timestamps into the canonical VTT shape", () => {
      const srt = "1\n0:00:01,5 --> 0:00:02,75\nShort components\n";

      expect(toWebVtt(srt)).toContain("00:00:01.500 --> 00:00:02.750 align:center position:50%");
    });

    it("keeps HTML entities and formatting tags untouched", () => {
      const srt = "1\n00:00:01,000 --> 00:00:02,000\n<i>Ol&aacute; &amp; welcome</i>\n";

      expect(toWebVtt(srt)).toContain("<i>Ol&aacute; &amp; welcome</i>");
    });

    it("keeps overlapping cues in file order", () => {
      const srt = [
        "1",
        "00:00:01,000 --> 00:00:05,000",
        "First (overlaps second)",
        "",
        "2",
        "00:00:03,000 --> 00:00:06,000",
        "Second",
        "",
      ].join("\n");

      const result = toWebVtt(srt);
      expect(result.indexOf("First (overlaps second)")).toBeLessThan(result.indexOf("Second"));
      expect(result.split("align:center position:50%")).toHaveLength(3);
    });

    it("skips malformed cues without failing the rest of the file", () => {
      const srt = [
        "1",
        "this is not a timing line",
        "Broken cue",
        "",
        "2",
        "00:00:05,000 --> 00:00:06,000",
        "Good cue",
        "",
        "3",
        "00:00:07,000 --> 00:00:08,000",
        "",
      ].join("\n");

      expect(toWebVtt(srt)).toBe("WEBVTT\n\n00:00:05.000 --> 00:00:06.000 align:center position:50%\nGood cue\n");
    });

    it("splits cues separated by a line that only contains whitespace", () => {
      const srt =
        "1\n00:00:01,000 --> 00:00:02,000\nFirst\n \n" +
        "2\n00:00:03,000 --> 00:00:04,000\nSecond\n\t \n\n" +
        "3\n00:00:05,000 --> 00:00:06,000\nThird\n";

      expect(toWebVtt(srt)).toBe(
        "WEBVTT\n\n00:00:01.000 --> 00:00:02.000 align:center position:50%\nFirst\n\n" +
          "00:00:03.000 --> 00:00:04.000 align:center position:50%\nSecond\n\n" +
          "00:00:05.000 --> 00:00:06.000 align:center position:50%\nThird\n",
      );
    });

    it("keeps the text after a whitespace-only line inside a cue", () => {
      const srt =
        "1\n00:00:01,000 --> 00:00:02,000\nLine one\n \nHome --> Settings\n\n" +
        "2\n00:00:03,000 --> 00:00:04,000\nSecond\n";

      expect(toWebVtt(srt)).toBe(
        "WEBVTT\n\n00:00:01.000 --> 00:00:02.000 align:center position:50%\nLine one\n \nHome --> Settings\n\n" +
          "00:00:03.000 --> 00:00:04.000 align:center position:50%\nSecond\n",
      );
    });

    it("returns a bare WebVTT header for an empty file", () => {
      expect(toWebVtt("")).toBe("WEBVTT\n");
      expect(toWebVtt("   \n\n  ")).toBe("WEBVTT\n");
    });

    it("does not fail on invalid byte sequences", () => {
      // What `response.text()` hands over for a file that is not valid UTF-8.
      const bytes = new TextEncoder().encode("1\n00:00:01,000 --> 00:00:02,000\nBad  byte");
      const invalid = Uint8Array.from([...bytes.slice(0, -5), 0xc3, ...bytes.slice(-5)]);

      expect(toWebVtt(new TextDecoder().decode(invalid))).toBe(
        "WEBVTT\n\n00:00:01.000 --> 00:00:02.000 align:center position:50%\nBad \uFFFD byte\n",
      );
    });
  });

  describe("VTT input", () => {
    it("injects centered cue settings into VTT cues that have none", () => {
      const vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nBare cue\n";

      expect(toWebVtt(vtt)).toBe("WEBVTT\n\n00:00:01.000 --> 00:00:04.000 align:center position:50%\nBare cue\n");
    });

    it("reads a file that starts with a UTF-8 BOM as WebVTT", () => {
      const vtt = "\uFEFFWEBVTT\n\nintro\n00:00:01.000 --> 00:00:04.000\nIdentified cue\n";

      expect(toWebVtt(vtt)).toBe(
        "WEBVTT\n\nintro\n00:00:01.000 --> 00:00:04.000 align:center position:50%\nIdentified cue\n",
      );
    });

    it("injects cue settings into every cue when separator lines contain whitespace", () => {
      const vtt = "WEBVTT\n \n00:01.000 --> 00:02.000\nFirst\n\t\noutro\n00:03.000 --> 00:04.000\nSecond\n";

      expect(toWebVtt(vtt)).toBe(
        "WEBVTT\n\n00:01.000 --> 00:02.000 align:center position:50%\nFirst\n\n" +
          "outro\n00:03.000 --> 00:04.000 align:center position:50%\nSecond\n",
      );
    });

    it("leaves cues that already carry settings untouched", () => {
      const vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:04.000 line:0 align:start\nAlready positioned\n";

      const result = toWebVtt(vtt);
      expect(result).toContain("00:00:01.000 --> 00:00:04.000 line:0 align:start");
      expect(result).not.toContain("position:50%");
    });

    it("preserves the header line, NOTE blocks, and cue identifiers", () => {
      const vtt = [
        "WEBVTT - with a description",
        "",
        "NOTE",
        "This is a comment",
        "",
        "intro",
        "00:00:01.000 --> 00:00:04.000",
        "Identified cue",
        "",
      ].join("\n");

      expect(toWebVtt(vtt)).toBe(
        [
          "WEBVTT - with a description",
          "",
          "NOTE",
          "This is a comment",
          "",
          "intro",
          "00:00:01.000 --> 00:00:04.000 align:center position:50%",
          "Identified cue",
          "",
        ].join("\n"),
      );
    });
  });
});
