import {
  ArrowFromBottomStroke,
  ArrowUp,
  CartPlus,
  CheckCircle,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  CursorClick,
  Dropbox as DropboxIcon,
  File,
  FileDetail,
  FolderPlus,
  Globe,
  Grid,
  Images,
  Key,
  Link as LinkIcon,
  Minus,
  Paperclip,
  Plus,
  Rename,
  Star,
  TwitterX,
  X,
} from "@boxicons/react";
import { type Editor, findChildren, generateJSON, Node as TiptapNode } from "@tiptap/core";
import { DOMSerializer } from "@tiptap/pm/model";
import { NodeSelection, type Transaction } from "@tiptap/pm/state";
import { EditorContent } from "@tiptap/react";
import { parseISO } from "date-fns";
import { partition } from "lodash-es";
import * as React from "react";
import { ReactSortable } from "react-sortablejs";

import { fetchDropboxFiles, ResponseDropboxFile, uploadDropboxFile } from "$app/data/dropbox_upload";
import {
  copyRichContentPages,
  fileEmbedChanges,
  filesOnNoPage,
  markFileRemoved,
  prepareRichContentPagesForMove,
  reconcileFileRemovalsWithEmbeds,
  reconcileMountedEditorFileEmbedIds,
  reconcileMountedEditorFileEmbeds,
  removedFileEmbedIdsForPage,
  resolveServerIdMapping,
  scopedRichContentPageKey,
  withoutFileEmbeds,
  withoutFileEmbedsFromVariants,
} from "$app/data/product_edit";
import { reorderRowsPreservingMembership } from "$app/data/product_save_contract";
import { type Post } from "$app/types/workflow";
import { escapeRegExp } from "$app/utils";
import { assertDefined } from "$app/utils/assert";
import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { formatDate } from "$app/utils/date";
import FileUtils from "$app/utils/file";
import GuidGenerator from "$app/utils/guid_generator";
import { getMimeType } from "$app/utils/mimetypes";
import { isLikelyImageFile } from "$app/utils/prepareImageForUpload";
import { assertResponseError, request, ResponseError } from "$app/utils/request";
import { generatePageIcon } from "$app/utils/rich_content_page";
import {
  canResetFileInputAfterSnapshot,
  fileListMatchesPickedFiles,
  snapshotPickedFiles,
} from "$app/utils/snapshotPickedFile";

import { Button } from "$app/components/Button";
import { InputtedDiscount } from "$app/components/CheckoutDashboard/DiscountInput";
import { ComboBox } from "$app/components/ComboBox";
import { PageList, PageListItem, PageListLayout } from "$app/components/Download/PageListLayout";
import { EvaporateUploaderProvider, useEvaporateUploader } from "$app/components/EvaporateUploader";
import { FileKindIcon } from "$app/components/FileRowContent";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Modal } from "$app/components/Modal";
import { Popover, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { EpubNudge } from "$app/components/ProductEdit/ContentTab/EpubNudge";
import { FileEmbedGroup } from "$app/components/ProductEdit/ContentTab/FileEmbedGroup";
import { VersionHistory } from "$app/components/ProductEdit/ContentTab/VersionHistoryButton";
import { Layout } from "$app/components/ProductEdit/Layout";
import {
  ExistingFileEntry,
  FileEntry,
  hasLiveBuildFile,
  useProductEditContext,
  Variant,
} from "$app/components/ProductEdit/state";
import { ReviewForm } from "$app/components/ReviewForm";
import {
  baseEditorOptions,
  getInsertAtFromSelection,
  lastContentResetFailed,
  PopoverMenuItem,
  RichTextEditorToolbar,
  selectionAfterInsertedNode,
  useImageUploadSettings,
  useRichTextEditor,
  validateUrl,
} from "$app/components/RichTextEditor";
import { S3UploadConfigProvider, useS3UploadConfig } from "$app/components/S3UploadConfig";
import { showAlert } from "$app/components/server-components/Alert";
import { TestimonialSelectModal } from "$app/components/TestimonialSelectModal";
import { FileUpload } from "$app/components/TiptapExtensions/FileUpload";
import { uploadImages } from "$app/components/TiptapExtensions/Image";
import { LicenseKey, LicenseProvider } from "$app/components/TiptapExtensions/LicenseKey";
import { LinkMenuItem } from "$app/components/TiptapExtensions/Link";
import { LongAnswer } from "$app/components/TiptapExtensions/LongAnswer";
import { EmbedMediaForm, ExternalMediaFileEmbed, insertMediaEmbed } from "$app/components/TiptapExtensions/MediaEmbed";
import { MoreLikeThis } from "$app/components/TiptapExtensions/MoreLikeThis";
import { MoveNode } from "$app/components/TiptapExtensions/MoveNode";
import { Posts, PostsProvider } from "$app/components/TiptapExtensions/Posts";
import { ShortAnswer } from "$app/components/TiptapExtensions/ShortAnswer";
import { UpsellCard } from "$app/components/TiptapExtensions/UpsellCard";
import { Alert } from "$app/components/ui/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Details, DetailsToggle } from "$app/components/ui/Details";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Menu, MenuItem } from "$app/components/ui/Menu";
import { Row, RowContent, Rows } from "$app/components/ui/Rows";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { Product, ProductOption, UpsellSelectModal } from "$app/components/UpsellSelectModal";
import { useConfigureEvaporate } from "$app/components/useConfigureEvaporate";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";
import { useRefToLatest } from "$app/components/useRefToLatest";
import { WithTooltip } from "$app/components/WithTooltip";

import { DisableDownloadsForAllFiles } from "./DisableDownloadsForAllFiles";
import type { FileActionResult } from "./FileActionResult";
import { FileEmbed, FileEmbedConfig } from "./FileEmbed";
import { PageLayoutMenu } from "./PageLayoutMenu";
import { Page, PageTab, titleWithFallback } from "./PageTab";
import { resolveCopiedFileEmbeds } from "./resolveCopiedFileEmbeds";
import { StampAllPdfs } from "./StampAllPdfs";
import { NodeVisibilityProvider } from "./useNodeVisibility";

declare global {
  interface Window {
    ___dropbox_files_picked: DropboxFile[] | null;
  }
}

// "Reset requested, not yet confirmed" marker for the mounted-doc identity
// guard. Distinct from undefined on purpose: undefined is the VALID no-page
// selection, and conflating the two lets a write fire in the switch window to
// an empty variant — addPage would copy the stale doc into it.
const EDITOR_CONTENT_PENDING = Symbol("editor-content-pending");

// Fallback node search for a stored doc the schema cannot parse: walks the
// raw JSON so single-instance checks (license key) stay fail-closed even when
// the doc also contains invalid nodes.
export const rawDocContainsNode = (value: unknown, type: string): boolean => {
  if (Array.isArray(value)) return value.some((child) => rawDocContainsNode(child, type));
  if (typeof value !== "object" || value === null) return false;
  if ("type" in value && value.type === type) return true;
  return "content" in value && rawDocContainsNode(value.content, type);
};

export const extensions = (productId: string, extraExtensions: TiptapNode[] = []) => [
  ...extraExtensions,
  ...[
    FileEmbed,
    FileEmbedGroup,
    ExternalMediaFileEmbed,
    Posts,
    LicenseKey,
    ShortAnswer,
    LongAnswer,
    FileUpload,
    MoveNode,
    UpsellCard,
    MoreLikeThis.configure({ productId }),
  ].filter((ext) => !extraExtensions.some((existing) => existing.name === ext.name)),
];

const FileUploadMenu = ({
  existingFiles,
  onEmbedMedia,
  onClickComputerFiles,
  onSelectExistingFiles,
  onUploadFromDropbox,
  onAddWebApp,
}: {
  existingFiles: ExistingFileEntry[];
  onEmbedMedia: () => void;
  onClickComputerFiles: () => void;
  onSelectExistingFiles: () => void;
  onUploadFromDropbox: () => void;
  onAddWebApp: (() => void) | null;
}) => (
  <Menu aria-label="Image and file uploader">
    <PopoverClose asChild>
      <MenuItem onClick={onEmbedMedia}>
        <Images className="size-5" />
        <span>Embed media</span>
      </MenuItem>
    </PopoverClose>
    <PopoverClose asChild>
      <MenuItem onClick={onClickComputerFiles}>
        <Paperclip className="size-5" />
        <span>Computer files</span>
      </MenuItem>
    </PopoverClose>
    {existingFiles.length > 0 ? (
      <PopoverClose asChild>
        <MenuItem onClick={onSelectExistingFiles}>
          <File className="size-5" />
          <span>Existing product files</span>
        </MenuItem>
      </PopoverClose>
    ) : null}
    <PopoverClose asChild>
      <MenuItem onClick={onUploadFromDropbox}>
        <DropboxIcon pack="brands" className="size-5" />
        <span>Dropbox files</span>
      </MenuItem>
    </PopoverClose>
    {onAddWebApp ? (
      <PopoverClose asChild>
        <MenuItem onClick={onAddWebApp}>
          <Globe className="size-5" />
          <span>Web app</span>
        </MenuItem>
      </PopoverClose>
    ) : null}
  </Menu>
);

export const ContentTabContent = ({ selectedVariantId }: { selectedVariantId: string | null }) => {
  const {
    id,
    product,
    updateProduct,
    save,
    existingFiles,
    setExistingFiles,
    uniquePermalink,
    filesById,
    richContentIdMappings,
    fileIdMappings,
    richContentRemovedFileEmbedIds,
    deletedFileIds,
    hasWebBuilds,
    webBuildPlayerEnabled,
    mediaEmbedDisplaySettingsEnabled,
  } = useProductEditContext();
  const [webAppHistoryOpen, setWebAppHistoryOpen] = React.useState(false);
  const uid = React.useId();
  const scrollContainerRef = React.useRef<HTMLDivElement>(null);
  const isDesktop = useIsAboveBreakpoint("lg");
  const PageListContainer = isDesktop ? React.Fragment : PageList;
  const imageSettings = useImageUploadSettings();

  const selectedVariant = product.has_same_rich_content_for_all_variants
    ? null
    : product.variants.find((variant) => variant.id === selectedVariantId);
  const pages: (Page & { chosen?: boolean })[] = selectedVariant ? selectedVariant.rich_content : product.rich_content;
  const pagesRef = useRefToLatest(pages);
  const setPages = (nextPages: Page[]) =>
    updateProduct((current) => {
      const variant = current.has_same_rich_content_for_all_variants
        ? undefined
        : current.variants.find((item) => item.id === selectedVariantId);
      if (variant) variant.rich_content = nextPages;
      else {
        current.has_same_rich_content_for_all_variants = true;
        current.rich_content = nextPages;
      }
    });
  // Only the sortable goes through this. Its report is a DOM-derived list, so a
  // page missing from it must not leave state — it carries no confirmed-removal
  // id, and would vanish from the editor while the server correctly keeps the
  // row (gumroad-private#1508). Intentional removals (the confirm modal, the
  // copy-from-version replacement) call setPages directly, so reconciliation
  // cannot resurrect what the seller actually deleted.
  const reorderPages = (reportedPages: Page[]) => {
    const currentPages = pagesRef.current;
    // A report whose ids are disjoint from this variant is the previous
    // variant's list arriving late (Sortable layout vs a stale pagesRef).
    // Adopting it would replace this tier's pages with another tier's.
    if (
      reportedPages.length > 0 &&
      currentPages.length > 0 &&
      reportedPages.every((row) => !currentPages.some((page) => page.id === row.id))
    ) {
      return;
    }
    setPages(reorderRowsPreservingMembership(reportedPages, currentPages));
  };
  // Records that the seller explicitly deleted these pages, so the server-side
  // wipe guard allows removing them even though they may still have content.
  // A STORED id another surviving page still carries is skipped: raw ids can
  // repeat across scopes, and sending a shared stored id names the surviving
  // page's row for deletion. Newly added pages' client ids record regardless
  // (inert until reconciliation resolves them, which drops ambiguous cases).
  const confirmPageRemovals = (removedPages: Page[]) => {
    if (removedPages.length === 0) return;
    updateProduct((product) => {
      const removed = new Set<Page>(removedPages);
      const survivingPageIds = new Set(
        [...product.rich_content, ...product.variants.flatMap((variant) => variant.rich_content)]
          .filter((page) => !removed.has(page))
          .map(({ id }) => id),
      );
      const removableIds = removedPages
        .filter((page) => page.newlyAdded || !survivingPageIds.has(page.id))
        .map(({ id }) => id);
      if (removableIds.length === 0) return;
      product.confirmed_removed_rich_content_ids = [
        ...(product.confirmed_removed_rich_content_ids ?? []),
        ...removableIds,
      ];
    });
  };
  const addPage = (description?: object) => {
    const page = {
      id: GuidGenerator.generate(),
      newlyAdded: true,
      description: description ?? { type: "doc", content: [{ type: "paragraph" }] },
      title: null,
      updated_at: new Date().toISOString(),
    };
    setPages([...pages, page]);
    setSelectedPageId(page.id);
    return page;
  };
  const [rawSelectedPageId, setSelectedPageId] = React.useState(pages[0]?.id);
  // A successful save swaps the client-generated ids of pages created this
  // session for their canonical server ids — follow the mapping so the
  // selection keeps pointing at the same page instead of falling back to the
  // first one.
  const selectedPageId =
    rawSelectedPageId == null
      ? rawSelectedPageId
      : (richContentIdMappings[scopedRichContentPageKey(selectedVariant?.id ?? null, rawSelectedPageId)] ??
        resolveServerIdMapping(rawSelectedPageId, richContentIdMappings));
  const selectedPage = pages.find((page) => page.id === selectedPageId);
  if ((selectedPageId || pages.length) && !selectedPage) setSelectedPageId(pages[0]?.id);
  const [renamingPageId, setRenamingPageId] = React.useState<string | null>(null);
  // A rename in progress names a page by raw id; after a variant switch that
  // id can address a DIFFERENT page in the new variant. Close the rename
  // instead of letting it carry over.
  React.useEffect(() => setRenamingPageId(null), [selectedVariantId]);
  const [confirmingDeletePage, setConfirmingDeletePage] = React.useState<Page | null>(null);
  const [pagesExpanded, setPagesExpanded] = React.useState(false);
  const showPageList =
    pages.length > 1 || selectedPage?.title || renamingPageId != null || product.native_type === "commission";
  const [insertMenuState, setInsertMenuState] = React.useState<"open" | "inputs" | null>(null);
  // Page identity is scope + id: two variants' pages can share a raw id
  // before save reconciliation, so raw-id keys miss same-id variant switches.
  const selectedScopedPageKey =
    selectedPageId == null ? undefined : scopedRichContentPageKey(selectedVariant?.id ?? null, selectedPageId);
  const initialValue = React.useMemo(() => selectedPage?.description ?? "", [selectedScopedPageKey]);

  const onSelectFiles = (ids: string[]) => {
    if (!editor) return;
    const insertAt = getInsertAtFromSelection(editor.state.selection);
    if (ids.length > 1) {
      const fileEmbedSchema = assertDefined(editor.view.state.schema.nodes[FileEmbed.name]);
      editor.commands.insertFileEmbedGroup({
        content: ids.map((id) => fileEmbedSchema.create({ id, uid: GuidGenerator.generate() })),
        pos: insertAt,
      });
    } else if (ids[0]) {
      editor.commands.insertContentAt(insertAt, {
        type: FileEmbed.name,
        attrs: { id: ids[0], uid: GuidGenerator.generate() },
      });
      // insertContentAt parks the selection on the node it inserted, and the next pick would
      // then insert above it.
      const { selection } = editor.state;
      if (selection instanceof NodeSelection)
        editor.view.dispatch(
          editor.state.tr.setSelection(
            selectionAfterInsertedNode(editor.state.doc, selection.from + selection.node.nodeSize),
          ),
        );
    }
  };
  const uploader = assertDefined(useEvaporateUploader());
  const s3UploadConfig = useS3UploadConfig();
  // An over-budget pick keeps the original File handle (see snapshotPickedFiles), and
  // Evaporate re-slices that handle for every part, so the toolbar input can only be
  // reset once each upload from the pick has completed or been cancelled.
  const pendingFileInputResetRef = React.useRef<{ picked: File[]; uploadIds: Set<string> } | null>(null);
  const [fileInputHeld, setFileInputHeld] = React.useState(false);
  const fileInputHeldRef = React.useRef(false);
  const holdFileInput = (held: boolean) => {
    fileInputHeldRef.current = held;
    setFileInputHeld(held);
  };
  // A retry pick over the snapshot budget keeps its original handle, so its input is held here
  // until the upload settles, after the row has already swapped in a fresh input.
  const heldRetryInputsRef = React.useRef(new Map<string, HTMLInputElement>());
  const settleFileInputUpload = (fileId: string) => {
    heldRetryInputsRef.current.delete(fileId);
    const pending = pendingFileInputResetRef.current;
    if (!pending?.uploadIds.delete(fileId) || pending.uploadIds.size > 0) return;
    pendingFileInputResetRef.current = null;
    holdFileInput(false);
    const input = fileInputRef.current;
    if (input && fileListMatchesPickedFiles(input.files, pending.picked)) input.value = "";
  };
  const pickedFileFields = (file: File) => {
    const extension = FileUtils.getFileExtension(file.name).toUpperCase();
    return {
      display_name: FileUtils.getFileNameWithoutExtension(file.name),
      extension,
      file_size: file.size,
      is_pdf: extension === "PDF",
      is_streamable: FileUtils.isFileExtensionStreamable(extension),
    };
  };
  // Returns the new status and whether Evaporate accepted the file. A rejected file is marked
  // failed right away so its row offers "Upload again" instead of sitting at 0%.
  const startUpload = (id: string, file: File) => {
    const { s3key, fileUrl } = s3UploadConfig.generateS3KeyForUpload(id, file.name);
    const fileStatus: FileEntry["status"] = {
      type: "unsaved",
      uploadStatus: { type: "uploading", progress: { percent: 0, bitrate: 0 } },
      url: URL.createObjectURL(file),
    };
    const status = uploader.scheduleUpload({
      cancellationKey: `file_${id}`,
      name: s3key,
      file,
      mimeType: getMimeType(file.name),
      onComplete: () => {
        fileStatus.uploadStatus = { type: "uploaded" };
        updateProduct((product) => {
          product.files = [...product.files];
        });
        settleFileInputUpload(id);
      },
      onError: () => {
        uploader.cancelUpload(`file_${id}`);
        fileStatus.uploadStatus = { type: "failed" };
        updateProduct((product) => {
          product.files = [...product.files];
        });
        showAlert(`Could not upload ${file.name}. Select "Upload again" on the file to retry.`, "error");
        settleFileInputUpload(id);
      },
      onProgress: (progress) => {
        fileStatus.uploadStatus = { type: "uploading", progress };
        updateProduct((product) => {
          product.files = [...product.files];
        });
      },
    });
    const scheduled = typeof status !== "string";
    if (!scheduled) {
      // status contains error string if any, otherwise index of file in array
      showAlert(status, "error");
      fileStatus.uploadStatus = { type: "failed" };
    }
    return { fileUrl, fileStatus, scheduled };
  };
  const newFileEntry = (id: string, file: File, upload: ReturnType<typeof startUpload>): FileEntry => ({
    ...pickedFileFields(file),
    description: null,
    pdf_stamp_enabled: false,
    hide_kindle_and_read_buttons: false,
    stream_only: false,
    is_transcoding_in_progress: false,
    id,
    subtitle_files: [],
    url: upload.fileUrl,
    status: upload.fileStatus,
    thumbnail: null,
  });
  const uploadFiles = (files: File[]) => {
    const scheduledIds: string[] = [];
    const fileEntries = files.map((file) => {
      const id = FileUtils.generateGuid();
      const upload = startUpload(id, file);
      if (upload.scheduled) scheduledIds.push(id);
      return newFileEntry(id, file, upload);
    });
    updateProduct({ files: [...product.files, ...fileEntries] });
    onSelectFiles(fileEntries.map((file) => file.id));
    return scheduledIds;
  };
  const productRef = useRefToLatest(product);
  // Keeps the file id, so every embed of the failed file stays where the seller put it.
  const retryUpload = (fileId: string, input: HTMLInputElement) => {
    const picked = input.files?.[0];
    if (!picked) return;
    void snapshotPickedFiles([picked])
      .then(([file = picked]) => {
        const failed = productRef.current.files.find((existing) => existing.id === fileId);
        // Removed while the pick was being copied.
        if (failed?.status.type !== "unsaved" || failed.status.uploadStatus.type !== "failed") return;
        URL.revokeObjectURL(failed.status.url);
        const upload = startUpload(fileId, file);
        if (upload.scheduled && file === picked) heldRetryInputsRef.current.set(fileId, input);
        // A fresh entry: settings made for the old file, such as an ISBN, may not fit the new file type.
        updateProduct((product) => {
          product.files = product.files.map((existing) =>
            existing.id === fileId
              ? { ...newFileEntry(fileId, file, upload), description: existing.description }
              : existing,
          );
        });
      })
      .catch((error: unknown) => {
        showAlert(error instanceof Error ? error.message : "Could not read the selected file.", "error");
      });
  };
  const fileInputRef = React.useRef<HTMLInputElement>(null);
  // A held input used to swallow the pick with no request, no row and no message, so the
  // seller had no way to learn why their file never appeared (gp#5601). Say it instead.
  const fileInputHeldNotice = "Wait for the files from your last pick to finish uploading, then pick this file again.";
  const openToolbarFileInput = () => {
    if (fileInputHeldRef.current || pendingFileInputResetRef.current) {
      showAlert(fileInputHeldNotice, "warning");
      return;
    }
    fileInputRef.current?.click();
  };
  const uploadFileInput = (input: HTMLInputElement) => {
    if (!input.files?.length) return;
    // A second pick replaces this input's FileList; Chromium can revoke the
    // original handles an in-flight over-budget upload still needs.
    if (fileInputHeldRef.current || pendingFileInputResetRef.current) {
      showAlert(fileInputHeldNotice, "warning");
      return;
    }
    const picked = [...input.files];
    holdFileInput(true);
    void snapshotPickedFiles(picked)
      .then((files) => {
        const uploadIds = uploadFiles(files);
        if (!fileListMatchesPickedFiles(input.files, picked)) {
          holdFileInput(false);
          return;
        }
        // With no scheduled upload left, nothing holds the original handles and an
        // immediate reset is safe.
        if (canResetFileInputAfterSnapshot(picked, files) || uploadIds.length === 0) {
          input.value = "";
          holdFileInput(false);
        } else pendingFileInputResetRef.current = { picked, uploadIds: new Set(uploadIds) };
      })
      .catch((error: unknown) => {
        holdFileInput(false);
        showAlert(error instanceof Error ? error.message : "Could not read the selected file.", "error");
      });
  };

  const fileEmbedGroupConfig = useRefToLatest({
    productId: id,
    variantId: selectedVariantId,
    prepareDownload: save,
    filesById,
  });
  const fileEmbedConfig = useRefToLatest<FileEmbedConfig>({
    filesById,
    onUploadCancelled: settleFileInputUpload,
    onRetryUpload: retryUpload,
  });
  const uploadFilesRef = useRefToLatest(uploadFiles);
  const contentEditorExtensions = extensions(id, [
    FileEmbedGroup.configure({ getConfig: () => fileEmbedGroupConfig.current }),
    FileEmbed.configure({ getConfig: () => fileEmbedConfig.current }),
    ExternalMediaFileEmbed.configure({ displaySettingsEnabled: mediaEmbedDisplaySettingsEnabled ?? false }),
  ]);
  const editor = useRichTextEditor({
    ariaLabel: "Content editor",
    initialValue,
    editable: true,
    extensions: contentEditorExtensions,
    onInputNonImageFiles: (files) => uploadFilesRef.current(files),
  });
  const removedFileEmbedIds = removedFileEmbedIdsForPage(selectedPage, richContentRemovedFileEmbedIds);
  // Which page the mounted doc actually belongs to (see updateContentRef).
  // Queued after useRichTextEditor's reset microtask (hook order), and set
  // only after a SUCCESSFUL reset: a failed reset leaves the wrong doc
  // mounted, so writes stay blocked and the seller gets an explicit error.
  const editorContentPageKeyRef = React.useRef<string | undefined | typeof EDITOR_CONTENT_PENDING>(
    EDITOR_CONTENT_PENDING,
  );
  React.useEffect(() => {
    // Invalidate synchronously: the mounted doc no longer matches the
    // selection until the paired reset lands — a switch-back to the key the
    // ref still holds must not inherit the old match.
    editorContentPageKeyRef.current = EDITOR_CONTENT_PENDING;
    queueMicrotask(() => {
      if (!editor) return;
      if (lastContentResetFailed(editor)) {
        showAlert("This page's content could not be displayed. Reload the page before editing it.", "error");
        return;
      }
      editorContentPageKeyRef.current = selectedScopedPageKey;
    });
  }, [selectedScopedPageKey, editor]);
  React.useEffect(() => {
    // Runs again for every new editor, so only ids no product file has still need it: a save renames
    // its files in the same commit, and a library file pasted, or picked again while its copy here is
    // attached, keeps its own id.
    if (editor)
      reconcileMountedEditorFileEmbedIds(
        editor,
        Object.fromEntries(Object.entries(fileIdMappings).filter(([fileId]) => !filesById.has(fileId))),
      );
  }, [editor, fileIdMappings]);
  const savedThisSessionFileIds = React.useMemo(() => new Set(Object.values(fileIdMappings)), [fileIdMappings]);
  // A file restored while its deleting save ran is stored anew by the next save, so its first id can
  // map through several copies before one is deleted. The walk stops at a file the product still has.
  const mapsToDeletedFile = (fileId: string) => {
    const seen = new Set([fileId]);
    for (let id = fileIdMappings[fileId]; id !== undefined && !seen.has(id); id = fileIdMappings[id]) {
      if (deletedFileIds.has(id)) return true;
      if (filesById.has(id)) return false;
      seen.add(id);
    }
    return false;
  };
  React.useEffect(() => {
    if (editor && removedFileEmbedIds?.length) {
      // A save can remove a legacy file node from product state while this
      // TipTap instance still holds the submitted document. Reconcile that
      // mounted document from the explicit save response; a broad prop-sync
      // effect could overwrite text the seller typed while the request ran.
      reconcileMountedEditorFileEmbeds(editor, removedFileEmbedIds);
    }
  }, [editor, removedFileEmbedIds]);
  const updateContentRef = useRefToLatest((transaction?: Transaction | null) => {
    if (!editor) return;
    // Mounted doc still belongs to the previous page during the switch window
    // (gp#1943); skip rather than misfile it under the newly selected page.
    if (editorContentPageKeyRef.current !== selectedScopedPageKey) return;

    // Correctly set the IDs of the file embeds copied from another product
    const fragment = DOMSerializer.fromSchema(editor.schema).serializeFragment(editor.state.doc.content);
    // Undo can restore a block under the id its file had before a save mapped it. A block pasted from
    // another product (it carries a url) keeps that product's id, and a save renames the product files
    // it maps, so neither mapping is followed.
    const pastedFileIds = new Set(
      Array.from(fragment.querySelectorAll("file-embed[url]"), (node) => node.getAttribute("id"))
        // A drag leaves a url as well, so only a file the library lists counts as pasted.
        .filter((id) => existingFiles.some((file) => file.id === id)),
    );
    const isDeletedFileId = (fileId: string) =>
      deletedFileIds.has(fileId) || (!filesById.has(fileId) && !pastedFileIds.has(fileId) && mapsToDeletedFile(fileId));
    // A block for a file a save deleted is taken back below, so it must not resolve to another file
    // with the same url and reach the page content.
    for (const node of fragment.querySelectorAll("file-embed"))
      if (isDeletedFileId(node.getAttribute("id") ?? "")) node.remove();
    const newFiles: FileEntry[] = resolveCopiedFileEmbeds(fragment, filesById, existingFiles);
    if (newFiles.length > 0) {
      updateProduct({ files: [...product.files.filter((f) => !newFiles.includes(f)), ...newFiles] });
    }
    const description = generateJSON(
      new XMLSerializer().serializeToString(fragment),
      baseEditorOptions(contentEditorExtensions).extensions,
    );

    if (selectedPage) setPages(pages.map((page) => (page === selectedPage ? { ...page, description } : page)));
    else addPage(description);

    if (!transaction?.docChanged) return;
    const embedChanges = fileEmbedChanges(transaction.before, transaction.doc);
    if (embedChanges.deleted.size > 0 || embedChanges.inserted.size > 0)
      updateProduct((current) => {
        current.files = reconcileFileRemovalsWithEmbeds(current, embedChanges, savedThisSessionFileIds);
      });
    const deletedFileEmbedIds = [...embedChanges.inserted].filter(isDeletedFileId);
    if (deletedFileEmbedIds.length > 0) {
      // Queued: this runs inside the editor's own update.
      queueMicrotask(() => reconcileMountedEditorFileEmbeds(editor, deletedFileEmbedIds));
      updateProduct((current) => {
        for (const fileId of deletedFileEmbedIds) {
          current.rich_content = withoutFileEmbeds(current.rich_content, fileId);
          withoutFileEmbedsFromVariants(current.variants, fileId);
        }
      });
      showAlert("This file was deleted from the product when you saved. Upload it again to add it back.", "warning");
    }
  });
  const handleCreatePageClick = () => {
    setPagesExpanded(true);
    setRenamingPageId((pages.length > 1 || selectedPage?.title ? addPage() : (selectedPage ?? addPage())).id);
  };
  React.useEffect(() => {
    if (!editor) return;

    const updateContent = ({ transaction }: { transaction?: Transaction | null }) =>
      updateContentRef.current(transaction);
    editor.on("update", updateContent);
    editor.on("blur", updateContent);
    return () => {
      editor.off("update", updateContent);
      editor.off("blur", updateContent);
    };
  }, [editor]);

  // A page whose stored doc the schema refuses must degrade to a plain page
  // entry, not crash the whole tab at render — the guarded editor reset is
  // what surfaces the failure when the page is selected.
  const parsedPageDescription = (mountedEditor: Editor, page: Page) => {
    try {
      return mountedEditor.schema.nodeFromJSON(page.description);
    } catch {
      return null;
    }
  };

  const findPageWithNode = (type: string) =>
    editor &&
    pages.find((page) => {
      const description = parsedPageDescription(editor, page);
      // Unparseable page: scan the raw JSON instead. Answering "not present"
      // here would let single-instance nodes (the license key) be inserted a
      // second time on a healthy page.
      if (!description) return rawDocContainsNode(page.description, type);
      return findChildren(description, (node) => node.type.name === type).length > 0;
    });

  const pageIcons = React.useMemo(
    () =>
      new Map(
        editor
          ? pages.map((page) => {
              const description = parsedPageDescription(editor, page);
              return [
                page.id,
                generatePageIcon({
                  hasLicense: description
                    ? findChildren(description, (node) => node.type.name === LicenseKey.name).length > 0
                    : false,
                  fileIds: description
                    ? findChildren(description, (node) => node.type.name === FileEmbed.name).map(({ node }) =>
                        String(node.attrs.id),
                      )
                    : [],
                  allFiles: product.files,
                }),
              ] as const;
            })
          : [],
      ),
    [pages],
  );

  const onInsertPosts = () => {
    if (!editor) return;
    if (selectedPage?.description && editor.$node(Posts.name)) {
      showAlert("You can't insert a list of posts more than once per page", "error");
    } else {
      editor.chain().focus().insertPosts({}).run();
    }
  };

  const onInsertLicense = () => {
    const pageWithLicense = findPageWithNode(LicenseKey.name);
    if (pageWithLicense) {
      showAlert(
        pages.length > 1
          ? `The license key has already been added to "${titleWithFallback(pageWithLicense.title)}"`
          : product.variants.length > 1
            ? `You can't insert more than one license key per ${product.native_type === "membership" ? "tier" : "version"}`
            : "You can't insert more than one license key",
        "error",
      );
    } else {
      editor?.chain().focus().insertLicenseKey({}).run();
    }
  };

  const [showInsertPostModal, setShowInsertPostModal] = React.useState(false);
  const [addingButton, setAddingButton] = React.useState<{ label: string; url: string } | null>(null);
  const [showEmbedModal, setShowEmbedModal] = React.useState(false);
  const [selectingExistingFiles, setSelectingExistingFiles] = React.useState<{
    selected: ExistingFileEntry[];
    query: string;
    isLoading?: boolean;
  } | null>(null);
  const filteredExistingFiles = React.useMemo(() => {
    if (!selectingExistingFiles) return [];
    const regex = new RegExp(escapeRegExp(selectingExistingFiles.query), "iu");
    return existingFiles.filter((file) => regex.test(file.display_name));
  }, [existingFiles, selectingExistingFiles?.query]);

  // On no page means no embed to strip: the removed status alone puts the file in deleted_ids.files.
  const unplacedFiles = React.useMemo(
    () => filesOnNoPage(product, savedThisSessionFileIds),
    [product, savedThisSessionFileIds],
  );
  const removeProductFile = (fileId: string) =>
    updateProduct((product) => {
      product.files = markFileRemoved(product.files, fileId);
    });

  const fetchLatestExistingFiles = async () => {
    try {
      const [response] = await Promise.all([
        request({
          method: "GET",
          url: Routes.internal_product_existing_product_files_path(uniquePermalink),
          accept: "json",
        }),
        // Enforce minimum loading time to prevent jarring spinner flicker UX on fast connections
        new Promise((resolve) => setTimeout(resolve, 250)),
      ]);
      if (!response.ok) throw new ResponseError();
      const parsedResponse = cast<{ existing_files: ExistingFileEntry[] }>(await response.json());
      setExistingFiles(parsedResponse.existing_files);
    } catch (error) {
      assertResponseError(error);
      showAlert(error.message, "error");
    } finally {
      setSelectingExistingFiles((state) => (state ? { ...state, isLoading: false } : null));
    }
  };

  const addDropboxFiles = (files: ResponseDropboxFile[]) => {
    updateProduct((product) => {
      const [updatedFiles, nonModifiedFiles] = partition(product.files, (file) =>
        files.some(({ external_id }) => file.id === external_id),
      );
      product.files = [
        ...nonModifiedFiles,
        ...files.map((file) => {
          const existing = updatedFiles.find(({ id }) => id === file.external_id);
          const extension = FileUtils.getFileExtension(file.name).toUpperCase();
          return {
            display_name: existing?.display_name ?? FileUtils.getFileNameWithoutExtension(file.name),
            extension,
            description: existing?.description ?? null,
            file_size: file.bytes,
            is_pdf: extension === "PDF",
            pdf_stamp_enabled: false,
            hide_kindle_and_read_buttons: false,
            is_streamable: FileUtils.isFileNameStreamable(file.name),
            stream_only: false,
            is_transcoding_in_progress: false,
            id: file.external_id,
            subtitle_files: [],
            url: file.s3_url,
            status: { type: "dropbox", externalId: file.external_id, uploadState: file.state } as const,
            thumbnail: existing?.thumbnail ?? null,
          };
        }),
      ];
    });
  };
  const uploadFromDropbox = () => {
    const uploadFiles = async (files: DropboxFile[]) => {
      for (const file of files) {
        try {
          const response = await uploadDropboxFile(uniquePermalink, file);
          addDropboxFiles([response.dropbox_file]);
          setTimeout(() => onSelectFiles([response.dropbox_file.external_id]), 100);
        } catch (error) {
          assertResponseError(error);
          showAlert(error.message, "error");
        }
      }
    };
    // hack for use in E2E tests
    if (window.___dropbox_files_picked) {
      void uploadFiles(window.___dropbox_files_picked);
      window.___dropbox_files_picked = null;
      return;
    }
    window.Dropbox.choose({ linkType: "direct", multiselect: true, success: (files) => void uploadFiles(files) });
  };
  React.useEffect(() => {
    const interval = setInterval(
      () => void fetchDropboxFiles(uniquePermalink).then(({ dropbox_files }) => addDropboxFiles(dropbox_files)),
      10000,
    );
    return () => clearInterval(interval);
  }, [editor]);

  const [showUpsellModal, setShowUpsellModal] = React.useState(false);
  const [fileActionResult, setFileActionResult] = React.useState<FileActionResult | null>(null);
  const [showReviewModal, setShowReviewModal] = React.useState(false);
  const [copyFromOpen, setCopyFromOpen] = React.useState(false);

  const variantsWithContent = selectedVariant
    ? product.variants.filter((v) => v.id !== selectedVariant.id && v.rich_content.length > 0)
    : [];

  const copyContentFromVariant = (sourceVariantId: string) => {
    const source = product.variants.find((v) => v.id === sourceVariantId);
    if (!source) return;
    const cloned = copyRichContentPages(source.rich_content, () => GuidGenerator.generate());
    // Replacing this variant's pages deletes the current ones — record that the
    // seller confirmed it (the copy-from-version dialog) for the server-side guard.
    confirmPageRemovals(pages);
    setPages(cloned);
    if (cloned[0]) setSelectedPageId(cloned[0].id);
    setCopyFromOpen(false);
  };

  const onInsertUpsell = (product: Product, variant: ProductOption | null, discount: InputtedDiscount | null) => {
    if (!editor) return;

    editor
      .chain()
      .focus()
      .insertUpsellCard({
        productId: product.id,
        variantId: variant?.id || null,
        discount: discount
          ? discount.type === "cents"
            ? { type: "fixed", cents: discount.value ?? 0 }
            : { type: "percent", percents: discount.value ?? 0 }
          : null,
      })
      .run();
    setShowUpsellModal(false);
  };

  const onInsertReviews = (reviewIds: string[]) => {
    if (!editor) return;
    for (const reviewId of reviewIds) {
      editor.chain().focus().insertReviewCard({ reviewId }).run();
    }
    setShowReviewModal(false);
  };

  const onInsertMoreLikeThis = () => {
    if (!editor) return;
    if (selectedPage?.description && editor.$node(MoreLikeThis.name)) {
      showAlert("You can't insert a More like this block more than once per page", "error");
    } else {
      editor
        .chain()
        .focus()
        .insertContent({ type: "moreLikeThis", attrs: { productId: id } })
        .run();
    }
  };

  const onInsertButton = () => {
    if (!editor) return;
    if (!addingButton) return;

    const href = validateUrl(addingButton.url);
    if (!href) return showAlert("Please enter a valid URL.", "error");
    editor
      .chain()
      .focus()
      .insertContent({
        type: "button",
        attrs: { href },
        content: [{ type: "text", text: addingButton.label || href || "" }],
      })
      .run();
    setAddingButton(null);
  };

  return (
    <>
      <input
        ref={fileInputRef}
        type="file"
        name="file"
        className="sr-only"
        multiple
        disabled={fileInputHeld}
        onChange={(e) => uploadFileInput(e.target)}
      />
      <div className="max-sm:min-h-screen sm:h-full md:flex md:flex-col">
        {fileActionResult ? (
          <div className="p-4 md:px-8">
            <Alert role="status" variant={fileActionResult.status}>
              <div className="flex flex-1 items-start gap-2">
                <span className="flex-1">{fileActionResult.message}</span>
                <button
                  type="button"
                  aria-label="Dismiss"
                  className="relative flex size-[1lh] shrink-0 cursor-pointer items-center justify-center text-muted all-unset before:absolute before:-inset-2 before:content-[''] hover:text-primary"
                  onClick={() => setFileActionResult(null)}
                >
                  <X className="size-4" />
                </button>
              </div>
            </Alert>
          </div>
        ) : null}
        {webBuildPlayerEnabled ? <VersionHistory open={webAppHistoryOpen} onOpenChange={setWebAppHistoryOpen} /> : null}
        {hasWebBuilds && !hasLiveBuildFile(product) ? (
          <div className="p-4 md:px-8">
            <Alert role="status" variant="info">
              Your web app is not in this product's content yet.{" "}
              <LinkButton onClick={() => setWebAppHistoryOpen(true)}>Open version history</LinkButton>
            </Alert>
          </div>
        ) : null}
        {unplacedFiles.length > 0 ? (
          <div className="p-4 md:px-8">
            <Alert role="status" variant="info">
              <p>
                {unplacedFiles.length === 1 ? "This file is" : "These files are"} attached to this product but not on
                any page.
              </p>
              <ul className="m-0 mt-2 grid list-none gap-2 p-0">
                {unplacedFiles.map((file) => (
                  <li key={file.id} className="flex flex-wrap items-baseline gap-x-4 gap-y-1">
                    <strong className="break-all">{file.display_name}</strong>
                    <span className="flex gap-4">
                      <LinkButton
                        aria-label={`Add ${file.display_name} to this page`}
                        onClick={() => onSelectFiles([file.id])}
                      >
                        Add to page
                      </LinkButton>
                      <LinkButton
                        aria-label={`Remove ${file.display_name} from this product`}
                        onClick={() => removeProductFile(file.id)}
                      >
                        Remove
                      </LinkButton>
                    </span>
                  </li>
                ))}
              </ul>
            </Alert>
          </div>
        ) : null}
        {editor ? (
          <RichTextEditorToolbar
            color="ghost"
            className="border-b border-border px-8"
            editor={editor}
            productId={id}
            custom={
              <>
                <LinkMenuItem editor={editor} />
                <PopoverMenuItem name="Upload files" icon={<ArrowFromBottomStroke pack="filled" className="size-5" />}>
                  <FileUploadMenu
                    existingFiles={existingFiles}
                    onEmbedMedia={() => setShowEmbedModal(true)}
                    onClickComputerFiles={openToolbarFileInput}
                    onSelectExistingFiles={() => {
                      setSelectingExistingFiles({ selected: [], query: "", isLoading: true });
                      void fetchLatestExistingFiles();
                    }}
                    onUploadFromDropbox={uploadFromDropbox}
                    onAddWebApp={webBuildPlayerEnabled ? () => setWebAppHistoryOpen(true) : null}
                  />
                </PopoverMenuItem>
                <DisableDownloadsForAllFiles onResult={setFileActionResult} />
                <StampAllPdfs onResult={setFileActionResult} />
                {selectingExistingFiles ? (
                  <Modal
                    open
                    onClose={() => setSelectingExistingFiles(null)}
                    title="Select existing product files"
                    footer={
                      <>
                        <Button onClick={() => setSelectingExistingFiles(null)}>Cancel</Button>
                        <Button
                          color="primary"
                          onClick={() => {
                            // A file no page shows goes back as itself. Any other attached file is a
                            // deliberate re-attach: a fresh client id makes the server create a
                            // second row, where the row's own id would resolve to the first.
                            const existingIds = new Set(product.files.map((file) => file.id));
                            const placeableIds = new Set([
                              ...product.files.filter((file) => file.status.type === "removed").map((file) => file.id),
                              ...unplacedFiles.map((file) => file.id),
                            ]);
                            // So is a library file whose copy here a save deleted: under its own id, it
                            // would read as that deleted copy.
                            const selected = selectingExistingFiles.selected.map((file) =>
                              (existingIds.has(file.id) && !placeableIds.has(file.id)) || mapsToDeletedFile(file.id)
                                ? { ...file, id: FileUtils.generateGuid() }
                                : file,
                            );
                            updateProduct({
                              files: [...product.files, ...selected.filter((file) => !existingIds.has(file.id))],
                            });
                            onSelectFiles(selected.map((file) => file.id));
                            setSelectingExistingFiles(null);
                          }}
                        >
                          Select
                        </Button>
                      </>
                    }
                  >
                    <div className="flex flex-col gap-4">
                      <Input
                        type="text"
                        placeholder="Find your files"
                        value={selectingExistingFiles.query}
                        onChange={(evt) =>
                          setSelectingExistingFiles({ ...selectingExistingFiles, query: evt.target.value })
                        }
                      />
                      <Rows
                        className="overflow-auto"
                        role="listbox"
                        style={{ maxHeight: "20rem", textAlign: "initial" }}
                      >
                        {selectingExistingFiles.isLoading ? (
                          <div className="flex min-h-40 justify-center">
                            <LoadingSpinner className="size-8" />
                          </div>
                        ) : (
                          filteredExistingFiles.map((file) => (
                            <Row key={file.id} role="option" className="cursor-pointer" asChild>
                              <Label>
                                <RowContent>
                                  <FileKindIcon extension={file.extension} />
                                  <div className="flex-1">
                                    <h4>{file.display_name}</h4>
                                    <span>{`${file.attached_product_name || "N/A"} (${FileUtils.getFullFileSizeString(file.file_size ?? 0)})`}</span>
                                  </div>
                                  <Checkbox
                                    checked={selectingExistingFiles.selected.includes(file)}
                                    onChange={() => {
                                      setSelectingExistingFiles({
                                        ...selectingExistingFiles,
                                        selected: selectingExistingFiles.selected.includes(file)
                                          ? selectingExistingFiles.selected.filter((id) => id !== file)
                                          : [...selectingExistingFiles.selected, file],
                                      });
                                    }}
                                    className="ml-auto"
                                  />
                                </RowContent>
                              </Label>
                            </Row>
                          ))
                        )}
                      </Rows>
                    </div>
                  </Modal>
                ) : null}

                <Modal open={showEmbedModal} onClose={() => setShowEmbedModal(false)} title="Embed media">
                  <p>Paste a video link or upload images or videos.</p>
                  <Tabs variant="buttons">
                    <Tab isSelected aria-controls={`${uid}-embed-tab`} asChild>
                      <button type="button">
                        <LinkIcon className="size-5" />
                        <h4>Embed link</h4>
                      </button>
                    </Tab>
                    <Tab isSelected={false} asChild>
                      <Label>
                        <input
                          className="sr-only"
                          type="file"
                          accept="image/*,video/*"
                          multiple
                          onChange={(e) => {
                            if (!e.target.files) return;
                            const picked = [...e.target.files];
                            const input = e.target;
                            void snapshotPickedFiles(picked)
                              .then((files) => {
                                const [images, nonImages] = partition(files, (file: File) => isLikelyImageFile(file));
                                uploadImages({ view: editor.view, files: images, imageSettings });
                                uploadFiles(nonImages);
                                if (
                                  fileListMatchesPickedFiles(input.files, picked) &&
                                  canResetFileInputAfterSnapshot(picked, files)
                                )
                                  input.value = "";
                                setShowEmbedModal(false);
                              })
                              .catch((error: unknown) => {
                                showAlert(
                                  error instanceof Error ? error.message : "Could not read the selected file.",
                                  "error",
                                );
                              });
                          }}
                        />
                        <ArrowUp pack="filled" className="size-5" />
                        <h4>Upload</h4>
                      </Label>
                    </Tab>
                  </Tabs>
                  <div id={`${uid}-embed-tab`}>
                    <EmbedMediaForm
                      type="embed"
                      onClose={() => setShowEmbedModal(false)}
                      onEmbedReceived={(embed) => {
                        insertMediaEmbed(editor, embed);
                        setShowEmbedModal(false);
                      }}
                    />
                  </div>
                </Modal>
                <div
                  role="separator"
                  aria-orientation="vertical"
                  className="m-2 hidden border-r border-solid border-muted sm:flex"
                />
                <Popover
                  open={insertMenuState != null}
                  onOpenChange={(open) => setInsertMenuState(open ? "open" : null)}
                >
                  <PopoverTrigger className="rounded px-2 py-1 all-unset hover:bg-active-bg">
                    Insert <ChevronDown className="size-5" />
                  </PopoverTrigger>
                  <PopoverContent sideOffset={4} className="border-0 p-0 shadow-none">
                    <Menu onClick={() => setInsertMenuState(null)}>
                      {insertMenuState === "inputs" ? (
                        <>
                          <MenuItem
                            onClick={(e) => {
                              e.stopPropagation();
                              setInsertMenuState("open");
                            }}
                          >
                            <ChevronLeft className="size-5" />
                            <span>Back</span>
                          </MenuItem>
                          <MenuItem onClick={() => editor.chain().focus().insertShortAnswer({}).run()}>
                            <FileDetail className="size-5" />
                            <span>Short answer</span>
                          </MenuItem>
                          <MenuItem onClick={() => editor.chain().focus().insertLongAnswer({}).run()}>
                            <FileDetail className="size-5" />
                            <span>Long answer</span>
                          </MenuItem>
                          <MenuItem onClick={() => editor.chain().focus().insertFileUpload({}).run()}>
                            <FolderPlus className="size-5" />
                            <span>Upload file</span>
                          </MenuItem>
                        </>
                      ) : (
                        <>
                          <MenuItem onClick={() => setAddingButton({ label: "", url: "" })}>
                            <CursorClick className="size-5" />
                            <span>Button</span>
                          </MenuItem>
                          <MenuItem onClick={() => editor.chain().focus().setHorizontalRule().run()}>
                            <Minus className="size-5" />
                            <span>Divider</span>
                          </MenuItem>
                          <MenuItem
                            onClick={(e) => {
                              e.stopPropagation();
                              setInsertMenuState("inputs");
                            }}
                            className="flex items-center"
                          >
                            <Rename />
                            <span>Input</span>
                            <ChevronRight className="ml-auto size-5" />
                          </MenuItem>
                          <MenuItem onClick={onInsertMoreLikeThis}>
                            <Grid className="size-5" />
                            <span>More like this</span>
                          </MenuItem>
                          <MenuItem onClick={onInsertPosts}>
                            <FileDetail className="size-5" />
                            <span>List of posts</span>
                          </MenuItem>
                          <MenuItem onClick={onInsertLicense}>
                            <Key className="size-5" />
                            <span>License key</span>
                          </MenuItem>
                          <MenuItem onClick={() => setShowInsertPostModal(true)}>
                            <TwitterX pack="brands" className="size-5" />
                            <span>X post</span>
                          </MenuItem>
                          <MenuItem
                            onClick={(e) => {
                              e.stopPropagation();
                              setShowUpsellModal(true);
                            }}
                          >
                            <CartPlus className="size-5" />
                            <span>Upsell</span>
                          </MenuItem>
                          <MenuItem
                            onClick={(e) => {
                              e.stopPropagation();
                              setShowReviewModal(true);
                            }}
                          >
                            <Star pack="filled" className="size-5" />
                            <span>Review</span>
                          </MenuItem>
                        </>
                      )}
                    </Menu>
                  </PopoverContent>
                </Popover>
                <div
                  role="separator"
                  aria-orientation="vertical"
                  className="m-2 hidden border-r border-solid border-muted sm:flex"
                />
                <button
                  className="cursor-pointer rounded px-2 py-1 all-unset hover:bg-active-bg"
                  onClick={handleCreatePageClick}
                >
                  <Plus className="size-5" /> Page
                </button>
                {selectedPage ? (
                  <PageLayoutMenu
                    layout={selectedPage.layout}
                    onChange={(layout) =>
                      setPages(
                        pagesRef.current.map((existing) =>
                          existing === selectedPage ? { ...existing, layout } : existing,
                        ),
                      )
                    }
                  />
                ) : null}
              </>
            }
          />
        ) : null}
        <EpubNudge />
        <PageListLayout
          ref={scrollContainerRef}
          className="md:h-auto! md:flex-1"
          pageList={
            !isDesktop && !showPageList ? null : (
              <div className="flex flex-col gap-4">
                {showPageList ? (
                  <PageListContainer>
                    {/* Keep the summary outside Sortable so its raw child indices match the pages. */}
                    {isDesktop ? null : (
                      <PageListItem asChild className="tailwind-override text-left">
                        <button className="cursor-pointer all-unset" onClick={() => setPagesExpanded(!pagesExpanded)}>
                          <span className="flex-1">
                            <strong>Table of contents:</strong>{" "}
                            <span dir="auto">{titleWithFallback(selectedPage?.title)}</span>
                          </span>

                          {pagesExpanded ? <ChevronDown className="size-5" /> : <ChevronRight className="size-5" />}
                        </button>
                      </PageListItem>
                    )}
                    {isDesktop || pagesExpanded ? (
                      <ReactSortable
                        draggable="[role=tab]"
                        handle="[aria-grabbed]"
                        fallbackOnBody
                        tag={isDesktop ? PageList : "div"}
                        className={isDesktop ? undefined : "grid border-t [&>:first-child]:rounded-t-none"}
                        list={pages.map((page) => ({ ...page, id: page.id }))}
                        setList={reorderPages}
                      >
                        <>
                          {pages.map((page) => (
                            <PageTab
                              // Scoped key: PageTab's title editor never resets
                              // on prop changes, so same-id pages across
                              // variants need a remount.
                              key={scopedRichContentPageKey(selectedVariant?.id ?? null, page.id)}
                              page={page}
                              selected={page === selectedPage}
                              icon={pageIcons.get(page.id) ?? "text-only"}
                              dragging={!!page.chosen}
                              renaming={page.id === renamingPageId}
                              setRenaming={(renaming) => setRenamingPageId(renaming ? page.id : null)}
                              onClick={() => {
                                setSelectedPageId(page.id);
                                if (!isDesktop) setPagesExpanded(false);
                              }}
                              onUpdate={(title) =>
                                setPages(
                                  pagesRef.current.map((existing) =>
                                    existing.id === page.id ? { ...existing, title } : existing,
                                  ),
                                )
                              }
                              onDelete={() => setConfirmingDeletePage(page)}
                            />
                          ))}
                          {product.native_type === "commission" ? (
                            <WithTooltip
                              tip="Commission files will appear on this page upon completion"
                              position="bottom"
                            >
                              <PageTab
                                page={{
                                  id: "",
                                  title: "Downloads",
                                  description: {
                                    type: "doc",
                                    content: [],
                                  },
                                  updated_at: pages[0]?.updated_at ?? new Date().toString(),
                                }}
                                selected={false}
                                icon="mixed-files"
                                dragging={false}
                                renaming={false}
                                onClick={() => {}}
                                onUpdate={() => {}}
                                onDelete={() => {}}
                                setRenaming={() => {}}
                                disabled
                              />
                            </WithTooltip>
                          ) : null}
                          <PageListItem asChild className="tailwind-override text-left">
                            <button
                              className="add-page"
                              onClick={(e) => {
                                e.preventDefault();
                                handleCreatePageClick();
                              }}
                            >
                              <Plus className="size-5" />
                              <span className="flex-1">Add another page</span>
                            </button>
                          </PageListItem>
                        </>
                      </ReactSortable>
                    ) : null}
                  </PageListContainer>
                ) : null}
                {isDesktop ? (
                  <>
                    <Card>
                      <ReviewForm
                        permalink=""
                        purchaseId=""
                        review={null}
                        preview
                        className="flex flex-wrap items-center justify-between gap-4 p-4"
                      />
                    </Card>
                    <Card>
                      {product.native_type === "membership" ? (
                        <CardContent asChild details>
                          <Details>
                            <DetailsToggle chevronPosition="right" className="grow opacity-30" inert>
                              Membership
                            </DetailsToggle>
                          </Details>
                        </CardContent>
                      ) : null}
                      <CardContent asChild details>
                        <Details>
                          <DetailsToggle chevronPosition="right" className="grow opacity-30" inert>
                            Receipt
                          </DetailsToggle>
                        </Details>
                      </CardContent>
                      <CardContent asChild details>
                        <Details>
                          <DetailsToggle chevronPosition="right" className="grow opacity-30" inert>
                            Library
                          </DetailsToggle>
                        </Details>
                      </CardContent>
                    </Card>
                  </>
                ) : null}
              </div>
            )
          }
        >
          <NodeVisibilityProvider scrollRef={scrollContainerRef}>
            <div className="relative h-full flex-1">
              {editor?.isEmpty ? (
                <div className="pointer-events-none absolute inset-0 flex items-start">
                  <p className="flex flex-wrap items-center gap-1 text-muted">
                    <span>Enter the content you want to sell.</span>
                    <Popover>
                      <PopoverTrigger asChild>
                        <Button size="sm" className="pointer-events-auto">
                          Upload your files
                        </Button>
                      </PopoverTrigger>
                      <PopoverContent sideOffset={4} className="pointer-events-auto border-0 p-0 shadow-none">
                        <FileUploadMenu
                          existingFiles={existingFiles}
                          onEmbedMedia={() => setShowEmbedModal(true)}
                          onClickComputerFiles={openToolbarFileInput}
                          onSelectExistingFiles={() => {
                            setSelectingExistingFiles({ selected: [], query: "", isLoading: true });
                            void fetchLatestExistingFiles();
                          }}
                          onUploadFromDropbox={uploadFromDropbox}
                          onAddWebApp={webBuildPlayerEnabled ? () => setWebAppHistoryOpen(true) : null}
                        />
                      </PopoverContent>
                    </Popover>
                    {variantsWithContent.length > 0 ? (
                      <Button size="sm" className="pointer-events-auto" onClick={() => setCopyFromOpen(true)}>
                        Copy from another version
                      </Button>
                    ) : null}
                    <span>or start typing.</span>
                  </p>
                </div>
              ) : null}
              <EditorContent className="rich-text grid h-full flex-1" editor={editor} data-gumroad-ignore />
            </div>
          </NodeVisibilityProvider>
        </PageListLayout>
      </div>
      {confirmingDeletePage !== null ? (
        <Modal
          open
          onClose={() => setConfirmingDeletePage(null)}
          title="Delete page?"
          footer={
            <>
              <Button onClick={() => setConfirmingDeletePage(null)}>No, cancel</Button>
              <Button
                color="danger"
                onClick={() => {
                  if (!editor) return;
                  confirmPageRemovals([confirmingDeletePage]);
                  setPages(pages.filter((page) => page !== confirmingDeletePage));
                  setConfirmingDeletePage(null);
                }}
              >
                Yes, delete
              </Button>
            </>
          }
        >
          Are you sure you want to delete the page "{titleWithFallback(confirmingDeletePage.title)}"? Existing customers
          will lose access to this content. This action cannot be undone.
        </Modal>
      ) : null}
      {editor ? (
        <>
          <Modal open={showInsertPostModal} onClose={() => setShowInsertPostModal(false)} title="Insert X post">
            <EmbedMediaForm
              type="twitter"
              onClose={() => setShowInsertPostModal(false)}
              onEmbedReceived={(data) => {
                insertMediaEmbed(editor, data);
                setShowInsertPostModal(false);
              }}
            />
          </Modal>
          <Modal
            open={addingButton != null}
            onClose={() => setAddingButton(null)}
            title="Insert button"
            footer={
              <>
                <Button onClick={() => setAddingButton(null)}>Cancel</Button>
                <Button color="primary" onClick={onInsertButton}>
                  Insert
                </Button>
              </>
            }
          >
            <Input
              type="text"
              placeholder="Enter text"
              autoFocus={addingButton != null}
              value={addingButton?.label ?? ""}
              onChange={(el) => setAddingButton({ label: el.target.value, url: addingButton?.url ?? "" })}
              onKeyDown={(el) => {
                if (el.nativeEvent.isComposing || el.nativeEvent.keyCode === 229) return; // IME composition
                if (el.key === "Enter") onInsertButton();
              }}
            />
            <Input
              type="text"
              placeholder="Enter URL"
              value={addingButton?.url ?? ""}
              onChange={(el) => setAddingButton({ label: addingButton?.label ?? "", url: el.target.value })}
              onKeyDown={(el) => {
                if (el.nativeEvent.isComposing || el.nativeEvent.keyCode === 229) return; // IME composition
                if (el.key === "Enter") onInsertButton();
              }}
            />
          </Modal>
        </>
      ) : null}
      <UpsellSelectModal isOpen={showUpsellModal} onClose={() => setShowUpsellModal(false)} onInsert={onInsertUpsell} />
      {id ? (
        <TestimonialSelectModal
          isOpen={showReviewModal}
          onClose={() => setShowReviewModal(false)}
          onInsert={onInsertReviews}
          productId={id}
        />
      ) : null}
      <Modal
        open={copyFromOpen}
        onClose={() => setCopyFromOpen(false)}
        title="Copy content from another version"
        footer={<Button onClick={() => setCopyFromOpen(false)}>Cancel</Button>}
      >
        <p>Select a version to copy content from. This will replace any content in the current version.</p>
        <Rows role="listbox" className="overflow-auto" style={{ maxHeight: "20rem", textAlign: "initial" }}>
          {variantsWithContent.map((variant) => (
            <Row key={variant.id} role="option" className="cursor-pointer" asChild>
              <button type="button" onClick={() => copyContentFromVariant(variant.id)}>
                <RowContent>
                  <div className="flex-1">
                    <h4>{variant.name || "Untitled"}</h4>
                    <small className="block text-muted">
                      {variant.rich_content.length} {variant.rich_content.length === 1 ? "page" : "pages"}
                    </small>
                  </div>
                  <ChevronRight className="ml-auto size-5" />
                </RowContent>
              </button>
            </Row>
          ))}
        </Rows>
      </Modal>
    </>
  );
};

export const ContentTab = () => {
  const {
    id,
    awsKey,
    s3Url,
    currentSellerExternalId,
    product,
    updateProduct,
    uniquePermalink,
    variantIdMappings,
    licenseDeviceLimitHelpAvailable,
  } = useProductEditContext();
  const [rawSelectedVariantId, setSelectedVariantId] = React.useState(product.variants[0]?.id ?? null);
  // A successful save swaps the client-generated ids of variants created this
  // session for their canonical server ids — follow the mapping so the
  // selection keeps pointing at the same variant instead of silently falling
  // back to the product-level pages.
  const selectedVariantId =
    rawSelectedVariantId == null ? null : resolveServerIdMapping(rawSelectedVariantId, variantIdMappings);
  const [confirmingDiscardVariantContent, setConfirmingDiscardVariantContent] = React.useState(false);
  const selectedVariant = product.variants.find((variant) => variant.id === selectedVariantId);

  const setHasSameRichContent = (value: boolean) => {
    if (value) {
      updateProduct((product) => {
        product.has_same_rich_content_for_all_variants = true;
        const sourceVariant = product.variants.find((variant) => variant.id === selectedVariantId);
        const movedPages = !product.rich_content.length && sourceVariant ? sourceVariant.rich_content : [];
        const movedPageIds = new Set(movedPages.map(({ id }) => id));
        const discardedPageIds = product.variants.flatMap((variant) =>
          variant.rich_content.filter(({ id }) => !movedPageIds.has(id)).map(({ id }) => id),
        );
        if (!product.rich_content.length && sourceVariant) {
          product.rich_content = prepareRichContentPagesForMove(sourceVariant.rich_content, sourceVariant.id, null);
        }
        // Pages from versions other than the chosen source are a confirmed
        // discard. The chosen pages are a move: their provenance below becomes
        // a deletion only at save time, and an inverse toggle cancels it.
        if (discardedPageIds.length > 0)
          product.confirmed_removed_rich_content_ids = [
            ...(product.confirmed_removed_rich_content_ids ?? []),
            ...discardedPageIds,
          ];
        for (const variant of product.variants) variant.rich_content = [];
      });
    } else {
      updateProduct((product) => {
        product.has_same_rich_content_for_all_variants = false;
        const [firstVariant, ...restVariants] = product.variants;
        if (firstVariant) {
          firstVariant.rich_content = prepareRichContentPagesForMove(product.rich_content, null, firstVariant.id);
        }
        for (const variant of restVariants) variant.rich_content = [];
        product.rich_content = [];
      });
      if (product.variants[0]) setSelectedVariantId(product.variants[0].id);
    }
  };

  const { evaporateUploader, s3UploadConfig } = useConfigureEvaporate({
    aws_access_key_id: awsKey,
    s3_url: s3Url,
    // Keyed by the editing account, not `seller` (the owner): the signature endpoint checks current_seller.
    user_id: currentSellerExternalId,
  });

  const loadedPostsData = React.useRef(
    new Map<string | null, { posts: Post[]; total: number; next_page: number | null }>(),
  );
  const [loadingPostsCount, setLoadingPostsCount] = React.useState(0);
  const postsDataForEditingId = loadedPostsData.current.get(selectedVariantId);
  const fetchMorePosts = async (refresh?: boolean) => {
    const page = refresh ? 1 : postsDataForEditingId?.next_page;
    if (page === null) return;
    setLoadingPostsCount((count) => ++count);
    try {
      const response = await request({
        method: "GET",
        url: Routes.internal_product_product_posts_path(uniquePermalink, {
          params: { page: page ?? 1, variant_id: selectedVariantId },
        }),
        accept: "json",
      });
      if (!response.ok) throw new ResponseError();
      const parsedResponse = cast<{ posts: Post[]; total: number; next_page: number | null }>(await response.json());
      loadedPostsData.current.set(
        selectedVariantId,
        refresh
          ? parsedResponse
          : {
              posts: [...(postsDataForEditingId?.posts ?? []), ...parsedResponse.posts],
              total: parsedResponse.total,
              next_page: parsedResponse.next_page,
            },
      );
    } finally {
      setLoadingPostsCount((count) => --count);
    }
  };
  const postsContext = {
    posts: postsDataForEditingId?.posts || null,
    total: postsDataForEditingId?.total || 0,
    isLoading: loadingPostsCount > 0,
    hasMorePosts: postsDataForEditingId?.next_page !== null,
    fetchMorePosts,
    productPermalink: uniquePermalink,
  };

  const licenseInfo = {
    licenseKey: "6F0E4C97-B72A4E69-A11BF6C4-AF6517E7",
    // Seat-based licensing applies wherever a purchase quantity makes sense. Calls schedule
    // one slot per purchase, so a seat count would conflict with the booking flow.
    isMultiSeatLicense: product.native_type === "call" ? null : product.is_multiseat_license,
    seats: product.is_multiseat_license ? 5 : null,
    onIsMultiSeatLicenseChange: (value: boolean) => updateProduct({ is_multiseat_license: value }),
    deviceLimit: product.license_device_limit,
    deviceLimitHelpAvailable: licenseDeviceLimitHelpAvailable ?? false,
    onDeviceLimitChange: (value: number | null) => updateProduct({ license_device_limit: value }),
    productId: id,
  };

  return (
    <PostsProvider value={postsContext}>
      <LicenseProvider value={licenseInfo}>
        <EvaporateUploaderProvider value={evaporateUploader}>
          <S3UploadConfigProvider value={s3UploadConfig}>
            <Layout
              versionPicker={
                product.variants.length > 0 ? (
                  <ComboBox<Variant>
                    input={(props) => (
                      <InputGroup {...props} className="cursor-pointer py-3" aria-label="Select a version">
                        <span className="flex-1 truncate">
                          {selectedVariant && !product.has_same_rich_content_for_all_variants
                            ? `Editing: ${selectedVariant.name || "Untitled"}`
                            : "Editing: All versions"}
                        </span>
                        <ChevronDown className="size-5" />
                      </InputGroup>
                    )}
                    options={product.variants}
                    option={(item, props, index) => (
                      <>
                        <div
                          {...props}
                          onClick={(e) => {
                            props.onClick?.(e);
                            setSelectedVariantId(item.id);
                          }}
                          aria-selected={item.id === selectedVariantId}
                          inert={product.has_same_rich_content_for_all_variants}
                          className={classNames(
                            props.className,
                            product.has_same_rich_content_for_all_variants ? "opacity-30" : undefined,
                          )}
                        >
                          <div className="flex-1">
                            <h4>{item.name || "Untitled"}</h4>
                            {item.id === selectedVariant?.id ? (
                              <small className="block">Editing</small>
                            ) : product.has_same_rich_content_for_all_variants || item.rich_content.length ? (
                              <small className="block">
                                Last edited on{" "}
                                {formatDate(
                                  (product.has_same_rich_content_for_all_variants
                                    ? product.rich_content
                                    : item.rich_content
                                  ).reduce<Date | null>((acc: Date | null, item: { updated_at: string }) => {
                                    const date = parseISO(item.updated_at);
                                    return acc && acc > date ? acc : date;
                                  }, null) ?? new Date(),
                                )}
                              </small>
                            ) : (
                              <small className="block text-muted">No content yet</small>
                            )}
                          </div>
                          {item.id === selectedVariant?.id && (
                            <CheckCircle pack="filled" className="ml-auto size-5 text-success" />
                          )}
                        </div>
                        {index === product.variants.length - 1 ? (
                          <div className="flex cursor-pointer items-center px-4 py-2">
                            <Label className="items-center">
                              <Checkbox
                                checked={product.has_same_rich_content_for_all_variants}
                                onChange={() => {
                                  if (!product.has_same_rich_content_for_all_variants && product.variants.length > 1)
                                    return setConfirmingDiscardVariantContent(true);
                                  setHasSameRichContent(!product.has_same_rich_content_for_all_variants);
                                }}
                              />
                              <small className="block">Use the same content for all versions</small>
                            </Label>
                          </div>
                        ) : null}
                      </>
                    )}
                  />
                ) : null
              }
            >
              <ContentTabContent selectedVariantId={selectedVariantId} />
            </Layout>
            <Modal
              open={confirmingDiscardVariantContent}
              onClose={() => setConfirmingDiscardVariantContent(false)}
              title="Discard content from other versions?"
              footer={
                <>
                  <Button onClick={() => setConfirmingDiscardVariantContent(false)}>No, cancel</Button>
                  <Button
                    color="danger"
                    onClick={() => {
                      setHasSameRichContent(true);
                      setConfirmingDiscardVariantContent(false);
                    }}
                  >
                    Yes, proceed
                  </Button>
                </>
              }
            >
              If you proceed, the content from all other versions of this product will be removed and replaced with the
              content of "{titleWithFallback(selectedVariant?.name)}".
              <strong>This action is irreversible.</strong>
            </Modal>
          </S3UploadConfigProvider>
        </EvaporateUploaderProvider>
      </LicenseProvider>
    </PostsProvider>
  );
};
