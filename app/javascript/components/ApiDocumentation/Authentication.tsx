import React from "react";

import { Card, CardContent } from "$app/components/ui/Card";

export const Authentication = () => (
  <Card id="api-authentication">
    <CardContent>
      <h2 className="grow">Authentication</h2>
    </CardContent>
    <CardContent>
      <p className="grow">
        On the application page, choose Read only or Full access, then click Generate access token to get the token you
        will use with the API.{" "}
        <a href="/help/article/280-create-application-api#Generating-an-access-token-mWCDy">Read the guide</a>.
      </p>
    </CardContent>
  </Card>
);
