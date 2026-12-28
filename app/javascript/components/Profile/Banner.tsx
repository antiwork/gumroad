import * as React from "react";

// The px-4 gutter and max-w-6xl cap are the ones the bio and sections use, so the edges line up.
export const ProfileBanner = ({ url }: { url: string }) => (
  <div className="px-4 pt-8">
    <img src={url} alt="" className="mx-auto block aspect-[4/1] w-full max-w-6xl rounded-sm object-cover" />
  </div>
);
