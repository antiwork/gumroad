import { usePage } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";

import { categorySticker, helpCenterHero } from "$app/components/HelpCenterPage/illustrations";
import { ArticleLink } from "$app/components/HelpCenterPage/types";
import { NavigationButtonInertia } from "$app/components/NavigationButton";
import { SUPPORT_EMAIL } from "$app/components/Support/ContactSupportModal";
import { Input } from "$app/components/ui/Input";

import { HelpCenterLayout } from "../Layout";

interface Category {
  url: string;
  slug: string;
  title: string;
  audience: string;
  articles: ArticleLink[];
}

interface ArticlesIndexPageProps {
  categories: Category[];
}

const escapeRegExp = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/gu, "\\$&");

const renderHighlightedText = (text: string, searchTerm: string): React.ReactNode => {
  if (!searchTerm) return text;

  const escaped = escapeRegExp(searchTerm);
  const regex = new RegExp(`(${escaped})`, "giu");

  return (
    <span
      dangerouslySetInnerHTML={{
        __html: text.replace(regex, (match) => `<mark class="highlight rounded-xs bg-pink">${match}</mark>`),
      }}
    />
  );
};

const CategoryArticles = ({ category, searchTerm }: { category: Category; searchTerm: string }) => {
  if (category.articles.length === 0) return null;

  const sticker = categorySticker(category.slug);

  return (
    <div className="w-full">
      <div className="mb-4 flex items-center gap-3">
        {sticker ? <img src={sticker} alt="" width={64} height={64} className="size-16 shrink-0" /> : null}
        <h2 className="font-semibold">{category.title}</h2>
      </div>
      <div
        className="w-full grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4"
        style={{ display: "grid", gridAutoRows: "160px" }}
      >
        {category.articles.map((article) => (
          <NavigationButtonInertia
            key={article.url}
            href={article.url}
            color="filled"
            className="box-border! flex! h-full! w-full! items-center! justify-center! p-12! text-center text-xl!"
          >
            {renderHighlightedText(article.title, searchTerm)}
          </NavigationButtonInertia>
        ))}
      </div>
    </div>
  );
};

export default function HelpCenterIndex() {
  const { categories } = cast<ArticlesIndexPageProps>(usePage().props);
  const [searchTerm, setSearchTerm] = React.useState("");

  const filteredCategories = searchTerm
    ? categories.map((category) => ({
        ...category,
        articles: category.articles.filter((article) => article.title.toLowerCase().includes(searchTerm.toLowerCase())),
      }))
    : categories;

  return (
    <HelpCenterLayout>
      <div className="flex flex-col overflow-hidden rounded-sm border border-black bg-orange text-black md:flex-row">
        <div className="flex flex-1 flex-col justify-center gap-4 p-6 md:p-10">
          <h2 className="text-3xl font-bold md:text-4xl">How can we help?</h2>
          <p className="text-lg">Guides for selling your work and for the things you've bought on Gumroad.</p>
          <Input
            type="text"
            autoFocus
            value={searchTerm}
            onChange={(e) => setSearchTerm(e.target.value)}
            placeholder="Search articles..."
            className="w-full"
          />
        </div>
        <img
          src={helpCenterHero.src}
          alt={helpCenterHero.alt}
          width={520}
          height={240}
          className="h-auto w-full max-w-[520px] self-center px-6 md:w-1/2 md:self-end md:pt-4 md:pr-6 md:pl-0"
        />
      </div>
      {filteredCategories.every((category) => category.articles.length === 0) ? (
        <p role="status" className="mt-12">
          No articles match “{searchTerm}”. Try fewer words, or <a href={`mailto:${SUPPORT_EMAIL}`}>email support</a>.
        </p>
      ) : null}
      <div className="mt-12 space-y-12">
        {filteredCategories.map((category) => (
          <CategoryArticles key={category.url} category={category} searchTerm={searchTerm} />
        ))}
      </div>
    </HelpCenterLayout>
  );
}
