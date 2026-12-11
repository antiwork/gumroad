import { Check } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

export const ProgressPie = ({
  progress,
  className,
  ...props
}: { progress: number } & React.HTMLAttributes<HTMLDivElement>) => {
  const radius = 0.5;
  const angle = -Math.PI / 2 + 2 * Math.PI * progress;
  const arcEndX = radius * (1 + Math.cos(angle));
  const arcEndY = radius * (1 + Math.sin(angle));
  const pathString = `
  M ${radius} ${radius}
  V 0
  A ${radius} ${radius} 0 ${progress > 0.5 ? 1 : 0} 1 ${arcEndX} ${arcEndY}
  Z`;
  return (
    <div
      className={classNames(
        "grid size-8 place-items-center rounded-full border border-border",
        progress === 1 && "bg-accent-with-text text-accent-foreground",
        className,
      )}
      role="progressbar"
      aria-valuenow={Math.round(progress * 10000) / 100}
      {...props}
    >
      {progress === 1 ? (
        <Check className="size-5" />
      ) : (
        <svg viewBox="0 0 1 1" className="size-full">
          <path className="fill-accent" d={pathString} />
        </svg>
      )}
    </div>
  );
};
