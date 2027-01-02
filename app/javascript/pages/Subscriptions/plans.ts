import { type RecurrenceId, recurrenceLabels, recurrenceNames } from "$app/utils/recurringPricing";

// A choice of the buyer that waits for the next renewal. `name`: of the tier.
export type ScheduledChange = {
  option_id: string | null;
  name: string | null;
  recurrence: RecurrenceId;
  quantity: number;
  price: number;
};

export type Plan = Pick<ScheduledChange, "option_id" | "name" | "recurrence" | "quantity">;

export const seats = (count: number) => (count === 1 ? "1 seat" : `${count} seats`);

export const every = (recurrence: RecurrenceId) => recurrenceLabels[recurrence].replace(/^a /u, "every ");

/** What `plan` has and `other` has not: its name, the words after "You keep", and the choice in its own field. */
const getDifferences = (plan: Plan, other: Plan) =>
  [
    { differs: plan.option_id !== other.option_id, name: plan.name, kept: plan.name, choice: plan.name },
    {
      differs: plan.recurrence !== other.recurrence,
      name: recurrenceNames[plan.recurrence].toLowerCase(),
      kept: `paying ${every(plan.recurrence)}`,
      choice: recurrenceNames[plan.recurrence],
    },
    {
      differs: plan.quantity !== other.quantity,
      name: seats(plan.quantity),
      kept: seats(plan.quantity),
      choice: plan.quantity,
    },
  ].filter(({ differs, name }) => differs && name);

// Where the buyer names the price, a change can have no difference but the price.
export const getOnlyDifference = (plan: Plan, other: Plan) => {
  const [difference, ...others] = getDifferences(plan, other);
  return others.length > 0 ? undefined : difference;
};

// The seller's lower price for a member who is about to cancel. `payments`: how many get it, or null for all.
export type CancellationOffer = {
  plan_revision: string;
  price: number;
  regular_price: number;
  payments: number | null;
};

/** What the member pays if they stay: on the button, in full, and what the page says once they took it. */
export const describeCancellationOffer = (
  { price, regular_price, payments }: CancellationOffer,
  {
    entity,
    recurrence,
    date,
    formatPrice,
  }: { entity: string; recurrence: RecurrenceId; date: string; formatPrice: (cents: number) => string },
) => {
  const period = recurrenceLabels[recurrence];
  const regular = formatPrice(regular_price);
  // "$8 a month" would promise more than one payment.
  const lower = price === 0 ? "free" : payments === 1 ? formatPrice(price) : `${formatPrice(price)} ${period}`;
  let terms = `you pay ${price === 0 ? "nothing" : `${lower} instead of ${regular}`} from ${date}.`;
  if (payments !== null) {
    const which =
      payments === 1 ? `your next payment, on ${date}, is` : `your next ${payments} payments, from ${date}, are`;
    terms = `${which} ${formatPrice(price)} instead of ${regular}. After that, you pay ${regular} ${period} again.`;
  }

  return {
    title: `Keep your ${entity} for ${lower}?`,
    // The embedded page says it right after "You … pay nothing more", which is what happens if they cancel.
    terms: `If you stay, ${terms}`,
    label: `Keep it for ${lower}`,
    done:
      price === 0
        ? `Saved. Your ${entity} is free from ${date}.`
        : `Saved. Your next payment, on ${date}, is ${formatPrice(price)}.`,
  };
};

/** What waits for the next renewal and, where the page still offers that plan too, how to keep the current one. */
export const describeScheduledChange = (
  change: ScheduledChange,
  {
    current,
    entity,
    price,
    date,
    onlyAfterRestart,
    offered,
  }: { current: Plan; entity: string; price: string; date: string; onlyAfterRestart: boolean; offered: boolean },
) => {
  const list = (plan: Plan, other: Plan) =>
    getDifferences(plan, other)
      .map(({ name }) => name)
      .join(", ");
  const changes = `${onlyAfterRestart ? "If you restart, your" : "Your"} ${entity} changes to ${list(change, current) || price} on ${date}.`;
  const everythingKept = list(current, change);
  if (!offered || !everythingKept) return changes;

  const { kept, choice } = getOnlyDifference(current, change) ?? { kept: everythingKept, choice: everythingKept };
  // "To keep Crew, choose Crew" would say the name twice.
  return `${changes} To keep ${kept === choice ? "what you have" : kept}, choose ${choice}.`;
};
