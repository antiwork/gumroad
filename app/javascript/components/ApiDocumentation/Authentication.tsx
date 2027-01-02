import React from "react";

import { Card, CardContent } from "$app/components/ui/Card";

export const Authentication = () => (
  <Card id="api-authentication">
    <CardContent>
      <h2 className="grow">Authentication</h2>
    </CardContent>
    <CardContent>
      <p className="grow">
        On the application page, choose Read only or Full access, then click{" "}
        <a href="/help/article/280-create-application-api#Generating-an-access-token-mWCDy">Generate access token</a> to
        get the token you will use with the API.
      </p>
    </CardContent>
  </Card>
);
