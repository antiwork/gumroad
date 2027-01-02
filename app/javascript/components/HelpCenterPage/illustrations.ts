import addingAProductBanner from "$assets/images/help-center/illustrations/article-adding-a-product.svg";
import gettingPaidBanner from "$assets/images/help-center/illustrations/article-getting-paid.svg";
import gumroadsFeesBanner from "$assets/images/help-center/illustrations/article-gumroads-fees.svg";
import accessingYourPurchaseSticker from "$assets/images/help-center/illustrations/category-accessing-your-purchase.svg";
import addAProductSticker from "$assets/images/help-center/illustrations/category-add-a-product.svg";
import advancedSticker from "$assets/images/help-center/illustrations/category-advanced.svg";
import beforeYouBuySticker from "$assets/images/help-center/illustrations/category-before-you-buy.svg";
import contactGumroadSticker from "$assets/images/help-center/illustrations/category-contact-gumroad.svg";
import getPaidSticker from "$assets/images/help-center/illustrations/category-get-paid.svg";
import issuesWithYourPurchaseSticker from "$assets/images/help-center/illustrations/category-issues-with-your-purchase.svg";
import marketYourWorkSticker from "$assets/images/help-center/illustrations/category-market-your-work.svg";
import openAnAccountSticker from "$assets/images/help-center/illustrations/category-open-an-account.svg";
import receiptsAndRefundsSticker from "$assets/images/help-center/illustrations/category-receipts-and-refunds.svg";
import startSellingSticker from "$assets/images/help-center/illustrations/category-start-selling.svg";
import heroImage from "$assets/images/help-center/illustrations/hero.svg";

export type Illustration = { src: string; alt: string };

export const helpCenterHero: Illustration = {
  src: heroImage,
  alt: "Two Gumroad characters. One asks “How?” and the other answers “Easy!”",
};

// A sticker always sits next to the name of its category, so it is decorative and has no alt text.
const CATEGORY_STICKERS: Record<string, string> = {
  "219-after-your-purchase": accessingYourPurchaseSticker,
  "220-before-you-buy": beforeYouBuySticker,
  "316-open-an-account": openAnAccountSticker,
  "318-add-a-product": addAProductSticker,
  "319-start-selling": startSellingSticker,
  "320-get-paid": getPaidSticker,
  "321-advanced": advancedSticker,
  "322-contact-gumroad": contactGumroadSticker,
  "328-market-your-work": marketYourWorkSticker,
  "337-receipts-and-refunds": receiptsAndRefundsSticker,
  "338-issues-with-your-purchase": issuesWithYourPurchaseSticker,
};

// A banner explains its article, so the alt text says what the picture says.
const ARTICLE_BANNERS: Record<string, Illustration> = {
  "13-getting-paid": {
    src: gettingPaidBanner,
    alt: "A Gumroad character says “Paid!” while coins travel to a bank.",
  },
  "66-gumroads-fees": {
    src: gumroadsFeesBanner,
    alt: "A calendar page reads “$0 a month” and a price tag reads “10% + $0.50, direct sale”.",
  },
  "149-adding-a-product": {
    src: addingAProductBanner,
    alt: "A new product gets a “$5+” price tag, and a Gumroad character says “Published!”",
  },
};

export const categorySticker = (categorySlug: string): string | undefined => CATEGORY_STICKERS[categorySlug];

export const articleBanner = (articleSlug: string): Illustration | undefined => ARTICLE_BANNERS[articleSlug];
