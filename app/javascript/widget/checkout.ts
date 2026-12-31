import { hasType } from "../utils/guards";

import {
  addRememberedAffiliate,
  isHeightMessage,
  isScrollIntoViewMessage,
  isValidHost,
  parseProductURL,
  rememberAffiliate,
  type ScrollIntoViewMessage,
} from "./utils";

const STYLES = `
  :host { display: block; position: relative }
  :host([hidden]), :host([ready]) slot { display: none }
  iframe { display: block; width: 100%; border: 0 }
  :host(:not([ready])) iframe { position: absolute; top: 0; left: 0; opacity: 0; pointer-events: none }
`;

// The checkout of a product as a part of the seller's page:
//
//   <gumroad-checkout product="https://seller.gumroad.com/l/product" appearance='{"theme":"night"}'>
//     <a href="https://seller.gumroad.com/l/product">Buy</a>
//   </gumroad-checkout>
//
// What is between the tags shows until the whole checkout is there, and stays where the seller cannot use it.
// `appearance` can change at any time. The element fires `ready`, and `purchase` with the sales in `detail`.
export const defineCheckoutElement = (customDomain?: string) => {
  // An old browser keeps what is between the tags. A page can load the script twice.
  if (!("adoptedStyleSheets" in document) || customElements.get("gumroad-checkout")) return;

  rememberAffiliate();

  const styles = new CSSStyleSheet();
  styles.replaceSync(STYLES);

  class CheckoutElement extends HTMLElement {
    private readonly frame: HTMLIFrameElement;
    // The checkout is on our domain, also when the product is on the seller's. Null until it listens.
    private origin: string | null;

    constructor() {
      super();
      this.origin = null;
      this.frame = document.createElement("iframe");
      this.frame.title = "Checkout";
      this.frame.allow = "payment";
      this.frame.loading = "lazy";
      const root = this.attachShadow({ mode: "open" });
      root.adoptedStyleSheets = [styles];
      root.append(document.createElement("slot"), this.frame);
    }

    static get observedAttributes() {
      return ["product", "appearance"];
    }

    connectedCallback() {
      window.addEventListener("message", this);
      this.open();
    }

    // A frame loads again when its element comes back to the page.
    disconnectedCallback() {
      window.removeEventListener("message", this);
      this.cover();
    }

    attributeChangedCallback(name: string, before: string | null, now: string | null) {
      if (!this.isConnected || before === now) return;
      if (name === "product") this.open();
      else this.dress();
    }

    handleEvent({ source, origin, data }: MessageEvent<unknown>) {
      if (source !== this.frame.contentWindow || !isValidHost(new URL(origin), customDomain)) return;

      if (hasType(data, "loaded")) {
        this.origin = origin;
        this.dress();
      } else if (isHeightMessage(data)) {
        this.frame.style.height = `${data.height}px`;
      } else if (isScrollIntoViewMessage(data)) {
        this.show(data);
      } else if (hasType(data, "ready")) {
        this.toggleAttribute("ready", true);
        this.frame.inert = false;
        this.dispatchEvent(new Event("ready"));
      } else if (hasType(data, "purchase")) {
        this.dispatchEvent(new CustomEvent("purchase", { detail: { sales: data.sales } }));
      }
    }

    private open() {
      const url = parseProductURL(this.getAttribute("product") ?? "", customDomain);
      if (url) addRememberedAffiliate(url);
      url?.searchParams.set("wanted", "true");
      url?.searchParams.set("embed", "true");
      const address = url?.href ?? "about:blank";
      if (this.frame.src === address) return;
      this.cover();
      this.frame.src = address;
    }

    private cover() {
      this.toggleAttribute("ready", false);
      this.frame.inert = true;
      this.origin = null;
    }

    // `scrollIntoView` also moves a dialog or a panel around the element, and knows the page's `scroll-padding`.
    private show({ top, bottom }: ScrollIntoViewMessage) {
      const part = document.createElement("div");
      part.style.cssText = `position: absolute; top: ${top}px; height: ${bottom - top}px; scroll-margin: 5rem`;
      this.shadowRoot?.append(part);
      part.scrollIntoView({ behavior: "smooth", block: "nearest" });
      part.remove();
    }

    // A message and not a new address, which would empty a form that is half filled in.
    private dress() {
      if (!this.origin) return;
      const appearance: unknown = JSON.parse(this.getAttribute("appearance") ?? "null");
      this.frame.contentWindow?.postMessage({ type: "appearance", appearance }, this.origin);
    }
  }

  customElements.define("gumroad-checkout", CheckoutElement);
};
