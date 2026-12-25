import { Link, useForm, usePage } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";

import { Layout } from "$app/components/Authentication/Layout";
import { Button } from "$app/components/Button";
import { Alert } from "$app/components/ui/Alert";
import { Card, CardContent } from "$app/components/ui/Card";

type TransferDetails = {
  token: string;
  sender_email: string;
  everything: boolean;
  product_names: string[];
  product_count: number;
  memberships: { name: string; price: string; renews_on: string }[];
  has_saved_card: boolean;
};

type Props = {
  status: "ready" | "wrong_account" | "own" | "unconfirmed" | "unavailable";
  transfer: TransferDetails | null;
};

const LibraryButton = () => (
  <Button asChild color="primary">
    <Link href={Routes.library_path()}>Go to Library</Link>
  </Button>
);

const Notice = ({ status }: { status: Exclude<Props["status"], "ready"> }) => {
  switch (status) {
    case "wrong_account":
      return (
        <TransferLayout
          title="This transfer was sent to another email address."
          description="Log out, then log in with the address that got the email."
        >
          <Button asChild color="primary">
            <Link href={Routes.logout_path()} method="delete">
              Log out
            </Link>
          </Button>
        </TransferLayout>
      );
    case "own":
      return (
        <TransferLayout
          title="You sent this transfer."
          description="It's waiting for the other person to accept. You can cancel it from your Library."
        >
          <LibraryButton />
        </TransferLayout>
      );
    case "unconfirmed":
      return (
        <TransferLayout
          title="Confirm your email first."
          description="Open the confirmation email we sent you, then open the transfer link again. You can resend the confirmation email from Settings."
        >
          <Button asChild color="primary">
            <Link href={Routes.settings_main_path()}>Go to Settings</Link>
          </Button>
        </TransferLayout>
      );
    case "unavailable":
      return (
        <TransferLayout
          title="This transfer is no longer available."
          description="It expired, was cancelled or was already accepted. If you don't see the products in your Library, ask the sender for a new transfer."
        >
          <LibraryButton />
        </TransferLayout>
      );
  }
};

const TransferLayout = ({
  title,
  description,
  children,
}: {
  title: string;
  description: string;
  children: React.ReactNode;
}) => (
  <div className="flex min-h-dvh">
    <Layout
      header={
        <>
          <h1 className="mt-12">{title}</h1>
          <h3 className="wrap-anywhere">{description}</h3>
        </>
      }
    >
      <div className="grid gap-8 pb-12">{children}</div>
    </Layout>
  </div>
);

const ReadyTransfer = ({ transfer }: { transfer: TransferDetails }) => {
  const form = useForm({});
  const uid = React.useId();
  const { sender_email, everything, product_names, product_count, memberships, has_saved_card } = transfer;
  const hiddenCount = product_count - product_names.length;
  const oneMembership = memberships.length === 1;

  return (
    <TransferLayout
      title="Accept this transfer?"
      description={
        everything
          ? `${sender_email} wants to transfer everything in their Library to you. If you accept, it moves to your Library.`
          : `${sender_email} wants to transfer a product to you. If you accept, it moves from their Library to yours.`
      }
    >
      <section className="grid gap-4" aria-labelledby={`${uid}-products`}>
        <h2 id={`${uid}-products`}>{product_count === 1 ? "Product" : `${product_count} products`}</h2>
        <Card asChild>
          <ul className="list-none pl-0">
            {product_names.map((name, index) => (
              <CardContent key={index} asChild>
                <li className="wrap-anywhere">{name}</li>
              </CardContent>
            ))}
            {hiddenCount > 0 ? (
              <CardContent asChild>
                <li className="text-muted">and {hiddenCount} more</li>
              </CardContent>
            ) : null}
          </ul>
        </Card>
      </section>
      {memberships.length > 0 ? (
        <section className="grid gap-4" aria-labelledby={`${uid}-memberships`}>
          <h2 id={`${uid}-memberships`}>
            {oneMembership ? "Membership you'll pay for" : "Memberships you'll pay for"}
          </h2>
          <Card asChild>
            <ul className="list-none pl-0">
              {memberships.map(({ name, price, renews_on }, index) => (
                <CardContent key={index} asChild>
                  <li>
                    <div className="grid gap-1 wrap-anywhere">
                      <strong>{name}</strong>
                      <span>
                        You'll pay {price}, starting {renews_on}.
                      </span>
                    </div>
                  </li>
                </CardContent>
              ))}
            </ul>
          </Card>
          {has_saved_card ? (
            <p>{oneMembership ? "It renews" : "They renew"} on the card saved to your Gumroad account.</p>
          ) : (
            <Alert role="status" variant="warning">
              You don't have a saved card. After you accept, add one from Subscriptions in your Library before{" "}
              {oneMembership ? "that date, or the membership ends." : "those dates, or the memberships end."}
            </Alert>
          )}
        </section>
      ) : null}
      <form
        className="grid gap-4"
        onSubmit={(e) => {
          e.preventDefault();
          form.post(Routes.accept_library_transfer_path(transfer.token));
        }}
      >
        <Button color="primary" type="submit" disabled={form.processing}>
          {form.processing ? "Accepting..." : "Accept transfer"}
        </Button>
        <Link href={Routes.library_path()} className="justify-self-center underline">
          Go to Library
        </Link>
      </form>
    </TransferLayout>
  );
};

function LibraryTransferPage() {
  const { status, transfer } = cast<Props>(usePage().props);

  if (status !== "ready") return <Notice status={status} />;
  return transfer ? <ReadyTransfer transfer={transfer} /> : <Notice status="unavailable" />;
}

LibraryTransferPage.publicLayout = true;

export default LibraryTransferPage;
