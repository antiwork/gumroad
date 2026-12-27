import { FileDetail, FileZip, Image, MusicAlt, PlayCircle, type BoxIconProps } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";
import { FILE_TYPE_EXTENSIONS_MAP } from "$app/utils/file";

import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { InlineList } from "$app/components/ui/InlineList";

type Props = {
  extension: string | null;
  name: string;
  details: React.ReactNode;
  externalLinkUrl: string | null;
  isUploading?: boolean;
  hideIcon?: boolean;
  thumbnailUrl?: string | null | undefined;
  // Set when other rows on the page show a thumbnail, so every file name starts at the same x.
  reserveThumbnailSlot?: boolean | undefined;
};
export const FileRowContent = ({
  extension,
  name,
  details,
  externalLinkUrl,
  isUploading,
  hideIcon,
  thumbnailUrl,
  reserveThumbnailSlot,
}: Props) => (
  <>
    {isUploading ? (
      <LoadingSpinner className="size-8" />
    ) : thumbnailUrl ? (
      <img src={thumbnailUrl} alt="" className="h-12 w-16 shrink-0 rounded-sm object-cover" />
    ) : hideIcon ? null : reserveThumbnailSlot ? (
      <div className="flex h-12 w-16 shrink-0 items-center justify-center">
        <FileKindIcon extension={extension} />
      </div>
    ) : (
      <FileKindIcon extension={extension} />
    )}
    <div>
      <h4>
        {extension === "URL" && externalLinkUrl ? (
          <a href={externalLinkUrl} target="_blank" rel="noopener noreferrer">
            {name}
          </a>
        ) : (
          name
        )}
      </h4>
      <InlineList>{details}</InlineList>
    </div>
  </>
);

const FILE_KIND_ICONS: [React.ComponentType<BoxIconProps>, string[]][] = [
  [Image, FILE_TYPE_EXTENSIONS_MAP.image],
  [MusicAlt, FILE_TYPE_EXTENSIONS_MAP.audio],
  [PlayCircle, FILE_TYPE_EXTENSIONS_MAP.video],
  [FileZip, FILE_TYPE_EXTENSIONS_MAP.zip],
];
export const FileKindIcon = ({ extension, className }: { extension: string | null; className?: string }) => {
  const match = extension && FILE_KIND_ICONS.find(([, exts]) => exts.includes(extension));
  const Component = match ? match[0] : FileDetail;
  return <Component pack="filled" className={classNames("type-icon size-5 max-sm:shrink-0", className)} />;
};
