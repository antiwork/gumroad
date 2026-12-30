import type { LineIconName } from "@/components/icon";
import { isWebPageShown, socialAccountsUrl, WEB_PAGES, webPage, type WebPageId } from "@/lib/web-pages";
import type { Href } from "expo-router";

export type AppPage = {
  title: string;
  icon: LineIconName;
  keywords?: string;
} & ({ href: Href } | { browserUrl: string });

const MAX_PAGES = 3;

const otherPages: AppPage[] = [
  { title: "Create a product", icon: "plus", href: "/create-product", keywords: "new add sell" },
  { title: "Edit profile", icon: "user-circle", href: "/settings/profile", keywords: "bio avatar username" },
  { title: "Payout settings", icon: "dollar-circle", href: "/settings/payments", keywords: "bank account paypal tax" },
  { title: "Export all sales", icon: "arrow-to-bottom-stroke", href: "/sales-export", keywords: "csv customers" },
  { title: "Social accounts", icon: "plug-connect", browserUrl: socialAccountsUrl, keywords: "twitter x connections" },
  { title: "Settings", icon: "cog", href: "/settings/preferences", keywords: "preferences" },
];

const wordsOf = (text: string) => text.toLowerCase().split(/[^a-z0-9]+/);

/** Screens and pages of the app whose name or subject starts with the words of the query. */
export const findPages = (query: string, isCreator: boolean | null): AppPage[] => {
  const queryWords = wordsOf(query).filter(Boolean);
  if (queryWords.length === 0 || query.trim().length < 2) return [];
  const matches = (text: string) => {
    const words = wordsOf(text);
    return queryWords.every((queryWord) => words.some((word) => word.startsWith(queryWord)));
  };

  const webPages = (Object.keys(WEB_PAGES) as WebPageId[])
    .filter((id) => isWebPageShown(id, isCreator))
    .map((id): AppPage => {
      const { title, icon, keywords } = webPage(id);
      return { title, icon, keywords, href: { pathname: "/web/[page]", params: { page: id } } };
    });
  const pages = [...webPages, ...otherPages];
  const byTitle = pages.filter(({ title }) => matches(title));
  const byKeyword = pages.filter((page) => !byTitle.includes(page) && matches(`${page.title} ${page.keywords ?? ""}`));
  return [...byTitle, ...byKeyword].slice(0, MAX_PAGES);
};
