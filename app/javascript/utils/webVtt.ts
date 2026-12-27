// Turns a subtitle file (SRT, or WebVTT) into WebVTT with centered cues, in the browser. A port of
// SubtitleToVttService (app/services/subtitle_to_vtt_service.rb), which explains the rules; keep the
// two in step.
//
// The browser's <track> reads only WebVTT, and buyers already get WebVTT from the server (each
// subtitle's captions.vtt). The seller's content editor plays the file as uploaded, often SRT, so
// the native player converts it here.

const CUE_SETTINGS = "align:center position:50%";

const TIMESTAMP = String.raw`(?:\d{1,2}:)?\d{1,2}:\d{1,2}[.,]\d{1,3}`;
const TIMING_LINE = new RegExp(String.raw`^\s*(?<from>${TIMESTAMP})\s*-->\s*(?<to>${TIMESTAMP})(?<settings>.*)$`, "u");

// The gap between two cues when a line in it looks blank but holds spaces or tabs. Only when a
// timing line follows, so a whitespace-only line inside a cue's text does not cut that cue short.
// The match starts at the last character of the text before the gap, so the replacement puts it back.
const CUE_SEPARATOR = /(\S)[\p{Zs}\t]*\n(?:[\p{Zs}\t]*\n)+(?=(?:.*\n)?[\p{Zs}\t]*[\d:.,]+[\p{Zs}\t]*-->)/gu;

const vttTimestamp = (timestamp: string) => {
  const [time = "", fraction = ""] = timestamp.trim().split(/[.,]/u);
  const components = time.split(":").map((component) => component.padStart(2, "0"));
  return `${components.join(":")}.${fraction.padEnd(3, "0")}`;
};

// One cue block, or null for a block to drop: a block with no timing line (kept as is in WebVTT,
// where it is the header's NOTE, STYLE or REGION) and a cue with no text.
const convertCue = (block: string, keepNonCueBlocks: boolean): string | null => {
  const lines = block.split("\n");
  const timingIndex = lines.findIndex((line) => TIMING_LINE.test(line));
  if (timingIndex === -1) return keepNonCueBlocks ? block : null;

  const groups = TIMING_LINE.exec(lines[timingIndex] ?? "")?.groups;
  const textLines = lines.slice(timingIndex + 1);
  if (!groups || textLines.every((line) => line.trim() === "")) return null;

  const settings = (groups.settings ?? "").trim() || CUE_SETTINGS;
  const timing = `${vttTimestamp(groups.from ?? "")} --> ${vttTimestamp(groups.to ?? "")} ${settings}`;
  // A WebVTT cue keeps its identifier line; SRT's cue numbers mean nothing to a player.
  const identifierLines = keepNonCueBlocks ? lines.slice(0, timingIndex) : [];
  return [...identifierLines, timing, ...textLines].join("\n");
};

export const toWebVtt = (content: string): string => {
  const text = content
    .replace(/^\uFEFF/u, "")
    .replace(/\r\n?/gu, "\n")
    .replace(CUE_SEPARATOR, "$1\n\n");
  const blocks = text
    .split(/\n{2,}/u)
    .map((block) => block.trimEnd())
    .filter((block) => block !== "");

  const isWebVtt = blocks[0]?.startsWith("WEBVTT") ?? false;
  const header = isWebVtt ? (blocks.shift() ?? "WEBVTT") : "WEBVTT";
  const cues = blocks.flatMap((block) => convertCue(block, isWebVtt) ?? []);
  return `${[header, ...cues].join("\n\n")}\n`;
};
