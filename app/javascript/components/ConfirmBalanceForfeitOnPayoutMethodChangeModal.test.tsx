// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { ConfirmBalanceForfeitOnPayoutMethodChangeModal } from "$app/components/ConfirmBalanceForfeitOnPayoutMethodChangeModal";

const onClose = vi.fn();
const onConfirm = vi.fn();

const renderModal = (
  props: {
    balance?: string | null;
    losesBankRail?: boolean;
    bankAccountNumberVisual?: string | null;
    savedPayoutMethod?: "bank" | "card" | null;
  } = {},
) => {
  const { balance = null, losesBankRail = false, bankAccountNumberVisual = null, savedPayoutMethod = "bank" } = props;
  render(
    <ConfirmBalanceForfeitOnPayoutMethodChangeModal
      balance={balance}
      losesBankRail={losesBankRail}
      bankAccountNumberVisual={bankAccountNumberVisual}
      savedPayoutMethod={savedPayoutMethod}
      open
      onClose={onClose}
      onConfirm={onConfirm}
    />,
  );
};

const railLossWarning = () => screen.queryByText(/Bank account payouts are no longer available/u);
const balanceRemovalNotice = () => screen.queryByText(/will also be removed from your payout settings/u);

beforeEach(() => {
  onClose.mockReset();
  onConfirm.mockReset();
  Object.assign(globalThis, { Routes: { help_center_root_path: () => "/help" } });
});
afterEach(cleanup);

describe("rail-loss warning", () => {
  it("names the saved account with the masked value the server already sent", () => {
    renderModal({ losesBankRail: true, bankAccountNumberVisual: "******6789" });

    expect(railLossWarning()).toBeTruthy();
    expect(screen.getAllByText("******6789")).toHaveLength(1);
    expect(balanceRemovalNotice()).toBeNull();
    expect(screen.getByText(/you will not be able to switch back yourself/u)).toBeTruthy();
    expect(screen.getByRole("link", { name: "Contact support" }).getAttribute("href")).toBe("/help");
  });

  it("identifies the account without offering a raw or editable account field", () => {
    renderModal({ losesBankRail: true, bankAccountNumberVisual: "******6789" });

    // The confirmation phrase is the only thing the seller may type here.
    const inputs = screen.getAllByRole("textbox");
    expect(inputs).toHaveLength(1);
    expect(inputs[0]?.getAttribute("id")).toBe("confirmation-input");
    expect(screen.queryByLabelText(/account number/iu)).toBeNull();
    expect(screen.queryByLabelText(/account holder/iu)).toBeNull();
    expect(document.body.textContent).not.toMatch(/\b\d{5,}\b/u);
  });

  it("falls back to a generic mention when no saved account reaches the modal", () => {
    renderModal({ losesBankRail: true });

    expect(railLossWarning()).toBeTruthy();
    expect(document.body.textContent).toContain("your bank account will be removed from your payout settings");
    expect(document.body.textContent).not.toMatch(/null|undefined/u);
  });

  it("promises support help rather than a restoration the seller cannot get back themselves", () => {
    renderModal({ losesBankRail: true, bankAccountNumberVisual: "******6789" });

    const body = document.body.textContent ?? "";
    expect(body).toContain("Contact support if you need help");
    expect(body).not.toMatch(/restore|permanently deleted|switch back at any time/iu);
  });
});

describe("balance-only confirmation", () => {
  it("names the saved account being removed with the masked value the server already sent", () => {
    renderModal({ balance: "$123.45", bankAccountNumberVisual: "******6789" });

    expect(screen.getByText(/forfeit your existing balance of/u)).toBeTruthy();
    expect(screen.getByText("$123.45")).toBeTruthy();
    expect(balanceRemovalNotice()).toBeTruthy();
    expect(document.body.textContent).toContain(
      "Your bank account ******6789 will also be removed from your payout settings.",
    );
    expect(screen.getAllByText("******6789")).toHaveLength(1);
    // The rail can be re-created here, so none of the irreversible rail-loss copy applies.
    expect(railLossWarning()).toBeNull();
    expect(document.body.textContent).not.toMatch(/switch back|Contact support/u);
    expect(document.body.textContent).not.toMatch(/\b\d{5,}\b/u);
  });

  it("omits the account sentence rather than asserting an account it cannot name", () => {
    renderModal({ balance: "$123.45" });

    expect(screen.getByText(/forfeit your existing balance of/u)).toBeTruthy();
    expect(balanceRemovalNotice()).toBeNull();
    expect(document.body.textContent).not.toMatch(
      /Your bank account|removed from your payout settings|null|undefined/u,
    );
    expect(screen.getByRole("button", { name: "Confirm" }).hasAttribute("disabled")).toBe(true);
  });

  it("leaves the rail-loss warning as the single mention of the account when both losses apply", () => {
    renderModal({ balance: "$123.45", losesBankRail: true, bankAccountNumberVisual: "******6789" });

    expect(screen.getByText(/forfeit your existing balance of/u)).toBeTruthy();
    expect(railLossWarning()).toBeTruthy();
    expect(balanceRemovalNotice()).toBeNull();
    expect(screen.getAllByText("******6789")).toHaveLength(1);
  });

  it("names a saved debit card instead of a bank account when the saved method is a card", () => {
    renderModal({ balance: "$331", savedPayoutMethod: "card" });

    expect(screen.getByText(/forfeit your existing balance of/u)).toBeTruthy();
    expect(screen.getByText("$331")).toBeTruthy();
    expect(document.body.textContent).toContain("change your payout method from debit card to PayPal");
    expect(document.body.textContent).not.toMatch(/bank account|Bank account/u);
    expect(screen.getByRole("button", { name: "Confirm" }).hasAttribute("disabled")).toBe(true);
    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    expect(screen.getByRole("button", { name: "Confirm" }).hasAttribute("disabled")).toBe(false);
  });

  it("names a saved bank account", () => {
    renderModal({ balance: "$123.45", savedPayoutMethod: "bank" });

    expect(document.body.textContent).toContain("change your payout method from bank account to PayPal");
  });

  it("names no earlier payout method when the seller has none saved", () => {
    renderModal({ balance: "$123.45", savedPayoutMethod: null });

    expect(document.body.textContent).toContain(
      "You will forfeit your existing balance of $123.45 if you save PayPal as your payout method.",
    );
    expect(document.body.textContent).not.toMatch(/bank account|debit card|null/iu);
    expect(screen.getByRole("button", { name: "Confirm" }).hasAttribute("disabled")).toBe(true);
  });

  it("requires the typed acknowledgment before confirming", () => {
    renderModal({ balance: "$123.45" });

    const confirm = screen.getByRole("button", { name: "Confirm" });
    expect(confirm.hasAttribute("disabled")).toBe(true);
    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    fireEvent.click(confirm);
    expect(onConfirm).toHaveBeenCalledTimes(1);
  });
});

describe("opening again", () => {
  it("asks for the acknowledgment again, because the amount can be different", () => {
    const modal = (balance: string, open: boolean) => (
      <ConfirmBalanceForfeitOnPayoutMethodChangeModal
        balance={balance}
        savedPayoutMethod="card"
        open={open}
        onClose={onClose}
        onConfirm={onConfirm}
      />
    );
    const { rerender } = render(modal("$331", true));
    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    expect(screen.getByRole("button", { name: "Confirm" }).hasAttribute("disabled")).toBe(false);

    rerender(modal("$331", false));
    rerender(modal("$531", true));

    expect(screen.getByRole("dialog").textContent).toContain("forfeit your existing balance of $531");
    expect(screen.getByRole("button", { name: "Confirm" }).hasAttribute("disabled")).toBe(true);
  });
});

describe("plain method change", () => {
  it("confirms without an acknowledgment when nothing is lost", () => {
    renderModal();

    expect(screen.queryByLabelText('Type "I understand" to confirm')).toBeNull();
    expect(railLossWarning()).toBeNull();
    expect(balanceRemovalNotice()).toBeNull();
    const confirm = screen.getByRole("button", { name: "Confirm" });
    expect(confirm.hasAttribute("disabled")).toBe(false);
    fireEvent.click(confirm);
    expect(onConfirm).toHaveBeenCalledTimes(1);
  });

  it("cancels without confirming", () => {
    renderModal({ losesBankRail: true, bankAccountNumberVisual: "******6789" });

    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
    expect(onClose).toHaveBeenCalledTimes(1);
    expect(onConfirm).not.toHaveBeenCalled();
  });
});
