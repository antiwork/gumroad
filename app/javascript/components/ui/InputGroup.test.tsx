// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Textarea } from "$app/components/ui/Textarea";

afterEach(cleanup);

const groupOf = (input: HTMLElement) => {
  const group = input.closest("div");
  if (!group) throw new Error("expected the input to be wrapped in a group element");
  return group;
};

describe("InputGroup", () => {
  it("uses the indicator token for grouped and standalone input focus", () => {
    render(
      <>
        <Input aria-label="Standalone" />
        <InputGroup>
          <Input aria-label="Grouped" />
        </InputGroup>
      </>,
    );

    expect(screen.getByLabelText("Standalone").className).toContain("focus:outline-indicator");
    expect(groupOf(screen.getByLabelText("Grouped")).className).toContain("focus-within:outline-indicator");
  });

  it("keeps a disabled group's contents at full opacity", () => {
    render(
      <InputGroup disabled>
        <Input aria-label="Amount" value="3" readOnly />
      </InputGroup>,
    );

    const group = groupOf(screen.getByLabelText("Amount"));
    // CSS `opacity` applies to the whole subtree, so fading the group hides any value it is
    // showing. The state is signalled with a background tint and the cursor instead.
    expect(group.className).not.toMatch(/\bopacity-(?!100\b)/u);
    expect(group.className).toContain("bg-active-bg");
    expect(group.className).toContain("cursor-not-allowed");
  });

  // A translucent background tint is exactly what forced-colours modes (Windows High Contrast)
  // throw away, which would leave a disabled group looking identical to an editable one. WCAG
  // 1.4.1 wants the state carried by something other than colour, so the border goes dashed.
  it("marks a disabled group with a non-colour cue under forced colours", () => {
    render(
      <InputGroup disabled>
        <Input aria-label="Amount" value="3" readOnly />
      </InputGroup>,
    );

    expect(groupOf(screen.getByLabelText("Amount")).className).toContain("forced-colors:border-dashed");
  });

  it("does not mark an enabled group as disabled", () => {
    render(
      <InputGroup>
        <Input aria-label="Amount" value="3" readOnly />
      </InputGroup>,
    );

    const { className } = groupOf(screen.getByLabelText("Amount"));
    expect(className).not.toContain("cursor-not-allowed");
    expect(className).not.toContain("forced-colors:border-dashed");
  });

  it("takes the fill away in the app from fields that cannot change", () => {
    render(
      <>
        <Input aria-label="Editable" />
        <Input aria-label="Read-only" readOnly />
        <Textarea aria-label="Read-only text" readOnly />
        <Input aria-label="Disabled" disabled />
        <InputGroup>
          <Input aria-label="Grouped" />
        </InputGroup>
        <InputGroup disabled>
          <Input aria-label="Disabled group" disabled />
        </InputGroup>
      </>,
    );
    const classesOf = (label: string) => screen.getByLabelText(label).className.split(" ");
    const groupClassesOf = (label: string) => groupOf(screen.getByLabelText(label)).className.split(" ");

    expect(classesOf("Editable")).toEqual(
      expect.arrayContaining(["mobile-app:bg-active-bg", "mobile-app:border-transparent"]),
    );
    expect(groupClassesOf("Grouped")).toEqual(
      expect.arrayContaining(["mobile-app:bg-active-bg", "mobile-app:border-transparent"]),
    );
    for (const classes of [classesOf("Read-only"), classesOf("Read-only text"), groupClassesOf("Disabled group")]) {
      expect(classes).toContain("mobile-app:bg-transparent");
      expect(classes).not.toContain("mobile-app:bg-active-bg");
      expect(classes).not.toContain("mobile-app:border-transparent");
    }
    expect(groupClassesOf("Disabled group")).toContain("mobile-app:border-dashed");
    expect(classesOf("Disabled")).toEqual(
      expect.arrayContaining(["mobile-app:disabled:bg-transparent", "mobile-app:disabled:border-dashed"]),
    );
    expect(classesOf("Disabled group")).toContain("mobile-app:disabled:border-none");
  });
});
