import { Link } from "@boxicons/react";
import { usePage } from "@inertiajs/react";
import React from "react";
import ReactDOMServer from "react-dom/server";

import { usePersistentExternalScript } from "$app/hooks/usePersistentExternalScript";
import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import {
  buildAnalyticsCodeToCopy,
  buildCheckoutCodeToCopy,
  buildEmbedCodeToCopy,
  buildOverlayCodeToCopy,
} from "$app/utils/widgetCodeToCopyBuilders";

import { Button } from "$app/components/Button";
import { CopyToClipboard } from "$app/components/CopyToClipboard";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { CodeContainer } from "$app/components/Developer/CodeContainer";
import { FollowFormEmbed, FOLLOW_FORM_EMBED_INPUT_ID } from "$app/components/Developer/FollowFormEmbed";
import { Layout } from "$app/components/Developer/Layout";
import { ProductSelect, Product } from "$app/components/Developer/ProductSelect";
import { Tab, Tabs } from "$app/components/Developer/Tabs";
import { useHasChanged } from "$app/components/Developer/useHasChanged";
import { DomainSettingsProvider, useDomains } from "$app/components/DomainSettings";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { FormSection } from "$app/components/ui/FormSection";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Switch } from "$app/components/ui/Switch";
import { Textarea } from "$app/components/ui/Textarea";

type WidgetsPageProps = {
  default_product: Product;
  display_product_select: boolean;
  products: Product[];
  affiliated_products: Product[];
  has_checkout_website: boolean;
};

export default function PublicWidgets() {
  const props = cast<WidgetsPageProps>(usePage().props);

  usePersistentExternalScript("/js/gumroad.js");
  usePersistentExternalScript("/js/gumroad-embed.js");

  const currentSeller = useCurrentSeller();
  const domains = useDomains();

  const copyButtonUID = React.useId();
  const followFormEmbedUID = React.useId();
  const [followFormEmbedHTML, setFollowFormEmbedHTML] = React.useState("");
  React.useEffect(
    () =>
      setFollowFormEmbedHTML(
        currentSeller
          ? ReactDOMServer.renderToString(
              <DomainSettingsProvider value={domains}>
                <FollowFormEmbed sellerId={currentSeller.id} />
              </DomainSettingsProvider>,
            )
          : "",
      ),
    [currentSeller],
  );

  return (
    <Layout currentPage="widgets">
      <form>
        <FormSection
          header={
            <>
              <h3>Share your product</h3>
              <p>
                You can easily bring the Gumroad purchase page right into your site, without directing your buyers
                elsewhere.{" "}
                <a href="/help/article/44-build-gumroad-into-your-website" target="_blank" rel="noreferrer">
                  Learn more
                </a>
              </p>
            </>
          }
        >
          <div>
            <Widgets
              display_product_select={props.display_product_select}
              products={props.products}
              affiliated_products={props.affiliated_products}
              default_product={props.default_product}
              has_checkout_website={props.has_checkout_website}
            />
          </div>
        </FormSection>
        {currentSeller ? (
          <FormSection
            header={
              <>
                <h3>Subscribe form</h3>
                <p>
                  Share your subscribe form on any website or blog using an embed or URL.{" "}
                  <a href="/help/article/170-audience" target="_blank" rel="noreferrer">
                    Learn more
                  </a>
                </p>
              </>
            }
          >
            <Fieldset>
              <FieldsetTitle>
                <Label htmlFor={copyButtonUID}>Share your subscribe page and grow your audience</Label>
              </FieldsetTitle>
              <CopyToClipboard
                text={Routes.custom_domain_subscribe_url({ host: currentSeller.subdomain })}
                copyTooltip="Copy link"
                tooltipPosition="bottom"
              >
                <Button id={copyButtonUID} color="primary">
                  <Link className="size-5" />
                  Copy link
                </Button>
              </CopyToClipboard>
            </Fieldset>
            <Fieldset>
              <FieldsetTitle>
                <Label htmlFor={FOLLOW_FORM_EMBED_INPUT_ID}>Test your subscribe form with your email</Label>
              </FieldsetTitle>
              <FollowFormEmbed sellerId={currentSeller.id} preview />
            </Fieldset>
            <Fieldset>
              <FieldsetTitle>
                <Label htmlFor={followFormEmbedUID}>Subscribe form embed code</Label>
                <CopyToClipboard text={followFormEmbedHTML} copyTooltip="Copy to Clipboard" tooltipPosition="top">
                  <LinkButton className="font-normal">Copy embed code</LinkButton>
                </CopyToClipboard>
              </FieldsetTitle>
              <Textarea id={followFormEmbedUID} value={followFormEmbedHTML} readOnly />
            </Fieldset>
          </FormSection>
        ) : null}
      </form>
    </Layout>
  );
}

const Widgets = ({
  display_product_select,
  products,
  affiliated_products,
  default_product,
  has_checkout_website,
}: WidgetsPageProps) => {
  const [selectedProduct, setSelectedProduct] = React.useState(default_product);
  const [selectedTab, setSelectedTab] = React.useState<Tab>("overlay");
  const overlayTabpanelUID = React.useId();
  const embedTabpanelUID = React.useId();
  const checkoutTabpanelUID = React.useId();
  const analyticsTabpanelUID = React.useId();

  const checkoutProducts = products.filter((product) => product.checkout_url);
  const checkoutProduct = selectedProduct.checkout_url ? selectedProduct : checkoutProducts[0];

  const productSelect = (
    <ProductSelect
      selectedProductUrl={selectedProduct.url}
      products={products}
      affiliatedProducts={affiliated_products}
      onProductSelectChange={setSelectedProduct}
    />
  );

  return (
    <div className="scoped-tailwind-preflight grid gap-4">
      <Tabs
        tab={selectedTab}
        setTab={setSelectedTab}
        overlayTabpanelUID={overlayTabpanelUID}
        embedTabpanelUID={embedTabpanelUID}
        checkoutTabpanelUID={checkoutProduct ? checkoutTabpanelUID : undefined}
        analyticsTabpanelUID={analyticsTabpanelUID}
      />
      <div
        role="tabpanel"
        id={overlayTabpanelUID}
        className={classNames("grid gap-6 rounded-sm border bg-background p-4", selectedTab !== "overlay" && "hidden")}
      >
        {display_product_select ? productSelect : null}
        <OverlayPanel selectedProduct={selectedProduct} />
      </div>
      <div
        role="tabpanel"
        id={embedTabpanelUID}
        className={classNames("grid gap-6 rounded-sm border bg-background p-4", selectedTab !== "embed" && "hidden")}
      >
        {display_product_select ? productSelect : null}
        <EmbedPanel selectedProduct={selectedProduct} />
      </div>
      {checkoutProduct?.checkout_url ? (
        <div
          role="tabpanel"
          id={checkoutTabpanelUID}
          className={classNames("grid gap-6 rounded-sm border bg-background p-4", selectedTab !== "checkout" && "hidden")}
        >
          {display_product_select ? (
            <ProductSelect
              selectedProductUrl={checkoutProduct.url}
              products={checkoutProducts}
              affiliatedProducts={[]}
              onProductSelectChange={setSelectedProduct}
            />
          ) : null}
          {/* The code box measures its height when it mounts, which must not happen while the tab is hidden. */}
          {selectedTab === "checkout" ? (
            <CheckoutPanel
              scriptBaseUrl={checkoutProduct.script_base_url}
              checkoutUrl={checkoutProduct.checkout_url}
              hasWebsite={has_checkout_website}
            />
          ) : null}
        </div>
      ) : null}
      <div
        role="tabpanel"
        id={analyticsTabpanelUID}
        className={classNames("grid gap-6 rounded-sm border bg-background p-4", selectedTab !== "analytics" && "hidden")}
      >
        {display_product_select ? productSelect : null}
        <AnalyticsPanel selectedProduct={selectedProduct} />
      </div>
    </div>
  );
};

type PanelProps = {
  selectedProduct: Product;
};

const OverlayPanel = ({ selectedProduct }: PanelProps) => {
  const [isWanted, setIsWanted] = React.useState(false);
  const [buttonText, setButtonText] = React.useState("");
  const [codeToCopy, setCodeToCopy] = React.useState("");
  const [overlayPreviewUrl, setOverlayPreviewUrl] = React.useState("");
  const buttonTextUID = React.useId();
  const overlayPreviewUID = React.useId();

  React.useEffect(() => {
    const { script_base_url: scriptBaseUrl, url: productUrl } = selectedProduct;

    setCodeToCopy(
      buildOverlayCodeToCopy({
        scriptBaseUrl,
        productUrl,
        isWanted,
        buttonText,
      }),
    );
  }, [selectedProduct, buttonText, isWanted]);

  React.useEffect(() => setOverlayPreviewUrl(selectedProduct.gumroad_domain_url), [selectedProduct, isWanted]);

  const hasChanged = useHasChanged([overlayPreviewUrl, isWanted]);

  return (
    <>
      <div style={{ display: "flex", flexWrap: "wrap", gap: "var(--spacer-5)" }}>
        <Fieldset style={{ flexGrow: 1 }}>
          <FieldsetTitle>
            <Label htmlFor={buttonTextUID}>Button text</Label>
          </FieldsetTitle>
          <Input
            id={buttonTextUID}
            type="text"
            value={buttonText}
            onChange={(evt) => setButtonText(evt.target.value)}
          />
        </Fieldset>
        <Fieldset>
          <FieldsetTitle>
            <Label htmlFor={overlayPreviewUID}>Button Preview</Label>
          </FieldsetTitle>
          {!hasChanged ? (
            <a
              id={overlayPreviewUID}
              href={overlayPreviewUrl}
              className="gumroad-button"
              data-gumroad-overlay-checkout={isWanted}
            >
              {/* Without <span> React overwrites overlay script changes  - https://github.com/gumroad/web/pull/27983 */}
              <span>{buttonText || "Buy on"}</span>
            </a>
          ) : null}
        </Fieldset>
      </div>
      <CodeContainer codeToCopy={codeToCopy} />
      <Fieldset className="grid gap-4">
        <Switch label="Send directly to checkout page" checked={isWanted} onChange={(e) => setIsWanted(e.target.checked)} />
      </Fieldset>
    </>
  );
};

const EmbedPanel = ({ selectedProduct }: PanelProps) => {
  const [codeToCopy, setCodeToCopy] = React.useState("");

  React.useEffect(() => {
    const { script_base_url: scriptBaseUrl, url: productUrl } = selectedProduct;

    setCodeToCopy(buildEmbedCodeToCopy({ scriptBaseUrl, productUrl }));
  }, [selectedProduct]);

  const hasChanged = useHasChanged([selectedProduct.url]);

  return (
    <>
      <div className="embed-preview-wrapper">
        {!hasChanged ? (
          <div>
            <div className="gumroad-product-embed">
              <a href={selectedProduct.url}>Loading...</a>
            </div>
          </div>
        ) : null}
      </div>
      <CodeContainer codeToCopy={codeToCopy} />
    </>
  );
};

const CheckoutPanel = ({
  scriptBaseUrl,
  checkoutUrl,
  hasWebsite,
}: {
  scriptBaseUrl: string;
  checkoutUrl: string;
  hasWebsite: boolean;
}) => (
  <>
    {hasWebsite ? (
      <p>
        The checkout opens only on websites you added.{" "}
        <a href={Routes.settings_advanced_path()} className="underline">Edit your websites in Settings</a>.
      </p>
    ) : (
      <Alert variant="warning">
        First, <a href={Routes.settings_advanced_path()} className="underline">add your website in Settings</a>. Until then, your page shows a
        link to buy on Gumroad.
      </Alert>
    )}
    <CodeContainer codeToCopy={buildCheckoutCodeToCopy({ scriptBaseUrl, checkoutUrl })} />
    <p>
      To set the version, quantity, or colors,{" "}
      <a href="/help/article/44-build-gumroad-into-your-website#checkout-on-your-website" className="underline" target="_blank" rel="noreferrer">
        edit the code with our guide
      </a>
      .
    </p>
  </>
);

const AnalyticsPanel = ({ selectedProduct }: PanelProps) => {
  const [codeToCopy, setCodeToCopy] = React.useState("");

  React.useEffect(() => {
    const { script_base_url: scriptBaseUrl, url: productUrl, analytics_script_token: analyticsScriptToken } = selectedProduct;
    setCodeToCopy(buildAnalyticsCodeToCopy({ scriptBaseUrl, productUrl, analyticsScriptToken }));
  }, [selectedProduct]);

  return (
    <>
      <p>
        Paste this on any page you sell from. It counts a view in your Gumroad analytics when someone loads that page.
      </p>
      <CodeContainer codeToCopy={codeToCopy} />
    </>
  );
};
