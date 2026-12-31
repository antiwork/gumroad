// @vitest-environment happy-dom
// @vitest-environment-options { "settings": { "disableIframePageLoading": true } }
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { cast } from "$app/utils/cast";
import { defineCheckoutElement } from "$app/widget/checkout";
import { rememberAffiliate } from "$app/widget/utils";

const PRODUCT = "https://seller.gumroad.com/l/hosting?quantity=3";
const NIGHT = { theme: "night" };

describe("<gumroad-checkout>", () => {
  const sent = vi.fn();
  const checkout = cast<Window>({ postMessage: sent });

  beforeAll(() => {
    process.env.ROOT_DOMAIN = "gumroad.com";
    process.env.SHORT_DOMAIN = "gum.co";
    defineCheckoutElement("shop.example");
  });

  beforeEach(() => {
    sent.mockReset();
    vi.spyOn(HTMLIFrameElement.prototype, "contentWindow", "get").mockReturnValue(cast(checkout));
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
    document.body.innerHTML = "";
    window.history.replaceState({}, "", "/");
    localStorage.clear();
  });

  const add = () => {
    const element = document.createElement("gumroad-checkout");
    element.setAttribute("product", PRODUCT);
    element.innerHTML = `<a href="${PRODUCT}">Buy</a>`;
    const heard: unknown[] = [];
    for (const type of ["ready", "purchase"])
      element.addEventListener(type, (event) => heard.push([type, event instanceof CustomEvent ? event.detail : null]));
    document.body.append(element);
    const frame = element.shadowRoot?.querySelector("iframe");
    if (!frame) throw new Error("There is no frame");
    return { element, frame, heard, opened: () => new URL(frame.src) };
  };
  const says = (data: unknown, { source = checkout, origin = "https://gumroad.com" } = {}) =>
    window.dispatchEvent(new MessageEvent("message", { data, origin, source }));

  it("opens the checkout of the product, with the choices in its address", () => {
    const { origin, pathname, searchParams } = add().opened();

    expect(origin + pathname).toBe("https://seller.gumroad.com/l/hosting");
    expect(Object.fromEntries(searchParams)).toMatchObject({ quantity: "3", wanted: "true", embed: "true" });
  });

  it("credits the affiliate who brought the customer to another page of the website", () => {
    window.history.replaceState({}, "", "/?affiliate_id=123");
    rememberAffiliate();
    // Another tool's parameter is no affiliate.
    window.history.replaceState({}, "", "/pricing?a=campaign");
    rememberAffiliate();
    window.history.replaceState({}, "", "/pricing");

    const { searchParams } = add().opened();
    expect(searchParams.get("affiliate_id")).toBe("123");
    expect(Number(searchParams.get("affiliate_clicked_at"))).toBeCloseTo(Date.now() / 1000, -1);
  });

  it("credits the affiliate in the address of the page before the one it remembers", () => {
    window.history.replaceState({}, "", "/?affiliate_id=123");
    rememberAffiliate();
    window.history.replaceState({}, "", "/?affiliate_id=456");

    const { searchParams } = add().opened();
    expect([searchParams.get("affiliate_id"), searchParams.has("affiliate_clicked_at")]).toEqual(["456", false]);
  });

  it("covers the checkout until the whole form is there", () => {
    const { element, frame, heard } = add();
    says({ type: "loaded" });
    says({ type: "height", height: 524 });
    expect([element.hasAttribute("ready"), frame.inert, heard]).toEqual([false, true, []]);

    says({ type: "ready" });
    expect([element.hasAttribute("ready"), frame.inert, heard]).toEqual([true, false, [["ready", null]]]);
    expect(frame.style.height).toBe("524px");
  });

  it("gives the checkout the seller's look, and again when it changes", () => {
    const { element } = add();
    element.setAttribute("appearance", JSON.stringify(NIGHT));
    expect(sent).not.toHaveBeenCalled();

    says({ type: "loaded" });
    element.setAttribute("appearance", '{"theme":"flat"}');
    element.removeAttribute("appearance");

    expect(sent.mock.calls).toEqual(
      [NIGHT, { theme: "flat" }, null].map((appearance) => [{ type: "appearance", appearance }, "https://gumroad.com"]),
    );
  });

  it("tells the seller's page about a purchase", () => {
    const { heard } = add();
    const sales = [{ id: "sale", permalink: "hosting", quantity: 3 }];
    says({ type: "purchase", sales });

    expect(heard).toEqual([["purchase", { sales }]]);
  });

  it("listens only to its own checkout", () => {
    const { element, heard } = add();
    says({ type: "ready" }, { source: cast<Window>({}) });
    says({ type: "ready" }, { origin: "https://evil.example" });
    expect([element.hasAttribute("ready"), heard]).toEqual([false, []]);

    says({ type: "ready" }, { origin: "https://shop.example" });
    expect(element.hasAttribute("ready")).toBe(true);
  });

  it("keeps a form that is half filled in when nothing changed", () => {
    const { element, opened } = add();
    const before = opened().href;
    says({ type: "ready" });
    window.history.pushState({}, "", "/?step=2");
    element.setAttribute("product", PRODUCT);

    expect(opened().href).toBe(before);
    expect(element.hasAttribute("ready")).toBe(true);
  });

  it("covers the checkout again when another product opens in it", () => {
    const { element, frame, opened } = add();
    says({ type: "ready" });
    element.setAttribute("product", "https://seller.gumroad.com/l/support");

    expect(opened().pathname).toBe("/l/support");
    expect([element.hasAttribute("ready"), frame.inert]).toEqual([false, true]);
  });

  it.each(["https://evil.example/l/hosting", "https://seller.gumroad.com/posts", ""])(
    "shows no checkout for %j",
    (product) => {
      const { element, frame } = add();
      says({ type: "ready" });
      element.setAttribute("product", product);

      expect(frame.src).toBe("about:blank");
      expect(element.hasAttribute("ready")).toBe(false);
    },
  );

  it("starts over when it comes back to the page, where the browser loads the frame again by itself", () => {
    const loads = vi.spyOn(HTMLIFrameElement.prototype, "src", "set");
    const { element, heard } = add();
    says({ type: "ready" });
    element.remove();
    expect(element.hasAttribute("ready")).toBe(false);
    says({ type: "ready" });
    expect(heard).toHaveLength(1);

    document.body.append(element);
    says({ type: "ready" });
    expect(heard).toHaveLength(2);
    expect(loads).toHaveBeenCalledOnce();
  });

  it("brings a part of the checkout on the screen, and leaves nothing behind", () => {
    const { element } = add();
    const before = element.shadowRoot?.childElementCount;
    const shown = vi.spyOn(HTMLElement.prototype, "scrollIntoView").mockImplementation(function (this: HTMLElement) {
      expect([this.style.top, this.style.height, this.isConnected]).toEqual(["542px", "78px", true]);
    });
    says({ type: "scroll-into-view", top: 542, bottom: 620 });

    expect(shown).toHaveBeenCalledExactlyOnceWith({ behavior: "smooth", block: "nearest" });
    expect(element.shadowRoot?.childElementCount).toBe(before);
  });

  it("stays quiet when a page loads the script twice", () => {
    expect(() => defineCheckoutElement()).not.toThrow();
  });

  it("leaves the link in a browser that is too old for the element", () => {
    const define = vi.spyOn(customElements, "define");
    vi.spyOn(customElements, "get").mockReturnValue(undefined);
    vi.stubGlobal("document", {});
    defineCheckoutElement();

    expect(define).not.toHaveBeenCalled();
  });
});
