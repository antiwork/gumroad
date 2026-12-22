// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { WeeklyAvailabilityEditor } from "$app/components/ProductEdit/ProductTab/WeeklyAvailabilityEditor";
import type { WeeklyAvailabilityRule } from "$app/components/ProductEdit/state";

afterEach(cleanup);

const renderEditor = (initialRules: WeeklyAvailabilityRule[] = [], initialClosedDates: string[] = []) => {
  const onRulesChange = vi.fn();
  const onClosedDatesChange = vi.fn();
  const Harness = () => {
    const [rules, setRules] = React.useState(initialRules);
    const [closedDates, setClosedDates] = React.useState(initialClosedDates);
    return (
      <WeeklyAvailabilityEditor
        rules={rules}
        closedDates={closedDates}
        onRulesChange={(next) => {
          onRulesChange(next);
          setRules(next);
        }}
        onClosedDatesChange={(next) => {
          onClosedDatesChange(next);
          setClosedDates(next);
        }}
      />
    );
  };
  render(<Harness />);
  return { onRulesChange, onClosedDatesChange };
};

describe("WeeklyAvailabilityEditor", () => {
  it("adds and edits a seller-local weekday rule", () => {
    const { onRulesChange } = renderEditor();

    fireEvent.click(screen.getByRole("button", { name: "Add weekly hours" }));
    fireEvent.change(screen.getByLabelText("Weekday 1"), { target: { value: "0" } });
    fireEvent.change(screen.getByLabelText("Weekly from 1"), { target: { value: "10:00" } });

    expect(onRulesChange).toHaveBeenLastCalledWith([{ day_of_week: 0, start_time: "10:00", end_time: "17:00" }]);
  });

  it("adds and removes a closed date without removing the weekly rule", () => {
    const rule = { day_of_week: 0, start_time: "09:00", end_time: "17:00" };
    const { onRulesChange, onClosedDatesChange } = renderEditor([rule]);

    fireEvent.change(screen.getByLabelText("Closed date"), { target: { value: "2026-12-27" } });
    fireEvent.click(screen.getByRole("button", { name: "Add closed date" }));
    expect(onClosedDatesChange).toHaveBeenLastCalledWith(["2026-12-27"]);
    fireEvent.click(screen.getByRole("button", { name: "Remove closed date 2026-12-27" }));
    expect(onClosedDatesChange).toHaveBeenLastCalledWith([]);
    expect(onRulesChange).not.toHaveBeenCalled();
  });
});
