import { type ReadablePage, useReadAloud } from "@/components/use-read-aloud";
import { toPassages } from "@/lib/read-aloud-text";
import { detectLanguage } from "@/modules/pdf-text";
import { type RefObject, useCallback, useRef, useState } from "react";
import type { WebView } from "react-native-webview";

const TEXT_TIMEOUT_MS = 15_000;
const LANGUAGE_SAMPLE_LENGTH = 2_000;
const MIN_LANGUAGE_SAMPLE_LENGTH = 200;

type TextBlock = { index: number; offset: number; text: string };
type SectionText = { blocks: TextBlock[]; language: string | null };
type PassagePlace = { block: number; offset: number };
type TextRequest = {
  id: string;
  resolve: (text: SectionText) => void;
  reject: (error: Error) => void;
  timer: ReturnType<typeof setTimeout>;
};

const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null;

const isTextBlock = (value: unknown): value is TextBlock =>
  isRecord(value) &&
  typeof value.index === "number" &&
  typeof value.offset === "number" &&
  typeof value.text === "string";

const placePassages = ({ blocks }: SectionText) => {
  const passages: string[] = [];
  const places: PassagePlace[] = [];
  for (const { index, offset, text } of blocks) {
    let cursor = 0;
    for (const passage of toPassages(text)) {
      const start = Math.max(cursor, text.indexOf(passage, cursor));
      passages.push(passage);
      places.push({ block: index, offset: offset + start });
      cursor = start + passage.length;
    }
  }
  return { passages, places };
};

// Many books declare a language they are not written in.
const findLanguage = async (passages: string[], declared: string | null) => {
  const sample = passages.join(" ").slice(0, LANGUAGE_SAMPLE_LENGTH);
  const detected = sample.length < MIN_LANGUAGE_SAMPLE_LENGTH ? null : await detectLanguage(sample).catch(() => null);
  if (!detected || declared?.toLowerCase().split("-")[0] === detected.toLowerCase().split("-")[0]) return declared;
  return detected;
};

// The web reader has the book, but Android web views cannot speak. It sends its text here to be spoken.
// See antiwork/gumroad:app/javascript/pages/UrlRedirects/epubReadAloud.ts
export const useEpubReadAloud = (webViewRef: RefObject<WebView | null>) => {
  const [reader, setReader] = useState<{ section: number; sectionCount: number } | null>(null);
  const requestRef = useRef<TextRequest | null>(null);
  const requestCountRef = useRef(0);
  const placesRef = useRef<{ section: number; places: PassagePlace[] } | null>(null);

  const post = useCallback((message: object) => webViewRef.current?.postMessage(JSON.stringify(message)), [webViewRef]);

  const endRequest = useCallback(() => {
    const request = requestRef.current;
    clearTimeout(request?.timer);
    requestRef.current = null;
    return request;
  }, []);

  const readPage = useCallback(
    async (_uri: string, section: number, options: { fromVisiblePlace: boolean }): Promise<ReadablePage> => {
      endRequest();
      const text = await new Promise<SectionText>((resolve, reject) => {
        const id = String(++requestCountRef.current);
        const timer = setTimeout(
          () => endRequest()?.reject(new Error("The EPUB reader did not send its text")),
          TEXT_TIMEOUT_MS,
        );
        requestRef.current = { id, resolve, reject, timer };
        post({
          type: "mobileAppEpubTextRequest",
          payload: { requestId: id, section, fromVisible: options.fromVisiblePlace },
        });
      });
      const { passages, places } = placePassages(text);
      const language = await findLanguage(passages, text.language);
      placesRef.current = { section, places };
      return { passages, language: language ?? undefined };
    },
    [endRequest, post],
  );

  const readAloud = useReadAloud({
    uri: reader ? "epub" : null,
    currentPage: reader?.section ?? 1,
    totalPages: reader?.sectionCount ?? 0,
    followsPageTurns: false,
    onPageChange: () => {},
    readPage,
    onProgress: ({ page, passageIndex, offset }) => {
      const place = placesRef.current?.section === page ? placesRef.current.places[passageIndex] : undefined;
      if (!place) return;
      post({
        type: "mobileAppEpubProgress",
        payload: { section: page, block: place.block, offset: place.offset + offset },
      });
    },
  });
  const { readerMoved } = readAloud;

  const reset = useCallback(() => {
    endRequest();
    setReader(null);
  }, [endRequest]);

  const handleMessage = useCallback(
    (message: unknown) => {
      if (!isRecord(message)) return false;
      const payload = isRecord(message.payload) ? message.payload : null;
      switch (message.type) {
        case "epubReaderState":
          if (typeof payload?.section === "number" && typeof payload.sectionCount === "number") {
            setReader({ section: payload.section, sectionCount: payload.sectionCount });
          } else reset();
          return true;
        case "epubReaderMoved":
          readerMoved();
          return true;
        case "epubText": {
          if (!payload || payload.requestId !== requestRef.current?.id) return true;
          const request = endRequest();
          if (Array.isArray(payload.blocks)) {
            request?.resolve({
              blocks: payload.blocks.filter(isTextBlock),
              language: typeof payload.language === "string" ? payload.language : null,
            });
          } else request?.reject(new Error("The EPUB reader could not read its text"));
          return true;
        }
        default:
          return false;
      }
    },
    [endRequest, readerMoved, reset],
  );

  return { ...readAloud, isReaderOpen: reader !== null, handleMessage, reset };
};
