import * as React from "react";
import { ResponsiveContainer, ComposedChart, XAxisProps, YAxisProps, LineProps } from "recharts";

import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";
import { WithTooltip } from "$app/components/WithTooltip";

export type TickProps = {
  x: number;
  y: number;
  payload: { value: string; index: number };
};

export type DotProps = {
  key: string;
  cx: number;
  cy: number;
  width: number;
};

export const Chart = ({
  aspect,
  containerRef,
  tooltipPosition,
  tooltip,
  ...props
}: {
  aspect?: number;
  containerRef: React.RefObject<HTMLDivElement>;
  tooltipPosition: { left: number; top: number } | null;
  tooltip: React.ReactNode;
} & React.ComponentPropsWithoutRef<typeof ComposedChart>) => {
  const isAboveSm = useIsAboveBreakpoint("sm");
  // The margins and the x-axis take the same height at every width, so on a phone the aspect would leave only a thin
  // strip for the plot.
  const size = isAboveSm ? { aspect: aspect ?? 1092 / 450 } : { height: 240 };

  return (
    <section className="rounded border border-border bg-background p-6 text-foreground max-sm:p-4">
      <WithTooltip
        tip={tooltip}
        className="block"
        position="top"
        tooltipProps={{
          style: { left: tooltipPosition?.left, top: tooltipPosition?.top, bottom: "unset" },
          className: "-translate-y-full",
        }}
      >
        <ResponsiveContainer {...size} maxHeight={650} ref={containerRef}>
          <ComposedChart margin={{ top: 32, right: 0, bottom: 16, left: 0 }} data-testid="chart" {...props} />
        </ResponsiveContainer>
      </WithTooltip>
    </section>
  );
};

export const xAxisProps: XAxisProps = {
  // recharts leaves room for a label as if it were centered on its tick. On a phone there is no room to spare, and with
  // these anchors the first and the last label would be printed over each other.
  tick: ({ x, y, payload }: TickProps) => (
    <text
      x={x}
      y={y}
      dy={16}
      textAnchor={payload.index > 0 ? "end" : "start"}
      fill="currentColor"
      className="max-sm:[text-anchor:middle]"
    >
      {payload.value}
    </text>
  ),
  interval: "preserveStartEnd",
  tickLine: false,
  axisLine: { stroke: "currentColor" },
};

export const yAxisProps: YAxisProps = {
  tick: { fill: "currentColor" },
  tickCount: 3,
  tickLine: false,
  axisLine: { stroke: "currentColor" },
};

export const lineProps = (
  dotRef: (element: SVGCircleElement) => void,
  dotCount: number,
): React.PropsWithoutRef<LineProps> => ({
  stroke: "rgb(var(--accent))",
  strokeWidth: 2,
  isAnimationActive: false,
  dot: ({ key, cx, cy, width }: DotProps) => (
    <circle
      ref={dotRef}
      key={key}
      cx={cx}
      cy={cy}
      r={Math.min(width / dotCount / 7, 8)}
      fill="rgb(var(--accent))"
      stroke="none"
      data-testid="chart-dot"
    />
  ),
});
