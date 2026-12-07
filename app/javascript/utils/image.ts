import { cast } from "$app/utils/cast";
import { readImageDimensionsFromHeader } from "$app/utils/imageHeaderDimensions";

const readFileAsDataURL = (file: File): Promise<string> =>
  new Promise((resolve, reject) => {
    const reader = new FileReader();

    reader.addEventListener("load", () => {
      resolve(cast<string>(reader.result));
    });

    reader.addEventListener("error", () => {
      reject(new Error());
    });

    reader.readAsDataURL(file);
  });

// The header answers the size for a JPEG, PNG or WebP without decoding the
// pixels, which is the only thing a caller of this needs. A file the browser
// cannot decode still has a readable header (antiwork/gumroad-private#5503), so
// try that first and keep the decode for the formats it cannot read.
export const getImageDimensionsFromFile = async (file: File): Promise<{ height: number; width: number }> => {
  const headerDimensions = await readImageDimensionsFromHeader(file).catch(() => null);
  if (headerDimensions) return headerDimensions;
  return readFileAsDataURL(file).then(getImageDimensionsFromURL);
};

export const getImageDimensionsFromURL = (fileUrl: string): Promise<{ height: number; width: number }> =>
  new Promise((resolve, reject) => {
    const img = new Image();

    img.onload = function () {
      resolve({ height: img.naturalHeight, width: img.naturalWidth });
    };

    img.onerror = function (_, __, ___, ____, error) {
      reject(error ?? new Error());
    };

    img.src = fileUrl;
  });
