import { Link, useForm, usePage } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import { asyncVoid } from "$app/utils/promise";
import { AbortError, request, ResponseError } from "$app/utils/request";
import {
  getPasskey,
  isConditionalMediationSupported,
  isPasskeySupported,
  type PasskeyAuthenticationOptions,
} from "$app/utils/webauthn";

import { AuthAlert } from "$app/components/AuthAlert";
import { Layout } from "$app/components/Authentication/Layout";
import { SlowConnectionNotice } from "$app/components/Authentication/SlowConnectionNotice";
import { SocialAuth } from "$app/components/Authentication/SocialAuth";
import { Button } from "$app/components/Button";
import { PasswordInput } from "$app/components/PasswordInput";
import { Separator } from "$app/components/Separator";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { useOriginalLocation } from "$app/components/useOriginalLocation";

const PASSKEY_ERROR = "We couldn't sign you in with that passkey. Please try again or use your password.";

type PageProps = {
  email: string | null;
  application_name: string | null;
  application_icon_url: string | null;
  migration_product_count?: number;
  authenticity_token: string;
  passkey_login_options: PasskeyAuthenticationOptions | null;
  is_gumroad_mobile_app: boolean;
};

type FormData = {
  user: {
    login_identifier: string;
    password: string;
  };
  next: string | null;
  authenticity_token: string;
};

function LoginPage() {
  const {
    email: initialEmail,
    application_name,
    application_icon_url,
    migration_product_count,
    authenticity_token,
    passkey_login_options,
    is_gumroad_mobile_app,
  } = usePage<PageProps>().props;

  const url = new URL(useOriginalLocation());
  const next = url.searchParams.get("next");
  const uid = React.useId();

  const [passkeyLoading, setPasskeyLoading] = React.useState(false);
  const [passkeyError, setPasskeyError] = React.useState<string | null>(null);
  const [passkeySupported, setPasskeySupported] = React.useState(false);
  React.useEffect(() => setPasskeySupported(isPasskeySupported()), []);
  const passkeyLoginEnabled = !is_gumroad_mobile_app && passkeySupported;
  const conditionalRequest = React.useRef<AbortController | null>(null);

  const form = useForm<FormData>({
    user: {
      login_identifier: initialEmail ?? "",
      password: "",
    },
    next,
    authenticity_token,
  });

  const handleSubmit = (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    form.post(Routes.login_path());
  };

  const runPasskeyLogin = React.useCallback(
    async ({
      embeddedOptions,
      mediation,
      signal,
      surfaceErrors,
    }: {
      embeddedOptions?: PasskeyAuthenticationOptions;
      mediation?: CredentialMediationRequirement;
      signal?: AbortSignal;
      surfaceErrors: boolean;
    }) => {
      try {
        let options = embeddedOptions;
        if (!options) {
          const optionsResponse = await request({
            url: Routes.login_passkey_options_path(),
            method: "POST",
            accept: "json",
            abortSignal: signal,
          });
          const optionsResult = cast<{
            success: boolean;
            options?: PasskeyAuthenticationOptions;
            error_message?: string;
          }>(await optionsResponse.json());
          if (!optionsResponse.ok || !optionsResult.success || !optionsResult.options) {
            throw new ResponseError(optionsResult.error_message ?? PASSKEY_ERROR);
          }
          options = optionsResult.options;
        }

        const credential = await getPasskey(options, { mediation, signal });

        setPasskeyLoading(true);

        const loginResponse = await request({
          url: Routes.login_passkey_path(),
          method: "POST",
          accept: "json",
          data: { credential, next },
          abortSignal: signal,
        });
        const loginResult = cast<{ success: boolean; redirect_location?: string; error_message?: string }>(
          await loginResponse.json(),
        );
        if (!loginResponse.ok || !loginResult.success || !loginResult.redirect_location) {
          throw new ResponseError(loginResult.error_message ?? PASSKEY_ERROR);
        }

        window.location.href = loginResult.redirect_location;
      } catch (e) {
        if (!signal?.aborted) setPasskeyLoading(false);
        if (e instanceof AbortError) return;
        if (e instanceof DOMException && (e.name === "NotAllowedError" || e.name === "AbortError")) return;
        if (surfaceErrors) setPasskeyError(e instanceof ResponseError ? e.message : PASSKEY_ERROR);
      }
    },
    [next],
  );

  const handlePasskeyLogin = asyncVoid(async () => {
    conditionalRequest.current?.abort();
    setPasskeyError(null);
    setPasskeyLoading(true);
    await runPasskeyLogin({ surfaceErrors: true });
  });

  React.useEffect(() => {
    if (!passkeyLoginEnabled || !passkey_login_options) return;
    const controller = new AbortController();
    conditionalRequest.current = controller;
    asyncVoid(async () => {
      if (!(await isConditionalMediationSupported()) || controller.signal.aborted) return;
      await runPasskeyLogin({
        embeddedOptions: passkey_login_options,
        mediation: "conditional",
        signal: controller.signal,
        surfaceErrors: false,
      });
    })();
    return () => controller.abort();
  }, [passkeyLoginEnabled, passkey_login_options, runPasskeyLogin]);

  // The app's own webview keeps the full page it was built around.
  const connecting =
    application_name && application_icon_url && migration_product_count === undefined && !is_gumroad_mobile_app
      ? { name: application_name, iconUrl: application_icon_url }
      : null;

  return (
    <Layout
      application={connecting ?? undefined}
      header={
        connecting ? (
          <>
            <h1 className="text-xl">
              Connect <strong>{connecting.name}</strong> to Gumroad
            </h1>
            <p>Log in to your Gumroad account to continue.</p>
          </>
        ) : (
          <h1>
            {migration_product_count !== undefined
              ? `Log in to import your ${migration_product_count === 1 ? "product" : "products"}`
              : application_name
                ? `Connect ${application_name} to Gumroad`
                : "Log in"}
          </h1>
        )
      }
      headerActions={
        connecting ? (
          <p>
            New to Gumroad? <Link href={Routes.signup_path({ next })}>Sign up</Link>
          </p>
        ) : (
          <Link href={Routes.signup_path({ next })}>Sign up</Link>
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
              // The server also accepts a username here, so a browser's email validation must not block it.
              type="text"
              inputMode="email"
              autoCapitalize="none"
              autoCorrect="off"
              spellCheck={false}
              value={form.data.user.login_identifier}
              onChange={(e) => form.setData("user.login_identifier", e.target.value)}
              required
              tabIndex={1}
              autoComplete={passkeyLoginEnabled ? "email webauthn" : "email"}
            />
          </Fieldset>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-password`}>Password</Label>
              <Link href={Routes.new_user_password_path({ next })} className="font-normal underline">
                Forgot your password?
              </Link>
            </FieldsetTitle>
            <PasswordInput
              id={`${uid}-password`}
              value={form.data.user.password}
              onChange={(e) => form.setData("user.password", e.target.value)}
              required
              tabIndex={1}
              autoComplete="current-password"
            />
          </Fieldset>
          <div className="grid gap-4">
            <Button color="primary" type="submit" disabled={form.processing}>
              {form.processing ? "Logging in..." : "Login"}
            </Button>
            <SlowConnectionNotice processing={form.processing} />
            {passkeyLoginEnabled ? (
              <>
                {passkeyError ? <Alert variant="danger">{passkeyError}</Alert> : null}
                <Button type="button" onClick={handlePasskeyLogin} disabled={passkeyLoading}>
                  {passkeyLoading ? "Waiting for passkey..." : "Log in with a passkey"}
                </Button>
              </>
            ) : null}
          </div>
        </section>
      </form>
    </Layout>
  );
}

LoginPage.publicLayout = true;
export default LoginPage;
