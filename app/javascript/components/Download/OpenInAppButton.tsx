import { Android, Apple } from "@boxicons/react";
import * as React from "react";

import { Button } from "$app/components/Button";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";

type Props = { iosAppUrl: string; androidAppUrl: string };

export const OpenInAppButton = ({ iosAppUrl, androidAppUrl }: Props) => (
  <Popover>
    <PopoverAnchor>
      <PopoverTrigger asChild>
        <Button>
          {/* The short label keeps this button on one line with the one next to it on a phone. */}
          <span>
            Get Gumroad<span className="max-sm:hidden"> app</span>
          </span>
        </Button>
      </PopoverTrigger>
    </PopoverAnchor>
    <PopoverContent sideOffset={4}>
      <div className="mx-auto grid w-72 gap-4 text-center">
        <h3>Get the Gumroad app</h3>
        <div>See your purchases on your phone.</div>
        <div className="grid grid-flow-col justify-between gap-4">
          <Button asChild color="apple">
            <a href={iosAppUrl} target="_blank" rel="noreferrer">
              <Apple pack="brands" className="size-5" />
              App Store
            </a>
          </Button>
          <Button asChild color="android">
            <a href={androidAppUrl} target="_blank" rel="noreferrer">
              <Android pack="brands" className="size-5" />
              Play Store
            </a>
          </Button>
        </div>
      </div>
    </PopoverContent>
  </Popover>
);
