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
