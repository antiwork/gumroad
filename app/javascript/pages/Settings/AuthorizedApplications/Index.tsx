import { XSquare } from "@boxicons/react";
import { router, usePage } from "@inertiajs/react";
import { parseISO } from "date-fns";
import * as React from "react";

import { SettingPage } from "$app/parsers/settings";
import { cast } from "$app/utils/cast";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { showAlert } from "$app/components/server-components/Alert";
import { Layout } from "$app/components/Settings/Layout";
import { Placeholder } from "$app/components/ui/Placeholder";
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { useUserAgentInfo } from "$app/components/UserAgent";

import placeholderAppIcon from "$assets/images/gumroad_app.png";

type AuthorizedApplication = {
  name: string;
  scopes: readonly Scope[];
  icon_url: string | null;
  is_own_app: boolean;
  first_authorized_at: string;
  id: string;
};

type Scope =
  | "account"
  | "edit_emails"
  | "edit_products"
  | "ifttt"
  | "mark_sales_as_shipped"
  | "refund_sales"
  | "edit_sales"
  | "manage_memberships"
  | "unfurl"
  | "view_profile"
  | "edit_profile"
  | "view_public"
  | "view_sales"
  | "view_payouts"
  | "view_library"
  | "view_tax_data"
  | "revenue_share"
  | "mobile_api"
  | "helper_api"
  | "creator_api"
  | "partner_api";

const SCOPE_DESCRIPTIONS: Record<Scope, string> = {
  account: "Full access to your account.",
  edit_emails: "Create and manage your audience emails.",
  edit_products: "Create new products and edit your existing products.",
  ifttt: "See your sales data.",
  mark_sales_as_shipped: "Mark your sales as shipped.",
  refund_sales: "Refund your sales.",
  edit_sales: "Refund your sales, revoke or restore buyer access, and resend purchase receipts to customers.",
  manage_memberships: "Change the plan, seats or card of your members and cancel their memberships.",
  unfurl: "Fetch public information of any product to preview it in Notion.",
  view_profile: "See your profile data.",
  edit_profile: "Edit your profile name and bio.",
  view_public: "See your public information (name, bio).",
  view_sales: "See your sales data.",
  view_payouts: "See your payouts data.",
  view_library: "See the products you bought.",
  view_tax_data: "See your tax forms and annual earnings summary.",
  revenue_share: "Revenue Share",
  mobile_api: "Mobile API",
  helper_api: "Helper API",
  creator_api: "Creator API",
  partner_api:
    "Link your Gumroad account to your account on this application. It can then list your published products and send you products to import, which you confirm first.",
};

type Props = {
  settings_pages: SettingPage[];
  authorized_applications: AuthorizedApplication[];
};

export default function AuthorizedApplicationsPage() {
  const props = cast<Props>(usePage().props);
  const userAgentInfo = useUserAgentInfo();
  const [applications, setApplications] = React.useState(props.authorized_applications);
  const [revokingAccessForApp, setRevokingAccessForApp] = React.useState<{ id: string; revoking?: boolean } | null>(
    null,
  );

  const handleRevokeAccess = (id: string) => {
    setRevokingAccessForApp({ id, revoking: true });
    router.delete(Routes.oauth_authorized_application_path(id), {
      only: ["authorized_applications"],
      onSuccess: (page) => {
        const updatedProps = cast<Props>(page.props);
        setApplications(updatedProps.authorized_applications);
        showAlert("Authorized application revoked", "success");
        setRevokingAccessForApp(null);
      },
      onError: () => {
        showAlert("Sorry, something went wrong. Please try again.", "error");
        setRevokingAccessForApp(null);
      },
    });
  };

  return (
    <Layout currentPage="authorized_applications" pages={props.settings_pages}>
      {applications.length > 0 ? (
        <section className="p-4! md:p-8!">
          <Table>
            <TableCaption>You've authorized the following applications to use your Gumroad account.</TableCaption>
            <TableHeader>
              <TableRow>
                <TableHead>Application</TableHead>
                <TableHead>Permissions</TableHead>
                <TableHead>Actions</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {applications.map((application) => (
                <TableRow key={application.id}>
                  <TableCell hideLabel>
                    <div className="flex gap-3">
                      <div className="shrink-0">
                        <img
                          src={application.icon_url || placeholderAppIcon}
                          className="rounded border"
                          width={72}
                          height={72}
                          alt={application.name}
                        />
                      </div>
                      <div>
                        <h3 className="mobile-app:mb-0.5!" style={{ marginBottom: "var(--spacer-1)" }}>
                          {application.name}
                          {application.is_own_app ? <span> (Your application)</span> : null}
                        </h3>
                        <p>
                          <small className="block">
                            First authorized on:{" "}
                            {parseISO(application.first_authorized_at).toLocaleDateString(userAgentInfo.locale, {
                              month: "long",
                              day: "numeric",
                              year: "numeric",
                            })}
                          </small>
                        </p>
                      </div>
                    </div>
                  </TableCell>
                  <TableCell>
                    <ul>
                      {application.scopes.map((scope) => (
                        <li key={scope}>{SCOPE_DESCRIPTIONS[scope]}</li>
                      ))}
                    </ul>
                  </TableCell>
                  <TableCell hideLabel>
                    <Button color="danger" outline onClick={() => setRevokingAccessForApp({ id: application.id })}>
                      <XSquare className="size-5" />
                      Revoke access
                    </Button>
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
          {revokingAccessForApp ? (
            <Modal
              open
              allowClose={!revokingAccessForApp.revoking}
              title="Revoke access"
              onClose={() => {
                setRevokingAccessForApp(null);
              }}
              footer={
                <>
                  <Button onClick={() => setRevokingAccessForApp(null)}>Cancel</Button>
                  <Button
                    color="danger"
                    disabled={revokingAccessForApp.revoking}
                    onClick={() => handleRevokeAccess(revokingAccessForApp.id)}
                  >
                    {revokingAccessForApp.revoking ? "Revoking access..." : "Yes, revoke access"}
                  </Button>
                </>
              }
            >
              <p>
                Are you sure you want to revoke access to{" "}
                {applications.find((app) => app.id === revokingAccessForApp.id)?.name ?? ""}?
              </p>
            </Modal>
          ) : null}
        </section>
      ) : (
        <div className="p-4 md:p-8">
          <Placeholder>
            <h3>Your account doesn't have any authorized applications.</h3>
            <p>Applications authorized to access your Gumroad account on your behalf will appear here.</p>
          </Placeholder>
        </div>
      )}
    </Layout>
  );
}
