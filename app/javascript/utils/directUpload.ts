import { Blob, DirectUpload, DirectUploadDelegate } from "@rails/activestorage";

// `DirectUpload` gives up on the first failure and, in its store-file step, calls back with a plain
// string (`Error storing "cover.png". Status: 0`) rather than an Error — so `error.message` reads as
// `undefined` and the seller sees an alert with no cause. Retry once before discarding the file the
// seller just picked, then report what actually failed.
const DEFAULT_ATTEMPTS = 2;

const FALLBACK_MESSAGE = "Could not upload your image. Please try again.";

export const uploadErrorMessage = (error: unknown): string => {
  if (typeof error === "string" && error.trim() !== "") return error;
  if (error instanceof Error && error.message !== "") return error.message;
  return FALLBACK_MESSAGE;
};

// Fraction of the file's bytes sent to storage, from 0 to 1. `DirectUpload` first hashes the whole
// file in the browser and reports nothing while it does, so the first call comes when the bytes start
// to move.
export type UploadProgressHandler = (fraction: number) => void;

const uploadOnce = (file: File, url: string, onProgress?: UploadProgressHandler): Promise<Blob> =>
  new Promise((resolve, reject) => {
    const delegate: DirectUploadDelegate | undefined = onProgress
      ? {
          directUploadWillStoreFileWithXHR: (xhr: XMLHttpRequest) => {
            onProgress(0);
            xhr.upload.addEventListener("progress", (event) => {
              if (event.lengthComputable && event.total > 0) onProgress(event.loaded / event.total);
            });
          },
        }
      : undefined;
    new DirectUpload(file, url, delegate).create((error, blob) => {
      if (error) reject(error);
      else resolve(blob);
    });
  });

export const uploadFileWithRetry = async (
  file: File,
  url: string,
  attempts = DEFAULT_ATTEMPTS,
  onProgress?: UploadProgressHandler,
): Promise<Blob> => {
  const total = Math.max(1, attempts);
  let lastError: unknown = null;
  for (let attempt = 1; attempt <= total; attempt += 1) {
    try {
      return await uploadOnce(file, url, onProgress);
    } catch (error) {
      lastError = error;
    }
  }
  throw lastError;
};
