import {
  Bold,
  CartPlus,
  ChevronDown,
  Code,
  FontFamily,
  Heading1,
  Heading2,
  Heading3,
  Italic,
  ListOl,
  ListUl,
  Minus,
  QuoteLeftAlt,
  Redo,
  Star,
  Strikethrough,
  Underline as UnderlineIcon,
  Undo,
} from "@boxicons/react";
import { Content, createDocument, Editor, getSchema, isList, JSONContent } from "@tiptap/core";
import Placeholder from "@tiptap/extension-placeholder";
import Underline from "@tiptap/extension-underline";
import { GapCursor } from "@tiptap/pm/gapcursor";
import { redoDepth, undoDepth } from "@tiptap/pm/history";
import { DOMSerializer, Node as ProseMirrorNode, Schema } from "@tiptap/pm/model";
import { EditorState, NodeSelection, Selection, TextSelection } from "@tiptap/pm/state";
import { EditorView } from "@tiptap/pm/view";
import { EditorContent, Extensions, useEditor } from "@tiptap/react";
import StarterKit from "@tiptap/starter-kit";
import { partition } from "lodash-es";
import * as React from "react";

import { assertDefined } from "$app/utils/assert";
import { classNames } from "$app/utils/classNames";
import { isLikelyImageFile } from "$app/utils/prepareImageForUpload";
import { getCssVariable } from "$app/utils/styles";

import { InputtedDiscount } from "$app/components/CheckoutDashboard/DiscountInput";
import { Modal } from "$app/components/Modal";
import { Popover, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { TestimonialSelectModal } from "$app/components/TestimonialSelectModal";
import { CodeBlock } from "$app/components/TiptapExtensions/CodeBlock";
import { Image, uploadImages } from "$app/components/TiptapExtensions/Image";
import { Link, LinkDialog, Button as TiptapButton } from "$app/components/TiptapExtensions/Link";
import { ReviewCard } from "$app/components/TiptapExtensions/ReviewCard";
import { UpsellCard } from "$app/components/TiptapExtensions/UpsellCard";
import { Menu as MenuContainer, MenuItem as MenuListItem, MenuItemRadio } from "$app/components/ui/Menu";
import { Product, ProductOption, UpsellSelectModal } from "$app/components/UpsellSelectModal";
import { Position, WithTooltip } from "$app/components/WithTooltip";

import { EmbedMediaForm, insertMediaEmbed, Raw } from "./TiptapExtensions/MediaEmbed";

export const getInsertAtFromSelection = ({ $head, anchor, empty, from }: Selection): number => {
  let insertAt = from;
  // If caret is not at the beginning of the editor and on an empty line, insert
  // content before the caret to avoid an empty row before the inserted content
  if (anchor > 0 && ((empty && $head.parent.content.size === 0) || $head.parentOffset === 0)) insertAt -= 1;
  return insertAt;
};

// Where the selection goes after inserting a node at `afterInserted`: a caret at the start of
// the next text block, else the next node, else a gap cursor at the end of the document. Leaving
// the selection ON the inserted node (the default for an atom node) makes the next insert land at
// the same position, so consecutive picks stack in reverse order.
export const selectionAfterInsertedNode = (doc: ProseMirrorNode, afterInserted: number): Selection => {
  const next = doc.nodeAt(afterInserted);
  if (next?.isTextblock) return TextSelection.create(doc, afterInserted + 1);
  if (next) return NodeSelection.create(doc, afterInserted);
  return new GapCursor(doc.resolve(afterInserted));
};

// Where the node carrying `uid` ends. A block inserted into the middle of a text block splits it,
// so the position the block was inserted at is not the position it landed at, and neither is the
// transaction mapping.
export const endOfNodeWithUid = (doc: ProseMirrorNode, uid: string): number | null => {
  let end: number | null = null;
  doc.descendants((node, pos) => {
    if (end !== null) return false;
    if (node.attrs.uid === uid) end = pos + node.nodeSize;
    return end === null;
  });
  return end;
};

export type ImageUploadSettings = {
  allowedExtensions: string[];
  onUpload: (file: File, src?: string) => Promise<string> | undefined;
  isUploading?: boolean;
  maxFileSize?: number;
};

const ToolbarTooltipContext = React.createContext<null | [boolean, (show: boolean) => void]>(null);
export const ImageUploadSettingsContext = React.createContext<null | ImageUploadSettings>(null);
export const useImageUploadSettings = () => React.useContext(ImageUploadSettingsContext);

const TOOLBAR_TOOLTIP_DEFAULT_DELAY = 800; // in milliseconds

const MenuItemTooltip = ({
  tip,
  children,
  position = "bottom",
}: {
  tip: string;
  children: React.ReactNode;
  position?: Position | undefined;
}) => {
  const [showTooltip, setShowTooltip] = assertDefined(React.useContext(ToolbarTooltipContext));

  const hoverTimeoutRef = React.useRef<ReturnType<typeof setTimeout>>();
  const onMouseEnter = () => {
    if (!showTooltip) {
      hoverTimeoutRef.current = setTimeout(() => setShowTooltip(true), TOOLBAR_TOOLTIP_DEFAULT_DELAY);
    }
  };
  const onMouseLeave = () => {
    if (hoverTimeoutRef.current) {
      clearTimeout(hoverTimeoutRef.current);
      hoverTimeoutRef.current = undefined;
    }
  };

  return (
    <WithTooltip position={position} tip={showTooltip ? tip : null}>
      <span onMouseEnter={onMouseEnter} onMouseLeave={onMouseLeave}>
        {children}
      </span>
    </WithTooltip>
  );
};

export const MenuItem = ({
  name,
  icon,
  active,
  disabled,
  onClick,
  position,
}: {
  name: string;
  icon: React.ReactNode;
  active?: boolean;
  disabled?: boolean;
  onClick?: () => void;
  position?: Position | undefined;
}) => (
  <MenuItemTooltip tip={name} position={position}>
    <button
      type="button"
      className="cursor-pointer rounded px-2 py-1 all-unset hover:bg-active-bg aria-pressed:text-accent"
      aria-pressed={active}
      disabled={disabled}
      aria-label={name}
      onClick={onClick}
    >
      {icon}
    </button>
  </MenuItemTooltip>
);

export const PopoverMenuItem = ({
  name,
  icon,
  children,
}: {
  name: string;
  icon: React.ReactNode;
  children: React.ReactNode;
}) => (
  <Popover>
    <PopoverTrigger aria-label={name} className="all-unset">
      <MenuItemTooltip tip={name}>
        <div className="flex items-center gap-2 rounded px-2 py-1 hover:bg-active-bg">
          {icon}
          <span>{name}</span>
        </div>
      </MenuItemTooltip>
    </PopoverTrigger>
    <PopoverContent usePortal sideOffset={4} className="border-0 p-0 shadow-none">
      {children}
    </PopoverContent>
  </Popover>
);

declare module "@tiptap/core" {
  type MenuItemOptions = {
    menuItem?: (editor: Editor, onOpen?: () => void) => React.ReactNode;
    submenu?: { menu: "insert"; item: (editor: Editor, onOpen?: () => void) => React.ReactNode };
  };
  /* eslint-disable */
  interface NodeConfig<Options, Storage> extends MenuItemOptions {}
  interface MarkConfig<Options, Storage> extends MenuItemOptions {}
  interface ExtensionConfig<Options, Storage> extends MenuItemOptions {}
  /* eslint-enable */
}

// An Insert item that opens a dialog or focuses the editor has already moved focus. Returning it to
// the Insert button would pull it out of the dialog's field, so the closing menu leaves it there.
const keepMovedFocus = (event: Event) => {
  if (document.activeElement !== document.body) event.preventDefault();
};

// Schemes we refuse to store in a link or button href. These can execute script or reach local
// resources in the visitor's browser, and content pages are rendered on Gumroad-owned domains, so
// a seller must never be able to emit them. Every other scheme is allowed, which is what makes
// custom app schemes (`goodsnooze://activate?key=...`) usable for deep-linking into a native app.
const BLOCKED_URL_SCHEMES = ["javascript", "data", "vbscript", "file", "blob"];

// Matches a scheme only when it is followed by `//`, e.g. `goodsnooze://`. Requiring the slashes
// matters: without them, a bare host with a port (`example.com:8080/x`) looks like the scheme
// `example.com` and would no longer get the `https://` prefix it needs.
const SCHEME_WITH_AUTHORITY_REGEX = /^([a-z][a-z0-9+.-]*):\/\//iu;

export const validateUrl = (url?: string) => {
  if (!url) return false;

  url = url.trim();

  // Fix the URL if it starts with an invalid protocol string that is accidentally mistyped as `http:/example.com`, `https//example.com`, etc.
  if (/^https?:?[/]{0,2}.*/iu.test(url)) url = url.replace(/^https?:?[/]{0,2}/iu, "https://");

  const schemeMatch = SCHEME_WITH_AUTHORITY_REGEX.exec(url);

  if (schemeMatch) {
    if (BLOCKED_URL_SCHEMES.includes((schemeMatch[1] ?? "").toLowerCase())) return false;
  } else {
    // Add a protocol to the URL if it doesn't have one.
    url = `https://${url}`;
  }

  try {
    return new URL(url).toString();
  } catch {
    return false;
  }
};

export const baseEditorOptions = (extensions: Extensions) => ({
  parseOptions: { preserveWhitespace: true },
  injectCSS: false,
  extensions: [
    StarterKit.configure({
      codeBlock: false,
      dropcursor: { color: "rgb(var(--accent))", width: 4, class: "drop-cursor" },
    }),
    Underline,
    Link,
    TiptapButton,
    Image,
    Raw,
    CodeBlock,
    ReviewCard,
  ]
    .filter((e) => !extensions.some((ex) => ex.name === e.name))
    .concat(extensions),
});

export const serializeEditorContentToHTML = (editor: Editor) => {
  const fragment = DOMSerializer.fromSchema(editor.schema).serializeFragment(editor.state.doc.content);
  for (const empty of fragment.querySelectorAll("p:not(.figcaption):empty, h2:empty, h3:empty, h4:empty")) {
    empty.innerHTML = "<br>";
  }
  for (const listItem of fragment.querySelectorAll("li")) {
    listItem.innerHTML = listItem.innerHTML.replace(/<\/?p>/gu, "");
  }
  for (const element of fragment.querySelectorAll("[src], [href], [data], [ping]"))
    for (const attr of ["src", "href", "data", "ping"])
      if (element.getAttribute(attr)?.startsWith("data:")) element.remove();
  const container = document.createElement("div");
  container.appendChild(fragment);
  return container.innerHTML;
};

// A stray node or mark type the schema doesn't recognize (bad seller-authoring tooling, a removed
// extension, hand-edited API payloads) makes ProseMirror's parser throw for the WHOLE document
// rather than skip just that piece — see `Schema.nodeType` / `Node.fromJSON`. Drop only the
// offending subtree (or strip the offending mark) so the rest of the page still renders; `text`
// nodes have no `type` to check against the schema and pass through with their marks filtered.
export const dropUnknownNodes = (content: JSONContent[], schema: Schema): JSONContent[] => {
  const withKnownMarks = (node: JSONContent): JSONContent =>
    node.marks ? { ...node, marks: node.marks.filter((mark) => schema.marks[mark.type]) } : node;

  return content.flatMap((node) => {
    if (node.type === "text") return [withKnownMarks(node)];
    if (!node.type || !schema.nodes[node.type]) return [];
    return [
      {
        ...withKnownMarks(node),
        content: node.content ? dropUnknownNodes(node.content, schema) : node.content,
      },
    ];
  });
};

export const useRichTextEditor = ({
  placeholder,
  initialValue,
  ariaLabel,
  id,
  className,
  editable = true,
  immediatelyRender = false,
  extensions = [],
  allowUpsells = true,
  onChange,
  onCreate,
  onInputNonImageFiles,
}: {
  ariaLabel?: string | undefined;
  id?: string | undefined;
  className?: string | undefined;
  placeholder?: string | undefined;
  initialValue: Content;
  editable?: boolean | undefined;
  // Creates the editor during the first render instead of after it, so the first paint already
  // shows the content.
  immediatelyRender?: boolean | undefined;
  extensions?: Extensions | undefined;
  // First-class Pages publish as static HTML with no client JS, and Page#content
  // sanitization drops <upsell-card>. Keep the insert off that surface.
  allowUpsells?: boolean | undefined;
  onChange?: ((newValue: string) => void) | undefined;
  onCreate?: ((editor: Editor) => void) | undefined;
  onInputNonImageFiles?: (files: File[]) => void;
}) => {
  const onUpdate = (editor: Editor) => {
    if (!onChange) return;

    onChange(serializeEditorContentToHTML(editor));
  };
  function walk(node: Element, moveBlocks?: { target: Node; before: Node | null }) {
    // cloning the array here as we modify it during iteration
    for (const child of [...node.children]) {
      if (/^(p|h\d|figure|div)$/iu.test(child.tagName) && moveBlocks) {
        child.remove();
        moveBlocks.target.insertBefore(child, moveBlocks.before);
      }
      walk(child, /^(p|h\d)$/iu.test(child.tagName) ? { target: node, before: child.nextSibling } : undefined);
    }
  }

  const allExtensions = [
    ...extensions,
    ...(placeholder ? [Placeholder.configure({ placeholder })] : []),
    ...(allowUpsells ? [UpsellCard] : []),
  ];
  const dedupedExtensions = allExtensions.filter(
    (ext, index) => allExtensions.findIndex((e) => e.name === ext.name) === index,
  );
  // Read through a ref, never a dep: this list is rebuilt on every render, and the effect below
  // rebuilds the whole EditorState whenever `content`'s identity changes — depending on it here
  // would discard the seller's unsaved edits on any re-render.
  const extensionsRef = React.useRef(dedupedExtensions);
  extensionsRef.current = dedupedExtensions;

  // `useEditor` below is called with `deps: []`, so the mounted editor is never recreated when
  // `dedupedExtensions` changes shape (e.g. a workflow's trigger swapping which extension is
  // included) — it keeps parsing with whatever schema it was first created with. Sanitizing
  // against `extensionsRef.current` (this render's, possibly newer, schema) can therefore let a
  // node type through that the STILL-MOUNTED editor doesn't recognize, reintroducing the same
  // "Unknown node type" throw this function exists to prevent. `editorSchemaRef` is populated
  // after each render with the schema the live editor actually parses against, so sanitization
  // always targets that schema; only before the first mount (editor undefined) do we fall back to
  // computing it fresh, which is safe because that's the schema the editor is about to be created
  // with in this same pass.
  const editorSchemaRef = React.useRef<Schema | null>(null);

  const content: Content = React.useMemo(() => {
    if (!SSR && typeof initialValue === "string") {
      const dom = document.createElement("div");
      dom.innerHTML = initialValue;
      walk(dom);
      return dom.innerHTML.replace("<br></", "</");
    }

    // A type-less object (e.g. a profile section's default empty `{}`) is not a valid
    // ProseMirror document. Coerce it to an empty doc so the editor doesn't throw
    // "Unknown node type: undefined" while still rendering an empty, editable section.
    if (
      typeof initialValue === "object" &&
      initialValue !== null &&
      !Array.isArray(initialValue) &&
      !("type" in initialValue)
    ) {
      return { type: "doc", content: [{ type: "paragraph" }] };
    }

    if (typeof initialValue !== "object" || initialValue === null) return initialValue;

    const schema = editorSchemaRef.current ?? getSchema(baseEditorOptions(extensionsRef.current).extensions);
    if (Array.isArray(initialValue)) return dropUnknownNodes(initialValue, schema);
    if (!initialValue.content) return initialValue;
    return { ...initialValue, content: dropUnknownNodes(initialValue.content, schema) };
  }, [initialValue]);
  const imageSettings = useImageUploadSettings();
  const uploadFiles = ({ view, files }: { view: EditorView; files: File[] }) => {
    const [images, nonImages] = partition(files, (file) => isLikelyImageFile(file));
    onInputNonImageFiles?.(nonImages);
    uploadImages({ view, files: images, imageSettings });
  };

  const editor = useEditor({
    ...baseEditorOptions(dedupedExtensions),
    immediatelyRender,
    editable,
    editorProps: {
      attributes: {
        class: classNames(
          "focus-within:outline-none",
          editable && "min-h-full whitespace-break-spaces rounded-t-none",
          className,
        ),
        ...(ariaLabel ? { "aria-label": ariaLabel } : {}),
        ...(id ? { id } : {}),
      },
      handleDOMEvents: {
        paste(view, event: Event) {
          if (!(event instanceof ClipboardEvent)) return false;
          const files = [...(event.clipboardData?.files ?? [])];
          if (!files.length) return false;
          uploadFiles({ view, files });
          event.preventDefault();
          return true;
        },
        drop(view, event: Event) {
          if (!(event instanceof DragEvent)) return false;
          const files = [...(event.dataTransfer?.files ?? [])];
          if (!files.length) return false;
          const insertAt = view.posAtCoords({ left: event.clientX, top: event.clientY })?.pos;
          if (insertAt) {
            const transaction = view.state.tr;
            view.dispatch(transaction.setSelection(Selection.near(transaction.doc.resolve(insertAt))));
          }
          uploadFiles({ view, files });
          event.preventDefault();
          return true;
        },
      },
    },
    content,
    onUpdate: ({ editor }) => onUpdate(editor),
    onCreate: ({ editor }) => onCreate?.(editor),
  });
  // Mutated directly during render, not in an effect: the content memo above reads this ref on
  // the NEXT render, and an effect wouldn't run until after that render's commit, one render late.
  if (editor) editorSchemaRef.current = editor.state.schema;

  React.useEffect(() => editor?.setOptions({ editable }), [editable]);

  // What useEditor itself applied at creation: when the effect fires because
  // the editor materialized (not because content changed), it validates
  // without replacing the state — a replay would discard edits typed since.
  const appliedContentRef = React.useRef(content);
  React.useEffect(
    () =>
      queueMicrotask(() => {
        if (!editor) return;
        try {
          // Strict for JSON docs only: an unparseable doc otherwise mounts
          // EMPTY and the next update/blur persists that emptiness. HTML
          // strings keep the lenient parse (stored HTML legitimately contains
          // tags with no schema rule).
          const doc = createDocument(content, editor.state.schema, undefined, {
            errorOnInvalidContent: typeof content !== "string",
          });
          loadedDocuments.set(editor, doc);
          // Also reset when recovering from a failure with unchanged content:
          // the mounted doc may carry edits typed over the stale selection.
          if (appliedContentRef.current !== content || contentResetFailures.has(editor)) {
            // discard any history from before content was reset
            editor.view.updateState(EditorState.create({ doc, schema: editor.schema, plugins: editor.state.plugins }));
          }
          appliedContentRef.current = content;
          contentResetFailures.delete(editor);
        } catch (error) {
          // The wrong doc stays mounted; record the failure so callers that
          // gate writes on the mounted doc keep them blocked.
          contentResetFailures.set(editor, error);
          // eslint-disable-next-line no-console
          console.error("RichTextEditor: content reset failed", error);
        }
      }),
    [content, editor],
  );

  return editor ?? null;
};

// Editors whose most recent content reset threw. queueMicrotask swallows
// exceptions, so this is the only signal that the mounted doc does not match
// the content the caller last passed in.
const contentResetFailures = new WeakMap<Editor, unknown>();
export const lastContentResetFailed = (editor: Editor) => contentResetFailures.has(editor);

// The document parsed from the content the caller last passed in. HTML the schema has no rule for
// (tables, inline styles, bare images) is already missing from it, so a caller that would write the
// serialized document back can check for edits first and keep the original HTML when there are none.
const loadedDocuments = new WeakMap<Editor, Editor["state"]["doc"]>();
export const hasEditsSinceContentLoaded = (editor: Editor) => !loadedDocuments.get(editor)?.eq(editor.state.doc);

export const RichTextEditorToolbar = ({
  editor,
  custom,
  productId,
  allowUpsells = true,
  color = "primary",
  className,
}: {
  custom?: React.ReactNode;
  editor: Editor;
  productId?: string;
  allowUpsells?: boolean;
  color?: "primary" | "ghost";
  className?: string;
}) => {
  const showTooltipState = React.useState(false);
  const [_, setShowTooltip] = showTooltipState;
  const [_renderedAt, setRenderedAt] = React.useState(Date.now());

  const [isUpsellModalOpen, setIsUpsellModalOpen] = React.useState(false);
  const [isReviewModalOpen, setIsReviewModalOpen] = React.useState(false);
  const [embedDialogType, setEmbedDialogType] = React.useState<"embed" | "twitter" | null>(null);
  const [linkDialogType, setLinkDialogType] = React.useState<"link" | "button" | null>(null);

  const handleUpsellInsert = (product: Product, variant: ProductOption | null, discount: InputtedDiscount | null) => {
    editor
      .chain()
      .focus()
      .insertContent({
        type: "upsellCard",
        attrs: {
          productId: product.id,
          variantId: variant?.id,
          discount: discount
            ? discount.type === "cents"
              ? { type: "fixed", cents: discount.value ?? 0 }
              : { type: "percent", percents: discount.value ?? 0 }
            : null,
        },
      })
      .run();
    setIsUpsellModalOpen(false);
  };

  function handleReviewInsert(reviewIds: string[]) {
    for (const reviewId of reviewIds) {
      editor.chain().focus().insertReviewCard({ reviewId }).run();
    }
    setIsReviewModalOpen(false);
  }

  React.useEffect(() => {
    // This component is only reliably re-rendered when the content changes,
    // however toggling marks or moving the selection can also affect what buttons should be active.
    // This manually re-renders the component in these cases.
    // See also https://github.com/gumroad/web/pull/26370/files#r1273868758
    const handleTransaction = () => setRenderedAt(Date.now());
    editor.on("transaction", handleTransaction);
    return () => void editor.off("transaction", handleTransaction);
  }, [editor]);

  const toolbarRef = React.useRef<HTMLDivElement>(null);
  React.useEffect(() => {
    // On phones the page header and this toolbar stick over the text, but ProseMirror scrolls the caret to 5px from
    // the edge of the scroll region, which is under both. A selected node keeps that default: it can be taller than
    // the room below the bars.
    const stickyBarsHeight = () => {
      const toolbar = toolbarRef.current;
      if (!toolbar || editor.state.selection instanceof NodeSelection) return 0;
      if (window.innerWidth >= parseInt(getCssVariable("breakpoint-sm"), 10)) return 0;
      return (parseFloat(getComputedStyle(toolbar).top) || 0) + toolbar.offsetHeight;
    };
    editor.view.setProps({
      scrollThreshold: {
        get top() {
          return stickyBarsHeight();
        },
        right: 0,
        bottom: 0,
        left: 0,
      },
      scrollMargin: {
        get top() {
          return stickyBarsHeight() + 5;
        },
        right: 5,
        bottom: 5,
        left: 5,
      },
    });
  }, [editor]);

  const textFormatOptions: { name: string; icon: React.ReactNode; type: string; attrs?: object }[] = [
    { name: "Text", icon: <FontFamily className="size-5" />, type: "paragraph" },
    { name: "Header", icon: <Heading1 className="size-5" />, type: "heading", attrs: { level: 1 } },
    { name: "Title", icon: <Heading2 className="size-5" />, type: "heading", attrs: { level: 2 } },
    { name: "Subtitle", icon: <Heading3 className="size-5" />, type: "heading", attrs: { level: 3 } },
    { name: "Bulleted list", icon: <ListUl className="size-5" />, type: "bulletList" },
    { name: "Numbered list", icon: <ListOl className="size-5" />, type: "orderedList" },
    { name: "Code block", icon: <Code className="size-5" />, type: "codeBlock" },
  ];
  const activeFormatOption = [...textFormatOptions]
    .reverse()
    .find((option) => editor.isActive(option.type, option.attrs));
  const insertMenuItems = editor.extensionManager.extensions.filter(
    (extension) => extension.config.submenu?.menu === "insert",
  );
  const dividerExtension = editor.extensionManager.extensions.find((extension) => extension.name === "horizontalRule");
  if (dividerExtension) insertMenuItems.push(dividerExtension);
  const topMenuItems = editor.extensionManager.extensions.filter(
    (extension) => extension.config.menuItem && !extension.config.submenu,
  );
  if (insertMenuItems.length < 2) topMenuItems.push(...insertMenuItems);

  const openDialogForExtension = (name: string) => {
    switch (name) {
      case "raw":
        return () => setEmbedDialogType("twitter");
      case "videoEmbed":
        return () => setEmbedDialogType("embed");
      case "button":
        return () => setLinkDialogType("button");
      default:
        return undefined;
    }
  };

  return (
    <ToolbarTooltipContext.Provider value={showTooltipState}>
      <div
        ref={toolbarRef}
        role="toolbar"
        className={classNames(
          "sticky z-1 flex flex-wrap gap-1 px-2 py-1 text-foreground max-sm:z-2",
          // In light mode the toolbar is an inverted (black) bar. Inverting in dark mode would
          // make it near-white — a glaring light strip on a dark page — so there it uses the
          // page background instead, which sits slightly lighter than the black text field
          // beneath it and reads as the same toolbar without breaking the dark theme.
          color === "ghost" ? "bg-background" : "bg-primary text-primary-foreground dark:bg-body dark:text-foreground",
          className,
        )}
        style={{
          // Clears a sticky page header instead of sticking underneath it (usePageHeaderOffset
          // publishes the height). Falls back to the top of the scroll region on pages with none.
          top: "var(--page-header-height, 0px)",
          ...(color === "primary"
            ? {
                // Fix muted to work with the toolbar's own background. This is necessary because muted is
                // currently semitransparent, but when we're fully in Tailwind we can remove the --gray-3
                // definition, make muted a solid color, and remove this. currentColor tracks the toolbar's
                // text color in both schemes (inverted in light mode, regular foreground in dark mode).
                "--color-muted": "color-mix(in srgb, currentColor calc(var(--gray-3) * 100%), transparent)",
              }
            : {}),
        }}
        onMouseLeave={() => setShowTooltip(false)}
      >
        <Popover>
          <PopoverTrigger aria-label="Text formats" className="rounded px-2 py-1 all-unset hover:bg-active-bg">
            {activeFormatOption?.name ?? "Text"} <ChevronDown className="size-5" />
          </PopoverTrigger>
          <PopoverContent sideOffset={4} className="border-0 p-0 shadow-none">
            <MenuContainer>
              {textFormatOptions.map((option) => (
                <PopoverClose key={option.name} asChild>
                  <MenuItemRadio
                    checked={option === activeFormatOption}
                    aria-checked={option === activeFormatOption}
                    className="aria-checked:bg-active-bg"
                    onClick={() => {
                      const commands = editor.chain();
                      if (isList(option.type, editor.extensionManager.extensions))
                        commands.toggleList(option.type, "listItem", false, option.attrs);
                      else commands.toggleNode(option.type, "paragraph", option.attrs);
                      commands.focus().run();
                    }}
                  >
                    {option.icon}
                    <span>{option.name}</span>
                  </MenuItemRadio>
                </PopoverClose>
              ))}
            </MenuContainer>
          </PopoverContent>
        </Popover>
        <div
          role="separator"
          aria-orientation="vertical"
          className="m-2 hidden border-r border-solid border-muted sm:flex"
        />
        <MenuItem
          name="Bold"
          icon={<Bold className="size-5" />}
          active={editor.isActive("bold")}
          onClick={() => editor.chain().focus().toggleBold().run()}
        />
        <MenuItem
          name="Italic"
          icon={<Italic className="size-5" />}
          active={editor.isActive("italic")}
          onClick={() => editor.chain().focus().toggleItalic().run()}
        />
        <MenuItem
          name="Underline"
          icon={<UnderlineIcon className="size-5" />}
          active={editor.isActive("underline")}
          onClick={() => editor.chain().focus().toggleUnderline().run()}
        />
        <MenuItem
          name="Strikethrough"
          icon={<Strikethrough className="size-5" />}
          active={editor.isActive("strike")}
          onClick={() => editor.chain().focus().toggleStrike().run()}
        />
        <MenuItem
          name="Quote"
          icon={<QuoteLeftAlt pack="filled" className="size-5" />}
          active={editor.isActive("blockquote")}
          onClick={() => editor.chain().focus().toggleBlockquote().run()}
        />
        <div
          role="separator"
          aria-orientation="vertical"
          className="m-2 hidden border-r border-solid border-muted sm:flex"
        />
        {custom ?? (
          <>
            {topMenuItems.map((extension, i) => (
              <React.Fragment key={i}>
                {extension.name === "horizontalRule" ? (
                  <MenuItem
                    name="Divider"
                    icon={<Minus className="size-5" />}
                    onClick={() => editor.chain().focus().setHorizontalRule().run()}
                  />
                ) : (
                  extension.config.menuItem?.(editor, openDialogForExtension(extension.name))
                )}
              </React.Fragment>
            ))}

            {insertMenuItems.length > 1 ? (
              <>
                <div
                  role="separator"
                  aria-orientation="vertical"
                  className="m-2 hidden border-r border-muted sm:flex"
                />
                <Popover>
                  <PopoverTrigger className="rounded px-2 py-1 all-unset hover:bg-active-bg">
                    Insert <ChevronDown className="size-5" />
                  </PopoverTrigger>
                  <PopoverContent sideOffset={4} className="border-0 p-0 shadow-none" onCloseAutoFocus={keepMovedFocus}>
                    <MenuContainer>
                      {insertMenuItems.map((item, i) => (
                        <React.Fragment key={i}>
                          {item.name === "horizontalRule" ? (
                            <PopoverClose asChild>
                              <MenuListItem onClick={() => editor.chain().focus().setHorizontalRule().run()}>
                                <Minus className="size-5" />
                                <span>Divider</span>
                              </MenuListItem>
                            </PopoverClose>
                          ) : (
                            <PopoverClose asChild>
                              <div>{item.config.submenu?.item(editor, openDialogForExtension(item.name))}</div>
                            </PopoverClose>
                          )}
                        </React.Fragment>
                      ))}
                      {allowUpsells ? (
                        <PopoverClose asChild>
                          <MenuListItem onClick={() => setIsUpsellModalOpen(true)}>
                            <CartPlus className="size-5" />
                            <span>Upsell</span>
                          </MenuListItem>
                        </PopoverClose>
                      ) : null}
                      {productId ? (
                        <PopoverClose asChild>
                          <MenuListItem onClick={() => setIsReviewModalOpen(true)}>
                            <Star pack="filled" className="size-5" />
                            <span>Reviews</span>
                          </MenuListItem>
                        </PopoverClose>
                      ) : null}
                    </MenuContainer>
                  </PopoverContent>
                </Popover>
              </>
            ) : null}
          </>
        )}
        <div className="grow" />
        <div className="flex">
          <MenuItem
            name="Undo last change"
            icon={<Undo className="size-5" />}
            active={editor.isActive("undo")}
            disabled={undoDepth(editor.state) === 0}
            onClick={() => editor.chain().focus().undo().run()}
          />
          <MenuItem
            name="Redo last undone change"
            icon={<Redo className="size-5" />}
            active={editor.isActive("redo")}
            disabled={redoDepth(editor.state) === 0}
            onClick={() => editor.chain().focus().redo().run()}
            position="bottom-end"
          />
        </div>
      </div>
      {allowUpsells ? (
        <UpsellSelectModal
          isOpen={isUpsellModalOpen}
          onClose={() => setIsUpsellModalOpen(false)}
          onInsert={handleUpsellInsert}
        />
      ) : null}
      {productId ? (
        <TestimonialSelectModal
          isOpen={isReviewModalOpen}
          onClose={() => setIsReviewModalOpen(false)}
          onInsert={handleReviewInsert}
          productId={productId}
        />
      ) : null}
      {embedDialogType ? (
        <Modal
          open
          onClose={() => setEmbedDialogType(null)}
          title={`Insert ${embedDialogType === "embed" ? "video" : "post"}`}
        >
          <EmbedMediaForm
            type={embedDialogType}
            onEmbedReceived={(data) => {
              insertMediaEmbed(editor, data);
              setEmbedDialogType(null);
            }}
            onClose={() => setEmbedDialogType(null)}
          />
        </Modal>
      ) : null}
      {linkDialogType ? (
        <LinkDialog editor={editor} type={linkDialogType} onClose={() => setLinkDialogType(null)} />
      ) : null}
    </ToolbarTooltipContext.Provider>
  );
};

export const RichTextEditor = ({
  id,
  className,
  placeholder,
  initialValue,
  ariaLabel,
  editable,
  onChange,
  onCreate,
  extensions,
  allowUpsells = true,
}: {
  id?: string;
  className?: string;
  placeholder?: string;
  initialValue: Content;
  ariaLabel?: string;
  editable?: boolean | undefined;
  onChange?: (newValue: string) => void;
  onCreate?: (editor: Editor) => void;
  extensions?: Extensions;
  allowUpsells?: boolean;
}) => {
  const editor = useRichTextEditor({
    id,
    className,
    ariaLabel,
    placeholder,
    initialValue,
    editable,
    onChange,
    onCreate,
    extensions,
    allowUpsells,
  });

  return (
    <div className="grid min-h-56 grid-rows-[max-content_1fr] rounded" data-gumroad-ignore>
      {editor ? (
        <RichTextEditorToolbar
          editor={editor}
          allowUpsells={allowUpsells}
          className="rounded-t rounded-b-none border border-b-0 border-border"
        />
      ) : null}
      <EditorContent className="rich-text" editor={editor} />
    </div>
  );
};
