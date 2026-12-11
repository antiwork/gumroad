import { Plus, RefreshCcw, Trash } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";
import FileUtils from "$app/utils/file";
import { isLikelyImageFile, prepareImageForUpload, heicDecodingLikely } from "$app/utils/prepareImageForUpload";

import { Button, buttonVariants } from "$app/components/Button";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { showAlert } from "$app/components/server-components/Alert";
import { Placeholder } from "$app/components/ui/Placeholder";

export const ImageUploader = ({
  id,
  helpText,
  imageUrl,
  allowedExtensions,
  onSelectFile,
  onRemove,
  imageAlt,
  disabled,
  defaultImageUrl,
  circular = false,
}: {
  id?: string;
  helpText: string;
  imageUrl: string | null;
  defaultImageUrl?: string | undefined;
  allowedExtensions: string[];
  onSelectFile: (file: File) => Promise<void>;
  onRemove: () => void;
  imageAlt: string;
  disabled?: boolean;
  circular?: boolean;
}) => {
  const [uploading, setUploading] = React.useState(false);

  const overlayColor = "rgb(var(--filled) / calc(1 - var(--disabled-opacity)))";
  const background =
    defaultImageUrl && `linear-gradient(${overlayColor}, ${overlayColor}), url(${defaultImageUrl}) center / cover`;
  const shape = circular ? "rounded-full" : "rounded-sm";

  const handleFile = async (file: File) => {
    const prepared = isLikelyImageFile(file) ? await prepareImageForUpload(file) : file;
    if (!FileUtils.isFileNameExtensionAllowed(prepared.name, allowedExtensions)) {
      showAlert("Invalid file type.", "error");
      return;
    }
    setUploading(true);
    try {
      await onSelectFile(prepared);
    } finally {
      setUploading(false);
    }
  };

  const accept = [
    ...allowedExtensions.map((ext) => `.${ext}`),
    "image/avif",
    ...(heicDecodingLikely() ? [".heic", ".heif"] : []),
  ].join(",");

  const fileInput = (
    <input
      type="file"
      className="sr-only"
      id={id}
      accept={accept}
      onChange={(evt) => {
        const file = evt.target.files?.[0];
        evt.target.value = "";
        if (!file) return;
        void handleFile(file).catch(() => showAlert("Could not process that image.", "error"));
      }}
      disabled={disabled}
    />
  );

  return (
    <div
      className="grid grid-cols-[12.5rem_1fr] items-center gap-5"
      onDragOver={(event: React.DragEvent) => {
        if (event.dataTransfer.types.includes("Files")) event.preventDefault();
      }}
      onDrop={(event: React.DragEvent) => {
        event.preventDefault();
        const file = event.dataTransfer.files[0];
        if (!file || disabled || uploading) return;
        void handleFile(file).catch(() => showAlert("Could not process that image.", "error"));
      }}
    >
      {uploading ? (
        <Placeholder className={classNames("aspect-square items-center", shape)}>
          <LoadingSpinner className="size-8" />
        </Placeholder>
      ) : imageUrl == null ? (
        <Placeholder className={classNames("aspect-square items-center", shape)} style={{ background }}>
          <label className={classNames(buttonVariants({ size: "default", color: "primary" }), "relative")}>
            {fileInput}
            <Plus pack="filled" className="size-5" />
            Upload
          </label>
        </Placeholder>
      ) : (
        <figure className="relative aspect-square">
          <img
            alt={imageAlt}
            src={imageUrl}
            className={classNames("h-full w-full border border-border bg-background", shape)}
          />
          <div className="absolute inset-x-0 bottom-3 flex justify-center gap-2">
            <label
              className={classNames(
                buttonVariants({ size: "default", color: "primary" }),
                "relative",
                disabled && "pointer-events-none opacity-50",
              )}
            >
              {fileInput}
              <RefreshCcw className="size-5" />
              Replace
            </label>
            <Button color="primary" size="icon" aria-label="Remove" onClick={onRemove} disabled={disabled}>
              <Trash className="size-5" />
            </Button>
          </div>
        </figure>
      )}
      <div>{helpText}</div>
    </div>
  );
};
