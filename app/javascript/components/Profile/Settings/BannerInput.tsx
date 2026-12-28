import { DirectUpload } from "@rails/activestorage";
import * as React from "react";

import { ImageUploader } from "$app/components/ImageUploader";
import { showAlert } from "$app/components/server-components/Alert";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Label } from "$app/components/ui/Label";

const ALLOWED_EXTENSIONS = ["jpeg", "jpg", "png"];

export const BannerInput = ({
  onChange,
  bannerUrl,
  disabled,
}: {
  bannerUrl: string | null;
  disabled: boolean;
  onChange: (blob: { key: string; signedId: string } | null) => void;
}) => {
  const id = React.useId();

  return (
    <Fieldset>
      <FieldsetTitle>
        <Label htmlFor={id}>Banner</Label>
      </FieldsetTitle>
      <ImageUploader
        id={id}
        helpText="A wide image at the top of your profile. Use a JPG or PNG up to 5 MB. 2300x575px looks sharpest; other shapes are cropped to fit."
        allowedExtensions={ALLOWED_EXTENSIONS}
        imageUrl={bannerUrl}
        onRemove={() => onChange(null)}
        onSelectFile={(file) =>
          new Promise((resolve, reject) => {
            const upload = new DirectUpload(file, "/rails/active_storage/direct_uploads");

            upload.create((error, blob) => {
              if (error) {
                showAlert(error.message, "error");
                reject(error);
              } else {
                onChange({ key: blob.key, signedId: blob.signed_id });
                resolve();
              }
            });
          })
        }
        imageAlt="Current banner"
        disabled={disabled}
        wide
      />
    </Fieldset>
  );
};
