const MIN_PASSAGE_LENGTH = 160;
const MAX_PASSAGE_LENGTH = 600;
const SENTENCE_BREAK = /(?<=[.!?…]["'”’)\]]*)\s+|(?<=[。！？])/;

const splitLongSentence = (sentence: string) => {
  const parts: string[] = [];
  let rest = sentence;
  while (rest.length > MAX_PASSAGE_LENGTH) {
    const space = rest.lastIndexOf(" ", MAX_PASSAGE_LENGTH);
    const end = space > 0 ? space : MAX_PASSAGE_LENGTH;
    parts.push(rest.slice(0, end));
    rest = rest.slice(end).trimStart();
  }
  return [...parts, rest];
};

export const toPassages = (pageText: string): string[] => {
  const text = pageText
    .replace(/\u00ad\s*/g, "")
    .replace(/(\p{L})[-\u2010\u0002\ufffe]\s*[\r\n]+\s*(?=\p{Ll})/gu, "$1")
    .replace(/\s+/g, " ")
    .trim();
  if (!/[\p{L}\p{N}]/u.test(text)) return [];

  const passages: string[] = [];
  for (const sentence of text.split(SENTENCE_BREAK).filter(Boolean).flatMap(splitLongSentence)) {
    const previous = passages.at(-1);
    if (previous && previous.length < MIN_PASSAGE_LENGTH && previous.length + sentence.length < MAX_PASSAGE_LENGTH) {
      passages[passages.length - 1] = previous + (/[。！？]$/.test(previous) ? "" : " ") + sentence;
    } else {
      passages.push(sentence);
    }
  }
  return passages;
};
