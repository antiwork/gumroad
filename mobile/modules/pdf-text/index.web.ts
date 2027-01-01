import type * as PdfText from "./index";

// The browser reads no text from a PDF yet, so every page counts as a page without text.
export const extractPageText: typeof PdfText.extractPageText = async () => ({ text: "", language: null });

export const detectLanguage: typeof PdfText.detectLanguage = async () => null;

export const startSpeechAudio: typeof PdfText.startSpeechAudio = async () => undefined;

export const endSpeechAudio: typeof PdfText.endSpeechAudio = async () => undefined;

export const addSpeechAudioLostListener: typeof PdfText.addSpeechAudioLostListener = () => ({
  remove: () => undefined,
});
