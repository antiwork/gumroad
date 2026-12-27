// @vitest-environment happy-dom
import { cleanup, render } from "@testing-library/react";
import * as React from "react";
import { Line } from "recharts";
import { afterEach, describe, expect, it, vi } from "vitest";

import { Chart } from "$app/components/Chart";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";

vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: vi.fn(() => true) }));

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

const chartHeight = (width: number, props?: { aspect: number }) => {
  // happy-dom has no layout, so this is the width that the chart's container measures.
  vi.spyOn(Element.prototype, "getBoundingClientRect").mockReturnValue(new DOMRect(0, 0, width, 0));
  const { container } = render(
    <Chart
      containerRef={React.createRef()}
      tooltip={null}
      tooltipPosition={null}
      data={[{ totals: 1 }, { totals: 2 }]}
      {...props}
    >
      <Line dataKey="totals" />
    </Chart>,
  );
  return Number(container.querySelector("svg")?.getAttribute("height"));
};

describe("Chart", () => {
  it("has a fixed height on a phone, where the aspect would leave a thin strip for the plot", () => {
    vi.mocked(useIsAboveBreakpoint).mockReturnValue(false);

    expect(chartHeight(310)).toBe(240);
  });

  it("keeps its aspect on wider screens", () => {
    vi.mocked(useIsAboveBreakpoint).mockReturnValue(true);

    expect(chartHeight(1092)).toBeCloseTo(450);
    expect(chartHeight(1092, { aspect: 1092 / 300 })).toBeCloseTo(300);
  });
});
