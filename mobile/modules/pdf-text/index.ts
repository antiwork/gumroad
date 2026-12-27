import { NativeModule, requireNativeModule } from "expo";

type PageText = {
  text: string;
  language: string | null;
};

declare class PdfTextNativeModule extends NativeModule<{ onSpeechAudioLost: () => void }> {
  extractPage(filePath: string, page: number): Promise<PageText>;
  detectLanguage(text: string): Promise<string | null>;
  startSpeechAudio(): Promise<void>;
  endSpeechAudio(): Promise<void>;
}

const PdfTextModule = requireNativeModule<PdfTextNativeModule>("PdfText");

export const extractPageText = (filePath: string, page: number): Promise<PageText> =>
  PdfTextModule.extractPage(filePath, page);

export const detectLanguage = (text: string) => PdfTextModule.detectLanguage(text);

export const startSpeechAudio = () => PdfTextModule.startSpeechAudio();

export const endSpeechAudio = () => PdfTextModule.endSpeechAudio();

/** A call or another app took over the audio. */
export const addSpeechAudioLostListener = (listener: () => void) =>
  PdfTextModule.addListener("onSpeechAudioLost", listener);
