import React from "react";

import CodeSnippet from "$app/components/ui/CodeSnippet";
import { Pill } from "$app/components/ui/Pill";

import { CardContent } from "../ui/Card";

export const ApiEndpoint = ({
  method,
  path,
  description,
  isOAuth,
  customUrl,
  children,
}: {
  method: string;
  path: string;
  description: React.ReactNode;
  isOAuth?: boolean;
  customUrl?: string;
  children?: React.ReactNode;
}) => {
  const methodId = `${method}-${path}`;
  const url = customUrl ?? (isOAuth ? `https://gumroad.com${path}` : `https://api.gumroad.com/v2${path}`);

  return (
    <CardContent details id={methodId}>
      <div className="flex flex-col gap-4">
        <div role="heading" aria-level={3} className="flex items-center gap-2">
          <Pill color="primary" className="shrink-0">
            {method.toUpperCase()}
          </Pill>
          <span>{path}</span>
        </div>
        <div>{description}</div>
        <CodeSnippet>{url}</CodeSnippet>
        {children}
      </div>
    </CardContent>
  );
};
