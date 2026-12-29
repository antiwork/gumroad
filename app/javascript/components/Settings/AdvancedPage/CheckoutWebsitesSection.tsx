import * as React from "react";

import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { FormSection } from "$app/components/ui/FormSection";
import { Label } from "$app/components/ui/Label";
import { Textarea } from "$app/components/ui/Textarea";

type Props = {
  sites: string;
  setSites: (sites: string) => void;
};
const CheckoutWebsitesSection = ({ sites, setSites }: Props) => {
  const uid = React.useId();
  const descriptionUid = React.useId();

  return (
    <FormSection header={<h2>Checkout on your website</h2>}>
      <Fieldset>
        <FieldsetTitle>
          <Label htmlFor={uid}>Websites that can show your checkout</Label>
        </FieldsetTitle>
        <Textarea
          id={uid}
          rows={4}
          placeholder="https://example.com"
          inputMode="url"
          autoCapitalize="none"
          autoCorrect="off"
          spellCheck={false}
          aria-describedby={descriptionUid}
          value={sites}
          onChange={(e) => setSites(e.target.value)}
        />
        <FieldsetDescription id={descriptionUid}>
          Enter each website on a new line, up to 50. We include www for you. To cover all subdomains, like
          shop.example.com, add https://*.example.com. While this list is empty, no other website can show your
          checkout.
        </FieldsetDescription>
      </Fieldset>
    </FormSection>
  );
};

export default CheckoutWebsitesSection;
