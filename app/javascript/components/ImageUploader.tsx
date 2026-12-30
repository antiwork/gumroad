import { ImagePlus, Pencil, Plus, Trash } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";
import FileUtils from "$app/utils/file";
import { isLikelyImageFile, prepareImageForUpload, heicDecodingLikely } from "$app/utils/prepareImageForUpload";
import { snapshotPickedFile } from "$app/utils/snapshotPickedFile";

import { Button, buttonVariants } from "$app/components/Button";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Popover, PopoverAnchor, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { showAlert } from "$app/components/server-components/Alert";
import { Menu, MenuItem } from "$app/components/ui/Menu";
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
  wide = false,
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
  // A 4:1 frame that fills the row, with the help text below it.
  wide?: boolean;
}) => {
  const [uploading, setUploading] = React.useState(false);
  const fileInputRef = React.useRef<HTMLInputElement>(null);

  const overlayColor = "rgb(var(--filled) / calc(1 - var(--disabled-opacity)))";
  const background =
    defaultImageUrl && `linear-gradient(${overlayColor}, ${overlayColor}), url(${defaultImageUrl}) center / cover`;
  const shape = classNames(circular ? "rounded-full" : "rounded-sm", wide ? "aspect-[4/1]" : "aspect-square");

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
      ref={fileInputRef}
      type="file"
      className="sr-only"
      id={id}
      accept={accept}
      onChange={(evt) => {
        const input = evt.currentTarget;
        const picked = input.files?.[0];
        if (!picked) return;
        // Resetting the input revokes the picked file in Chromium (on Android the read then
        // fails with "Error reading <name>"), so copy it first and reset once it is handled.
        void snapshotPickedFile(picked)
          .then(handleFile, () => showAlert("Could not read the selected file.", "error"))
          .catch(() => showAlert("Could not process that image.", "error"))
          .finally(() => {
            input.value = "";
          });
      }}
      disabled={disabled}
    />
  );

  return (
    <div
      className={classNames("grid", wide ? "gap-3" : "grid-cols-[12.5rem_1fr] items-center gap-5")}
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
        <Placeholder className={classNames("items-center", shape)}>
          <LoadingSpinner className="size-8" />
        </Placeholder>
      ) : imageUrl == null ? (
        <Placeholder className={classNames("items-center", shape)} style={{ background }}>
          <label className={classNames(buttonVariants({ size: "default", color: "primary" }), "relative")}>
            {fileInput}
            <Plus pack="filled" className="size-5" />
            Upload
          </label>
        </Placeholder>
      ) : (
        <figure className={classNames("relative", wide ? "aspect-[4/1]" : "aspect-square")}>
          <img
            alt={imageAlt}
            src={imageUrl}
            className={classNames("h-full w-full border border-border bg-background", wide && "object-cover", shape)}
          />
          {/* The file input stays outside the menu, so closing the menu does not unmount it while the
              file picker is open. */}
          {fileInput}
          <Popover>
            <PopoverAnchor className="absolute bottom-3 left-3">
              <PopoverTrigger asChild disabled={disabled}>
                <Button color="primary" size="sm" disabled={disabled} className="mobile-app:bg-background!">
                  <Pencil className="size-4" />
                  Edit
                </Button>
              </PopoverTrigger>
            </PopoverAnchor>
            <PopoverContent sideOffset={4} className="border-0 p-0 shadow-none">
              <Menu>
                <PopoverClose asChild>
                  <MenuItem onClick={() => fileInputRef.current?.click()}>
                    <ImagePlus className="size-5" />
                    <span>Upload new image</span>
                  </MenuItem>
                </PopoverClose>
                <PopoverClose asChild>
                  <MenuItem variant="danger" onClick={onRemove}>
                    <Trash className="size-5" />
                    <span>Remove</span>
                  </MenuItem>
                </PopoverClose>
              </Menu>
            </PopoverContent>
          </Popover>
        </figure>
      )}
      <div className="max-sm:col-span-full">{helpText}</div>
    </div>
  );
};
