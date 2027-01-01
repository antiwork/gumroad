import * as React from "react";

import { LuluCopy } from "$app/data/customers";

import { NavigationButton } from "$app/components/Button";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { CardContent } from "$app/components/ui/Card";
import { Pill } from "$app/components/ui/Pill";
import { useUserAgentInfo } from "$app/components/UserAgent";

type Sale = { isRefunded: boolean; isMarkedAsShipped: boolean };

const canStillCancel = (copy: LuluCopy) =>
  copy.status === "waiting" && copy.prints_at !== null && new Date(copy.prints_at) > new Date();

// A bundle can be marked as shipped because of its other books.
const needsSeller = (copy: LuluCopy, { isRefunded, isMarkedAsShipped }: Sale) =>
  copy.status === "not_printed" && !isRefunded && (!isMarkedAsShipped || copy.name !== null);

export const luluAddressNote = (
  copies: LuluCopy[],
  { isRefunded, canEdit }: { isRefunded: boolean; canEdit: boolean },
) => {
  const copiesToShip = copies.filter(({ status }) => status !== "shipped" && status !== "not_printed");
  if (isRefunded || copiesToShip.length === 0) return null;
  if (canEdit) {
    const isOne = copiesToShip.reduce((sum, { quantity }) => sum + quantity, 0) === 1;
    return `If you edit this address, the ${isOne ? "copy from Lulu still goes" : "copies from Lulu still go"} to the old one.`;
  }
  if (!copies.every(canStillCancel)) return "This address can't be changed.";
  return "This address can't be changed. If it's wrong, refund the whole sale and ask the buyer to order again.";
};

const describeCopies = (copy: LuluCopy, count: number, sale: Sale, formatTime: (date: Date) => string) => {
  const isOne = count === 1;
  const theCopies = isOne ? "this copy" : `these ${count} copies`;
  const them = isOne ? "it" : "them";

  switch (copy.status) {
    case "waiting":
      if (sale.isRefunded)
        return `We're cancelling ${theCopies}. If Lulu has already started printing, the buyer still gets ${them} and you pay for ${them}.`;
      if (!copy.prints_at) return `We're sending the order for ${theCopies} to Lulu. You don't need to do anything.`;
      if (canStillCancel(copy))
        return `Lulu starts printing ${theCopies} on ${formatTime(new Date(copy.prints_at))}. To cancel, refund the whole sale before then. The cost then goes back to your balance.`;
      return `Lulu is about to start printing ${theCopies}. If you refund the sale now, the buyer may still get ${them} and you may pay for ${them}.`;
    case "printing":
      return sale.isRefunded
        ? `It was too late to cancel ${theCopies}. The buyer still gets ${them}, and you pay for ${them}.`
        : `Lulu is printing ${theCopies}. We'll email the buyer when ${isOne ? "it ships" : "they ship"}. If you refund the sale now, the buyer still gets ${them} and you pay for ${them}.`;
    case "shipped":
      return `Lulu shipped ${theCopies}. We emailed the buyer.`;
    case "delayed":
      return `There's a problem with ${theCopies} at Lulu. Our team is looking into it. You don't need to do anything.`;
    case "not_printed": {
      if (sale.isRefunded) return `Lulu didn't print ${theCopies}. You don't pay for ${them}.`;
      if (!needsSeller(copy, sale)) return `Lulu didn't print ${theCopies}. The cost is back in your balance.`;
      const sendCopies = `send ${isOne ? "a copy" : "the copies"} yourself`;
      const nextStep = sale.isMarkedAsShipped
        ? `If you haven't yet, refund them or ${sendCopies}.`
        : `Refund them, or ${sendCopies} and mark the order as shipped below.`;
      return `Lulu didn't print ${theCopies}. The cost is back in your balance. We didn't tell the buyer. ${nextStep}`;
    }
  }
};

const StatusPill = ({ copy, sale }: { copy: LuluCopy; sale: Sale }) => {
  const isCancelling = copy.status === "waiting" && sale.isRefunded;
  const labels = {
    waiting: isCancelling ? "Cancelling" : "Waiting",
    printing: "Printing",
    shipped: "Shipped",
    delayed: "Delayed",
    not_printed: "Not printed",
  };

  return (
    <Pill
      size="small"
      color={copy.status === "shipped" ? "primary" : needsSeller(copy, sale) ? "danger" : undefined}
      className="shrink-0"
    >
      {labels[copy.status]}
    </Pill>
  );
};

const Cost = ({ copy }: { copy: LuluCopy }) => {
  const count = copy.name && copy.quantity > 1 ? `${copy.quantity} copies` : null;
  const cost = copy.status === "not_printed" ? null : `Printing and shipping: ${copy.cost}`;
  const text = [count, cost].filter(Boolean).join(" · ");
  return text ? <p className="text-sm text-muted">{text}</p> : null;
};

export const LuluCopiesSection = ({ copies, ...sale }: { copies: LuluCopy[] } & Sale) => {
  const currentSeller = useCurrentSeller();
  const userAgentInfo = useUserAgentInfo();

  const formatTime = (date: Date) =>
    date.toLocaleString(userAgentInfo.locale, {
      day: "numeric",
      month: "short",
      hour: "numeric",
      minute: "2-digit",
      timeZone: currentSeller?.timeZone.name,
    });

  // Books of a bundle in the same state share one text, so that the seller doesn't read it twice.
  const groups = new Map<string, LuluCopy[]>();
  for (const copy of copies) {
    const key = `${describeCopies(copy, copy.quantity, sale, formatTime)} ${copy.tracking_url}`;
    groups.set(key, [...(groups.get(key) ?? []), copy]);
  }

  const isBundle = copies.some(({ name }) => name);

  return (
    <>
      {isBundle ? (
        <CardContent asChild>
          <header>
            <h3 className="grow">Printing by Lulu</h3>
          </header>
        </CardContent>
      ) : null}
      {[...groups.values()].map((group) => {
        const [first] = group;
        if (!first) return null;
        const count = group.reduce((sum, { quantity }) => sum + quantity, 0);

        return (
          <CardContent asChild key={first.id}>
            <section>
              <div className="flex w-full flex-col gap-4">
                {group.map((copy) => (
                  <div key={copy.id}>
                    <div className="flex items-start justify-between gap-2">
                      {copy.name ? <h5 className="font-bold">{copy.name}</h5> : <h3>Printing by Lulu</h3>}
                      <StatusPill copy={copy} sale={sale} />
                    </div>
                    {copy.name ? <Cost copy={copy} /> : null}
                  </div>
                ))}
                <div className="flex flex-col gap-2">
                  <p>{describeCopies(first, count, sale, formatTime)}</p>
                  {isBundle ? null : <Cost copy={first} />}
                </div>
                {first.status === "shipped" && first.tracking_url ? (
                  <NavigationButton color="primary" href={first.tracking_url} target="_blank" className="w-full">
                    Track shipment
                  </NavigationButton>
                ) : null}
              </div>
            </section>
          </CardContent>
        );
      })}
    </>
  );
};
