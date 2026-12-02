import { cleanAddressBarForTag, sanitizedPageLocation } from "$app/data/google_analytics";

type InitialPage = { url: string };

function withoutHash(url: URL) {
  const copy = new URL(url.href);
  copy.hash = "";
  return copy.href;
}

// The analytics tag removes secret query parameters (reset_password_token, ...)
// from the address bar before Inertia starts. Inertia's first page set then sees
// a page.url that no longer matches the address bar and calls history.pushState
// with the original URL, which puts the secret back where the tag reads it
// (gumroad#9319). When the two URLs differ only by those secrets, give Inertia
// the address bar's URL, so that its own same-URL rule replaces the entry.
// Any other difference, including no cleanup at all (tag off, or cleanup
// failed), leaves the page untouched.
export function alignInitialPageUrl<T extends InitialPage>(page: T): T {
  try {
    const current = new URL(window.location.href);
    const pageUrl = new URL(page.url, current);
    if (withoutHash(pageUrl) === withoutHash(current)) return page;
    const cleaned = sanitizedPageLocation(pageUrl.href);
    if (cleaned === "" || withoutHash(new URL(cleaned)) !== withoutHash(current)) return page;
    return { ...page, url: current.pathname + current.search };
  } catch {
    return page;
  }
}

// Cleans the address bar for the tag, then reads the page Inertia would read from the DOM (data-page on the root element,
// or the JSON script element) and aligns its url. Returns undefined when there
// is nothing to read, so Inertia falls back to its own lookup.
export function initialPageForAddressBar(id = "app"): InitialPage | undefined {
  if (typeof document === "undefined") return undefined;
  try {
    // The base entry may run after this one, so do the cleanup here too.
    cleanAddressBarForTag();
    const raw =
      document.getElementById(id)?.dataset.page ??
      document.querySelector(`script[data-page="${id}"][type="application/json"]`)?.textContent;
    if (!raw) return undefined;
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- Inertia's own page JSON
    return alignInitialPageUrl(JSON.parse(raw) as InitialPage);
  } catch {
    return undefined;
  }
}
