// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { ComplianceInfo, FormFieldName, User } from "$app/types/payments";

import AccountDetailsSection from "$app/components/Settings/PaymentsPage/AccountDetailsSection";

afterEach(cleanup);

// The document-upload link reads js-routes, which is only a global in the real page.
beforeEach(() => {
  Object.assign(globalThis, {
    Routes: { remediation_settings_payments_path: () => "/settings/payments/remediation" },
  });
});

// happy-dom's compareDocumentPosition does not report source order, so read the form controls back
// in the order the DOM actually has them.
const passportFieldsInOrder = (number: HTMLElement, issuingCountry: HTMLElement): HTMLElement[] =>
  Array.from(document.querySelectorAll<HTMLElement>("input, select")).filter(
    (field) => field === number || field === issuingCountry,
  );

const makeUser = (overrides: Partial<User> = {}): User => ({
  country_supports_native_payouts: true,
  no_payout_rail_in_country: false,
  country_supports_iban: false,
  need_full_ssn: false,
  country_code: "US",
  payout_currency: "usd",
  is_from_europe: false,
  individual_tax_id_needed_countries: ["US"],
  individual_tax_id_entered: true,
  individual_tax_id_last_four: "6789",
  individual_tax_id_is_last_four: false,
  has_outstanding_full_ssn_requirement: false,
  has_outstanding_identity_document_requirement: false,
  has_outstanding_nationality_requirement: false,
  has_outstanding_state_requirement: false,
  has_outstanding_business_state_requirement: false,
  business_tax_id_entered: false,
  business_tax_id_last_four: null,
  requires_credit_card: false,
  is_charged_paypal_payout_fee: false,
  joined_at: "2026-01-01",
  ...overrides,
});

const complianceInfo: ComplianceInfo = {
  is_business: false,
  business_name: null,
  business_type: null,
  business_street_address: null,
  business_city: null,
  business_state: null,
  business_country: null,
  business_zip_code: null,
  business_phone: null,
  job_title: null,
  first_name: "Test",
  last_name: "Seller",
  street_address: "123 Main St",
  city: "San Francisco",
  state: "CA",
  country: "US",
  zip_code: "94103",
  phone: "+14155551234",
  nationality: null,
  dob_month: 1,
  dob_day: 1,
  dob_year: 2000,
};

const usBusinessTypes = [
  { code: "sole_proprietorship", name: "Sole Proprietorship" },
  { code: "single_member_llc", name: "LLC (single member)" },
  { code: "multi_member_llc", name: "LLC (multi-member)" },
  { code: "partnership", name: "Partnership" },
  { code: "corporation", name: "Corporation" },
  { code: "profit", name: "Non Profit" },
];

type SectionProps = React.ComponentProps<typeof AccountDetailsSection>;

const sectionProps = (
  user: User,
  complianceOverrides: Partial<ComplianceInfo> = {},
  props: Partial<SectionProps> = {},
): SectionProps => ({
  user,
  complianceInfo: { ...complianceInfo, ...complianceOverrides },
  updateComplianceInfo: () => {},
  isFormDisabled: false,
  minDobYear: 2008,
  countries: { US: "United States", GB: "United Kingdom" },
  usBusinessTypes,
  uaeBusinessTypes: [],
  indiaBusinessTypes: [],
  canadaBusinessTypes: [],
  states: { us: [{ code: "CA", name: "California" }], ca: [], au: [], mx: [], ae: [], ir: [], br: [], jp: [] },
  errorFieldNames: new Set(),
  saveCounter: 0,
  ...props,
});

const renderSection = (
  user: User,
  complianceOverrides: Partial<ComplianceInfo> = {},
  props: Partial<SectionProps> = {},
) => render(<AccountDetailsSection {...sectionProps(user, complianceOverrides, props)} />);

const renderEditableSection = (user: User, complianceOverrides: Partial<ComplianceInfo>) => {
  const updates: Partial<ComplianceInfo>[] = [];
  const EditableSection = () => {
    const [info, setInfo] = React.useState<ComplianceInfo>({ ...complianceInfo, ...complianceOverrides });
    return (
      <AccountDetailsSection
        {...sectionProps(user)}
        complianceInfo={info}
        updateComplianceInfo={(update) => {
          updates.push(update);
          setInfo((previous) => ({ ...previous, ...update }));
        }}
      />
    );
  };
  render(<EditableSection />);
  return updates;
};

describe("AccountDetailsSection foreign representative tax ID", () => {
  it("renders a generic field for an unmapped representative country on a US business", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }), {
      is_business: true,
      business_country: "US",
      country: "DZ",
    });
    expect(screen.getByLabelText<HTMLInputElement>("Personal tax ID").disabled).toBe(false);
    expect(screen.getByText(/US ITIN or SSN \(9 digits\)/u)).toBeTruthy();
    // The link it used to name is offered only once the account exists, i.e. never here.
    expect(screen.queryByText(/verification link/u)).toBeNull();
    expect(screen.getByText(/leave this blank/u)).toBeTruthy();
  });

  it.each([
    ["nothing on file", { individual_tax_id_entered: false }],
    ["only the last four", { individual_tax_id_entered: true, individual_tax_id_is_last_four: true }],
  ])(
    "keeps offering the leave-blank advice to a non-US representative while a full SSN is owed (%s)",
    (_label, userOverrides) => {
      renderSection(makeUser({ ...userOverrides, has_outstanding_full_ssn_requirement: true }), {
        is_business: true,
        business_country: "US",
        country: "DZ",
      });
      expect(screen.getByText(/US ITIN or SSN \(9 digits\)/u)).toBeTruthy();
      expect(screen.getByText(/leave this blank/u)).toBeTruthy();
    },
  );

  it("does not require the tax ID from a US company's non-US representative", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }), {
      is_business: true,
      business_country: "US",
      country: "DZ",
    });
    expect(screen.getByLabelText<HTMLInputElement>("Personal tax ID").required).toBe(false);
  });

  it("does not require a mapped foreign ID either", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }), {
      is_business: true,
      business_country: "US",
      country: "BO",
    });
    expect(screen.getByLabelText<HTMLInputElement>("Cédula de Identidad (CI)").required).toBe(false);
  });

  it("still requires the field from a US representative of a US company", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }), {
      is_business: true,
      business_country: "US",
      country: "US",
    });
    expect(screen.getByLabelText<HTMLInputElement>("Last 4 digits of SSN").required).toBe(true);
  });

  it("still requires a non-US company's representative to enter an ID", () => {
    renderSection(makeUser({ individual_tax_id_entered: false, individual_tax_id_needed_countries: ["GB"] }), {
      is_business: true,
      business_country: "GB",
      country: "DZ",
    });
    expect(screen.getByLabelText<HTMLInputElement>("Personal tax ID").required).toBe(true);
  });

  it.each([
    ["nothing on file", { individual_tax_id_entered: false }],
    ["only the last four", { individual_tax_id_entered: true, individual_tax_id_is_last_four: true }],
  ])(
    "does not require the field from a non-US representative while Stripe asks for the full SSN (%s)",
    (_label, userOverrides) => {
      renderSection(
        makeUser({
          ...userOverrides,
          has_outstanding_full_ssn_requirement: true,
          has_outstanding_identity_document_requirement: true,
        }),
        { is_business: true, business_country: "US", country: "DZ" },
        { hasIdDocumentAlternative: true },
      );
      expect(screen.getByLabelText<HTMLInputElement>("Personal tax ID").required).toBe(false);
      expect(screen.getByText(/Upload a passport via Stripe instead/u)).toBeTruthy();
    },
  );

  it("still requires the field while Stripe asks for the full SSN from a US representative", () => {
    renderSection(makeUser({ individual_tax_id_entered: false, has_outstanding_full_ssn_requirement: true }), {
      is_business: true,
      business_country: "US",
      country: "US",
    });
    expect(screen.getByLabelText<HTMLInputElement>("Last 4 digits of SSN").required).toBe(true);
  });

  it("keeps a mapped foreign-ID field's existing length behavior", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }), {
      is_business: true,
      business_country: "US",
      country: "BO",
    });
    const input = screen.getByLabelText<HTMLInputElement>("Cédula de Identidad (CI)");
    expect([input.minLength, input.maxLength]).toEqual([7, 8]);
    fireEvent.change(input, { target: { value: "12345678" } });
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("accepts a seven-digit Bolivian Cédula de Identidad", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }), {
      is_business: true,
      business_country: "US",
      country: "BO",
    });
    const input = screen.getByLabelText<HTMLInputElement>("Cédula de Identidad (CI)");
    expect(input.minLength).toBe(7);
    fireEvent.change(input, { target: { value: "1234567" } });
    expect(screen.queryByRole("alert")).toBeNull();
    expect(input.validity.tooShort).toBe(false);
  });

  it("floors the Guatemala NIT input at the validator's 7 characters", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }), {
      is_business: true,
      business_country: "US",
      country: "GT",
    });
    const input = screen.getByLabelText<HTMLInputElement>("Número de Identificación Tributaria (NIT)");
    expect([input.placeholder, input.minLength, input.maxLength]).toEqual(["805813-K", 7, 12]);
    fireEvent.change(input, { target: { value: "805813-K" } });
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("maps the Canadian field to a Social Insurance Number with no character cap", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }), {
      is_business: true,
      business_country: "US",
      country: "CA",
    });
    const input = screen.getByLabelText<HTMLInputElement>("Social Insurance Number");
    // The placeholder is the printed 3-3-3 shape, and there is no maxLength: a 9-character cap cut
    // a grouped SIN to 7 digits and saved a value Stripe rejects on every retry.
    expect([input.placeholder, input.minLength, input.hasAttribute("maxlength")]).toEqual(["123-456-789", 9, false]);
    expect(screen.queryByLabelText("Personal tax ID")).toBeNull();
  });

  it.each(["1234", "12345678", "1234567890", "abcdefghi"])(
    "shows an inline error for invalid US tax ID %s",
    (value) => {
      renderSection(makeUser({ individual_tax_id_entered: false }), {
        is_business: true,
        business_country: "US",
        country: "DZ",
      });
      const input = screen.getByLabelText("Personal tax ID");
      fireEvent.change(input, { target: { value } });
      expect(screen.getByRole("alert").textContent).toBe("Enter a 9-digit US ITIN or SSN.");
      expect(input.getAttribute("aria-invalid")).toBe("true");
      fireEvent.change(input, { target: { value: "000000000" } });
      expect(screen.queryByRole("alert")).toBeNull();
    },
  );

  it("does not show a fallback when no country requires an ID", () => {
    renderSection(makeUser(), { country: "DZ" });
    expect(screen.queryByLabelText("Personal tax ID")).toBeNull();
  });
});

describe("AccountDetailsSection Hong Kong passport", () => {
  const hongKongUser = () =>
    makeUser({ country_code: "HK", individual_tax_id_needed_countries: ["HK"], individual_tax_id_entered: false });

  it("asks a Hong Kong company's representative who lives abroad for a passport number and issuing country", () => {
    renderSection(hongKongUser(), { is_business: true, business_country: "HK", country: "GB" });

    expect(screen.getByLabelText("Passport number")).toBeTruthy();
    expect(screen.queryByLabelText("Hong Kong ID Number")).toBeNull();
    expect(screen.getByLabelText("Passport issuing country")).toBeTruthy();
  });

  it("puts the passport number, with its explanation, before the issuing country", () => {
    renderSection(hongKongUser(), { is_business: true, business_country: "HK", country: "GB" });

    const number = screen.getByLabelText("Passport number");
    const issuingCountry = screen.getByLabelText("Passport issuing country");

    expect(passportFieldsInOrder(number, issuingCountry)).toEqual([number, issuingCountry]);
    expect(screen.getByText(/Enter your passport number instead of a Hong Kong ID number/u)).toBeTruthy();
  });

  it("shows an example passport number instead of repeating the label", () => {
    renderSection(hongKongUser(), { is_business: true, business_country: "HK", country: "GB" });

    expect(screen.getByLabelText<HTMLInputElement>("Passport number").placeholder).toBe("123456789");
  });

  it("explains the omitted countries on the issuing-country note only", () => {
    renderSection(hongKongUser(), { is_business: true, business_country: "HK", country: "GB" });

    const note = screen.getByText(
      "Nationals of Cuba, Iran, North Korea and Syria cannot be verified, so those countries are not listed.",
    );

    expect(screen.getByLabelText("Passport issuing country").getAttribute("aria-describedby")).toBe(note.id);
  });

  it("keeps the Hong Kong ID number for a representative who lives in Hong Kong", () => {
    renderSection(hongKongUser(), { is_business: true, business_country: "HK", country: "HK" });

    expect(screen.getByLabelText("Hong Kong ID Number")).toBeTruthy();
    expect(screen.queryByLabelText("Passport number")).toBeNull();
    expect(screen.queryByLabelText("Passport issuing country")).toBeNull();
  });

  it("does not require the issuing country until a passport number is typed", () => {
    renderSection(hongKongUser(), { is_business: true, business_country: "HK", country: "GB" });

    expect(screen.getByLabelText<HTMLSelectElement>("Passport issuing country").required).toBe(false);
  });

  it("does not ask an individual seller in Hong Kong for a passport", () => {
    renderSection(hongKongUser(), { is_business: false, business_country: null, country: "HK" });

    expect(screen.queryByLabelText("Passport number")).toBeNull();
  });
});

describe("AccountDetailsSection Pakistan CNIC field", () => {
  const pakistanSeller = () =>
    makeUser({ country_code: "PK", individual_tax_id_needed_countries: ["PK"], individual_tax_id_entered: false });

  it("does not cap the field, so a CNIC pasted with spaces is not cut short", () => {
    renderSection(pakistanSeller(), { country: "PK" });

    const input = screen.getByLabelText<HTMLInputElement>("National Identity Card Number (SNIC or CNIC)");
    expect(input.hasAttribute("maxlength")).toBe(false);
    expect(input.placeholder).toBe("12345-1234567-1");
    const help = screen.getByText("13 digits, dashes optional");
    // The muted description color is under 4.5:1 contrast; this guidance uses the foreground color.
    expect(help.classList.contains("text-foreground")).toBe(true);
    expect(help.classList.contains("text-muted")).toBe(false);
    fireEvent.change(input, { target: { value: " 12345-1234567-1\u00a0" } });
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("reveals only the saved last four in the CNIC's 5-7-1 grouping", () => {
    renderSection(
      makeUser({
        country_code: "PK",
        individual_tax_id_needed_countries: ["PK"],
        individual_tax_id_entered: true,
        individual_tax_id_last_four: "5671",
      }),
      { country: "PK" },
    );

    const saved = screen.getByLabelText<HTMLInputElement>("National Identity Card Number (SNIC or CNIC)");
    expect(saved.value).toBe("•••••-•••••••-•");
    fireEvent.click(screen.getByRole("button", { name: "Show last 4 digits" }));
    expect(saved.value).toBe("•••••-••••567-1");
    expect(saved.value.replace(/\D/gu, "")).toBe("5671");
    fireEvent.click(screen.getByRole("button", { name: "Hide tax ID" }));
    expect(saved.value).toBe("•••••-•••••••-•");
  });

  it("does not repeat the dash of a CNIC saved with its dashes before digits-only storage", () => {
    renderSection(
      makeUser({
        country_code: "PK",
        individual_tax_id_needed_countries: ["PK"],
        individual_tax_id_entered: true,
        individual_tax_id_last_four: "67-1",
      }),
      { country: "PK" },
    );

    const saved = screen.getByLabelText<HTMLInputElement>("National Identity Card Number (SNIC or CNIC)");
    fireEvent.click(screen.getByRole("button", { name: "Show last 4 digits" }));
    expect(saved.value).toBe("•••••-•••••67-1");
    fireEvent.click(screen.getByRole("button", { name: "Hide tax ID" }));
    expect(saved.value).toBe("•••••-•••••••-•");
  });

  it("keeps the hint in the danger color when the server flags the CNIC", () => {
    renderSection(
      makeUser({ country_code: "PK", individual_tax_id_needed_countries: ["PK"], individual_tax_id_entered: false }),
      { country: "PK" },
      { errorFieldNames: new Set<FormFieldName>(["individual_tax_id"]) },
    );

    const help = screen.getByText("13 digits, dashes optional");
    expect(help.classList.contains("text-danger-text")).toBe(true);
    expect(help.classList.contains("text-foreground")).toBe(false);
  });

  it("flags a value with letters even though it holds 13 digits", () => {
    renderSection(pakistanSeller(), { country: "PK" });

    const input = screen.getByLabelText("National Identity Card Number (SNIC or CNIC)");
    fireEvent.change(input, { target: { value: "P1234512345671" } });
    expect(screen.getByRole("alert").textContent).toMatch(/Your CNIC must be 13 digits/u);
  });
});

describe("AccountDetailsSection UAE Emirates ID field", () => {
  const uaeSeller = (overrides: Partial<User> = {}) =>
    makeUser({
      country_code: "AE",
      individual_tax_id_needed_countries: ["AE"],
      individual_tax_id_entered: false,
      ...overrides,
    });
  const uaeBusiness: Partial<ComplianceInfo> = { is_business: true, business_country: "AE", country: "AE" };

  it("does not cap the field, so an Emirates ID typed with its printed dashes is not cut to 13 digits", () => {
    renderSection(uaeSeller(), { country: "AE" });

    const input = screen.getByLabelText<HTMLInputElement>("Emirates ID");
    expect(input.hasAttribute("maxlength")).toBe(false);
    expect(input.minLength).toBe(15);
    expect(input.placeholder).toBe("784-1234-1234567-1");
    const help = screen.getByText("15 digits, dashes optional");
    expect(help.classList.contains("text-foreground")).toBe(true);
    for (const value of ["784-1990-1234567-1", "784 1990 1234567 1", "784199012345671", " 784-1990-1234567-1\u00a0"]) {
      fireEvent.change(input, { target: { value } });
      expect(input.value).toBe(value);
      expect(screen.queryByRole("alert")).toBeNull();
    }
  });

  it("flags the 15-character value the old cap cut a dashed Emirates ID to", () => {
    renderSection(uaeSeller(), { country: "AE" });

    const input = screen.getByLabelText("Emirates ID");
    for (const value of ["784-1990-123456", "78419901234567", "7841990123456712", "784199012345A71"]) {
      fireEvent.change(input, { target: { value } });
      expect(screen.getByRole("alert").textContent).toMatch(/Your Emirates ID must be 15 digits/u);
      expect(input.getAttribute("aria-invalid")).toBe("true");
    }
  });

  it("holds a UAE company's UAE-resident representative to the same shape", () => {
    renderSection(uaeSeller(), uaeBusiness);

    const input = screen.getByLabelText<HTMLInputElement>("Emirates ID");
    expect(input.hasAttribute("maxlength")).toBe(false);
    fireEvent.change(input, { target: { value: "784-1990-123456" } });
    expect(screen.getByRole("alert").textContent).toMatch(/Your Emirates ID must be 15 digits/u);
    fireEvent.change(input, { target: { value: "784-1990-1234567-1" } });
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("does not hold a UAE company's representative who lives abroad to an Emirates ID", () => {
    renderSection(uaeSeller(), { ...uaeBusiness, country: "GB" });

    expect(screen.queryByLabelText("Emirates ID")).toBeNull();
    const input = screen.getByLabelText("Personal tax ID");
    fireEvent.change(input, { target: { value: "GB1234567" } });
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("reveals only the saved last four in the Emirates ID's 3-4-7-1 grouping", () => {
    renderSection(uaeSeller({ individual_tax_id_entered: true, individual_tax_id_last_four: "5671" }), {
      country: "AE",
    });

    const saved = screen.getByLabelText<HTMLInputElement>("Emirates ID");
    expect(saved.value).toBe("•••-••••-•••••••-•");
    fireEvent.click(screen.getByRole("button", { name: "Show last 4 digits" }));
    expect(saved.value).toBe("•••-••••-••••567-1");
  });
});

describe("AccountDetailsSection Canada SIN field", () => {
  const canadaSeller = (overrides: Partial<User> = {}) =>
    makeUser({
      country_code: "CA",
      payout_currency: "cad",
      individual_tax_id_needed_countries: ["CA"],
      individual_tax_id_entered: false,
      ...overrides,
    });

  it("does not cap the field, so a SIN typed with its printed grouping is not cut to 7 digits", () => {
    renderSection(canadaSeller(), { country: "CA" });

    const input = screen.getByLabelText<HTMLInputElement>("Social Insurance Number");
    expect(input.hasAttribute("maxlength")).toBe(false);
    expect(input.placeholder).toBe("123-456-789");
    const help = screen.getByText("9 digits, spaces and dashes optional");
    expect(help.classList.contains("text-foreground")).toBe(true);
    for (const value of ["571-118-000", "571 118 000", "571118000", " 571-118-000\u00a0"]) {
      fireEvent.change(input, { target: { value } });
      expect(input.value).toBe(value);
      expect(screen.queryByRole("alert")).toBeNull();
    }
  });

  it("flags the 7-digit value the old cap cut a grouped SIN to", () => {
    renderSection(canadaSeller(), { country: "CA" });

    const input = screen.getByLabelText("Social Insurance Number");
    for (const value of ["571 118 0", "5711180", "57111800", "5711180000", "571-118-0001"]) {
      fireEvent.change(input, { target: { value } });
      expect(screen.getByRole("alert").textContent).toMatch(/must be exactly 9 digits/u);
      expect(input.getAttribute("aria-invalid")).toBe("true");
    }
  });

  it("reveals only the saved last four in the SIN's 3-3-3 grouping", () => {
    renderSection(canadaSeller({ individual_tax_id_entered: true, individual_tax_id_last_four: "8000" }), {
      country: "CA",
    });

    const saved = screen.getByLabelText<HTMLInputElement>("Social Insurance Number");
    expect(saved.value).toBe("•••-•••-•••");
    fireEvent.click(screen.getByRole("button", { name: "Show last 4 digits" }));
    expect(saved.value).toBe("•••-••8-000");
  });
});

describe("AccountDetailsSection SSN field", () => {
  it("reveals a saved SSN's last four in the same place as before", () => {
    renderSection(makeUser());

    const saved = screen.getByLabelText<HTMLInputElement>("Last 4 digits of SSN");
    expect(saved.value).toBe("•••-••-••••");
    fireEvent.click(screen.getByRole("button", { name: "Show last 4 digits" }));
    expect(saved.value).toBe("•••-••-6789");
    fireEvent.click(screen.getByRole("button", { name: "Hide tax ID" }));
    expect(saved.value).toBe("•••-••-••••");
  });

  it("reveals a Peru DNI saved with its dash without repeating the dash", () => {
    renderSection(
      makeUser({
        country_code: "PE",
        individual_tax_id_needed_countries: ["PE"],
        individual_tax_id_entered: true,
        individual_tax_id_last_four: "78-9",
      }),
      { country: "PE" },
    );

    const saved = screen.getByLabelText<HTMLInputElement>("DNI number");
    expect(saved.value).toBe("••••••••-•");
    fireEvent.click(screen.getByRole("button", { name: "Show last 4 digits" }));
    expect(saved.value).toBe("••••••78-9");
    fireEvent.click(screen.getByRole("button", { name: "Hide tax ID" }));
    expect(saved.value).toBe("••••••••-•");
  });

  it("accepts only four digits on the permitted US-resident last-four path", () => {
    renderSection(makeUser({ individual_tax_id_entered: false }));
    const input = screen.getByLabelText("Last 4 digits of SSN");
    fireEvent.change(input, { target: { value: "000" } });
    expect(screen.getByRole("alert").textContent).toBe("Enter the last 4 digits of your SSN.");
    fireEvent.change(input, { target: { value: "0000" } });
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("renders the masked completed display when the full SSN is already on file", () => {
    renderSection(
      makeUser({
        need_full_ssn: true,
        has_outstanding_full_ssn_requirement: true,
        individual_tax_id_is_last_four: false,
      }),
    );

    const input = screen.getByLabelText<HTMLInputElement>("Social Security Number");
    expect(input.disabled).toBe(true);
    expect(screen.getByRole("button", { name: "Change" })).toBeTruthy();
  });

  it("renders the masked completed display when only last-4 is on file and the full SSN is not required", () => {
    renderSection(
      makeUser({
        need_full_ssn: false,
        has_outstanding_full_ssn_requirement: false,
        individual_tax_id_is_last_four: true,
      }),
    );

    const input = screen.getByLabelText<HTMLInputElement>("Last 4 digits of SSN");
    expect(input.disabled).toBe(true);
  });

  it("forces the full-SSN input open with an explanation when Stripe requires id_number but only last-4 is on file", () => {
    renderSection(
      makeUser({
        need_full_ssn: true,
        has_outstanding_full_ssn_requirement: true,
        individual_tax_id_is_last_four: true,
      }),
    );

    const input = screen.getByLabelText<HTMLInputElement>("Social Security Number");
    expect(input.disabled).toBe(false);
    expect(input.required).toBe(true);
    expect(screen.queryByRole("button", { name: "Change" })).toBeNull();
    expect(screen.getByText(/payments provider now requires your full 9-digit Social Security Number/u)).toBeTruthy();
  });
  it("keeps the masked display when the full-SSN request was already satisfied another way (e.g. document upload)", () => {
    renderSection(
      makeUser({
        need_full_ssn: true,
        has_outstanding_full_ssn_requirement: false,
        individual_tax_id_is_last_four: true,
      }),
    );

    const input = screen.getByLabelText<HTMLInputElement>("Social Security Number");
    expect(input.disabled).toBe(true);
    expect(screen.getByRole("button", { name: "Change" })).toBeTruthy();
  });
});

describe("AccountDetailsSection business type", () => {
  const optionValues = () =>
    Array.from(screen.getByLabelText<HTMLSelectElement>("Type").options).map((option) => option.value);

  it("offers the US list, split by LLC membership, for a US legal entity", () => {
    renderSection(makeUser({ country_code: "AE" }), { is_business: true, business_country: "US" });

    expect(optionValues()).toEqual([
      "",
      "sole_proprietorship",
      "single_member_llc",
      "multi_member_llc",
      "partnership",
      "corporation",
      "profit",
    ]);
  });

  it("keeps the generic list for a legal entity without its own list", () => {
    renderSection(makeUser(), { is_business: true, business_country: "GB" });

    expect(optionValues()).toEqual(["", "llc", "partnership", "profit", "sole_proprietorship", "corporation"]);
  });

  it.each([
    ["US", "llc"],
    ["GB", "registered_charity"],
  ])("requires a new selection for an unsupported %s business type %s", (business_country, business_type) => {
    renderSection(makeUser(), { is_business: true, business_country, business_type });

    const select = screen.getByLabelText<HTMLSelectElement>("Type");
    expect(optionValues()).not.toContain(business_type);
    expect(select.value).toBe("");
    expect(select.selectedOptions[0]?.text).toBe("Select a type");
    expect(select.validity.valueMissing).toBe(true);
    expect(screen.getByText("Your saved type is no longer offered. Choose a new one before saving.")).toBeTruthy();
  });

  it("does not explain a dropped type when the saved type is still an option", () => {
    renderSection(makeUser(), { is_business: true, business_country: "US", business_type: "single_member_llc" });

    expect(screen.queryByText("Your saved type is no longer offered. Choose a new one before saving.")).toBeNull();
  });

  it("does not repeat a saved type that is already an option", () => {
    renderSection(makeUser(), { is_business: true, business_country: "US", business_type: "single_member_llc" });

    expect(optionValues()).toEqual([
      "",
      "sole_proprietorship",
      "single_member_llc",
      "multi_member_llc",
      "partnership",
      "corporation",
      "profit",
    ]);
  });
});

describe("AccountDetailsSection nationality field", () => {
  it("renders when Stripe requires individual.nationality, outside the four hardcoded countries", () => {
    renderSection(makeUser({ country_code: "GR", has_outstanding_nationality_requirement: true }));

    expect(screen.getByLabelText("Nationality")).toBeTruthy();
  });

  it("does not render when nothing is asking for it", () => {
    renderSection(makeUser({ country_code: "GR", has_outstanding_nationality_requirement: false }));

    expect(screen.queryByLabelText("Nationality")).toBeNull();
  });

  it("keeps rendering for the four countries it used to be hardcoded to", () => {
    for (const country_code of ["AE", "SG", "PK", "BD"]) {
      cleanup();
      renderSection(makeUser({ country_code, has_outstanding_nationality_requirement: false }));

      expect(screen.getByLabelText("Nationality")).toBeTruthy();
    }
  });

  // The select silently omits four nationalities; without this the seller cannot tell that from a bug.
  it("says why the sanctioned nationalities are missing", () => {
    renderSection(makeUser({ country_code: "AE" }));

    const note = screen.getByText(
      "Nationals of Cuba, Iran, North Korea and Syria cannot be verified, so their nationalities are not listed.",
    );

    expect(screen.getByLabelText("Nationality").getAttribute("aria-describedby")).toBe(note.id);
  });

  it("does not carry the note when the field is not rendered", () => {
    renderSection(makeUser({ country_code: "GR", has_outstanding_nationality_requirement: false }));

    expect(screen.queryByText(/Nationals of Cuba/u)).toBeNull();
  });
});

describe("AccountDetailsSection state outside the listed countries", () => {
  const indonesianSeller = { country: "ID", state: null, city: "Bandung", zip_code: "40111" };

  it("collects the state Stripe asks an Indonesian individual for", () => {
    const updateComplianceInfo = vi.fn();
    renderSection(makeUser({ country_code: "ID", has_outstanding_state_requirement: true }), indonesianSeller, {
      updateComplianceInfo,
    });

    const input = screen.getByLabelText<HTMLInputElement>("State / region");
    expect(input.tagName).toBe("INPUT");
    expect(input.disabled).toBe(false);
    fireEvent.change(input, { target: { value: "Jawa Barat" } });
    expect(updateComplianceInfo).toHaveBeenCalledWith({ state: "Jawa Barat" });
  });

  it("collects the business state Stripe asks an Indonesian business for, without a second field for the representative", () => {
    const updateComplianceInfo = vi.fn();
    renderSection(
      makeUser({ country_code: "ID", has_outstanding_business_state_requirement: true }),
      {
        ...indonesianSeller,
        is_business: true,
        business_country: "ID",
        business_city: "Bandung",
      },
      { updateComplianceInfo },
    );

    fireEvent.change(screen.getByLabelText("State / region"), { target: { value: "Jawa Barat" } });
    expect(updateComplianceInfo).toHaveBeenCalledWith({ business_state: "Jawa Barat" });
  });

  it("keeps showing a saved state once the request is closed, so the seller can still correct it", () => {
    renderSection(makeUser({ country_code: "ID" }), { ...indonesianSeller, state: "Jawa Barat" });

    expect(screen.getByLabelText<HTMLInputElement>("State / region").value).toBe("Jawa Barat");
  });

  it("keeps a saved state's field while the seller clears it and types a replacement", () => {
    const updates = renderEditableSection(makeUser({ country_code: "ID" }), {
      ...indonesianSeller,
      state: "Jawa Barat",
    });

    fireEvent.change(screen.getByLabelText("State / region"), { target: { value: "" } });
    expect(screen.getByLabelText<HTMLInputElement>("State / region").value).toBe("");
    fireEvent.change(screen.getByLabelText("State / region"), { target: { value: "Jawa Timur" } });

    expect(screen.getByLabelText<HTMLInputElement>("State / region").value).toBe("Jawa Timur");
    expect(updates).toEqual([{ state: "" }, { state: "Jawa Timur" }]);
  });

  it("keeps a saved business state's field while the seller clears it and types a replacement", () => {
    const updates = renderEditableSection(makeUser({ country_code: "ID" }), {
      ...indonesianSeller,
      is_business: true,
      business_country: "ID",
      business_city: "Bandung",
      business_state: "Jawa Barat",
    });

    fireEvent.change(screen.getByLabelText("State / region"), { target: { value: "" } });
    expect(screen.getByLabelText<HTMLInputElement>("State / region").value).toBe("");
    fireEvent.change(screen.getByLabelText("State / region"), { target: { value: "Jawa Timur" } });

    expect(screen.getByLabelText<HTMLInputElement>("State / region").value).toBe("Jawa Timur");
    expect(updates).toEqual([{ business_state: "" }, { business_state: "Jawa Timur" }]);
  });

  it("adds no state field when Stripe is not asking and none is saved", () => {
    renderSection(makeUser({ country_code: "ID" }), indonesianSeller);

    expect(screen.queryByLabelText("State / region")).toBeNull();
  });

  it("keeps the listed countries on their own state select, even with a requirement open", () => {
    renderSection(makeUser({ has_outstanding_state_requirement: true }));

    expect(screen.getByLabelText<HTMLSelectElement>("State").tagName).toBe("SELECT");
    expect(screen.queryByLabelText("State / region")).toBeNull();
  });
});

describe("AccountDetailsSection (Kanji) field reasons", () => {
  const LONGEST = "Must include Japanese characters.";
  const kanjiFields: [FormFieldName, string][] = [
    ["business_name_kanji", "Business Name (Kanji)"],
    ["business_street_address_kanji", "Business town/Cho-me (Kanji)"],
    ["business_city", "Business city/Ward (Kanji)"],
    ["first_name_kanji", "First name / 名 (Kanji)"],
    ["last_name_kanji", "Last name / 姓 (Kanji)"],
    ["street_address_kanji", "Town/Cho-me (Kanji)"],
    ["city", "City/Ward (Kanji)"],
  ];

  const japanSection = (fieldErrorMessages: Map<FormFieldName, string>) => (
    <AccountDetailsSection
      user={makeUser({ country_code: "JP", payout_currency: "jpy" })}
      complianceInfo={{ ...complianceInfo, country: "JP", is_business: true, business_country: "JP" }}
      updateComplianceInfo={() => {}}
      isFormDisabled={false}
      minDobYear={2008}
      countries={{ JP: "Japan" }}
      usBusinessTypes={usBusinessTypes}
      uaeBusinessTypes={[]}
      indiaBusinessTypes={[]}
      canadaBusinessTypes={[]}
      states={{ us: [], ca: [], au: [], mx: [], ae: [], ir: [], br: [], jp: [] }}
      errorFieldNames={new Set(fieldErrorMessages.keys())}
      fieldErrorMessages={fieldErrorMessages}
      saveCounter={0}
    />
  );

  // The slot under each input is what keeps the form still: it must exist, hidden from assistive
  // technology, whether or not a reason is showing.
  const slotBelow = (label: string) => {
    const slot = screen.getByLabelText(label).nextElementSibling;
    const sizer = slot?.querySelector('[aria-hidden="true"]');
    expect(sizer?.textContent).toBe(LONGEST);
    expect(sizer?.id).toBe("");
    return slot;
  };

  it("reserves the longest reason's room under every (Kanji) input before any reason shows", () => {
    render(japanSection(new Map()));

    for (const [, label] of kanjiFields) {
      slotBelow(label);
      expect(screen.getByLabelText(label).hasAttribute("aria-describedby")).toBe(false);
    }
  });

  it("shows each reason inside the reserved slot and describes the input with that reason alone", () => {
    for (const [field, label] of kanjiFields) {
      for (const message of ["Required.", LONGEST]) {
        cleanup();
        render(japanSection(new Map([[field, message]])));

        const input = screen.getByRole("textbox", { name: label, description: message });
        const reason = document.getElementById(input.getAttribute("aria-describedby") ?? "");
        expect(reason?.textContent).toBe(message);
        expect(reason?.getAttribute("aria-hidden")).toBeNull();
        expect(reason?.parentElement).toBe(slotBelow(label));
      }
    }
  });

  it("keeps the same slot when the reasons clear", () => {
    const { rerender } = render(japanSection(new Map(kanjiFields.map(([field]) => [field, "Required."]))));
    const slots = kanjiFields.map(([, label]) => slotBelow(label));

    rerender(japanSection(new Map()));

    kanjiFields.forEach(([, label], index) => {
      expect(slotBelow(label)).toBe(slots[index]);
      expect(screen.getByLabelText(label).hasAttribute("aria-describedby")).toBe(false);
    });
    expect(screen.queryByText("Required.")).toBeNull();
  });
});

describe("AccountDetailsSection personal country", () => {
  const representativeCountries = { US: "United States", GB: "United Kingdom", GP: "Guadeloupe" };
  const personalCountryCodes = () =>
    Array.from(document.querySelector<HTMLSelectElement>('select[id$="-creator-country"]')?.options ?? []).map(
      (option) => option.value,
    );

  it("offers a business representative the representative list, including French overseas departments", () => {
    renderSection(
      makeUser(),
      { is_business: true, business_country: "FR", country: "GP" },
      { representativeCountries },
    );
    expect(personalCountryCodes()).toEqual(["US", "GB", "GP"]);
  });

  it("keeps an individual on the compliance list", () => {
    renderSection(makeUser(), {}, { representativeCountries });
    expect(personalCountryCodes()).toEqual(["US", "GB"]);
  });
});

describe("AccountDetailsSection address length", () => {
  // Stripe refuses an address line1 over 200 characters behind a message naming no field, so a form
  // without the cap saves a value that can never reach the payout rail.
  const STRIPE_LINE1_MAX_LENGTH = 200;
  const inputById = (suffix: string) => document.querySelector<HTMLInputElement>(`input[id$="${suffix}"]`);

  it("caps the individual and business address inputs", () => {
    renderSection(makeUser(), {
      is_business: true,
      business_country: "US",
      business_street_address: "1 Main St",
    });

    expect(inputById("-creator-street-address")?.maxLength).toBe(STRIPE_LINE1_MAX_LENGTH);
    expect(inputById("-business-street-address")?.maxLength).toBe(STRIPE_LINE1_MAX_LENGTH);
  });

  // For a Japanese account Stripe reads the block/building number as line1.
  it("caps the Japanese block-number inputs", () => {
    renderSection(makeUser({ country_code: "JP", payout_currency: "jpy" }), {
      country: "JP",
      is_business: true,
      business_country: "JP",
    });

    for (const suffix of [
      "-creator-building-number",
      "-creator-building-number-kana",
      "-business-building-number",
      "-business-building-number-kana",
    ]) {
      expect(inputById(suffix)?.maxLength).toBe(STRIPE_LINE1_MAX_LENGTH);
    }
  });
});

describe("AccountDetailsSection removing a saved representative tax ID", () => {
  const usEntityForeignRep = { is_business: true, business_country: "US", country: "IN" };

  it("offers Remove for a US business with a representative outside the US and flags the clear", () => {
    const updates = renderEditableSection(makeUser({ individual_tax_id_entered: true }), usEntityForeignRep);
    fireEvent.click(screen.getByText("Remove"));
    expect(updates).toContainEqual({ clear_individual_tax_id: true });
    expect(screen.getByText(/will be removed when you save/u)).toBeTruthy();
    fireEvent.click(screen.getByText("Undo"));
    expect(updates.at(-1)).toEqual({ clear_individual_tax_id: false });
  });

  it("does not offer Remove where the personal tax ID is required", () => {
    renderSection(makeUser({ individual_tax_id_entered: true }), {
      is_business: true,
      business_country: "US",
      country: "US",
    });
    expect(screen.queryByText("Remove")).toBeNull();
    expect(screen.getByText("Change")).toBeTruthy();
  });
});
