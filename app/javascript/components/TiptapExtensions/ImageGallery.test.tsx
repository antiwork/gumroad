// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { Editor } from "@tiptap/core";
import { NodeSelection } from "@tiptap/pm/state";
import StarterKit from "@tiptap/starter-kit";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { assertDefined } from "$app/utils/assert";

import { ImageUploadSettings, ImageUploadSettingsContext } from "$app/components/RichTextEditor";
import { Image, uploadImages } from "$app/components/TiptapExtensions/Image";
import { ImageGallery, ImageGalleryWithMenu } from "$app/components/TiptapExtensions/ImageGallery";

const { showAlert } = vi.hoisted(() => ({ showAlert: vi.fn() }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert }));
vi.mock("$app/utils/prepareImageForUpload", () => ({
  isLikelyImageFile: () => false,
  prepareImageForUpload: async (file: File) => Promise.resolve(file),
  heicDecodingLikely: () => false,
}));

let blobSeq = 0;
Object.assign(URL, { createObjectURL: () => `blob:picked-${++blobSeq}`, revokeObjectURL: () => {} });

const LIMIT_MESSAGE = "A gallery can hold up to 9 images.";
const src = (index: number) => `https://cdn.example.com/${index}.png`;
const figure = (index: number) => `<figure><img src="${src(index)}"><p class="figcaption"></p></figure>`;
const galleryOf = (count: number) =>
  `<div class="image-gallery">${Array.from({ length: count }, (_, i) => figure(i + 1)).join("")}</div>`;
const pngs = (...names: string[]) => names.map((name) => new File(["png"], `${name}.png`, { type: "image/png" }));

const imageSettings: ImageUploadSettings = {
  allowedExtensions: ["png"],
  onUpload: (file) => Promise.resolve(`https://cdn.example.com/${file.name}`),
};

let editor: Editor;
const mount = (content: string) => {
  const element = document.createElement("div");
  document.body.append(element);
  editor = new Editor({ element, extensions: [StarterKit, Image, ImageGalleryWithMenu], content });
  return editor;
};

// The document as a list: a gallery is an array of its image sources.
const outline = () => {
  const names: unknown[] = [];
  const name = (value: unknown) => String(value).replace("https://cdn.example.com/", "").replace(".png", "");
  editor.state.doc.forEach((node) => {
    if (node.type.name === "imageGallery") {
      const images: string[] = [];
      node.forEach((image) => images.push(name(image.attrs.src)));
      names.push(images);
    } else names.push(node.type.name === "image" ? name(node.attrs.src) : node.textContent);
  });
  return names;
};

beforeEach(() => showAlert.mockReset());
afterEach(() => {
  cleanup();
  editor.destroy();
  document.body.replaceChildren();
});

describe("Image gallery uploads", () => {
  it("inserts one gallery with the images in the order they were picked", async () => {
    mount("<p>before</p><p></p>");
    editor.commands.setTextSelection(9);
    await uploadImages({ view: editor.view, files: pngs("a", "b", "c", "d"), imageSettings, asGallery: true });

    expect(outline()).toEqual(["before", ["a", "b", "c", "d"], ""]);
    expect(showAlert).not.toHaveBeenCalled();
  });

  it("keeps the first 9 images and says so when more are picked", async () => {
    mount("<p></p>");
    const files = pngs(..."abcdefghijk");
    await uploadImages({ view: editor.view, files, imageSettings, asGallery: true });

    expect(outline()[0]).toEqual([..."abcdefghi"]);
    expect(showAlert).toHaveBeenCalledExactlyOnceWith(LIMIT_MESSAGE, "error");
  });

  it("adds to the end of the gallery the selection is in", async () => {
    mount(galleryOf(2));
    editor.commands.setNodeSelection(1);
    await uploadImages({ view: editor.view, files: pngs("a", "b"), imageSettings, asGallery: true });

    expect(outline()).toEqual([["1", "2", "a", "b"]]);
  });

  it("puts a plain image insert into the gallery next to the caption being edited, up to the limit", async () => {
    mount(galleryOf(8).replace("</p>", "one</p>"));
    editor.commands.setTextSelection(4);
    await uploadImages({ view: editor.view, files: pngs("a", "b"), imageSettings });

    expect(outline()).toEqual([["1", "a", "2", "3", "4", "5", "6", "7", "8"]]);
    expect(showAlert).toHaveBeenCalledExactlyOnceWith(LIMIT_MESSAGE, "error");
  });

  it("uploads nothing into a full gallery", async () => {
    mount(galleryOf(9));
    editor.commands.setNodeSelection(1);
    const onUpload = vi.fn(imageSettings.onUpload);
    await uploadImages({ view: editor.view, files: pngs("a"), imageSettings: { ...imageSettings, onUpload } });

    expect(outline()).toEqual([["1", "2", "3", "4", "5", "6", "7", "8", "9"]]);
    expect(onUpload).not.toHaveBeenCalled();
    expect(showAlert).toHaveBeenCalledExactlyOnceWith(LIMIT_MESSAGE, "error");
  });

  it("drops only the images that fail, and the gallery once none is left", async () => {
    mount("<p>before</p>");
    const fail = (names: string[]): ImageUploadSettings => ({
      ...imageSettings,
      onUpload: (file) =>
        names.includes(file.name)
          ? Promise.reject(new Error("Upload failed"))
          : Promise.resolve(`https://cdn.example.com/${file.name}`),
    });
    const insertAt = editor.state.doc.content.size;
    const upload = (failing: string[]) =>
      uploadImages({
        view: editor.view,
        files: pngs("a", "b"),
        imageSettings: fail(failing),
        insertAt,
        asGallery: true,
      });
    await upload(["a.png", "b.png"]);
    expect(outline()).toEqual(["before"]);

    await upload(["a.png"]);
    expect(outline()).toEqual(["before", ["b"]]);
  });

  it("keeps a link that was added while the upload was still running", async () => {
    mount("<p></p>");
    let finish: (src: string) => void = () => {};
    const onUpload = () => new Promise<string>((resolve) => (finish = resolve));
    const upload = uploadImages({
      view: editor.view,
      files: pngs("a"),
      imageSettings: { ...imageSettings, onUpload },
      insertAt: 0,
      asGallery: true,
    });
    await waitFor(() => expect(outline()).toHaveLength(2));
    editor.chain().setNodeSelection(1).updateAttributes("image", { link: "https://example.com/a" }).run();
    finish(src(1));
    await upload;

    expect(editor.state.doc.nodeAt(1)?.attrs).toMatchObject({ src: src(1), link: "https://example.com/a" });
    expect(editor.getHTML()).not.toContain("uploading");
  });
});

describe("Image gallery document", () => {
  it("round-trips through the stored HTML with a separate link on each image", () => {
    mount(galleryOf(3));
    editor.chain().setNodeSelection(1).updateAttributes("image", { link: "https://example.com/one" }).run();
    const third = 1 + 2 * assertDefined(editor.state.doc.nodeAt(1)).nodeSize;
    editor.chain().setNodeSelection(third).updateAttributes("image", { link: "https://example.com/three" }).run();
    const html = editor.getHTML();

    const stored = new DOMParser().parseFromString(html, "text/html");
    const figures = [...stored.querySelectorAll("div.image-gallery > figure")];
    expect(figures.map((element) => element.querySelector("a")?.getAttribute("href") ?? null)).toEqual([
      "https://example.com/one",
      null,
      "https://example.com/three",
    ]);
    editor.commands.setContent(html);
    expect(editor.getHTML()).toBe(html);
  });

  it("removes the gallery with its last image", () => {
    mount(`<p>before</p>${galleryOf(1)}<p>after</p>`);
    editor.chain().setNodeSelection(9).deleteSelection().run();
    expect(outline()).toEqual(["before", "after"]);
  });

  it("does not turn an empty wrapper into an image without a source", () => {
    mount('<p>before</p><div class="image-gallery"></div><div class="image-gallery"><p>text</p></div>');
    expect(outline()).toEqual(["before", "text"]);
  });

  it("starts a paragraph below the gallery on Enter in its last caption", () => {
    mount(galleryOf(2));
    editor.commands.setTextSelection(editor.state.doc.content.size - 2);
    fireEvent.keyDown(editor.view.dom, { key: "Enter", keyCode: 13 });
    expect(outline()).toEqual([["1", "2"], ""]);
  });

  it("selects one image at a time", () => {
    mount(galleryOf(2));
    editor.commands.setNodeSelection(1);
    expect(editor.state.selection).toBeInstanceOf(NodeSelection);
    expect(editor.isActive("image")).toBe(true);
  });
});

describe("Image gallery menu item", () => {
  const renderItem = () => {
    mount("<p></p>");
    const item = ImageGalleryWithMenu.config.submenu?.item(editor);
    render(<ImageUploadSettingsContext.Provider value={imageSettings}>{item}</ImageUploadSettingsContext.Provider>);
    fireEvent.click(screen.getByText("Image gallery"));
    return assertDefined(document.querySelector<HTMLInputElement>('body > input[type="file"]'));
  };

  it("uploads the picked files into a gallery and removes its input", async () => {
    const input = renderItem();
    expect(input.multiple).toBe(true);
    expect(input.accept).toBe(".png,image/avif");
    // The menu closes on click, before the seller has picked anything.
    cleanup();
    Object.defineProperty(input, "files", { value: pngs("a", "b") });
    fireEvent.change(input);

    await waitFor(() => expect(outline()).toEqual([["a", "b"], ""]));
    expect(input.isConnected).toBe(false);
  });

  it("removes its input when the picker is cancelled", () => {
    const input = renderItem();
    fireEvent(input, new Event("cancel"));
    expect(input.isConnected).toBe(false);
  });

  it("is only offered by the variant with the menu", () => {
    mount("<p></p>");
    expect(ImageGallery.config.submenu).toBeUndefined();
    expect(ImageGalleryWithMenu.config.submenu?.menu).toBe("insert");
  });
});
