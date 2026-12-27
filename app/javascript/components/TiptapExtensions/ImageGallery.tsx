import { Images } from "@boxicons/react";
import { Node as TiptapNode } from "@tiptap/core";
import { Editor } from "@tiptap/react";
import * as React from "react";

import { getInsertAtFromSelection, useImageUploadSettings } from "$app/components/RichTextEditor";
import {
  IMAGE_GALLERY_NAME,
  imageInputAccept,
  MAX_GALLERY_IMAGES,
  uploadImages,
} from "$app/components/TiptapExtensions/Image";
import { MenuItem as MenuListItem } from "$app/components/ui/Menu";

// Rendering only. Every editor that can load a stored description needs this, so a gallery saved
// while the seller had the menu item is not flattened when they no longer do.
export const ImageGallery = TiptapNode.create({
  name: IMAGE_GALLERY_NAME,
  group: "block",
  content: `image{1,${MAX_GALLERY_IMAGES}}`,
  parseHTML: () => [
    {
      tag: "div.image-gallery",
      // Without this an empty wrapper would be filled with an image that has no source.
      getAttrs: (node) => (node instanceof Element && node.querySelector(":scope > figure img") ? null : false),
    },
  ],
  renderHTML: () => ["div", { class: "image-gallery" }, 0],
});

const ImageGalleryMenuItem = ({ editor }: { editor: Editor }) => {
  const imageSettings = useImageUploadSettings();
  if (!imageSettings) return null;

  const pickImages = () => {
    // The Insert menu unmounts as soon as an item is clicked, so the input cannot live inside it.
    const input = document.createElement("input");
    input.type = "file";
    input.multiple = true;
    input.hidden = true;
    input.accept = imageInputAccept(imageSettings);
    input.addEventListener("cancel", () => input.remove());
    input.addEventListener("change", () => {
      const files = [...(input.files ?? [])];
      input.remove();
      if (editor.isDestroyed) return;
      void uploadImages({
        view: editor.view,
        files,
        imageSettings,
        insertAt: getInsertAtFromSelection(editor.state.selection),
        asGallery: true,
      });
    });
    document.body.append(input);
    input.click();
  };

  return (
    <MenuListItem onClick={pickImages}>
      <Images className="size-5" />
      <span>Image gallery</span>
    </MenuListItem>
  );
};

export const ImageGalleryWithMenu = ImageGallery.extend({
  submenu: { menu: "insert", item: (editor) => <ImageGalleryMenuItem editor={editor} /> },
});
