// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { DurationEditor } from "$app/components/ProductEdit/ProductTab/DurationEditor";

type Settings = {
  duration_in_months: number | null;
  membership_length_choice_enabled?: boolean;
  membership_renews_by_default?: boolean;
};
const context = vi.hoisted(() => ({ current: {} }));
vi.mock("$app/components/ProductEdit/state", () => ({ useProductEditContext: () => context.current }));

afterEach(cleanup);

const renderEditor = (initial: Settings, available: boolean) => {
  const saved = { current: initial };
  const Harness = () => {
    const [product, setProduct] = React.useState(initial);
    saved.current = product;
    context.current = {
      product,
      updateProduct: (update: Partial<Settings>) => setProduct((prev) => ({ ...prev, ...update })),
      membershipLengthChoiceAvailable: available,
    };
    return <DurationEditor />;
  };
  render(<Harness />);
  return saved;
};

const offer = "Let buyers choose to keep renewing instead";
const preselect = 'Select "Renews automatically" by default';

describe("DurationEditor membership length choice", () => {
  it("offers the renewing default only once buyers can choose, and clears it with the choice", () => {
    const saved = renderEditor({ duration_in_months: 12, membership_length_choice_enabled: false }, true);
    expect(screen.queryByLabelText(preselect)).toBeNull();

    fireEvent.click(screen.getByLabelText(offer));
    fireEvent.click(screen.getByLabelText(preselect));
    expect(saved.current).toMatchObject({ membership_length_choice_enabled: true, membership_renews_by_default: true });

    fireEvent.click(screen.getByLabelText(offer));
    expect(saved.current).toMatchObject({
      membership_length_choice_enabled: false,
      membership_renews_by_default: false,
    });
  });

  it("turns the choice off together with the fixed length", () => {
    const saved = renderEditor(
      { duration_in_months: 12, membership_length_choice_enabled: true, membership_renews_by_default: true },
      true,
    );

    fireEvent.click(screen.getByLabelText("Automatically end memberships after a number of months"));

    expect(saved.current).toEqual({
      duration_in_months: null,
      membership_length_choice_enabled: false,
      membership_renews_by_default: false,
    });
  });

  it("shows and changes nothing new while the feature is off", () => {
    const saved = renderEditor({ duration_in_months: 12 }, false);
    expect(screen.queryByLabelText(offer)).toBeNull();

    fireEvent.click(screen.getByLabelText("Automatically end memberships after a number of months"));

    expect(saved.current).toEqual({ duration_in_months: null });
  });
});
