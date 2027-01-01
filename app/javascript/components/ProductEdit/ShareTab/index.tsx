import { CartPlus } from "@boxicons/react";
import * as React from "react";

import { Button } from "$app/components/Button";
import { CopyToClipboard } from "$app/components/CopyToClipboard";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { useDiscoverUrl } from "$app/components/DomainSettings";
import { Layout, useProductUrl } from "$app/components/ProductEdit/Layout";
import { ProductPreview } from "$app/components/ProductEdit/ProductPreview";
import { CartRecoveryCard } from "$app/components/ProductEdit/ShareTab/CartRecoveryCard";
import { DiscoverEligibilityChecklist } from "$app/components/ProductEdit/ShareTab/DiscoverEligibilityChecklist";
import { DiscoverEligibilityPromo } from "$app/components/ProductEdit/ShareTab/DiscoverEligibilityPromo";
import { LandingPageEditor } from "$app/components/ProductEdit/ShareTab/LandingPageEditor";
import { ProfileSectionsEditor } from "$app/components/ProductEdit/ShareTab/ProfileSectionsEditor";
import { ShareYourLaunchCard } from "$app/components/ProductEdit/ShareTab/ShareYourLaunchCard";
import { TagSelector } from "$app/components/ProductEdit/ShareTab/TagSelector";
import { TaxonomyAttributesEditor } from "$app/components/ProductEdit/ShareTab/TaxonomyAttributesEditor";
import { TaxonomyEditor } from "$app/components/ProductEdit/ShareTab/TaxonomyEditor";
import { WaitlistCard } from "$app/components/ProductEdit/ShareTab/WaitlistCard";
import { useProductEditContext } from "$app/components/ProductEdit/state";
import { ShareButtons } from "$app/components/ShareButtons";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset } from "$app/components/ui/Fieldset";
import { Switch } from "$app/components/ui/Switch";

export const ShareTab = () => {
  const currentSeller = useCurrentSeller();

  const {
    product,
    uniquePermalink,
    updateProduct,
    customHtmlPagesEnabled,
    profileSections,
    taxonomies,
    taxonomyAttributes,
    isListedOnDiscover,
    discoverReasons,
    accountUnderReview,
    riskReviewReason,
    autoMarketingEnabled,
    waitlist,
  } = useProductEditContext();

  const url = useProductUrl();
  const checkoutUrl = useProductUrl({ wanted: true });
  const discoverUrl = useDiscoverUrl();

  if (!currentSeller) return;
  const discoverLink = new URL(discoverUrl);
  discoverLink.searchParams.set("query", product.name);

  return (
    <Layout preview={<ProductPreview />}>
      <div className="squished">
        <form>
          <section className="grid gap-8 p-4! md:p-8! mobile-app:gap-4">
            <DiscoverEligibilityPromo rememberDismissal={product.is_published} />
            {product.is_published ? (
              <>
                <header className="mobile-app:-mb-2">
                  <h2>Share</h2>
                </header>
                <ShareButtons url={url} twitterText={`Buy ${product.name} on @Gumroad`} facebookText={product.name}>
                  <CopyToClipboard text={checkoutUrl} copyTooltip="Copy checkout URL" tooltipPosition="top">
                    <Button>
                      <CartPlus className="size-5" />
                      Copy checkout URL
                    </Button>
                  </CopyToClipboard>
                </ShareButtons>
              </>
            ) : (
              <Alert role="status" variant="info">
                Share links appear here once you publish. Unpublished products don't appear on your profile.
              </Alert>
            )}
            {waitlist && product.is_published ? (
              <WaitlistCard waitlist={waitlist} productName={product.name} productPermalink={uniquePermalink} />
            ) : null}
            {autoMarketingEnabled && product.is_published ? (
              <>
                <ShareYourLaunchCard productPermalink={uniquePermalink} />
                <CartRecoveryCard productPermalink={uniquePermalink} />
              </>
            ) : null}
          </section>
          {customHtmlPagesEnabled ? (
            <LandingPageEditor
              uniquePermalink={uniquePermalink}
              url={url}
              hasLandingPage={!!product.custom_html?.trim()}
              onRemoved={() => updateProduct({ custom_html: null })}
            />
          ) : null}
          <ProfileSectionsEditor
            sectionIds={product.section_ids}
            onChange={(sectionIds) => updateProduct({ section_ids: sectionIds })}
            profileSections={profileSections}
          />
          <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
            <header className="mobile-app:-mb-2">
              <h2>Search engines</h2>
            </header>
            <Fieldset>
              <Switch
                checked={product.exclude_from_search}
                onChange={(e) => updateProduct({ exclude_from_search: e.target.checked })}
                label="Keep this product out of Google and other search results"
              />
            </Fieldset>
            <p>
              Buyers who have the link can still open and buy the product. Google may take a few weeks to drop a page it
              has already indexed.
            </p>
          </section>
          <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
            <header
              className="mobile-app:-mb-2"
              style={{ display: "flex", alignItems: "center", justifyContent: "space-between" }}
            >
              <h2>Gumroad Discover</h2>
              <a href="/help/article/79-gumroad-discover" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </header>
            {isListedOnDiscover ? (
              <Alert role="status" variant="success">
                <div className="flex flex-col justify-between sm:flex-row">
                  {product.name} is listed on Gumroad Discover.
                  <a href={discoverLink.toString()}>View</a>
                </div>
              </Alert>
            ) : null}
            <DiscoverEligibilityChecklist
              reasons={discoverReasons}
              isPublished={product.is_published}
              accountUnderReview={accountUnderReview}
              riskReviewReason={riskReviewReason}
            />
            <div className="flex flex-col gap-4">
              <p>
                Gumroad Discover recommends your products to prospective customers for a flat 30% fee on each sale,
                helping you grow beyond your existing following and find even more people who care about your work.
              </p>
              <p>When enabled, the product will also become part of the Gumroad affiliate program.</p>
            </div>
            <TaxonomyEditor
              taxonomyId={product.taxonomy_id}
              onChange={(taxonomy_id) => updateProduct({ taxonomy_id })}
              taxonomies={taxonomies}
            />
            <TaxonomyAttributesEditor
              attributes={taxonomyAttributes.filter((attribute) => attribute.taxonomy_id === product.taxonomy_id)}
              values={product.taxonomy_attribute_values}
              inferredValues={product.inferred_taxonomy_attribute_values}
              setValues={(taxonomy_attribute_values) => updateProduct({ taxonomy_attribute_values })}
            />
            <TagSelector tags={product.tags} onChange={(tags) => updateProduct({ tags })} />
            <Fieldset className="mobile-app:gap-4">
              <Switch
                checked={product.display_product_reviews}
                onChange={(e) => updateProduct({ display_product_reviews: e.target.checked })}
                label="Display your product's 1-5 star rating to prospective customers"
              />
              <Switch
                checked={product.is_adult}
                onChange={(e) => updateProduct({ is_adult: e.target.checked })}
                label={
                  <>
                    This product contains content meant{" "}
                    <a href="/help/article/156-gumroad-and-adult-content" target="_blank" rel="noreferrer">
                      only for adults,
                    </a>{" "}
                    including the preview
                  </>
                }
              />
            </Fieldset>
          </section>
        </form>
      </div>
    </Layout>
  );
};
