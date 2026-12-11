import { ChevronDown, ChevronRight, Dropbox as DropboxIcon, Folder } from "@boxicons/react";
import { Content, findParentNodeClosestToPos, Mark, Node as TiptapNode } from "@tiptap/core";
import { LinkOptions as BaseLinkOptions } from "@tiptap/extension-link";
import { Node as ProseMirrorNode } from "@tiptap/pm/model";
import { EditorContent, NodeViewContent, NodeViewProps, NodeViewWrapper, ReactNodeViewRenderer } from "@tiptap/react";
import * as React from "react";

import { FolderArchiveStatus, folderArchiveFailedMessage } from "$app/data/products";
import { RichContent, RichContentLayout } from "$app/parsers/richContent";
import { assertDefined } from "$app/utils/assert";
import { classNames } from "$app/utils/classNames";
import { assertString } from "$app/utils/guards";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError } from "$app/utils/request";

import { Button, buttonVariants, NavigationButton } from "$app/components/Button";
import { useDomains } from "$app/components/DomainSettings";
import { FileItem, FileRow, imageThumbnailUrlFor, shouldShowSubtitlesForFile } from "$app/components/Download/FileList";
import { License, useContentFiles } from "$app/components/DownloadPage/WithContent";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { titleWithFallback } from "$app/components/ProductEdit/ContentTab/FileEmbedGroup";
import { useRichTextEditor } from "$app/components/RichTextEditor";
import { showAlert } from "$app/components/server-components/Alert";
import { FileUpload } from "$app/components/TiptapExtensions/FileUpload";
import { LicenseKey, LicenseProvider } from "$app/components/TiptapExtensions/LicenseKey";
import { LongAnswer } from "$app/components/TiptapExtensions/LongAnswer";
import { ExternalMediaFileEmbed } from "$app/components/TiptapExtensions/MediaEmbed";
import { MoreLikeThis } from "$app/components/TiptapExtensions/MoreLikeThis";
import { Posts } from "$app/components/TiptapExtensions/Posts";
import { ShortAnswer } from "$app/components/TiptapExtensions/ShortAnswer";
import { ProductCardGrid } from "$app/components/ui/ProductCardGrid";
import { Row, RowActions, RowContent, RowDetails, Rows } from "$app/components/ui/Rows";
import { useRunOnce } from "$app/components/useRunOnce";

type SaleInfo = { sale_id: string; product_id: string | null; product_permalink: string | null };

const AudioPlaybackContext = React.createContext<
  [string | null, React.Dispatch<React.SetStateAction<string | null>>] | null
>(null);

const FILE_EMBED_NODE_TYPE = "fileEmbed";
const FILE_EMBED_GRID_NODE_TYPE = "fileEmbedGrid";

// A grid page shows each run of top-level file embeds as one grid. Only the rendered document
// changes: the stored one keeps its fileEmbed nodes, so switching back to the list loses nothing.
// Embeds inside a folder are not top-level and keep their rows.
export const withFileEmbedGrids = (richContent: RichContent): RichContent => {
  const content: RichContent[] = [];
  let openGridFileIds: unknown[] | null = null;
  for (const node of richContent.content ?? []) {
    if (node.type !== FILE_EMBED_NODE_TYPE) {
      openGridFileIds = null;
      content.push(node);
    } else if (openGridFileIds) {
      openGridFileIds.push(node.attrs?.id);
    } else {
      openGridFileIds = [node.attrs?.id];
      content.push({ type: FILE_EMBED_GRID_NODE_TYPE, attrs: { fileIds: openGridFileIds } });
    }
  }
  return { ...richContent, content };
};

export const RichContentView = ({
  richContent,
  layout = "list",
  saleInfo,
  license,
}: {
  richContent: RichContent | null;
  layout?: RichContentLayout | undefined;
  saleInfo: SaleInfo | null;
  license: License | null;
}) => {
  const { rootDomain } = useDomains();
  const audioPlayback = React.useState<string | null>(null);
  const licenseKey = license?.license_key ?? null;
  const editor = useRichTextEditor({
    ariaLabel: "Product content",
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- to be fixed with product edit refactor
    initialValue: (richContent && layout === "grid" ? withFileEmbedGrids(richContent) : richContent) as Content,
    editable: false,
    extensions: [
      RichContentLink.configure({ saleInfo, licenseKey, rootDomain }),
      TiptapLink.configure({ saleInfo, licenseKey, rootDomain }),
      TiptapButton.configure({ saleInfo, licenseKey, rootDomain }),
      FileEmbed,
      FileEmbedGrid,
      FileEmbedGroup,
      ExternalMediaFileEmbed,
      LicenseKey,
      Posts,
      MoreLikeThis.configure({ productId: saleInfo?.product_id ?? "" }),
      ShortAnswer.extend({ draggable: false }),
      LongAnswer.extend({ draggable: false }),
      FileUpload.extend({ draggable: false }),
    ],
  });
  const licenseInfo = {
    licenseKey,
    isMultiSeatLicense: license?.is_multiseat_license ?? null,
    seats: license?.seats ?? null,
  };

  return (
    <AudioPlaybackContext.Provider value={audioPlayback}>
      <LicenseProvider value={licenseInfo}>
        <EditorContent className="rich-text grid h-full flex-1" editor={editor} />
      </LicenseProvider>
    </AudioPlaybackContext.Provider>
  );
};

const SALE_INFO_PLACEHOLDER_QUERY_PARAM = "__sale_info__";

// Sellers can put this token anywhere in a link or button href (query value, path segment, ...) and
// the buyer's own license key is substituted in when the content page renders. The main use is
// deep-linking into a native app that activates the licence in one tap, e.g.
// `myapp://activate?key=__license_key__`. The substitution happens at render time only — the
// resolved key is never written back into the stored `rich_content`, so the stored document stays
// the same for every buyer.
const LICENSE_KEY_PLACEHOLDER = "__license_key__";

const isGumroadPostUrl = (url: URL, rootDomain: string) => {
  const isGumroadDomain = url.host.endsWith(`.${rootDomain}`) || url.host === rootDomain;
  const isPostPath = /^\/([^/]+\/)?p\/[^/]+$/u.test(url.pathname);
  return isGumroadDomain && isPostPath;
};

// When there is no license key for this purchase (product doesn't generate licenses) the token is
// left in place rather than blanked out, so a seller testing the link sees plainly that their
// placeholder wasn't substituted instead of an empty `key=` that looks like a Gumroad bug.
const substituteLicenseKey = (href: string, licenseKey: string | null) =>
  licenseKey === null ? href : href.split(LICENSE_KEY_PLACEHOLDER).join(encodeURIComponent(licenseKey));

const addSaleInfoQueryParams = (href: string, saleInfo: SaleInfo | null, rootDomain: string) => {
  if (!saleInfo) return href;

  try {
    const url = new URL(href);

    if (url.searchParams.has(SALE_INFO_PLACEHOLDER_QUERY_PARAM)) {
      url.searchParams.delete(SALE_INFO_PLACEHOLDER_QUERY_PARAM);
      url.searchParams.set("sale_id", saleInfo.sale_id);
      url.searchParams.set("product_id", saleInfo.product_id || "");
      url.searchParams.set("product_permalink", saleInfo.product_permalink || "");
      return url.href;
    }

    if (isGumroadPostUrl(url, rootDomain)) {
      url.searchParams.set("purchase_id", saleInfo.sale_id);
      return url.href;
    }

    return href;
  } catch {
    return href;
  }
};

type LinkRenderOptions = { saleInfo: SaleInfo | null; licenseKey: string | null; rootDomain: string };

// Every link/button href on the download page goes through this: first the license-key token, then
// the sale-info query parameters.
const resolveHref = (href: string, options: LinkRenderOptions) =>
  addSaleInfoQueryParams(substituteLicenseKey(href, options.licenseKey), options.saleInfo, options.rootDomain);

export const RichContentLink = Mark.create<BaseLinkOptions & LinkRenderOptions>({
  name: "link",
  addAttributes: () => ({
    href: { default: null },
    target: { default: "_blank" },
    rel: { default: "noopener noreferrer nofollow" },
    class: { default: null },
  }),
  renderHTML({ HTMLAttributes }) {
    return [
      "a",
      {
        ...HTMLAttributes,
        href: resolveHref(assertString(HTMLAttributes.href), this.options),
        target: "_blank",
        rel: "noopener noreferrer nofollow",
      },
      0,
    ];
  },
});

const TiptapLink = TiptapNode.create<LinkRenderOptions>({
  name: "tiptap-link",
  group: "inline",
  inline: true,
  content: "text*",
  addAttributes: () => ({ href: { default: null } }),
  renderHTML({ HTMLAttributes }) {
    return [
      "a",
      {
        ...HTMLAttributes,
        target: "_blank",
        rel: "noopener noreferrer nofollow",
        href: resolveHref(assertString(HTMLAttributes.href), this.options),
      },
      0,
    ];
  },
});

const TiptapButton = TiptapNode.create<LinkRenderOptions>({
  name: "button",
  group: "block",
  content: "inline+",
  addAttributes: () => ({ href: { default: null } }),
  renderHTML({ HTMLAttributes }) {
    return [
      "div",
      {},
      [
        "a",
        {
          ...HTMLAttributes,
          class: buttonVariants({ size: "default", color: "primary" }),
          target: "_blank",
          rel: "noopener noreferrer nofollow",
          href: resolveHref(assertString(HTMLAttributes.href), this.options),
        },
        0,
      ],
    ];
  },
});

export const connectedFileRowClassName = (isLastInGroup: boolean) =>
  isLastInGroup ? "border-none!" : "rounded-b-none! border-0! border-b! border-border";

// Only the current page counts: contentFiles holds the files of every page.
const pageHasImageThumbnail = (doc: ProseMirrorNode, files: FileItem[]) => {
  const thumbnailFileIds = new Set(files.filter((file) => imageThumbnailUrlFor(file)).map((file) => file.id));
  let found = false;
  doc.descendants((node) => {
    if (node.type.name === FileEmbed.name && thumbnailFileIds.has(String(node.attrs.id))) found = true;
    return !found;
  });
  return found;
};

const FileEmbedNodeView = ({ node, getPos, editor }: NodeViewProps) => {
  const contentFiles = useContentFiles();
  const file = contentFiles.find((file) => file.id === node.attrs.id);
  const [playingAudioEmbedId, setPlayingAudioEmbedId] = assertDefined(React.useContext(AudioPlaybackContext));
  const audioEmbedId = React.useId();
  const pos = getPos();
  const groupNode =
    // eslint-disable-next-line @typescript-eslint/no-unnecessary-condition -- Tiptap types are wrong
    pos !== undefined
      ? findParentNodeClosestToPos(
          editor.state.tr.doc.resolve(pos),
          (parent) => parent.type.name === FileEmbedGroup.name,
        )
      : undefined;
  const { hasStreamable } = useFilesInGroup(groupNode?.node);
  const isConnectedRow = !!groupNode && !hasStreamable;
  const isLastInGroup = node === groupNode?.node.content.lastChild;
  const fileRow = file ? (
    <FileRow
      file={file}
      playingAudioForId={playingAudioEmbedId === audioEmbedId ? file.id : null}
      setPlayingAudioForId={(id) => setPlayingAudioEmbedId(id === null ? null : audioEmbedId)}
      isEmbed
      isTreeItem={!!groupNode}
      collapsed={!!node.attrs.collapsed}
      reserveThumbnailSlot={pageHasImageThumbnail(editor.state.doc, contentFiles)}
      className={isConnectedRow ? connectedFileRowClassName(isLastInGroup) : undefined}
    />
  ) : null;
  return file ? (
    <NodeViewWrapper>
      {shouldShowSubtitlesForFile(file) ? (
        <Rows role="tree" style={{ border: 0 }}>
          {fileRow}
        </Rows>
      ) : (
        fileRow
      )}
    </NodeViewWrapper>
  ) : null;
};

const FileEmbed = TiptapNode.create({
  name: FILE_EMBED_NODE_TYPE,
  group: "block",
  selectable: false,
  addAttributes: () => ({ id: { default: null }, collapsed: { default: false } }),
  parseHTML: () => [{ tag: "file-embed" }],
  renderHTML: ({ HTMLAttributes }) => ["file-embed", HTMLAttributes],
  addNodeView: () => ReactNodeViewRenderer(FileEmbedNodeView),
});

const FileEmbedGridNodeView = ({ node }: NodeViewProps) => {
  const contentFiles = useContentFiles();
  const [playingAudioEmbedId, setPlayingAudioEmbedId] = assertDefined(React.useContext(AudioPlaybackContext));
  const gridId = React.useId();
  const fileIds: unknown[] = Array.isArray(node.attrs.fileIds) ? node.attrs.fileIds : [];
  const files = fileIds.flatMap((id) => contentFiles.find((file) => file.id === id) ?? []);
  return files.length > 0 ? (
    <NodeViewWrapper>
      <ProductCardGrid role="list" aria-label="Files">
        {files.map((file, index) => {
          // Keyed by position as the rows are by node: one file can be embedded twice on a page.
          const audioEmbedId = `${gridId}-${index}`;
          return (
            <FileRow
              key={audioEmbedId}
              file={file}
              playingAudioForId={playingAudioEmbedId === audioEmbedId ? file.id : null}
              setPlayingAudioForId={(id) => setPlayingAudioEmbedId(id === null ? null : audioEmbedId)}
              card
            />
          );
        })}
      </ProductCardGrid>
    </NodeViewWrapper>
  ) : null;
};

const FileEmbedGrid = TiptapNode.create({
  name: FILE_EMBED_GRID_NODE_TYPE,
  group: "block",
  atom: true,
  selectable: false,
  addAttributes: () => ({ fileIds: { default: [] } }),
  parseHTML: () => [{ tag: "file-embed-grid" }],
  renderHTML: ({ HTMLAttributes }) => ["file-embed-grid", HTMLAttributes],
  addNodeView: () => ReactNodeViewRenderer(FileEmbedGridNodeView),
});

export type FileDownloadInfo = {
  id: string;
  status?: string;
  url: string;
  size: number;
  s3Url?: string | null;
  downloadFileName?: string | undefined;
};
type FilesAndFoldersDownloadInfo = {
  downloadableFiles: FileDownloadInfo[];
  isMobileAppWebView: boolean;
  pdfStampingEnabled: boolean;
  getFolderArchive: (folderId: string) => Promise<FolderArchiveStatus>;
  getDownloadUrlsForFiles: (ids: string[]) => Promise<{ url: string; filename: string | null }[]>;
  hasStreamable: (ids: string[]) => boolean;
};
const FilesAndFoldersDownloadInfoContext = React.createContext<FilesAndFoldersDownloadInfo | null>(null);
export const FilesAndFoldersDownloadInfoProvider = FilesAndFoldersDownloadInfoContext.Provider;

const useFilesAndFoldersDownloadInfo = () =>
  assertDefined(
    React.useContext(FilesAndFoldersDownloadInfoContext),
    "Download info is not set. Make sure FilesAndFoldersDownloadInfoProvider is used.",
  );

const useFilesInGroup = (node: ProseMirrorNode | undefined) => {
  const downloadInfo = useFilesAndFoldersDownloadInfo();
  return React.useMemo(() => {
    if (!node) return { downloadableFilesInFolder: [], hasStreamable: false };

    const files: FileDownloadInfo[] = [];
    const fileIds: string[] = [];
    node.content.descendants((c) => {
      if (!c.attrs.id) return;
      const fileId = assertString(c.attrs.id);
      fileIds.push(fileId);
      const file = downloadInfo.downloadableFiles.find((f) => f.id === fileId);
      if (file) files.push(file);
    });
    return { downloadableFilesInFolder: files, hasStreamable: downloadInfo.hasStreamable(fileIds) };
  }, [node?.content.childCount, downloadInfo]);
};

const ARCHIVE_FETCH_INTERVAL_DURATION_IN_MS = 5000;
// The actual archive size limit is 500 MB (524288000B)
const ARCHIVE_SIZE_LIMIT_IN_BYTES = 500000000;
const FileEmbedGroupNodeView = ({ node, editor }: NodeViewProps) => {
  // Count the top-level folders on this page: when there's exactly one, it
  // starts expanded so buyers aren't left staring at a single closed chevron.
  const isOnlyTopLevelFolder = React.useMemo(() => {
    let folderCount = 0;
    editor.state.doc.forEach((child) => {
      if (child.type.name === "fileEmbedGroup") folderCount += 1;
    });
    return folderCount === 1;
  }, [editor.state.doc]);
  const [expanded, setExpanded] = React.useState(node.attrs.expandedByDefault === true || isOnlyTopLevelFolder);
  const ref = React.useRef<HTMLDivElement>(null);
  const downloadInfo = useFilesAndFoldersDownloadInfo();
  const { downloadableFilesInFolder, hasStreamable } = useFilesInGroup(node);

  const canGenerateArchive =
    downloadableFilesInFolder.reduce((total, file) => total + file.size, 0) < ARCHIVE_SIZE_LIMIT_IN_BYTES;
  const folderTitle = titleWithFallback(node.attrs.name);
  const downloadAllButtonIsVisible = !(
    downloadInfo.isMobileAppWebView ||
    downloadInfo.pdfStampingEnabled ||
    downloadableFilesInFolder.length === 0 ||
    (!canGenerateArchive && downloadableFilesInFolder.length > 1)
  );
  const folderId = assertString(node.attrs.uid);

  useRunOnce(() => {
    const groupWrapper = ref.current?.querySelector("[data-node-view-content]")?.firstElementChild;
    if (groupWrapper instanceof HTMLElement) groupWrapper.style.display = "contents";
  });
  const uid = React.useId();

  return (
    <NodeViewWrapper>
      <Rows role="tree" ref={ref}>
        <Row role="treeitem" aria-expanded={expanded}>
          <RowContent onClick={() => setExpanded(!expanded)} contentEditable={false}>
            {expanded ? <ChevronDown className="size-5" /> : <ChevronRight className="size-5" />}
            <Folder pack="filled" className="type-icon size-5" />
            <div>
              <h4>{folderTitle}</h4>
            </div>
          </RowContent>
          {downloadAllButtonIsVisible ? (
            <RowActions>
              <FileGroupDownloadAllButton folderId={folderId} files={downloadableFilesInFolder} />
            </RowActions>
          ) : null}
          <RowDetails role="group" className={classNames({ hidden: !expanded })}>
            {hasStreamable ? (
              <NodeViewContent id={uid} />
            ) : (
              <Rows>
                <NodeViewContent id={uid} />
              </Rows>
            )}
          </RowDetails>
        </Row>
      </Rows>
    </NodeViewWrapper>
  );
};

declare module "@tiptap/core" {
  interface Commands<ReturnType> {
    fileEmbedGroup: {
      insertFileEmbedGroup: (options: { content: ProseMirrorNode[]; pos: number }) => ReturnType;
    };
  }
}

const FileEmbedGroup = TiptapNode.create({
  name: "fileEmbedGroup",
  content: "fileEmbed*",
  group: "block",
  selectable: false,
  draggable: true,
  atom: true,
  addAttributes: () => ({
    uid: { default: null },
    name: { default: null },
    // Per-folder seller setting: start this folder expanded on the download page.
    expandedByDefault: {
      default: false,
      parseHTML: (element) => element.getAttribute("expandedByDefault") === "true",
    },
  }),
  parseHTML: () => [{ tag: "file-embed-group" }],
  renderHTML: ({ HTMLAttributes }) => ["file-embed-group", HTMLAttributes, 0],
  addNodeView() {
    return ReactNodeViewRenderer(FileEmbedGroupNodeView);
  },
});

const FileGroupDownloadAllButton = ({ folderId, files }: { folderId: string; files: FileDownloadInfo[] }) => {
  const downloadInfo = useFilesAndFoldersDownloadInfo();

  const [isArchiving, setIsArchiving] = React.useState(false);
  const archiveFetchIntervalRef = React.useRef<ReturnType<typeof setInterval> | undefined>();
  React.useEffect(() => {
    if (isArchiving) {
      archiveFetchIntervalRef.current = setInterval(
        asyncVoid(async () => {
          try {
            const archive = await downloadInfo.getFolderArchive(folderId);
            if (archive.url) {
              setIsArchiving(false);
              showAlert(
                `<span>Your ZIP file is ready! <a href="${archive.url}" target="_blank">Download</a></span>`,
                "success",
                { html: true },
              );
              clearInterval(archiveFetchIntervalRef.current);
            } else if (archive.status === "failed") {
              setIsArchiving(false);
              showAlert(folderArchiveFailedMessage(archive), "error");
            }
          } catch (e) {
            setIsArchiving(false);
            assertResponseError(e);
            showAlert(e.message, "error");
          }
        }),
        ARCHIVE_FETCH_INTERVAL_DURATION_IN_MS,
      );
    }

    return () => clearInterval(archiveFetchIntervalRef.current);
  }, [isArchiving]);

  const [isDownloading, setIsDownloading] = React.useState(false);

  const firstDownloadableFile = files[0];
  const contentFiles = useContentFiles();
  const zipHasEveryFile = files.every((f) => contentFiles.find((c) => c.id === f.id)?.archivable !== false);

  return (
    <Popover>
      <PopoverAnchor>
        <PopoverTrigger disabled={isDownloading} contentEditable={false} asChild>
          <Button>
            Download all
            <ChevronDown className="size-5" />
          </Button>
        </PopoverTrigger>
      </PopoverAnchor>
      <PopoverContent sideOffset={4}>
        <div className="grid gap-2">
          {isArchiving ? (
            <Button contentEditable={false} disabled>
              <LoadingSpinner />
              Zipping files...
            </Button>
          ) : files.length === 1 && firstDownloadableFile ? (
            <NavigationButton
              contentEditable={false}
              href={firstDownloadableFile.url}
              download={firstDownloadableFile.downloadFileName}
              target="_blank"
              rel="noopener noreferrer"
            >
              Download file
            </NavigationButton>
          ) : zipHasEveryFile ? (
            <Button
              contentEditable={false}
              disabled={isDownloading}
              onClick={asyncVoid(async () => {
                setIsDownloading(true);
                try {
                  const archive = await downloadInfo.getFolderArchive(folderId);
                  if (archive.url) window.location.href = archive.url;
                  else if (archive.status === "failed") showAlert(folderArchiveFailedMessage(archive), "error");
                  else setIsArchiving(true);
                } catch (e) {
                  assertResponseError(e);
                  showAlert(e.message, "error");
                }
                setIsDownloading(false);
              })}
            >
              Download as ZIP
            </Button>
          ) : null}
          <Button
            contentEditable={false}
            disabled={isDownloading}
            onClick={asyncVoid(async () => {
              setIsDownloading(true);
              try {
                const fileDownloadInfos = await downloadInfo.getDownloadUrlsForFiles(files.map((f) => f.id));
                if (fileDownloadInfos.length === 0) return;
                Dropbox.save({ files: fileDownloadInfos });
              } catch (e) {
                assertResponseError(e);
                showAlert(e.message, "error");
              } finally {
                setIsDownloading(false);
              }
            })}
          >
            <DropboxIcon pack="brands" className="size-5" />
            Save to Dropbox
          </Button>
        </div>
      </PopoverContent>
    </Popover>
  );
};
