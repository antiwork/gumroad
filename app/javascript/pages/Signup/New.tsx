import { Link, useForm, usePage } from "@inertiajs/react";
import * as React from "react";

import { formatPrice } from "$app/utils/price";

import { AuthAlert } from "$app/components/AuthAlert";
import { Layout } from "$app/components/Authentication/Layout";
import { SlowConnectionNotice } from "$app/components/Authentication/SlowConnectionNotice";
import { SocialAuth } from "$app/components/Authentication/SocialAuth";
import { Button } from "$app/components/Button";
import { PasswordInput } from "$app/components/PasswordInput";
import { Separator } from "$app/components/Separator";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { useOriginalLocation } from "$app/components/useOriginalLocation";

type PageProps = {
  email: string | null;
  application_name: string | null;
  application_icon_url: string | null;
  is_gumroad_mobile_app?: boolean;
  migration_product_count?: number;
  referrer: {
    id: string;
    name: string;
  } | null;
  stats: {
    number_of_creators: number;
    total_made: number;
  };
};

function SignupPage() {
  const {
    email: initialEmail,
    application_name,
    application_icon_url,
    is_gumroad_mobile_app,
    migration_product_count,
    referrer,
    stats,
  } = usePage<PageProps>().props;
  const { number_of_creators, total_made } = stats;

  const url = new URL(useOriginalLocation());
  const next = url.searchParams.get("next");
  const uid = React.useId();

  const form = useForm<{
    user: {
      email: string;
      password: string;
      terms_accepted: boolean;
    };
    next: string | null;
    referral: string | null;
  }>({
    user: {
      email: initialEmail ?? "",
      password: "",
      terms_accepted: true,
    },
    next,
    referral: referrer?.id ?? null,
  });

  const handleSubmit = (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    form.post(Routes.signup_path());
  };

  const headerText =
    migration_product_count !== undefined
      ? `Sign up to import your ${migration_product_count === 1 ? "product" : "products"}`
      : referrer
        ? `Join ${referrer.name} on Gumroad`
        : application_name
          ? `Sign up for Gumroad and connect ${application_name}`
          : `Join over ${number_of_creators.toLocaleString()} creators who have earned over ${formatPrice("$", total_made, 0, { noCentsIfWhole: true })} on Gumroad selling digital products and memberships.`;

  // The same card as the login an application sends people to (Logins/New).
  const connecting =
    application_name &&
    application_icon_url &&
    migration_product_count === undefined &&
    !referrer &&
    !is_gumroad_mobile_app
      ? { name: application_name, iconUrl: application_icon_url }
      : null;

  return (
    <Layout
      application={connecting ?? undefined}
      header={
        connecting ? (
          <h1 className="text-xl">
            Sign up for Gumroad and connect <strong>{connecting.name}</strong>
          </h1>
        ) : (
          <h1>{headerText}</h1>
        )
      }
      headerActions={
        connecting ? (
          <p>
            Already have an account? <Link href={Routes.login_path({ next })}>Log in</Link>
          </p>
        ) : (
          <Link href={Routes.login_path({ next })}>Log in</Link>
        )
      }
      migration={
        migration_product_count !== undefined
          ? { productCount: migration_product_count, applicationName: application_name }
          : undefined
      }
    >
      <form onSubmit={handleSubmit}>
        <SocialAuth compact={!!connecting} />
        <Separator>
          <span>or</span>
        </Separator>
        <section className={connecting ? "grid gap-6 pt-6" : "grid gap-8 py-12"}>
          <AuthAlert />
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-email`}>Email</Label>
            </FieldsetTitle>
            <Input
              id={`${uid}-email`}
              type="email"
              value={form.data.user.email}
              onChange={(e) => form.setData("user.email", e.target.value)}
              required
            />
          </Fieldset>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-password`}>Password</Label>
            </FieldsetTitle>
            <PasswordInput
              id={`${uid}-password`}
              value={form.data.user.password}
              onChange={(e) => form.setData("user.password", e.target.value)}
              required
            />
          </Fieldset>
          <Button color="primary" type="submit" disabled={form.processing}>
            {form.processing ? "Creating..." : "Create account"}
          </Button>
          <SlowConnectionNotice
            processing={form.processing}
            actionHref={Routes.login_path({ next })}
            actionLabel="Go to sign in"
          />
          <p>
            You agree to our <a href="https://gumroad.com/terms">Terms of Use</a> and{" "}
            <a href="https://gumroad.com/privacy">Privacy Policy</a>.
          </p>
        </section>
      </form>
    </Layout>
  );
}

SignupPage.publicLayout = true;
export default SignupPage;
