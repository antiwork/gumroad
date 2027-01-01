// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import BundlesContentEdit from "$app/pages/Bundles/Content/Edit";
import { type RichContent } from "$app/parsers/richContent";

import { type BundleFilesEditor } from "$app/components/BundleEdit/ContentTab/BundleFilesEditor";
import { type PagePart } from "$app/components/BundleEdit/ContentTab/BundlePagePreview";
import { type BundlePageText, type BundlePageTextView } from "$app/components/BundleEdit/ContentTab/BundlePageText";
import { type BundleEditLayout } from "$app/components/BundleEdit/Layout";
import { type RetainedFile } from "$app/components/BundleEdit/RetainedFilesEditor";
import { showAlert } from "$app/components/server-components/Alert";

const inertia = vi.hoisted(
  (): { props: Record<string, unknown>; put: ReturnType<typeof vi.fn<(path: string) => void>> } => ({
    props: {},
    put: vi.fn(),
  }),
);
vi.mock("@inertiajs/react", () => ({
  router: {},
  usePage: () => ({ props: inertia.props }),
  useForm: (data: object) => ({
    data,
    setData: () => {},
    transform: () => {},
    put: inertia.put,
    processing: false,
    isDirty: true,
  }),
}));
vi.mock("$app/components/BundleEdit/Layout", () => ({
  useProductUrl: () => "https://seller.example/l/bundle",
  BundleEditLayout: ({
    preview,
    children,
    onSave,
    onPublish,
    onBeforeNavigate,
  }: React.ComponentProps<typeof BundleEditLayout>) => (
    <>
      <aside>{preview}</aside>
      <button onClick={onSave}>Save changes</button>
      <button onClick={onPublish}>Publish and continue</button>
      <button onClick={() => onBeforeNavigate?.("/share")}>Share</button>
      {children}
    </>
  ),
}));
vi.mock("$app/components/BundleEdit/ContentTab/BundleFilesEditor", () => ({
  BundleFilesEditor: ({
    files,
    onAdded,
    onRemoved,
    onUnsavedChange,
  }: React.ComponentProps<typeof BundleFilesEditor>) => (
    <section aria-label="Files editor">
      {files.length}
      <button onClick={() => onAdded(savedFile)}>File added</button>
      <button onClick={() => onRemoved(savedFile.id)}>File removed</button>
      <button onClick={() => onUnsavedChange(true)}>Upload started</button>
      <button onClick={() => onUnsavedChange(false)}>Upload finished</button>
    </section>
  ),
}));
vi.mock("$app/components/BundleEdit/ContentTab/BundlePageText", () => ({
  BundlePageText: ({ onRemoved }: React.ComponentProps<typeof BundlePageText>) => (
    <button onClick={onRemoved}>Text removed</button>
  ),
  BundlePageTextView: ({ text }: React.ComponentProps<typeof BundlePageTextView>) => (
    <p>{text.content?.map((node) => node.text)}</p>
  ),
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

const savedFile: RetainedFile = { id: "file-1", name: "Everything", filetype: "zip", size: "9 GB" };

const oldText: RichContent = { type: "doc", content: [{ type: "text", text: "Print at 300 dpi." }] };

const oldPages: PagePart[][] = [[{ text: oldText }, { file_ids: [savedFile.id] }]];

type PageOptions = {
  published?: boolean;
  uploads?: boolean;
  files?: RetainedFile[];
  text?: RichContent | null;
  pages?: PagePart[][];
};
const renderPage = ({
  published = true,
  uploads = true,
  files = [savedFile],
  text = oldText,
  pages = oldPages,
}: PageOptions = {}) => {
  inertia.props = {
    bundle: {
      name: "Design Toolkit",
      is_published: published,
      products: [],
      retained_files: files,
      custom_permalink: null,
    },
    id: "bundle-id",
    unique_permalink: "toolkit",
    products_count: 0,
    has_outdated_purchases: false,
    has_bundle_purchases: false,
    has_pre_bundle_purchases: false,
    skipped_buyers: null,
    ...(uploads && {
      file_uploads: { aws_access_key_id: "key", s3_url: "https://storage.example", user_id: "seller" },
      page_text: text,
      page_preview: pages,
    }),
  };
  render(<BundlesContentEdit />);
};

const click = (name: string) => fireEvent.click(screen.getByRole("button", { name }));
const preview = () => screen.getByRole("complementary");
const previewTitle = () => preview().querySelector("h1")?.textContent;

describe("the Content tab of a bundle", () => {
  beforeEach(() => {
    vi.resetAllMocks();
    vi.stubGlobal("Routes", { bundle_content_path: (id: string) => `/bundles/${id}/content` });
  });

  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
  });

  it("previews the bundle's page while the bundle has files, and the Library otherwise", () => {
    renderPage({ files: [] });
    expect(previewTitle()).toBe("Library");

    click("File added");
    // A repeated request answers with the file that is already listed.
    click("File added");
    expect(previewTitle()).toBe("Design Toolkit");
    expect(screen.getAllByText("Everything")).toHaveLength(1);

    click("File removed");
    expect(previewTitle()).toBe("Library");
  });

  it("stays as it was for a seller without bundle pages", () => {
    renderPage({ uploads: false });

    expect(screen.queryByRole("region", { name: "Files editor" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Text removed" })).toBeNull();
    expect(previewTitle()).toBe("Library");
  });

  it("previews the text the bundle's page still has until the seller removes it", () => {
    renderPage();
    expect(preview().textContent).toMatch(/Print at 300 dpi\..*Everything/u);

    click("Text removed");

    expect(preview().textContent).not.toContain("Print at 300 dpi.");
    expect(screen.queryByRole("button", { name: "Text removed" })).toBeNull();
    expect(previewTitle()).toBe("Design Toolkit");
  });

  it("previews the text and the files in the order buyers see them", () => {
    const text = (value: string) => ({ text: { type: "doc", content: [{ type: "text", text: value }] } });
    const named = (name: string): RetainedFile => ({ ...savedFile, id: name, name });
    renderPage({
      files: [named("Guide"), named("Brushes")],
      pages: [
        [text("Start here."), { file_ids: ["Brushes", "Deleted"] }, text("Then read this.")],
        [text("More."), { file_ids: ["Guide"] }],
      ],
    });
    // A new file goes to the end of the first page.
    click("File added");

    expect(preview().textContent).toMatch(/Start here\..*Brushes.*Then read this\..*Everything.*More\..*Guide/u);
  });

  it("previews the text before the first save makes the product a bundle, when it can't be removed yet", () => {
    renderPage({ text: null });

    expect(preview().textContent).toContain("Print at 300 dpi.");
    expect(screen.queryByRole("button", { name: "Text removed" })).toBeNull();
  });

  it("holds back what leaves the page until every file is in the bundle", () => {
    renderPage({ published: false });
    click("Upload started");

    click("Publish and continue");
    click("Share");
    expect(inertia.put).not.toHaveBeenCalled();
    expect(vi.mocked(showAlert).mock.calls).toEqual([
      ["Some files aren't in the bundle yet. Check their status under Files.", "warning"],
      ["Some files aren't in the bundle yet. Check their status under Files.", "warning"],
    ]);

    click("Upload finished");
    click("Publish and continue");
    expect(inertia.put).toHaveBeenCalledTimes(1);
  });

  it("saves the products while a file uploads", () => {
    renderPage();
    click("Upload started");

    click("Save changes");

    expect(inertia.put).toHaveBeenCalledTimes(1);
    expect(showAlert).not.toHaveBeenCalled();
  });
});
