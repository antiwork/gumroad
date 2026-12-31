import * as React from "react";

import { NavigationButton } from "$app/components/Button";
import { Alert } from "$app/components/ui/Alert";
import { Details, DetailsToggle } from "$app/components/ui/Details";

// The products that offer this one at checkout. `any` stands for every other product of the seller,
// and then `products` is empty.
export type SoldWith = { any: boolean; products: { name: string; url: string }[] };

const MAX_PRODUCTS = 3;

const ProductLinks = ({ products }: { products: SoldWith["products"] }) => (
  <ul className="list-disc pl-5">
    {products.map(({ name, url }) => (
      <li key={url}>
        <a href={url} target="_top" className="underline">
          {name}
        </a>
      </li>
    ))}
  </ul>
);

// Like the buy button it stands in for, it leaves a widget's frame. The notice has the full name.
const NextStepButton = ({ href, children }: { href: string; children: React.ReactNode }) => (
  <NavigationButton href={href} target="_top" color="accent" className="w-full min-w-0">
    <span className="line-clamp-2 text-center">{children}</span>
  </NavigationButton>
);

export const SoldWithNotice = ({
  soldWith: { any, products },
  seller,
}: {
  soldWith: SoldWith;
  seller: { name: string; profile_url: string } | null;
}) => {
  if (any)
    return (
      <>
        <Alert role="status" variant="info">
          This product isn't sold on its own. Buy any other product from {seller?.name ?? "the same seller"}, then add
          this one at checkout.
        </Alert>
        {seller ? <NextStepButton href={seller.profile_url}>View products from {seller.name}</NextStepButton> : null}
      </>
    );

  const [main] = products;
  if (!main)
    return (
      <Alert role="status" variant="warning">
        This product isn't sold on its own, and it can't be bought right now.
      </Alert>
    );

  if (products.length === 1)
    return (
      <>
        <Alert role="status" variant="info">
          This product isn't sold on its own. Buy <strong>{main.name}</strong>, then add this one at checkout.
        </Alert>
        <NextStepButton href={main.url}>View {main.name}</NextStepButton>
      </>
    );

  const more = products.slice(MAX_PRODUCTS);
  return (
    <Alert role="status" variant="info">
      <div className="grid gap-2">
        <p>This product isn't sold on its own. Buy one of these products, then add this one at checkout:</p>
        <ProductLinks products={products.slice(0, MAX_PRODUCTS)} />
        {more.length > 0 ? (
          <Details>
            <DetailsToggle>
              {more.length} more {more.length === 1 ? "product" : "products"}
            </DetailsToggle>
            <ProductLinks products={more} />
          </Details>
        ) : null}
      </div>
    </Alert>
  );
};
