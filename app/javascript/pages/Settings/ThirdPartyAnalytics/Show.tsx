import { ChevronDown, ChevronUp, CodeAlt, Plus, Trash } from "@boxicons/react";
import { useForm, usePage } from "@inertiajs/react";
import * as React from "react";

import { Snippet, SNIPPET_LOCATIONS, ThirdPartyAnalytics } from "$app/data/third_party_analytics";
import { SettingPage } from "$app/parsers/settings";
import { cast } from "$app/utils/cast";

import { Button } from "$app/components/Button";
import { Dropdown } from "$app/components/Dropdown";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Layout as SettingsLayout } from "$app/components/Settings/Layout";
import { TypeSafeOptionSelect } from "$app/components/TypeSafeOptionSelect";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Details, DetailsToggle } from "$app/components/ui/Details";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { FormSection } from "$app/components/ui/FormSection";
import { InlineList } from "$app/components/ui/InlineList";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Placeholder } from "$app/components/ui/Placeholder";
import { Row, RowActions, RowContent, RowDetails, Rows } from "$app/components/ui/Rows";
import { Switch } from "$app/components/ui/Switch";
import { Textarea } from "$app/components/ui/Textarea";

type Products = { permalink: string; name: string }[];

type ThirdPartyAnalyticsPageProps = {
  settings_pages: SettingPage[];
  third_party_analytics: ThirdPartyAnalytics;
  meta_conversions: { token_saved: boolean; token_rejected_at: string | null } | null;
  products: Products;
};

export default function ThirdPartyAnalyticsPage() {
  const props = cast<ThirdPartyAnalyticsPageProps>(usePage().props);
  const loggedInUser = useLoggedInUser();

  const form = useForm({
    user: {
      ...props.third_party_analytics,
      meta_conversions_access_token: "",
      remove_meta_conversions_access_token: false,
    },
  });

  const thirdPartyAnalytics = form.data.user;
  const updateUser = (update: Partial<typeof form.data.user>) =>
    form.setData("user", {
      ...form.data.user,
      ...update,
    });
  const updateThirdPartyAnalytics = (update: Partial<ThirdPartyAnalytics>) => updateUser(update);

  const metaConversions = props.meta_conversions;
  const metaTokenSaved = !!metaConversions?.token_saved && !thirdPartyAnalytics.remove_meta_conversions_access_token;
  const metaTokenRejected = metaTokenSaved && !!metaConversions.token_rejected_at;

  const uid = React.useId();

  const addSnippetButton = (
    <Button
      color="primary"
      onClick={() =>
        updateThirdPartyAnalytics({
          snippets: [
            ...thirdPartyAnalytics.snippets,
            { id: `${NEW_SNIPPET_ID_PREFIX}${Math.random()}`, name: "", location: "receipt", code: "", product: null },
          ],
        })
      }
    >
      <Plus className="size-5" />
      Add snippet
    </Button>
  );
  const handleSave = () => {
    form.transform((data) => ({
      user: {
        ...data.user,
        snippets: data.user.snippets.map((snippet: Snippet) => ({
          ...snippet,
          id: snippet.id && !snippet.id.startsWith(NEW_SNIPPET_ID_PREFIX) ? snippet.id : null,
        })),
      },
    }));

    form.put(Routes.settings_third_party_analytics_path(), {
      preserveScroll: true,
      onSuccess: () =>
        form.setData((data) => ({
          user: { ...data.user, meta_conversions_access_token: "", remove_meta_conversions_access_token: false },
        })),
    });
  };

  return (
    <SettingsLayout
      currentPage="third_party_analytics"
      pages={props.settings_pages}
      onSave={handleSave}
      canUpdate={Boolean(loggedInUser?.policies.settings_third_party_analytics_user.update) && !form.processing}
    >
      <form>
        <FormSection
          header={
            <>
              <h2>Third-party analytics</h2>
              <a href="/help/article/174-third-party-analytics" target="_blank" rel="noreferrer">
                Learn more
              </a>
              <div>
                You can add a Facebook or TikTok tracking pixel and link your Google Analytics properties to track your
                visitors.
              </div>
            </>
          }
        >
          <Details open={!thirdPartyAnalytics.disable_third_party_analytics}>
            <DetailsToggle chevronPosition="none" className="mb-0">
              <Switch
                checked={!thirdPartyAnalytics.disable_third_party_analytics}
                onChange={(evt) => updateThirdPartyAnalytics({ disable_third_party_analytics: !evt.target.checked })}
                label="Enable third-party analytics services"
              />
            </DetailsToggle>
            <Dropdown className="flex flex-col gap-4">
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}googleAnalyticsId`}>Google Analytics Property ID</Label>
                  <a
                    href="/help/article/174-third-party-analytics#Google-Analytics-Ib1dB"
                    target="_blank"
                    rel="noreferrer"
                  >
                    Learn more
                  </a>
                </FieldsetTitle>
                <Input
                  id={`${uid}googleAnalyticsId`}
                  type="text"
                  placeholder="G-ABCD232DSE"
                  value={thirdPartyAnalytics.google_analytics_id}
                  onChange={(evt) => updateThirdPartyAnalytics({ google_analytics_id: evt.target.value })}
                />
              </Fieldset>
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}facebookPixel`}>Facebook Pixel</Label>
                  <a href="/help/article/174-third-party-analytics#Meta-Pixel-Yisi6" target="_blank" rel="noreferrer">
                    Learn more
                  </a>
                </FieldsetTitle>
                <Input
                  id={`${uid}facebookPixel`}
                  type="text"
                  placeholder="9127380912836192"
                  value={thirdPartyAnalytics.facebook_pixel_id}
                  onChange={(evt) => updateThirdPartyAnalytics({ facebook_pixel_id: evt.target.value })}
                />
              </Fieldset>
              {metaConversions ? (
                <Fieldset state={metaTokenRejected ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}metaConversionsAccessToken`}>Conversions API access token</Label>
                    <a
                      href="https://developers.facebook.com/documentation/ads-commerce/conversions-api/get-started"
                      target="_blank"
                      rel="noreferrer"
                    >
                      Learn more
                    </a>
                  </FieldsetTitle>
                  <div className="flex items-center gap-2 max-sm:flex-col max-sm:items-stretch">
                    <Input
                      id={`${uid}metaConversionsAccessToken`}
                      type="password"
                      autoComplete="off"
                      className="flex-1 max-sm:flex-none"
                      aria-invalid={metaTokenRejected}
                      aria-describedby={metaTokenRejected ? `${uid}metaConversionsAccessTokenError` : undefined}
                      placeholder={metaTokenSaved ? "Enter a new token to replace it." : ""}
                      value={thirdPartyAnalytics.meta_conversions_access_token}
                      onChange={(evt) =>
                        updateUser({
                          meta_conversions_access_token: evt.target.value,
                          remove_meta_conversions_access_token: false,
                        })
                      }
                    />
                    {metaTokenSaved ? (
                      <>
                        <span className="text-sm whitespace-nowrap text-muted">A token is saved</span>
                        <Button
                          onClick={() =>
                            updateUser({
                              remove_meta_conversions_access_token: true,
                              meta_conversions_access_token: "",
                            })
                          }
                        >
                          Remove token
                        </Button>
                      </>
                    ) : null}
                  </div>
                  {metaTokenRejected ? (
                    <FieldsetDescription id={`${uid}metaConversionsAccessTokenError`} className="text-danger-text">
                      Meta rejected this token. Paste a new one to replace it.
                    </FieldsetDescription>
                  ) : null}
                  <FieldsetDescription className="text-muted">
                    {metaConversions.token_saved && thirdPartyAnalytics.remove_meta_conversions_access_token
                      ? "The token is removed when you update your settings. "
                      : null}
                    For server-side purchase events, Gumroad sends Meta the hashed buyer email, the IP address, the
                    browser user agent, and the order value.
                  </FieldsetDescription>
                </Fieldset>
              ) : null}
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}tiktokPixel`}>TikTok Pixel</Label>
                  <a href="/help/article/174-third-party-analytics#TikTok-Pixel-zK9mP" target="_blank" rel="noreferrer">
                    Learn more
                  </a>
                </FieldsetTitle>
                <Input
                  id={`${uid}tiktokPixel`}
                  type="text"
                  placeholder="CFH83AJC77UUUGLE2TJG"
                  value={thirdPartyAnalytics.tiktok_pixel_id}
                  onChange={(evt) => updateThirdPartyAnalytics({ tiktok_pixel_id: evt.target.value })}
                />
              </Fieldset>
              <Label>
                <Checkbox
                  checked={!thirdPartyAnalytics.skip_free_sale_analytics}
                  onChange={(evt) => updateThirdPartyAnalytics({ skip_free_sale_analytics: !evt.target.checked })}
                />
                Send 'Purchase' events for free ($0) sales
              </Label>
            </Dropdown>
          </Details>
        </FormSection>
        <FormSection header={<h2>Domain verification</h2>}>
          <Details open={thirdPartyAnalytics.enable_verify_domain_third_party_services}>
            <DetailsToggle chevronPosition="none" className="mb-0">
              <Switch
                checked={thirdPartyAnalytics.enable_verify_domain_third_party_services}
                onChange={(evt) =>
                  updateThirdPartyAnalytics({ enable_verify_domain_third_party_services: evt.target.checked })
                }
                label="Verify domain in third-party services"
              />
            </DetailsToggle>
            <Dropdown className="flex flex-col gap-4">
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}facebookMetaTag`}>Facebook Business</Label>
                  <a href="/help/article/290-facebook-domain-verification" target="_blank" rel="noreferrer">
                    Learn more
                  </a>
                </FieldsetTitle>
                <Textarea
                  id={`${uid}facebookMetaTag`}
                  placeholder='<meta name="facebook-domain-verification" content="me2vv6lgwoh" />'
                  value={thirdPartyAnalytics.facebook_meta_tag}
                  onChange={(evt) => updateThirdPartyAnalytics({ facebook_meta_tag: evt.target.value })}
                />
                <FieldsetDescription>
                  Enter meta tag containing the Facebook domain verification code.
                </FieldsetDescription>
              </Fieldset>
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}googleMetaTag`}>Google Search Console</Label>
                  <a
                    href="/help/article/174-third-party-analytics#Google-Search-Console-g7QaR"
                    target="_blank"
                    rel="noreferrer"
                  >
                    Learn more
                  </a>
                </FieldsetTitle>
                <Textarea
                  id={`${uid}googleMetaTag`}
                  placeholder='<meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx" />'
                  value={thirdPartyAnalytics.google_meta_tag}
                  onChange={(evt) => updateThirdPartyAnalytics({ google_meta_tag: evt.target.value })}
                />
                <FieldsetDescription>
                  Enter the HTML tag Google Search Console gives you for the "HTML tag" verification method. It is added
                  to a custom domain's home page, and to a custom HTML profile page on your {`{username}.gumroad.com`}{" "}
                  address too.
                </FieldsetDescription>
              </Fieldset>
            </Dropdown>
          </Details>
        </FormSection>
        <FormSection
          header={
            <>
              <h2>Snippets</h2>
              <div>Add custom JavaScript to pages in the checkout flow.</div>
              <a href="/help/article/174-third-party-analytics#Snippets-j1elc" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </>
          }
        >
          {thirdPartyAnalytics.snippets.length > 0 ? (
            <>
              <Rows role="list">
                {thirdPartyAnalytics.snippets.map((snippet) => (
                  <SnippetRow
                    key={snippet.id}
                    snippet={snippet}
                    thirdPartyAnalytics={thirdPartyAnalytics}
                    updateThirdPartyAnalytics={updateThirdPartyAnalytics}
                    products={props.products}
                  />
                ))}
              </Rows>
              {addSnippetButton}
            </>
          ) : (
            <Placeholder>{addSnippetButton}</Placeholder>
          )}
        </FormSection>
      </form>
    </SettingsLayout>
  );
}

const NEW_SNIPPET_ID_PREFIX = "__GUMROAD";

const LOCATION_TITLES: Record<string, string> = {
  receipt: "Receipt",
  product: "Product page",
  all: "All pages",
};

const SnippetRow = ({
  snippet,
  thirdPartyAnalytics,
  updateThirdPartyAnalytics,
  products,
}: {
  snippet: Snippet;
  thirdPartyAnalytics: ThirdPartyAnalytics;
  updateThirdPartyAnalytics: (update: Partial<ThirdPartyAnalytics>) => void;
  products: Products;
}) => {
  const [expanded, setExpanded] = React.useState(!!snippet.id?.startsWith(NEW_SNIPPET_ID_PREFIX));

  const updateSnippet = (update: Partial<Snippet>) => {
    const snippetIndex = thirdPartyAnalytics.snippets.findIndex(({ id }) => id === snippet.id);
    updateThirdPartyAnalytics({
      snippets: [
        ...thirdPartyAnalytics.snippets.slice(0, snippetIndex),
        { ...snippet, ...update },
        ...thirdPartyAnalytics.snippets.slice(snippetIndex + 1),
      ],
    });
  };

  const uid = React.useId();

  return (
    <Row role="listitem">
      <RowContent>
        <CodeAlt className="type-icon size-5" />
        <div>
          <h4>{snippet.name || "Untitled"}</h4>
          <InlineList>
            <li>{products.find(({ permalink }) => permalink === snippet.product)?.name ?? "All products"}</li>
            <li>{LOCATION_TITLES[snippet.location]}</li>
          </InlineList>
        </div>
      </RowContent>
      <RowActions>
        <Button size="icon" onClick={() => setExpanded((prevExpanded) => !prevExpanded)} aria-label="Edit snippet">
          {expanded ? <ChevronUp className="size-5" /> : <ChevronDown className="size-5" />}
        </Button>
        <Button
          size="icon"
          onClick={() =>
            updateThirdPartyAnalytics({
              snippets: thirdPartyAnalytics.snippets.filter(({ id }) => id !== snippet.id),
            })
          }
          aria-label="Delete snippet"
        >
          <Trash className="size-5" />
        </Button>
      </RowActions>
      {expanded ? (
        <RowDetails className="flex flex-col gap-4">
          <Fieldset>
            <Label htmlFor={`${uid}name`}>Name</Label>
            <Input
              id={`${uid}name`}
              type="text"
              value={snippet.name}
              onChange={(evt) => updateSnippet({ name: evt.target.value })}
            />
          </Fieldset>
          <Fieldset>
            <Label htmlFor={`${uid}location`}>Location</Label>
            <TypeSafeOptionSelect
              id={`${uid}location`}
              value={snippet.location}
              onChange={(key) => updateSnippet({ location: key })}
              options={SNIPPET_LOCATIONS.map((location) => ({
                id: location,
                label: LOCATION_TITLES[location] ?? "Receipt",
              }))}
            />
          </Fieldset>
          <Fieldset>
            <Label htmlFor={`${uid}product`}>Products</Label>
            <TypeSafeOptionSelect
              id={`${uid}product`}
              value={snippet.product ?? ""}
              onChange={(key) => updateSnippet({ product: key || null })}
              options={[
                { id: "", label: "All products" },
                ...products.map(({ permalink, name }) => ({
                  id: permalink,
                  label: name,
                })),
              ]}
            />
          </Fieldset>
          <Fieldset>
            <Label htmlFor={`${uid}code`}>Code</Label>
            <Textarea
              id={`${uid}code`}
              value={snippet.code}
              onChange={(evt) => updateSnippet({ code: evt.target.value })}
            />
          </Fieldset>
        </RowDetails>
      ) : null}
    </Row>
  );
};
