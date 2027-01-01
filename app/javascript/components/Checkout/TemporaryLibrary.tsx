import * as React from "react";

import { ProductNativeType } from "$app/parsers/product";
import { freeSignupSummary, purchaseConfirmationMessage } from "$app/utils/purchaseConfirmation";

import type { Creator, Result } from "$app/components/Checkout/cartState";
import { useState } from "$app/components/Checkout/payment";
import { CreateAccountForm } from "$app/components/Checkout/Receipt";
import { OpenFilesAction } from "$app/components/Library/OpenFilesAction";
import { PurchaseConfirmationAlert } from "$app/components/Library/PurchaseConfirmationAlert";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { AuthorByline } from "$app/components/Product/AuthorByline";
import { Thumbnail } from "$app/components/Product/Thumbnail";
import { showAlert } from "$app/components/server-components/Alert";
import { CardContent, Card as UICard } from "$app/components/ui/Card";
import { PageHeader } from "$app/components/ui/PageHeader";
import { ProductCard, ProductCardFigure, ProductCardFooter, ProductCardHeader } from "$app/components/ui/ProductCard";
import { ProductCardGrid } from "$app/components/ui/ProductCardGrid";
import { StretchedLink } from "$app/components/ui/StretchedLink";
import { useRunOnce } from "$app/components/useRunOnce";

const formatName = (productName: string, optionName: string | null) =>
  optionName ? `${productName} - ${optionName}` : productName;

export const TemporaryLibrary = ({
  results,
  canBuyerSignUp,
  openFilesAction = false,
}: {
  results: Result[];
  canBuyerSignUp: boolean;
  openFilesAction?: boolean;
}) => {
  const user = useLoggedInUser();

  const [state] = useState();

  const [confirmation, setConfirmation] = React.useState<string | null>(null);

  useRunOnce(() => {
    const message = purchaseConfirmationMessage({ ...freeSignupSummary(results), email: state.email });
    if (openFilesAction) setConfirmation(message);
    else showAlert(message, "success");
  });

  if (state.status.type !== "finished") return null;
  return (
    <div>
      <PageHeader title="Library" showTitleOnMobile />
      <section className="p-4 md:p-8">
        {openFilesAction ? (
          <PurchaseConfirmationAlert message={confirmation} onClose={() => setConfirmation(null)} />
        ) : null}
        <div className="grid grid-cols-1 items-start gap-x-16 gap-y-8 lg:grid-cols-[var(--grid-cols-sidebar)]">
          {!user && canBuyerSignUp ? (
            <UICard>
              <CardContent>
                <CreateAccountForm
                  createAccountData={{
                    email: state.email,
                    cardParams:
                      // Client-confirm methods carry no cardParamsResult (see Receipt.tsx / #5784).
                      state.status.paymentMethod.type === "not-applicable" ||
                      state.status.paymentMethod.type === "saved" ||
                      state.status.paymentMethod.type === "payment-element-client-confirm"
                        ? null
                        : state.status.paymentMethod.cardParamsResult.cardParams,
                  }}
                  className="grow"
                />
              </CardContent>
            </UICard>
          ) : null}
          <ProductCardGrid>
            {results.flatMap(({ result, item }) => {
              if (!result.success || !result.content_url) return [];
              const card = (
                <Card
                  key={result.id}
                  name={formatName(
                    item.product.name,
                    item.product.options.find(({ id }) => id === item.option_id)?.name ?? null,
                  )}
                  contentUrl={result.content_url}
                  thumbnailUrl={item.product.thumbnail_url}
                  nativeType={item.product.native_type}
                  creator={item.product.creator}
                  openFilesAction={openFilesAction}
                />
              );
              if (!result.bundle_products?.length) return card;
              const bundleProductCards = result.bundle_products.map(({ id, content_url }) => {
                const bundleProduct = item.product.bundle_products.find(({ product_id }) => product_id === id);
                if (!bundleProduct) return null;
                return (
                  <Card
                    key={`${result.id}-${id}`}
                    name={formatName(bundleProduct.name, bundleProduct.variant?.name ?? null)}
                    contentUrl={content_url}
                    thumbnailUrl={bundleProduct.thumbnail_url}
                    nativeType={bundleProduct.native_type}
                    creator={item.product.creator}
                    openFilesAction={openFilesAction}
                  />
                );
              });
              return result.has_bundle_page ? [card, ...bundleProductCards] : bundleProductCards;
            })}
          </ProductCardGrid>
        </div>
      </section>
    </div>
  );
};

const Card = ({
  name,
  contentUrl,
  thumbnailUrl,
  nativeType,
  creator,
  openFilesAction,
}: {
  name: string;
  contentUrl: string | null;
  thumbnailUrl: string | null;
  nativeType: ProductNativeType;
  creator: Creator | null;
  openFilesAction: boolean;
}) => (
  <ProductCard>
    <ProductCardFigure>
      <Thumbnail url={thumbnailUrl} nativeType={nativeType} />
    </ProductCardFigure>
    <ProductCardHeader>
      {contentUrl ? (
        <StretchedLink href={contentUrl} aria-label={name}>
          <h3 itemProp="name">{name}</h3>
        </StretchedLink>
      ) : (
        <h3 itemProp="name">{name}</h3>
      )}
    </ProductCardHeader>
    <ProductCardFooter>
      {creator ? (
        <div className="p-4">
          <AuthorByline name={creator.name} profileUrl={creator.profile_url} avatarUrl={creator.avatar_url} />
        </div>
      ) : null}
    </ProductCardFooter>
    {openFilesAction && contentUrl ? <OpenFilesAction /> : null}
  </ProductCard>
);
