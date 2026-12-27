// @vitest-environment happy-dom
import { act, cleanup, render } from "@testing-library/react";
import { Editor } from "@tiptap/core";
import { NodeSelection } from "@tiptap/pm/state";
import { EditorContent } from "@tiptap/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { assertDefined } from "$app/utils/assert";

import { RichTextEditorToolbar, useRichTextEditor } from "$app/components/RichTextEditor";

Object.assign(globalThis, { SSR: false });

const initialValue = {
  type: "doc",
  content: [{ type: "paragraph", content: [{ type: "text", text: "Hello" }] }, { type: "horizontalRule" }],
};

describe("scrolling the selection of a rich text editor into view", () => {
  let mountedEditor: Editor | null;

  const Harness = () => {
    const editor = useRichTextEditor({ initialValue });
    mountedEditor = editor;
    return (
      <main>
        {editor ? <RichTextEditorToolbar editor={editor} allowUpsells={false} /> : null}
        <EditorContent editor={editor} />
      </main>
    );
  };

  // A scroll region 450px tall, with a page header of 142px and the toolbar of 56px stuck over its first 198px.
  const setup = async () => {
    const screen = render(<Harness />);
    await act(async () => {
      await Promise.resolve();
    });
    const toolbar = screen.getByRole("toolbar");
    toolbar.style.top = "142px";
    vi.spyOn(toolbar, "offsetHeight", "get").mockReturnValue(56);
    const scrollRegion = screen.getByRole("main");
    vi.spyOn(scrollRegion, "clientHeight", "get").mockReturnValue(450);
    scrollRegion.scrollTop = 500;
    const editor = assertDefined(mountedEditor);
    // Only the scroll region scrolls, but the test DOM would let the elements inside it scroll too.
    for (let el: Element = editor.view.dom; el !== scrollRegion; el = assertDefined(el.parentElement)) {
      vi.spyOn(el, "scrollTop", "set").mockImplementation(() => {});
    }
    return { editor, scrollRegion };
  };

  const scrollToCaretAt = (editor: Editor, top: number) => {
    vi.spyOn(editor.view, "coordsAtPos").mockReturnValue({ left: 0, right: 0, top, bottom: top + 20 });
    act(() => void editor.commands.scrollIntoView());
  };

  const setBreakpoint = (width: number) => document.documentElement.style.setProperty("--breakpoint-sm", `${width}px`);

  beforeEach(() => {
    mountedEditor = null;
  });
  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
    document.documentElement.style.removeProperty("--breakpoint-sm");
  });

  describe("on phones", () => {
    beforeEach(() => setBreakpoint(window.innerWidth + 1));

    it("brings a caret that is behind the page header and the toolbar out below them", async () => {
      const { editor, scrollRegion } = await setup();
      scrollToCaretAt(editor, 100);
      expect(scrollRegion.scrollTop).toBe(500 - (198 + 5 - 100));
    });

    it("does not scroll for a caret that is below the bars", async () => {
      const { editor, scrollRegion } = await setup();
      scrollToCaretAt(editor, 200);
      expect(scrollRegion.scrollTop).toBe(500);
    });

    it("keeps the top of a selected node that is taller than the scroll region in view", async () => {
      const { editor, scrollRegion } = await setup();
      const node = assertDefined(editor.view.dom.querySelector("hr"));
      vi.spyOn(node, "getBoundingClientRect").mockReturnValue(new DOMRect(0, 250, 300, 900));
      act(() =>
        editor.view.dispatch(editor.state.tr.setSelection(NodeSelection.create(editor.state.doc, 7)).scrollIntoView()),
      );
      expect(scrollRegion.scrollTop).toBe(500 + 250 + 5);
    });
  });

  it("scrolls on wider screens only when the caret leaves the scroll region", async () => {
    setBreakpoint(window.innerWidth);
    const { editor, scrollRegion } = await setup();
    scrollToCaretAt(editor, 100);
    expect(scrollRegion.scrollTop).toBe(500);
    scrollToCaretAt(editor, -10);
    expect(scrollRegion.scrollTop).toBe(500 - (10 + 5));
  });
});
