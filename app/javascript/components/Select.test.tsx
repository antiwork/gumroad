// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { Select } from "$app/components/Select";
import { Fieldset } from "$app/components/ui/Fieldset";

const option = { id: "one", label: "One" };
afterEach(cleanup);

describe("Select option state", () => {
  it.each([
    { platform: "Linux x86_64", selected: "true", unselected: "false" },
    { platform: "MacIntel", selected: null, unselected: null },
  ])("preserves the library's option state on $platform", ({ platform, selected, unselected }) => {
    const navigatorPlatform = vi.spyOn(window.navigator, "platform", "get").mockReturnValue(platform);
    try {
      render(<Select isMulti={false} value={option} options={[option, { id: "two", label: "Two" }]} />);
      fireEvent.focus(screen.getByRole("combobox"));

      const combobox = screen.getByRole("combobox");
      const listbox = screen.getByRole("listbox");
      expect(combobox.getAttribute("aria-controls")).toBe(listbox.id);
      const options = within(listbox).getAllByRole("option");
      expect(options.map((item) => item.textContent)).toEqual(["One", "Two"]);
      expect(options.map((item) => item.getAttribute("aria-selected"))).toEqual([selected, unselected]);
    } finally {
      navigatorPlatform.mockRestore();
    }
  });
});

describe("Select in an error state", () => {
  it("takes the border color of its fieldset", () => {
    render(
      <Fieldset state="danger">
        <Select isMulti={false} options={[option]} />
      </Fieldset>,
    );

    expect(screen.getByRole("combobox").closest(".border-danger")).toBeTruthy();
  });

  it("stays closed on focus and opens on a click", () => {
    render(<Select isMulti={false} options={[option]} aria-invalid />);
    const input = screen.getByRole("combobox");

    fireEvent.focus(input);
    expect(screen.queryByRole("option")).toBeNull();

    fireEvent.mouseDown(input, { button: 0 });
    expect(screen.getByRole("option")).toBeTruthy();
  });

  it("opens on the first click after a keyboard clear", () => {
    render(<Select isMulti={false} isClearable value={option} options={[option]} aria-invalid />);

    fireEvent.click(screen.getByLabelText("Clear value"));
    const input = screen.getByRole("combobox");
    expect(document.activeElement).toBe(input);
    expect(screen.queryByRole("option")).toBeNull();

    fireEvent.mouseDown(input, { button: 0 });
    expect(screen.getByRole("option")).toBeTruthy();
  });
});

describe("Select action buttons", () => {
  it.each([false, true])("keeps isMulti=%s actions out of a form's default submit buttons", (isMulti) => {
    render(
      <form aria-label="Editor">
        <Select isMulti={isMulti} isClearable value={isMulti ? [option] : option} options={[option]} />
      </form>,
    );

    expect(screen.getByRole("form").querySelectorAll('button:not([type="button"]):not([type="reset"])')).toHaveLength(
      0,
    );
  });

  it.each(["Enter", " "])("clears the selection with %s without opening the menu", (key) => {
    const onChange = vi.fn();
    render(<Select isMulti={false} isClearable value={option} options={[option]} onChange={onChange} />);
    const button = screen.getByLabelText("Clear value");

    // Emulate the native activation only when the keydown was not canceled. Real Chrome QA
    // separately covers implicit form submission, which happy-dom does not implement.
    if (fireEvent.keyDown(button, { key })) fireEvent.click(button);

    expect(onChange).toHaveBeenCalledOnce();
    expect(onChange).toHaveBeenCalledWith(null, expect.objectContaining({ action: "clear" }));
    expect(screen.queryByRole("option")).toBeNull();
    // The clear button unmounts with the value it cleared, so focus goes back to the control's input.
    expect(document.activeElement).toBe(screen.getByRole("combobox"));
  });

  it.each(["Enter", " "])("removes a selected tag with %s without opening the menu", (key) => {
    const onChange = vi.fn();
    render(<Select isMulti value={[option]} options={[option]} onChange={onChange} />);
    const button = screen.getByRole("button", { name: "One" });

    if (fireEvent.keyDown(button, { key })) fireEvent.click(button);

    expect(onChange).toHaveBeenCalledOnce();
    expect(onChange).toHaveBeenCalledWith([], expect.objectContaining({ action: "remove-value" }));
    expect(screen.queryByRole("option")).toBeNull();
  });

  it("pins the clear-all control to the top only when asked, and keeps it keyboard-operable", () => {
    const onChange = vi.fn();
    const { rerender } = render(<Select isMulti isClearable value={[option]} options={[option]} onChange={onChange} />);
    expect(screen.getByLabelText("Clear value").parentElement?.className).not.toContain("self-start");

    rerender(<Select isMulti isClearable pinClearIndicator value={[option]} options={[option]} onChange={onChange} />);
    const button = screen.getByLabelText("Clear value");
    expect(button.parentElement?.className).toContain("self-start");
    if (fireEvent.keyDown(button, { key: "Enter" })) fireEvent.click(button);
    expect(onChange).toHaveBeenCalledWith([], expect.objectContaining({ action: "clear" }));
  });

  it("keeps mouse clearing working", () => {
    const onChange = vi.fn();
    render(<Select isMulti={false} isClearable value={option} options={[option]} onChange={onChange} />);
    const button = screen.getByLabelText("Clear value");
    fireEvent.mouseDown(button, { button: 0 });
    fireEvent.click(button, { detail: 1 });
    expect(onChange).toHaveBeenCalledOnce();
    expect(onChange).toHaveBeenCalledWith(null, expect.objectContaining({ action: "clear" }));
  });

  it("keeps touch clearing working", () => {
    const onChange = vi.fn();
    render(<Select isMulti={false} isClearable value={option} options={[option]} onChange={onChange} />);
    fireEvent.touchEnd(screen.getByLabelText("Clear value"));
    expect(onChange).toHaveBeenCalledWith(null, expect.objectContaining({ action: "clear" }));
  });

  it("keeps mouse tag removal working", () => {
    const onChange = vi.fn();
    render(<Select isMulti value={[option]} options={[option]} onChange={onChange} />);
    fireEvent.click(screen.getByRole("button", { name: "One" }));
    expect(onChange).toHaveBeenCalledWith([], expect.objectContaining({ action: "remove-value" }));
  });

  it("disables tag buttons in a disabled select", () => {
    render(<Select isMulti isDisabled value={[option]} options={[option]} />);
    expect(screen.getByRole<HTMLButtonElement>("button", { name: "One" }).disabled).toBe(true);
  });

  it("keeps keyboard option selection working", () => {
    const onChange = vi.fn();
    render(<Select isMulti={false} options={[option]} onChange={onChange} />);
    const input = screen.getByRole("combobox");
    fireEvent.focus(input);
    fireEvent.keyDown(input, { key: "ArrowDown" });
    fireEvent.keyDown(input, { key: "Enter" });
    expect(onChange).toHaveBeenCalledWith(option, expect.objectContaining({ action: "select-option" }));
  });
});
