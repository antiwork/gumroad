// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { Editor } from "@tiptap/core";
import { NodeSelection } from "@tiptap/pm/state";
import { EditorContent } from "@tiptap/react";
import StarterKit from "@tiptap/starter-kit";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { ResponseError } from "$app/utils/request";

import {
  DEFAULT_RAW_EMBED_HEIGHT,
  EmbedMediaForm,
  ExternalMediaFileEmbed,
  heyzineShelfUrl,
  insertMediaEmbed,
  Raw,
  rawEmbedHeight,
  resizedRawEmbedHtml,
  resizeTweetEmbed,
} from "$app/components/TiptapExtensions/MediaEmbed";

const state = vi.hoisted(() => ({
  requests: new Array<string>(),
  bodies: new Array<unknown>(),
  showAlert: vi.fn(),
}));

vi.mock("$app/utils/request", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/utils/request")>()),
  request: async ({ url }: { url: string }) => {
    state.requests.push(url);
    const body = state.bodies[state.requests.length - 1];
    if (body instanceof Error) throw body;
    return { ok: true, json: async () => body };
  },
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: state.showAlert }));

Object.assign(globalThis, {
  Routes: {
    internal_media_embed_path: ({ url }: { url: string }) => `/internal/media_embed?url=${encodeURIComponent(url)}`,
  },
});

const ID = "xwE0xYM0S6k";
const CANONICAL = `https://www.youtube.com/watch?v=${ID}`;
const EMBED = {
  html: '<iframe src="about:blank"></iframe>',
  title: "Welcome",
  url: CANONICAL,
  provider_name: "YouTube",
};

const askedUrls = () =>
  state.requests.map((url) => new URL(url, "https://gumroad.example.com").searchParams.get("url"));

const insertUrl = async (value: string) => {
  const onEmbedReceived = vi.fn();
  render(<EmbedMediaForm type="embed" onEmbedReceived={onEmbedReceived} onClose={() => undefined} />);
  const input = document.querySelector<HTMLInputElement>("input.top-level-input");
  if (!input) throw new Error("embed input did not mount");
  input.value = value;
  const insert = [...document.querySelectorAll("button")].find((button) => button.textContent === "Insert");
  if (!insert) throw new Error("insert button did not mount");
  await act(async () => {
    fireEvent.click(insert);
  });
  return onEmbedReceived;
};

afterEach(() => {
  cleanup();
  state.requests.length = 0;
  state.bodies.length = 0;
  state.showAlert.mockReset();
});

describe("EmbedMediaForm", () => {
  it("inserts the embed the server resolves for the pasted link", async () => {
    state.bodies = [{ embed: EMBED }];

    const onEmbedReceived = await insertUrl(`https://youtu.be/${ID}?si=39y64u9WmoVVivHh`);

    expect(askedUrls()).toEqual([`https://youtu.be/${ID}?si=39y64u9WmoVVivHh`]);
    expect(onEmbedReceived).toHaveBeenCalledWith(EMBED);
    expect(document.querySelector<HTMLInputElement>("input.top-level-input")?.value).toBe("");
  });

  it("accepts an embed whose response omits provider_name", async () => {
    state.bodies = [{ embed: HEYZINE_SHELF }];

    const onEmbedReceived = await insertUrl(HEYZINE_SHELF.url);

    expect(onEmbedReceived).toHaveBeenCalledWith(HEYZINE_SHELF);
  });

  it("says the link cannot be embedded when the server finds no embed for it", async () => {
    state.bodies = [{ embed: null }];

    const onEmbedReceived = await insertUrl("https://example.com/post");

    expect(onEmbedReceived).not.toHaveBeenCalled();
    expect(state.showAlert).toHaveBeenCalledWith(
      "Sorry, we couldn't embed this media. Please make sure the URL points to an embeddable media type.",
      "error",
    );
  });

  it("keeps the link in the field when the lookup fails", async () => {
    state.bodies = [new ResponseError("Something went wrong.")];

    const onEmbedReceived = await insertUrl("https://vimeo.com/76979871");

    expect(onEmbedReceived).not.toHaveBeenCalled();
    expect(state.showAlert).toHaveBeenCalledWith("Something went wrong.", "error");
    expect(document.querySelector<HTMLInputElement>("input.top-level-input")?.value).toBe("https://vimeo.com/76979871");
  });
});

describe("ExternalMediaFileEmbed node view", () => {
  it("labels the remove control so the row does not rely on a bare icon", async () => {
    const editor = new Editor({
      extensions: [StarterKit, ExternalMediaFileEmbed],
      content: {
        type: "doc",
        content: [{ type: "mediaEmbed", attrs: { html: "<p>preview</p>", title: EMBED.title, url: EMBED.url } }],
      },
    });

    try {
      await act(async () => {
        render(<EditorContent editor={editor} />);
      });

      const remove = [...document.querySelectorAll("button")].find((button) => button.textContent.trim() === "Remove");

      expect(remove, "remove control did not mount").toBeDefined();
    } finally {
      editor.destroy();
    }
  });
});

describe("ExternalMediaFileEmbed title and link", () => {
  const mount = async (
    attrs: Record<string, unknown>,
    { editable = true, displaySettingsEnabled = true }: { editable?: boolean; displaySettingsEnabled?: boolean } = {},
  ) => {
    const editor = new Editor({
      editable,
      extensions: [StarterKit, ExternalMediaFileEmbed.configure({ displaySettingsEnabled })],
      content: {
        type: "doc",
        content: [
          { type: "mediaEmbed", attrs: { html: "<p>preview</p>", title: EMBED.title, url: EMBED.url, ...attrs } },
        ],
      },
    });
    await act(async () => {
      render(<EditorContent editor={editor} />);
    });
    return editor;
  };
  const savedAttrs = (editor: Editor) => editor.getJSON().content?.[0]?.attrs;

  it("shows buyers the title and the address by default", async () => {
    const editor = await mount({}, { editable: false });

    expect(screen.getByRole("heading").textContent).toBe(EMBED.title);
    expect(screen.getByRole("link").textContent).toBe(EMBED.url);
    editor.destroy();
  });

  it("leaves buyers only the player when the title and link are hidden, whatever the option says", async () => {
    const editor = await mount({ showTitleAndLink: false }, { editable: false, displaySettingsEnabled: false });

    expect(screen.getByText("preview")).toBeTruthy();
    expect(document.querySelector(".content")).toBeNull();
    expect(document.body.textContent).not.toContain(EMBED.url);
    editor.destroy();
  });

  it("shows the seller's link text instead of an address used as both title and link", async () => {
    const editor = await mount({ title: EMBED.url, linkText: "Watch the film" }, { editable: false });

    expect(screen.queryByRole("heading")).toBeNull();
    expect(screen.getByRole("link").textContent).toBe("Watch the film");
    expect(screen.getByRole("link").getAttribute("href")).toBe(EMBED.url);
    expect(document.body.textContent).not.toContain(EMBED.url);
    editor.destroy();
  });

  it("falls back to the address when the link text is blank", async () => {
    const editor = await mount({ linkText: "  " }, { editable: false });

    expect(screen.getByRole("link").textContent).toBe(EMBED.url);
    editor.destroy();
  });

  it("saves the link text and the hidden state from the drawer", async () => {
    const editor = await mount({});

    fireEvent.click(screen.getByRole("button", { name: "Edit" }));
    await act(async () => {
      fireEvent.change(screen.getByLabelText("Link text"), { target: { value: "Watch the film" } });
    });
    expect(savedAttrs(editor)).toMatchObject({ linkText: "Watch the film", showTitleAndLink: true });

    await act(async () => {
      fireEvent.click(screen.getByRole("switch", { name: "Show title and link" }));
    });
    expect(savedAttrs(editor)).toMatchObject({ linkText: "Watch the film", showTitleAndLink: false });
    expect(screen.queryByLabelText("Link text")).toBeNull();
    expect(screen.getByText("Title and link hidden from buyers")).toBeTruthy();
    editor.destroy();
  });

  it("offers no drawer when the option is off", async () => {
    const editor = await mount({}, { displaySettingsEnabled: false });

    expect(screen.queryByRole("button", { name: "Edit" })).toBeNull();
    expect(screen.getByRole("button", { name: "Remove" })).toBeTruthy();
    editor.destroy();
  });

  it("keeps the settings through copy and paste", async () => {
    const editor = await mount({ showTitleAndLink: false, linkText: "2024" });
    const html = editor.getHTML();

    editor.commands.setContent(html);

    expect(savedAttrs(editor)).toMatchObject({ showTitleAndLink: false, linkText: "2024" });
    editor.destroy();
  });
});

describe("Raw node view", () => {
  const INTRO = { type: "paragraph", content: [{ type: "text", text: "Intro" }] };
  const RAW = {
    type: "raw",
    attrs: { html: '<iframe src="about:blank"></iframe>', title: "Flipbook", url: "https://heyzine.com/x" },
  };
  const mount = async (editable: boolean) => {
    const editor = new Editor({
      extensions: [StarterKit, Raw],
      editable,
      content: { type: "doc", content: [INTRO, RAW, { type: "horizontalRule" }] },
    });
    await act(async () => {
      render(<EditorContent editor={editor} />);
    });
    return editor;
  };
  const topLevelTypes = (editor: Editor) => editor.getJSON().content?.map((node) => node.type);

  it("selects the block on a click that reaches it, so Backspace removes it and not its neighbour", async () => {
    const editor = await mount(true);
    try {
      const embed = editor.view.dom.querySelector<HTMLElement>(".tiptap__raw");
      if (!embed) throw new Error("embed did not mount");
      expect(embed.classList).toContain("[&_iframe]:pointer-events-none");
      // happy-dom has no layout, so hand ProseMirror the clicked element; the system spec covers
      // the iframe letting the click through.
      vi.spyOn(document, "elementFromPoint").mockReturnValue(embed);
      expect(editor.state.selection instanceof NodeSelection).toBe(false);
      await act(async () => {
        fireEvent.mouseDown(embed, { button: 0, clientX: 1, clientY: 1 });
        fireEvent.mouseUp(embed, { button: 0, clientX: 1, clientY: 1 });
      });
      const { selection } = editor.state;
      expect(selection instanceof NodeSelection && selection.node.type.name).toBe("raw");

      act(() => {
        editor.commands.keyboardShortcut("Backspace");
      });
      expect(topLevelTypes(editor)).toEqual(["paragraph", "horizontalRule"]);
    } finally {
      vi.restoreAllMocks();
      editor.destroy();
    }
  });

  it("offers a Delete action that removes the block only while editing", async () => {
    const editor = await mount(true);
    try {
      const trigger = document.querySelector<HTMLElement>("[aria-label='Actions']");
      if (!trigger) throw new Error("actions menu did not mount");
      await act(async () => {
        fireEvent.click(trigger);
      });
      await act(async () => {
        fireEvent.click(screen.getByRole("menuitem", { name: "Delete" }));
      });
      expect(topLevelTypes(editor)).toEqual(["paragraph", "horizontalRule"]);
    } finally {
      editor.destroy();
    }

    const readOnly = await mount(false);
    try {
      const embed = readOnly.view.dom.querySelector(".tiptap__raw");
      expect(embed?.parentElement).toBe(readOnly.view.dom);
      expect(embed?.getAttribute("data-url")).toBe("https://heyzine.com/x");
      expect(readOnly.view.dom.querySelector("[aria-label='Actions']")).toBeNull();
    } finally {
      readOnly.destroy();
    }
  });
});

describe("resizeTweetEmbed", () => {
  const TWEET_ORIGIN = "https://platform.twitter.com";
  // What the resolver stores for a post, minus the frame's src so that happy-dom loads nothing.
  const TWEET =
    '<div style="max-width: 550px;"><div style="left: 0; width: 100%; height: 600px; position: relative;"><iframe title="Post" style="top: 0; left: 0; width: 100%; height: 100%; position: absolute; border: 0;"></iframe></div></div>';
  const resize = (height: unknown) => ({
    "twttr.embed": {
      jsonrpc: "2.0",
      method: "twttr.private.resize",
      id: "embed-0",
      params: [{ width: 550, height, data: { tweet_id: "20" } }],
    },
  });
  const message = (source: Window | null, data: unknown, origin = TWEET_ORIGIN) =>
    new MessageEvent("message", { origin, source, data });
  const boxesIn = (root: ParentNode) =>
    [...root.querySelectorAll("iframe")].map((frame) => {
      if (!frame.parentElement) throw new Error("tweet frame has no box");
      return { frame, box: frame.parentElement };
    });

  afterEach(() => {
    document.body.innerHTML = "";
  });

  it("sizes the box of the frame that posted to the height it rendered at", () => {
    document.body.innerHTML = `<div class="tiptap__raw">${TWEET}</div><div class="tiptap__raw">${TWEET}</div>`;
    const [posted, other] = boxesIn(document);
    if (!posted || !other) throw new Error("tweets did not mount");

    resizeTweetEmbed(message(posted.frame.contentWindow, resize(248.4)));

    expect(posted.box.style.height).toBe("249px");
    expect(other.box.style.height).toBe("600px");
  });

  it("drops the padding ratio of a box Iframely sized", () => {
    document.body.innerHTML = `<div class="tiptap__raw"><div style="left: 0; width: 100%; height: 0; position: relative; padding-bottom: 120%;"><iframe title="Post"></iframe></div></div>`;
    const [tweet] = boxesIn(document);
    if (!tweet) throw new Error("tweet did not mount");

    resizeTweetEmbed(message(tweet.frame.contentWindow, resize(249)));

    expect(tweet.box.style.paddingBottom).toBe("0px");
    expect(tweet.box.style.height).toBe("249px");
  });

  it("ignores other origins, other messages and frames outside an embed", () => {
    document.body.innerHTML = `<div class="tiptap__raw">${TWEET}</div><div>${TWEET}</div>`;
    const [tweet, outside] = boxesIn(document);
    if (!tweet || !outside) throw new Error("tweets did not mount");
    const source = tweet.frame.contentWindow;

    resizeTweetEmbed(message(source, resize(249), "https://platform.twitter.example.com"));
    resizeTweetEmbed(
      message(source, { "twttr.embed": { method: "twttr.private.rendered", params: [{ height: 249 }] } }),
    );
    resizeTweetEmbed(message(source, JSON.stringify(resize(249))));
    resizeTweetEmbed(message(source, resize(0)));
    resizeTweetEmbed(message(source, resize("249")));
    resizeTweetEmbed(message(outside.frame.contentWindow, resize(249)));

    expect(tweet.box.style.height).toBe("600px");
    expect(outside.box.style.height).toBe("600px");
  });

  it("listens from the moment an editor holding embeds is created, editable or read-only", async () => {
    for (const editable of [false, true]) {
      const editor = new Editor({
        extensions: [StarterKit, Raw],
        editable,
        content: {
          type: "doc",
          content: [{ type: "raw", attrs: { html: TWEET, title: "Post", url: "https://x.com/a/status/20" } }],
        },
      });
      const created = new Promise((resolve) => editor.on("create", resolve));
      try {
        await act(async () => {
          render(<EditorContent editor={editor} />);
        });
        await act(async () => {
          await created;
        });
        const [tweet] = boxesIn(editor.view.dom);
        if (!tweet) throw new Error("tweet did not mount");

        window.dispatchEvent(message(tweet.frame.contentWindow, resize(311)));

        expect(tweet.box.style.height).toBe("311px");
      } finally {
        cleanup();
        editor.destroy();
      }
    }
  });
});

const RESPONSIVE_VIDEO =
  '<div style="left: 0; width: 100%; height: 0px; position: relative; padding-bottom: 56.25%;"><iframe src="about:blank" style="top: 0; left: 0; width: 100%; height: 100%; position: absolute; border: 0;" allowfullscreen=""></iframe></div>';

const HEYZINE_SHELF = {
  html: '<div><div style="left: 0; width: 100%; height: 170px; position: relative;"><iframe src="about:blank" style="top: 0; left: 0; width: 100%; height: 100%; position: absolute; border: 0;" allowfullscreen=""></iframe></div></div>',
  title: "Online flipbook bookshelf",
  url: "https://heyzine.com/shelf/66f3c4fc1e.html",
  thumbnail_url: "https://cdnm.heyzine.com/files/library-thumb.jpg",
};

// What iframely answered for a shelf: a card wrapping a frame to its own proxy, with no live
// page behind it (see gumroad-private#4343).
const HEYZINE_SHELF_LOOKUP = {
  ...HEYZINE_SHELF,
  html: HEYZINE_SHELF.html.replace(
    "about:blank",
    "https://iframely.net/api/iframe?app=1&url=https%3A%2F%2Fheyzine.com%2Fshelf%2F66f3c4fc1e.html&key=abc",
  ),
};

describe("heyzineShelfUrl", () => {
  it("recognizes a shelf page and drops the parts of the URL that page does not use", () => {
    expect(heyzineShelfUrl("https://heyzine.com/shelf/66f3c4fc1e.html")).toBe(
      "https://heyzine.com/shelf/66f3c4fc1e.html",
    );
    expect(heyzineShelfUrl("  https://heyzine.com/shelf/66f3c4fc1e.html?utm_source=x#page-2  ")).toBe(
      "https://heyzine.com/shelf/66f3c4fc1e.html",
    );
  });

  it("recognizes the named shelf address Heyzine serves as the page's canonical URL", () => {
    expect(heyzineShelfUrl("https://heyzine.com/shelf/turningtopeacelibrary")).toBe(
      "https://heyzine.com/shelf/turningtopeacelibrary",
    );
    expect(heyzineShelfUrl("  https://heyzine.com/shelf/turningtopeacelibrary?utm_source=x#page-2  ")).toBe(
      "https://heyzine.com/shelf/turningtopeacelibrary",
    );
  });

  it.each([
    "https://heyzine.com/flip-book/66f3c4fc1e.html",
    "https://heyzine.com/shelf/",
    "https://heyzine.com/shelf/66f3c4fc1e.html.evil",
    "https://heyzine.com/shelf/turningtopeacelibrary.html.evil",
    "https://heyzine.com/shelf/turningtopeacelibrary/2",
    "https://www.heyzine.com/shelf/66f3c4fc1e.html",
    "https://www.heyzine.com/shelf/turningtopeacelibrary",
    "https://heyzine.com.evil.test/shelf/66f3c4fc1e.html",
    "http://heyzine.com/shelf/66f3c4fc1e.html",
    "http://heyzine.com/shelf/turningtopeacelibrary",
    "not a url at all",
  ])("leaves %s alone", (url) => {
    expect(heyzineShelfUrl(url)).toBeNull();
  });
});

describe("raw embed height", () => {
  it("reads the fixed height around the frame", () => {
    expect(rawEmbedHeight(HEYZINE_SHELF.html)).toBe(170);
    expect(rawEmbedHeight('<div style="padding-bottom: 56.25%;"><iframe src="about:blank"></iframe></div>')).toBeNull();
  });

  it("ignores a wrapper shaped by percentage padding, so a responsive video is not stretched", () => {
    const video = RESPONSIVE_VIDEO;

    expect(rawEmbedHeight(video)).toBeNull();
    expect(resizedRawEmbedHtml(video, 1200)).toBe(video);
  });

  it("preserves the provider height through repeated resizing and HTML round trips", () => {
    const resized = resizedRawEmbedHtml(resizedRawEmbedHtml(HEYZINE_SHELF.html, 800), 1800);
    const editor = new Editor({
      extensions: [StarterKit, Raw],
      content: { type: "doc", content: [{ type: "raw", attrs: { html: resized } }] },
    });
    try {
      const saved = editor.getHTML();
      expect(saved).toContain('data-original-height="170px"');
      editor.commands.setContent(saved);
      act(() => {
        render(<EditorContent editor={editor} />);
      });
      act(() => {
        fireEvent.click(screen.getByRole("button", { name: "Actions" }));
      });
      act(() => {
        fireEvent.click(screen.getByRole("menuitem", { name: "Height" }));
      });
      act(() => {
        fireEvent.click(screen.getByRole("menuitem", { name: "170 px" }));
      });
      const raw = editor.getJSON().content?.find((node) => node.type === "raw");
      expect(rawEmbedHeight(String(raw?.attrs?.html))).toBe(170);
    } finally {
      editor.destroy();
    }
  });

  it("rewrites only that height, keeping the frame and its wrapper markup", () => {
    const html = resizedRawEmbedHtml(HEYZINE_SHELF.html, 1200);

    expect(rawEmbedHeight(html)).toBe(1200);
    expect(html).toContain('src="about:blank"');
    expect(html).toContain("position: absolute");
  });
});

describe("insertMediaEmbed", () => {
  const editorWith = (content: object) =>
    new Editor({ extensions: [StarterKit, Raw, ExternalMediaFileEmbed], content });

  const insertedNode = (editor: Editor) =>
    editor.getJSON().content?.find((node) => node.type === "raw" || node.type === "mediaEmbed");

  it("stores a form embed as a block tall enough to hold a quiz", () => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, { ...HEYZINE_SHELF, url: "https://tally.so/r/1" });

      const node = insertedNode(editor);
      expect(node?.type).toBe("raw");
      expect(rawEmbedHeight(String(node?.attrs?.html))).toBe(DEFAULT_RAW_EMBED_HEIGHT);
      expect(String(node?.attrs?.html)).toContain('src="about:blank"');
    } finally {
      editor.destroy();
    }
  });

  it("frames the shelf itself rather than a preview card of it", () => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, HEYZINE_SHELF_LOOKUP);

      const node = insertedNode(editor);
      const html = String(node?.attrs?.html);
      expect(html).toContain('src="https://heyzine.com/shelf/66f3c4fc1e.html"');
      expect(html).not.toContain("iframely.net");
      // The frame we build needs a name of its own: the lookup gives none for a shelf.
      expect(html).toContain('title="Flipbook"');
      expect(rawEmbedHeight(html)).toBe(DEFAULT_RAW_EMBED_HEIGHT);
      // The link an email falls back to still opens the seller's library.
      expect(node?.attrs?.url).toBe("https://heyzine.com/shelf/66f3c4fc1e.html");
    } finally {
      editor.destroy();
    }
  });

  it("frames the named shelf address too, which is what the seller's page links", () => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, { ...HEYZINE_SHELF_LOOKUP, url: "https://heyzine.com/shelf/turningtopeacelibrary" });

      const node = insertedNode(editor);
      const html = String(node?.attrs?.html);
      expect(html).toContain('src="https://heyzine.com/shelf/turningtopeacelibrary"');
      expect(html).not.toContain("iframely.net");
      expect(rawEmbedHeight(html)).toBe(DEFAULT_RAW_EMBED_HEIGHT);
      expect(node?.attrs?.url).toBe("https://heyzine.com/shelf/turningtopeacelibrary");
    } finally {
      editor.destroy();
    }
  });

  it("keeps the looked-up html for a Heyzine page that is not a shelf", () => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, { ...HEYZINE_SHELF_LOOKUP, url: "https://heyzine.com/flip-book/66f3c4fc1e.html" });

      const html = String(insertedNode(editor)?.attrs?.html);
      expect(html).toContain("iframely.net/api/iframe");
      expect(html).not.toContain('src="https://heyzine.com/flip-book/');
      expect(rawEmbedHeight(html)).toBe(DEFAULT_RAW_EMBED_HEIGHT);
    } finally {
      editor.destroy();
    }
  });

  it("stores a provider's responsive video layout without a pixel height", () => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, { ...HEYZINE_SHELF, html: RESPONSIVE_VIDEO, url: "https://tally.so/r/1" });

      expect(String(insertedNode(editor)?.attrs?.html)).toBe(RESPONSIVE_VIDEO);
    } finally {
      editor.destroy();
    }
  });

  it.each([
    ["Spotify", 152],
    ["SoundCloud", 166],
  ])("keeps the height %s asked for", (provider, height) => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, {
        html: `<div style="left: 0; width: 100%; height: ${height}px; position: relative;"><iframe src="about:blank" style="top: 0; left: 0; width: 100%; height: 100%; position: absolute; border: 0;"></iframe></div>`,
        title: "A track",
        url: "https://example.com/track/1",
        provider_name: provider,
        thumbnail_url: "https://example.com/cover",
      });

      expect(rawEmbedHeight(String(insertedNode(editor)?.attrs?.html))).toBe(height);
    } finally {
      editor.destroy();
    }
  });

  it("grows a provider whose own embed is clipped", () => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, {
        html: '<div style="height: 600px; position: relative;"><iframe src="about:blank" style="width: 100%; height: 100%; border: 0;"></iframe></div>',
        title: "A quiz",
        url: "https://tally.so/r/1",
        provider_name: "Tally Forms",
      });

      expect(rawEmbedHeight(String(insertedNode(editor)?.attrs?.html))).toBe(DEFAULT_RAW_EMBED_HEIGHT);
    } finally {
      editor.destroy();
    }
  });

  it("keeps a frame the provider already sized taller than the default", () => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, {
        ...HEYZINE_SHELF,
        url: "https://tally.so/r/1",
        html: resizedRawEmbedHtml(HEYZINE_SHELF.html, 1200),
      });

      expect(rawEmbedHeight(String(insertedNode(editor)?.attrs?.html))).toBe(1200);
    } finally {
      editor.destroy();
    }
  });

  it("still inserts a whitelisted video provider through the media embed node", () => {
    const editor = editorWith({ type: "doc", content: [{ type: "paragraph" }] });
    try {
      insertMediaEmbed(editor, EMBED);

      const node = insertedNode(editor);
      expect(node?.type).toBe("mediaEmbed");
      expect(String(node?.attrs?.html)).toBe('<iframe src="about:blank"></iframe>');
    } finally {
      editor.destroy();
    }
  });
});

describe("raw embed height menu", () => {
  it("sets a taller frame on the block so a long form is not clipped", () => {
    const editor = new Editor({
      extensions: [StarterKit, Raw],
      content: {
        type: "doc",
        content: [
          { type: "paragraph", content: [{ type: "text", text: "Intro" }] },
          { type: "raw", attrs: { html: HEYZINE_SHELF.html, title: HEYZINE_SHELF.title, url: HEYZINE_SHELF.url } },
        ],
      },
    });
    try {
      act(() => {
        render(<EditorContent editor={editor} />);
      });

      const trigger = document.querySelector<HTMLElement>("[aria-label='Actions']");
      if (!trigger) throw new Error("actions menu did not mount");
      act(() => {
        fireEvent.click(trigger);
      });
      act(() => {
        fireEvent.click(screen.getByRole("menuitem", { name: "Height" }));
      });
      expect(screen.getByRole("menuitem", { name: "170 px" }), "provider height is not restorable").toBeDefined();
      act(() => {
        fireEvent.click(screen.getByRole("menuitem", { name: "1800 px" }));
      });

      const raw = editor.getJSON().content?.find((node) => node.type === "raw");
      expect(rawEmbedHeight(String(raw?.attrs?.html))).toBe(1800);

      act(() => {
        fireEvent.click(trigger);
      });
      act(() => {
        fireEvent.click(screen.getByRole("menuitem", { name: "170 px" }));
      });
      const restored = editor.getJSON().content?.find((node) => node.type === "raw");
      expect(rawEmbedHeight(String(restored?.attrs?.html))).toBe(170);
    } finally {
      editor.destroy();
    }
  });
});
