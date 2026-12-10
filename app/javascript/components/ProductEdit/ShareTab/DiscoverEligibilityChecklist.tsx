import * as React from "react";

import { Alert } from "$app/components/ui/Alert";

// Mirrors Product::Recommendations#recommendable_reasons and User::Recommendations#recommendable_reasons.
// A key the seller has not failed is absent from the unmet list, so a gate added on the server without
// copy here still shows up (humanized) instead of silently vanishing.
const CRITERIA: { key: string; label: string; fix: string }[] = [
  {
    key: "alive",
    label: "This product is deleted.",
    fix: "Restore it from your archived products.",
  },
  {
    key: "not_archived",
    label: "This product is archived.",
    fix: "Unarchive it to make it visible again.",
  },
  {
    key: "reviews_displayed",
    label: "Product reviews are turned off.",
    fix: 'Turn them back on with the "Display your product\'s 1-5 star rating to prospective customers" switch below.',
  },
  {
    key: "not_sold_out",
    label: "This product is sold out.",
    fix: "Raise the available quantity, or remove the purchase limit.",
  },
  {
    key: "taxonomy_filled",
    label: "This product has no category.",
    fix: "Pick a category below.",
  },
  {
    key: "sale_made",
    label: "This product hasn't made a sale yet.",
    fix: "Discover only lists products with at least one successful sale.",
  },
  {
    key: "user_name_filled",
    label: "Your profile has no name.",
    fix: "Add your name or username in your profile settings.",
  },
  {
    key: "user_not_deleted",
    label: "Your account is marked for deletion.",
    fix: "Contact support to reopen it.",
  },
  {
    key: "user_payout_filled",
    label: "You haven't set up a payout method.",
    fix: "Add one in payments settings.",
  },
  {
    key: "user_compliant",
    label: "Your account is still under risk review.",
    fix: "Discover stays off until the review finishes. Connecting your largest social account in payouts settings gives the review more to go on.",
  },
];

const humanize = (key: string) => {
  const words = key.replace(/^user_/u, "").replace(/_/gu, " ");
  return `${words.charAt(0).toUpperCase()}${words.slice(1)}.`;
};

// `alive` is `Link#alive?`, which is also false for a listing that has never been published
// (`purchase_disabled_at` is set from creation). Calling that state "deleted" sent sellers to
// archived products to hunt for a product that was only still a draft (gp#5187).
const UNPUBLISHED_ALIVE = {
  label: "This product isn't published yet.",
  fix: "Publish it to be considered for Discover.",
};

export const unmetDiscoverCriteria = (
  reasons: Record<string, boolean>,
  { isPublished = true }: { isPublished?: boolean } = {},
) => {
  const known = new Set(CRITERIA.map((criterion) => criterion.key));
  const unmet = CRITERIA.filter((criterion) => reasons[criterion.key] === false).map((criterion) =>
    criterion.key === "alive" && !isPublished ? { ...criterion, ...UNPUBLISHED_ALIVE } : criterion,
  );
  const unknown = Object.entries(reasons)
    .filter(([key, met]) => met === false && !known.has(key))
    .map(([key]) => ({ key, label: humanize(key), fix: "" }));
  return [...unmet, ...unknown];
};

// Sellers could not see which Discover gate they were failing: the product page said "not listed" and
// stopped there. This names every unmet criterion, newest gates included.
export const DiscoverEligibilityChecklist = ({
  reasons,
  isPublished = true,
}: {
  reasons?: Record<string, boolean> | undefined;
  isPublished?: boolean;
}) => {
  const unmet = unmetDiscoverCriteria(reasons ?? {}, { isPublished });
  if (unmet.length === 0) return null;

  return (
    <Alert role="status" variant="warning">
      <div className="flex flex-col gap-2">
        <strong>Your product isn't on Gumroad Discover yet.</strong>
        <ul className="list-disc pl-5">
          {unmet.map(({ key, label, fix }) => (
            <li key={key}>
              {label} {fix ? <span className="text-muted">{fix}</span> : null}
            </li>
          ))}
        </ul>
      </div>
    </Alert>
  );
};
