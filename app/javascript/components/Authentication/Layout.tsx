import * as React from "react";

import { useDomains } from "$app/components/DomainSettings";
import { Logo } from "$app/components/Logo";
import { Card, CardContent } from "$app/components/ui/Card";
import { PageHeader } from "$app/components/ui/PageHeader";

import background from "$assets/images/auth/background.png";

export const Layout = ({
  children,
  header,
  headerActions,
  migration,
  application,
}: {
  children: React.ReactNode;
  header: React.ReactNode;
  headerActions?: React.ReactNode;
  migration?: { productCount: number; applicationName: string | null } | undefined;
  application?: { iconUrl: string } | undefined;
}) => {
  const { rootDomain, scheme } = useDomains();

  // Someone an application sent here to connect their account. They get the card of the consent
  // screen that follows (doorkeeper/authorizations/new), so the two read as one flow.
  if (application) {
    return (
      <div className="flex flex-1 flex-col p-4">
        <Card className="mx-auto my-4 h-min w-full max-w-md">
          <CardContent asChild>
            <header className="flex-col text-center">
              <img src={application.iconUrl} width={72} height={72} alt="" />
              {header}
            </header>
          </CardContent>
          <CardContent details>{children}</CardContent>
          {headerActions ? (
            <CardContent asChild>
              <footer className="justify-center">{headerActions}</footer>
            </CardContent>
          ) : null}
        </Card>
      </div>
    );
  }

  return (
    <div className="flex flex-1">
      <div className="squished flex-1">
        <PageHeader
          title={
            <a href={`${scheme}://${rootDomain}`}>
              <Logo />
            </a>
          }
          actions={headerActions}
          className="p-8 sm:p-16"
        >
          {header}
          {migration ? (
            <p className="mt-4">
              {migration.productCount === 1 ? "Your product" : `Your ${migration.productCount} products`}
              {migration.applicationName ? ` from ${migration.applicationName}` : ""}{" "}
              {migration.productCount === 1 ? "arrives on Gumroad as a draft" : "arrive on Gumroad as drafts"}. Next,
              you confirm the import.
            </p>
          ) : null}
        </PageHeader>
        <div className="p-8 sm:p-16">{children}</div>
      </div>
      <div className="relative hidden w-[40vw] border-l lg:block">
        <img src={background} className="absolute inset-0 size-full max-h-full object-cover" />
      </div>
    </div>
  );
};
