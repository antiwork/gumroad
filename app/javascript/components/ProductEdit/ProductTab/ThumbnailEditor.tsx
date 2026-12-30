import * as React from "react";

import { Thumbnail, ThumbnailPayload, createThumbnail, deleteThumbnail } from "$app/data/thumbnails";
import { AssetPreview, ProductNativeType } from "$app/parsers/product";
import { uploadErrorMessage, uploadFileWithRetry } from "$app/utils/directUpload";
import FileUtils, { ALLOWED_EXTENSIONS } from "$app/utils/file";
import { getImageDimensionsFromFile } from "$app/utils/image";
import { assertResponseError } from "$app/utils/request";

import { ImageUploader } from "$app/components/ImageUploader";
import { showAlert } from "$app/components/server-components/Alert";

const rawThumbnails = import.meta.glob<string>("$assets/images/native_types/thumbnails/*", {
  eager: true,
  query: "?url",
  import: "default",
});
const nativeTypeThumbnails = Object.fromEntries(
  Object.entries(rawThumbnails).map(([key, value]) => [`./${key.split("/").pop()}`, value]),
);

const MIN_SIDE_DIMENSION = 600;
const MEGABYTE = 1024 * 1024;
const MAX_FILE_SIZE = 5 * MEGABYTE;
export class ValidationError extends Error {
  constructor(message = "Invalid file type.") {
    super(message);
  }
}

const validateFile = async (file: File) => {
  if (!FileUtils.isFileNameExtensionAllowed(file.name, ALLOWED_EXTENSIONS)) throw new ValidationError();

  if (file.size > MAX_FILE_SIZE)
    throw new ValidationError("Could not process your thumbnail. Please try another image.");

  const dimensions = await getImageDimensionsFromFile(file).catch(() => null);
  if (!dimensions) throw new ValidationError();
  if (dimensions.height !== dimensions.width) throw new ValidationError("Image must be square.");

  if (dimensions.height < MIN_SIDE_DIMENSION) throw new ValidationError("Image must be at least 600x600px.");
};

export const coverUrlForThumbnail = (covers: AssetPreview[]) =>
  covers.find((cover) => cover.type === "image" || cover.type === "unsplash")?.url ?? null;

export const ThumbnailEditor = ({
  covers,
  thumbnail,
  setThumbnail,
  permalink,
  nativeType,
}: {
  covers: AssetPreview[];
  thumbnail: Thumbnail | null;
  setThumbnail: (thumbnail: Thumbnail | null) => void;
  permalink: string;
  nativeType: ProductNativeType;
}) => {
  const saveThumbnail = async (thumbnailPayload: ThumbnailPayload) => {
    try {
      const thumbnail = await createThumbnail(permalink, thumbnailPayload);
      setThumbnail(thumbnail);
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
  };

  const removeThumbnail = async (guid: string) => {
    try {
      await deleteThumbnail(permalink, guid);
      showAlert("Thumbnail has been deleted.", "success");
      setThumbnail(null);
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
  };

  return (
    <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
      <div className="flex items-center justify-between mobile-app:-mb-2">
        <h2>Thumbnail</h2>
        <a href="/help/article/60-adding-a-cover-image" target="_blank" rel="noreferrer">
          Learn more
        </a>
      </div>
      <ImageUploader
        imageAlt="Thumbnail image"
        imageUrl={thumbnail?.url ?? null}
        allowedExtensions={ALLOWED_EXTENSIONS}
        helpText="This image appears in the Gumroad Library, Discover and Profile pages. Your image should be square and at least 600x600px."
        onRemove={() => void removeThumbnail(thumbnail?.guid ?? "")}
        defaultImageUrl={coverUrlForThumbnail(covers) ?? nativeTypeThumbnails[`./${nativeType}.svg`]}
        onSelectFile={(file) =>
          new Promise((resolve, reject) => {
            validateFile(file).then(
              () => {
                uploadFileWithRetry(file, "/rails/active_storage/direct_uploads").then(
                  (blob) => {
                    saveThumbnail({ type: "file", signedBlobId: blob.signed_id }).then(resolve, (e: unknown) => {
                      assertResponseError(e);
                      reject(e);
                    });
                  },
                  (error: unknown) => resolve(showAlert(uploadErrorMessage(error), "error")),
                );
              },
              (e: unknown) => {
                if (e instanceof ValidationError) return resolve(showAlert(e.message, "error"));
                throw e;
              },
            );
          })
        }
      />
    </section>
  );
};
