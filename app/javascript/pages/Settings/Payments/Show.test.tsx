// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

// Show is imported statically rather than lazily: it pulls in the whole ui component tree, and transforming that graph inside a hook exceeds vitest's default hookTimeout.
import PaymentsPage from "$app/pages/Settings/Payments/Show";
import type { ComplianceInfo, User } from "$app/types/payments";

import { DesignContextProvider } from "$app/components/DesignSettings";

const mocks = vi.hoisted(() => ({
  usePage: vi.fn(),
  put: vi.fn(),
}));

vi.mock("@inertiajs/react", () => ({
  router: { get: vi.fn(), reload: vi.fn(), replace: vi.fn() },
  usePage: mocks.usePage,
  useForm: <T,>(initial: T) => {
    const [data, setDataState] = React.useState(initial);
    const transformRef = React.useRef<(d: T) => unknown>((d) => d);
    return {
      data,
      processing: false,
      // Inertia's setData takes one field, a partial payload, or an updater of the previous data; the
      // country-change reset uses the payload form, which a field-only double drops without failing.
      setData: (key: string | Partial<T> | ((prev: T) => T), value?: T[keyof T]) =>
        setDataState((prev) =>
          typeof key === "function"
            ? key(prev)
            : typeof key === "object"
              ? { ...prev, ...key }
              : { ...prev, [key]: value },
        ),
      transform: (fn: (d: T) => unknown) => {
        transformRef.current = fn;
      },
      put: (url: string, options: { onSuccess: (page: { props: unknown }) => void; onFinish: () => void }) => {
        const response = mocks.put(url, transformRef.current(data));
        if (response) options.onSuccess(response);
        options.onFinish();
      },
    };
  },
  Link: ({ href, children }: { href: string; children: React.ReactNode }) => <a href={href}>{children}</a>,
}));
vi.mock("$app/components/CurrentSeller", () => ({ useCurrentSeller: () => ({ can_publish_products: false }) }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

beforeAll(() => {
  Object.assign(globalThis, {
    Routes: new Proxy({}, { get: (_target, name: string) => () => `/${String(name).replace(/_path$|_url$/u, "")}` }),
  });
});

afterEach(cleanup);
beforeEach(() => {
  mocks.put.mockReset();
});

const user = (overrides: Partial<User> = {}): User => ({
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

const complianceInfo = (overrides: Partial<ComplianceInfo> = {}): ComplianceInfo => ({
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
  phone: "+14155552671",
  nationality: null,
  dob_month: 1,
  dob_day: 1,
  dob_year: 2000,
  ...overrides,
});

const pageProps = (userOverrides: Partial<User> = {}, complianceOverrides: Partial<ComplianceInfo> = {}) => ({
  settings_pages: ["payments"],
  is_form_disabled: false,
  should_show_country_modal: false,
  aus_backtax_details: {
    total_amount_to_au: "$0",
    au_backtax_amount: "$0",
    credit_creation_date: "2026-01-01",
    opt_in_date: null,
    opted_in_to_au_backtax: false,
    legal_entity_name: null,
    are_au_backtaxes_paid: false,
    au_backtaxes_paid_date: null,
    show_au_backtax_prompt: false,
  },
  countries: { US: "United States" },
  ip_country_code: "US",
  bank_account_details: {
    show_bank_account: false,
    show_paypal: true,
    is_a_card: false,
    routing_number: null,
    account_number_visual: null,
    card: null,
    card_data_handling_mode: null,
    bank_account: null,
  },
  paypal_address: "seller@example.com",
  stripe_connect: {
    has_connected_stripe: false,
    stripe_connect_account_id: null,
    stripe_connect_routing_active: false,
    stripe_disconnect_allowed: false,
    supported_countries_help_text: "",
  },
  fee_info: {
    merchant_account_fee_info: { summary: "", items: [] },
    connect_account_fee_info: { summary: "", items: [] },
  },
  min_dob_year: 2008,
  user: user(userOverrides),
  compliance_info: complianceInfo(complianceOverrides),
  us_business_types: [
    { code: "single_member_llc", name: "LLC (single member)" },
    { code: "multi_member_llc", name: "LLC (multi-member)" },
  ],
  uae_business_types: [],
  india_business_types: [],
  canada_business_types: [],
  states: {
    us: [{ code: "CA", name: "California" }],
    ca: [],
    au: [],
    mx: [],
    ae: [],
    ir: [],
    br: [],
    jp: [],
  },
  saved_card: null,
  formatted_balance_to_forfeit_on_country_change: null,
  formatted_balance_to_forfeit_on_payout_method_change: null,
  paypal_switch_loses_bank_rail: false,
  payouts_paused_internally: false,
  automatic_payout_hold: null,
  chargeback_rate_warning: null,
  payouts_paused_by: null,
  account_status: {
    show_section: false,
    is_suspended: false,
    suspension_reason: null,
    compliance_actions: [],
    needs_id_upload: false,
    gumroad_status: null,
    social_connections_for_review: null,
    stripe_rejected: false,
    stripe_rejected_balance_status: null,
    stripe_rejected_formatted_balance: null,
    stripe_rejected_payout_date: null,
  },
  payouts_paused_by_user: false,
  payout_threshold_cents: 1000,
  minimum_payout_threshold_cents: 1000,
  payout_country_name: "United States",
  payout_frequency: "weekly",
  payout_frequency_daily_supported: false,
  instant_payout_fee_percent: 3,
  buyer_local_currency_enabled: false,
  disable_buyer_local_currency: false,
  buyer_currency_charging_enabled: false,
  buyer_currency_clean_prices_enabled: false,
  disable_buyer_currency_rounding: false,
  can_manage_beneficial_owners: false,
  legal_guardian: { required: false, unsupported: false, blocking_payouts: false, guardian: null },
});

const renderPage = (userOverrides: Partial<User> = {}, complianceOverrides: Partial<ComplianceInfo> = {}) => {
  mocks.usePage.mockReturnValue({ props: pageProps(userOverrides, complianceOverrides) });
  render(<PaymentsPage />);
};

const save = () => fireEvent.click(screen.getByRole("button", { name: "Update settings" }));

// The inline field hint says "now requires"; the validation banner omits the "now", so an exact
// match keeps the two apart.
const fullSsnError = () =>
  screen.queryByText("Our payments provider requires your full 9-digit Social Security Number.");

const typeSsn = (value: string) => {
  fireEvent.change(screen.getByLabelText("Social Security Number"), { target: { value } });
};

describe("the clean prices toggle", () => {
  const renderToggle = (cleanPrices: boolean, { localCurrencyOff = false } = {}) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps(),
        buyer_local_currency_enabled: true,
        disable_buyer_local_currency: localCurrencyOff,
        buyer_currency_charging_enabled: true,
        buyer_currency_clean_prices_enabled: cleanPrices,
      },
    });
    render(<PaymentsPage />);
  };

  it("is on by default and can be turned off", () => {
    renderToggle(true);
    const toggle = screen.getByRole("switch", { name: "Show rounded prices in local currency" });
    expect(toggle).toHaveProperty("checked", true);
    expect(screen.getByText(/shows as €8\.99 instead of €8\.53/u)).toBeTruthy();
    fireEvent.click(toggle);
    save();
    expect(mocks.put.mock.calls[0]?.[1]).toMatchObject({ disable_buyer_currency_rounding: true });
  });

  it("appears as soon as local currency is turned on", () => {
    renderToggle(true, { localCurrencyOff: true });
    expect(screen.queryByRole("switch", { name: "Show rounded prices in local currency" })).toBeNull();
    fireEvent.click(screen.getByRole("switch", { name: "Show buyers their local currency on product pages" }));
    expect(screen.getByRole("switch", { name: "Show rounded prices in local currency" })).toBeTruthy();
  });

  it("does not call the page price approximate, because the buyer pays that price", () => {
    renderToggle(true);
    expect(screen.getByText(/see prices in their local currency/u)).toBeTruthy();
    expect(screen.queryByText(/approximate price/u)).toBeNull();
  });

  it("keeps the old wording for sellers who do not have clean prices yet", () => {
    renderToggle(false);
    expect(screen.getByRole("switch", { name: "Keep price endings in local currency" })).toBeTruthy();
    expect(screen.queryByText(/shows as €8\.99 instead of €8\.53/u)).toBeNull();
    expect(screen.getByText(/see an approximate price/u)).toBeTruthy();
  });
});

describe("US company representative tax ID", () => {
  const business = {
    is_business: true,
    business_country: "US",
    country: "DZ",
    business_type: "single_member_llc",
    business_name: "Test LLC",
    business_street_address: "1 Main St",
    business_city: "San Francisco",
    business_state: "CA",
    business_zip_code: "94103",
    business_phone: "+14155552671",
    job_title: "Owner",
    phone: "+213551234567",
  };
  it.each(["1234", "12345678", "1234567890", "abcdefghi"])("blocks submission of %s", (value) => {
    renderPage({ individual_tax_id_entered: false }, business);
    fireEvent.change(screen.getByLabelText("Personal tax ID"), { target: { value } });
    save();
    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText("Enter a 9-digit US ITIN or SSN.").length).toBeGreaterThan(0);
  });

  it("saves the form for a representative who has no US tax ID at all", () => {
    renderPage({ individual_tax_id_entered: false, business_tax_id_entered: true }, business);
    save();
    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put.mock.calls[0]?.[1]?.user).not.toHaveProperty("individual_tax_id");
    expect(document.querySelectorAll('[aria-invalid="true"]').length).toBe(0);
  });

  it("offers Stripe's document upload when the account is waiting on one", () => {
    renderPage(
      {
        individual_tax_id_entered: false,
        business_tax_id_entered: true,
        has_outstanding_identity_document_requirement: true,
        has_outstanding_full_ssn_requirement: true,
      },
      business,
    );
    expect(screen.getByText("Upload a passport via Stripe instead")).toBeTruthy();
  });

  it("does not offer it as a tax ID substitute when the document request is for another field", () => {
    renderPage(
      {
        individual_tax_id_entered: false,
        business_tax_id_entered: true,
        has_outstanding_identity_document_requirement: true,
      },
      business,
    );
    expect(screen.queryByText(/Upload a passport via Stripe instead/u)).toBeNull();
  });

  it.each([
    ["a US representative", { country: "US" }],
    ["a US individual", { is_business: false, country: "US", business_country: null }],
  ])("does not offer the document as a tax ID substitute to %s", (_, overrides) => {
    renderPage(
      {
        individual_tax_id_is_last_four: true,
        individual_tax_id_entered: true,
        business_tax_id_entered: true,
        has_outstanding_identity_document_requirement: true,
        has_outstanding_full_ssn_requirement: true,
      },
      { ...business, ...overrides },
    );
    expect(screen.getByLabelText(/^(Social Security Number|Last 4 digits of SSN)$/u)).toBeTruthy();
    expect(screen.queryByText(/via Stripe instead/u)).toBeNull();
  });

  it("does not offer the document upload when Stripe has not asked for a document", () => {
    renderPage({ individual_tax_id_entered: false, business_tax_id_entered: true }, business);
    expect(screen.queryByText(/Upload a passport via Stripe instead/u)).toBeNull();
  });

  it.each(["000000000", "000-00-0000", "000 00 0000"])(
    "submits nine digits for the foreign representative's formatted ITIN %s",
    (value) => {
      renderPage({ individual_tax_id_entered: false, business_tax_id_entered: true }, business);
      fireEvent.change(screen.getByLabelText("Personal tax ID"), { target: { value } });
      save();
      expect(mocks.put).toHaveBeenCalledWith(
        "/settings_payments",
        expect.objectContaining({
          user: expect.objectContaining({ individual_tax_id: "000000000" }),
        }),
      );
    },
  );

  it.each([true, false])("shows the document CTA only when Stripe offers that alternative: %s", async (offered) => {
    const props = { ...pageProps({ individual_tax_id_entered: false }, business), can_manage_beneficial_owners: true };
    mocks.usePage.mockReturnValue({ props });
    vi.stubGlobal(
      "fetch",
      vi.fn(
        async () =>
          new Response(
            JSON.stringify({
              beneficial_owners: [
                {
                  id: "person_test",
                  first_name: "Test",
                  last_name: "Representative",
                  email: null,
                  phone: null,
                  dob: null,
                  address: { country: "DZ" },
                  relationship: {
                    representative: true,
                    owner: true,
                    director: false,
                    executive: false,
                    title: "Owner",
                    percent_ownership: 100,
                  },
                  id_number_provided: false,
                  ssn_last_4_provided: false,
                  nationality: null,
                  verification_status: "unverified",
                  requirements_currently_due: ["id_number"],
                  requirements_alternatives: offered
                    ? [{ original_fields_due: ["id_number"], alternative_fields_due: ["verification.document"] }]
                    : [],
                },
              ],
            }),
            { status: 200, headers: { "content-type": "application/json" } },
          ),
      ),
    );
    render(<PaymentsPage />);
    await screen.findByText("Stripe needs: Personal tax ID");
    // The link renders a commit after the owner text: the section reports the alternative to the page from an effect.
    if (offered)
      expect(
        (await screen.findByRole("link", { name: "Upload a passport via Stripe instead" })).getAttribute("href"),
      ).toBe("/remediation_settings_payments");
    else expect(screen.queryByRole("link", { name: "Upload a passport via Stripe instead" })).toBeNull();
    vi.unstubAllGlobals();
  });
});

// A personal tax ID belongs to the representative, so a business registered in one country whose
// representative lives in another must not have an ID shape demanded that they cannot hold
// (Stripe verifies their passport instead).
describe("personal tax ID shape check for a business whose representative lives elsewhere", () => {
  const singaporeBusiness = {
    is_business: true,
    business_country: "SG",
    country: "VN",
    business_type: "corporation",
    business_name: "Example Pte Ltd",
    business_street_address: "1 Raffles Place",
    business_city: "Singapore",
    business_zip_code: "048616",
    business_phone: "+6591234567",
    job_title: "Director",
    phone: "+84912345678",
  };

  const renderBusiness = (complianceOverrides: Partial<ComplianceInfo>) => {
    const props = pageProps(
      {
        individual_tax_id_entered: false,
        business_tax_id_entered: true,
        individual_tax_id_needed_countries: ["US", "SG"],
      },
      { ...singaporeBusiness, ...complianceOverrides },
    );
    mocks.usePage.mockReturnValue({ props: { ...props, countries: { SG: "Singapore", VN: "Vietnam" } } });
    render(<PaymentsPage />);
  };

  it("saves a personal tax ID that is not an NRIC when the representative is outside Singapore", () => {
    renderBusiness({});

    fireEvent.change(screen.getByLabelText("Personal tax ID"), { target: { value: "B1234567" } });
    save();

    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ user: expect.objectContaining({ individual_tax_id: "B1234567" }) }),
    );
  });

  it("still blocks a malformed NRIC when the representative lives in Singapore", () => {
    renderBusiness({ country: "SG", phone: "+6591234567" });

    fireEvent.change(screen.getByLabelText("NRIC number / FIN"), { target: { value: "123456789" } });
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(/Your NRIC\/FIN must start with S, T, F, G or M/u).length).toBeGreaterThan(0);
  });
});

// A stored threshold below the platform minimum changes no payout, so it must not flag the field
// or block saving an unrelated change.
describe("stale payout threshold below the platform minimum", () => {
  const stale = { payout_threshold_cents: 1000, minimum_payout_threshold_cents: 10_000 };
  const saveButton = () => screen.getByRole("button", { name: "Update settings" });
  const thresholdField = () => screen.getByLabelText<HTMLInputElement>("Minimum payout threshold");

  it("does not flag the untouched stored value and still allows saving", () => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...stale } });
    render(<PaymentsPage />);

    expect(thresholdField().getAttribute("aria-invalid")).toBe("false");
    expect(saveButton().hasAttribute("disabled")).toBe(false);
  });

  it("says the payouts use the minimum while the stored value sits below it", () => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...stale } });
    render(<PaymentsPage />);

    expect(screen.getByText(/Until you enter a higher amount, your payouts use that minimum\./u)).toBeTruthy();
  });

  it("omits the note once the stored value reaches the minimum", () => {
    renderPage();

    expect(screen.queryByText(/Until you enter a higher amount/u)).toBeNull();
  });

  it("leaves the stored value out when the seller retypes the same amount", () => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...stale } });
    render(<PaymentsPage />);

    fireEvent.change(thresholdField(), { target: { value: "50" } });
    fireEvent.change(thresholdField(), { target: { value: "10" } });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put.mock.calls[0]?.[1]).not.toHaveProperty("payout_threshold_cents");
  });

  it("leaves the untouched stale value out when saving another change", () => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...stale, payout_frequency_daily_supported: true } });
    render(<PaymentsPage />);

    fireEvent.change(screen.getByLabelText("Schedule"), { target: { value: "daily" } });
    save();

    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payout_frequency: "daily" }),
    );
    expect(mocks.put.mock.calls[0]?.[1]).not.toHaveProperty("payout_threshold_cents");
  });

  it("follows a minimum that drops after a save instead of treating the old one as the seller's edit", () => {
    const local = (cents: number, formatted: string) => ({
      payout_threshold_cents: cents,
      minimum_payout_threshold_cents: cents,
      formatted_minimum_payout_threshold: formatted,
      payout_frequency_daily_supported: true,
    });
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...local(2600, "$26 (based on ₹2,500)") } });
    const { rerender } = render(<PaymentsPage />);

    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...local(1000, "$10 (based on ₹1,000)") } });
    rerender(<PaymentsPage />);
    expect(thresholdField().value).toBe("10");

    fireEvent.change(screen.getByLabelText("Schedule"), { target: { value: "daily" } });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put.mock.calls[0]?.[1]).not.toHaveProperty("payout_threshold_cents");
  });

  it("keeps the seller's edit when the minimum changes", () => {
    const minimum = (cents: number) => ({ payout_threshold_cents: cents, minimum_payout_threshold_cents: cents });
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...minimum(2600) } });
    const { rerender } = render(<PaymentsPage />);
    fireEvent.change(thresholdField(), { target: { value: "50" } });

    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...minimum(1000) } });
    rerender(<PaymentsPage />);
    save();

    expect(mocks.put.mock.calls[0]?.[1]).toMatchObject({ payout_threshold_cents: 5000 });
  });

  it("submits a threshold the seller raises to the minimum", () => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...stale } });
    render(<PaymentsPage />);

    fireEvent.change(thresholdField(), { target: { value: "100" } });
    save();

    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payout_threshold_cents: 10_000 }),
    );
  });

  it.each([1000, 1200])("keeps an untouched threshold of %i cents when the local minimum can move", (threshold) => {
    const local = {
      payout_threshold_cents: threshold,
      minimum_payout_threshold_cents: 1000,
      formatted_minimum_payout_threshold: "$10 (based on ₹1,000)",
      payout_frequency_daily_supported: true,
    };
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...local } });
    render(<PaymentsPage />);

    expect(screen.getAllByText(/\$10 \(based on ₹1,000\)/u)).toHaveLength(2);

    fireEvent.change(screen.getByLabelText("Schedule"), { target: { value: "daily" } });
    save();

    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payout_frequency: "daily" }),
    );
    expect(mocks.put.mock.calls[0]?.[1]).not.toHaveProperty("payout_threshold_cents");
  });

  it("still flags a value the seller types below the minimum and blocks saving", () => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...stale } });
    render(<PaymentsPage />);

    fireEvent.change(thresholdField(), { target: { value: "50" } });

    expect(thresholdField().getAttribute("aria-invalid")).toBe("true");
    expect(saveButton().hasAttribute("disabled")).toBe(true);
  });

  // These two paths call handleSave past the disabled button.
  it("refuses a value typed below the minimum when the mobile app saves", () => {
    vi.stubGlobal("ReactNativeWebView", { postMessage: vi.fn() });
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), ...stale, is_mobile_app_web_view: true } });
    render(<PaymentsPage />);

    fireEvent.change(thresholdField(), { target: { value: "50" } });
    fireEvent(window, new MessageEvent("message", { data: JSON.stringify({ type: "mobileAppSettingsSave" }) }));

    expect(mocks.put).not.toHaveBeenCalled();
    vi.unstubAllGlobals();
  });

  it("refuses a value typed below the minimum when the country change is confirmed", () => {
    mocks.usePage.mockReturnValue({
      props: { ...pageProps(), ...stale, countries: { US: "United States", CA: "Canada" } },
    });
    render(<PaymentsPage />);

    fireEvent.change(thresholdField(), { target: { value: "50" } });
    fireEvent.change(screen.getByLabelText("Country"), { target: { value: "CA" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirm" }));

    expect(mocks.put).not.toHaveBeenCalled();
  });
});

describe("state Stripe asks for outside the listed countries", () => {
  it("saves the state an Indonesian seller types", () => {
    renderPage(
      { country_code: "ID", payout_currency: "idr", has_outstanding_state_requirement: true },
      {
        country: "ID",
        state: null,
        street_address: "Jl. Asia Afrika No. 8",
        city: "Bandung",
        zip_code: "40111",
        phone: "+6281234567890",
      },
    );

    fireEvent.change(screen.getByLabelText("State / region"), { target: { value: "Jawa Barat" } });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put.mock.lastCall).toMatchObject([
      "/settings_payments",
      { user: { country: "ID", state: "Jawa Barat" } },
    ]);
  });

  it("saves a replacement typed after clearing a saved state", () => {
    renderPage(
      { country_code: "ID", payout_currency: "idr" },
      {
        country: "ID",
        state: "Jawa Barat",
        street_address: "Jl. Asia Afrika No. 8",
        city: "Bandung",
        zip_code: "40111",
        phone: "+6281234567890",
      },
    );

    fireEvent.change(screen.getByLabelText("State / region"), { target: { value: "" } });
    fireEvent.change(screen.getByLabelText("State / region"), { target: { value: "Jawa Timur" } });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put.mock.lastCall).toMatchObject([
      "/settings_payments",
      { user: { country: "ID", state: "Jawa Timur" } },
    ]);
  });
});

describe("full-SSN re-entry validation", () => {
  it("blocks saving when Stripe requires the full SSN and only last-4 is on file", () => {
    renderPage({
      need_full_ssn: true,
      has_outstanding_full_ssn_requirement: true,
      individual_tax_id_is_last_four: true,
    });

    save();

    expect(fullSsnError()).toBeTruthy();
    expect(mocks.put).not.toHaveBeenCalled();
  });

  it("blocks saving a fresh value with fewer than 9 digits into a full-SSN requirement", () => {
    renderPage({
      need_full_ssn: true,
      has_outstanding_full_ssn_requirement: true,
      individual_tax_id_is_last_four: true,
    });

    typeSsn("6789");
    save();

    expect(fullSsnError()).toBeTruthy();
    expect(mocks.put).not.toHaveBeenCalled();
  });

  it("saves when a full 9-digit SSN is re-entered", () => {
    renderPage({
      need_full_ssn: true,
      has_outstanding_full_ssn_requirement: true,
      individual_tax_id_is_last_four: true,
    });

    typeSsn("123-45-6789");
    save();

    expect(fullSsnError()).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
  });

  it("saves without re-entry when the full SSN is already on file", () => {
    renderPage({
      need_full_ssn: true,
      has_outstanding_full_ssn_requirement: true,
      individual_tax_id_is_last_four: false,
    });

    save();

    expect(fullSsnError()).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
  });

  it("saves without re-entry when only last-4 is on file but the full SSN is not required", () => {
    renderPage({
      need_full_ssn: false,
      has_outstanding_full_ssn_requirement: false,
      individual_tax_id_is_last_four: true,
    });

    save();

    expect(fullSsnError()).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
  });
  it("saves without re-entry when an old full-SSN request was satisfied another way (no outstanding requirement)", () => {
    renderPage({
      need_full_ssn: true,
      has_outstanding_full_ssn_requirement: false,
      individual_tax_id_is_last_four: true,
    });

    save();

    expect(fullSsnError()).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
  });
  it("saves for a US business's non-US representative, who has no number Stripe would accept", () => {
    renderPage(
      {
        need_full_ssn: true,
        has_outstanding_full_ssn_requirement: true,
        individual_tax_id_is_last_four: true,
        business_tax_id_entered: true,
      },
      {
        is_business: true,
        country: "CA",
        business_type: "single_member_llc",
        business_name: "Test LLC",
        business_street_address: "123 Main St",
        business_city: "San Francisco",
        business_state: "CA",
        business_country: "US",
        business_zip_code: "94103",
        business_phone: "+14155552671",
      },
    );

    save();

    expect(fullSsnError()).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
  });

  it("still blocks a US representative of that same US business", () => {
    renderPage(
      {
        need_full_ssn: true,
        has_outstanding_full_ssn_requirement: true,
        individual_tax_id_is_last_four: true,
        business_tax_id_entered: true,
      },
      {
        is_business: true,
        country: "US",
        business_type: "single_member_llc",
        business_name: "Test LLC",
        business_street_address: "123 Main St",
        business_city: "San Francisco",
        business_state: "CA",
        business_country: "US",
        business_zip_code: "94103",
        business_phone: "+14155552671",
      },
    );

    save();

    expect(fullSsnError()).toBeTruthy();
    expect(mocks.put).not.toHaveBeenCalled();
  });
});

describe("buyer local currency description", () => {
  const renderWithCurrencyProps = (overrides: Record<string, unknown>) => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), buyer_local_currency_enabled: true, ...overrides } });
    render(<PaymentsPage />);
  };

  it("describes the checkout currency choice only when buyer-currency charging is enabled", () => {
    renderWithCurrencyProps({ buyer_currency_charging_enabled: true });

    expect(
      screen.getByText(/When this is on, buyers can also choose the currency they pay in at checkout/u),
    ).toBeTruthy();
    expect(screen.queryByText(/Checkout still uses USD/u)).toBeNull();
  });

  it("keeps the USD checkout description while charging is not enabled for the seller", () => {
    renderWithCurrencyProps({ buyer_currency_charging_enabled: false });

    expect(screen.getByText(/Checkout still uses USD/u)).toBeTruthy();
    expect(screen.queryByText(/choose the currency they pay in/u)).toBeNull();
  });
});

describe("business type validation", () => {
  const business = {
    is_business: true,
    business_type: "llc",
    business_country: "US",
    business_name: "Example LLC",
    business_street_address: "123 Main St",
    business_city: "San Francisco",
    business_state: "CA",
    business_zip_code: "94103",
    business_phone: "+14155552671",
    job_title: "Owner",
  };

  it("blocks a legacy US LLC until the seller selects its member count", () => {
    renderPage({ business_tax_id_entered: true }, business);
    const select = screen.getByLabelText<HTMLSelectElement>("Type");
    expect(select.value).toBe("");
    save();
    expect(select.getAttribute("aria-invalid")).toBe("true");
    expect(screen.getByText("Please complete the required fields below: Type.")).toBeTruthy();
    expect(mocks.put).not.toHaveBeenCalled();

    fireEvent.change(select, { target: { value: "multi_member_llc" } });
    save();
    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put.mock.calls[0]?.[1]).toMatchObject({ user: { business_type: "multi_member_llc" } });
  });

  it("still accepts a generic LLC where the active country list offers it", () => {
    renderPage({ business_tax_id_entered: true }, { ...business, business_country: "GB" });
    save();
    expect(mocks.put).toHaveBeenCalledTimes(1);
  });
});

describe("server error naming a field", () => {
  const message =
    "Our payment partner couldn't find a bank for the bank code QNBAEGCX027. Use the 8-character SWIFT/BIC code instead: QNBAEGCX rather than QNBAEGCX027.";

  const renderWithServerError = (errors: Record<string, unknown>) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps({ country_code: "EG", country_supports_iban: true, payout_currency: "egp" }, { country: "EG" }),
        countries: { EG: "Egypt" },
        bank_account_details: {
          show_bank_account: true,
          show_paypal: false,
          is_a_card: false,
          routing_number: null,
          account_number_visual: null,
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
        errors,
      },
    });
    render(<PaymentsPage />);
  };

  it("shows the banner and flags the named bank-code input", () => {
    renderWithServerError({ base: [message], field: "bank_code" });

    expect(screen.getByText(message)).toBeTruthy();
    expect(screen.getByLabelText("SWIFT / BIC Code").getAttribute("aria-invalid")).toBe("true");
  });

  it("shows only the banner when the server names no field", () => {
    renderWithServerError({ base: [message] });

    expect(screen.getByText(message)).toBeTruthy();
    expect(screen.getByLabelText("SWIFT / BIC Code").getAttribute("aria-invalid")).toBe("false");
  });
});

describe("server banner status", () => {
  const underwayMessage =
    "We're already setting up payouts for your account. Refresh this page in a moment to see its status.";

  const renderBanner = (message: string, status?: string) => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), errors: { base: [message], status } } });
    render(<PaymentsPage />);
    const banner = screen.getByText(message).closest('[role="status"]');
    if (!banner) throw new Error("banner not rendered");
    return banner;
  };

  it("shows payout setup already underway as information above the payout schedule", () => {
    const banner = renderBanner(underwayMessage, "info");

    expect(banner.className).toContain("border-info");
    expect(banner.className).not.toContain("border-danger");
    expect(
      banner.compareDocumentPosition(screen.getByRole("heading", { name: "Payout schedule" })) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
  });

  it("keeps a server error without a status in the danger style", () => {
    const banner = renderBanner("Bank payouts are not supported in your country yet. Please use PayPal instead.");

    expect(banner.className).toContain("border-danger");
    expect(banner.className).not.toContain("border-info");
  });
});

describe("Bolivia bank validation", () => {
  it("flags the bank picker, not the branch code, when no bank is chosen", () => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps({ country_code: "BO", payout_currency: "bob" }, { country: "BO" }),
        countries: { BO: "Bolivia" },
        bank_account_details: {
          show_bank_account: true,
          show_paypal: false,
          is_a_card: false,
          routing_number: null,
          account_number_visual: null,
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
    render(<PaymentsPage />);
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getByLabelText("Bank").getAttribute("aria-invalid")).toBe("true");
  });
});

describe("Dominican Republic CIE", () => {
  const blankError = /Enter your Cédula de identidad y electoral/u;
  const formatError = /must be 13 characters including the dashes/u;
  const bankDetails = {
    show_bank_account: true,
    show_paypal: true,
    is_a_card: false,
    routing_number: null,
    account_number_visual: "******6789",
    card: null,
    card_data_handling_mode: null,
    bank_account: null,
  };

  const renderDominicanSeller = (
    userOverrides: Partial<User> = {},
    complianceOverrides: Partial<ComplianceInfo> = {},
    propOverrides: Record<string, unknown> = {},
  ) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps(
          { country_code: "DO", individual_tax_id_needed_countries: ["US", "DO"], ...userOverrides },
          { country: "DO", ...complianceOverrides },
        ),
        countries: { DO: "Dominican Republic", VN: "Vietnam" },
        bank_account_details: bankDetails,
        ...propOverrides,
      },
    });
    render(<PaymentsPage />);
  };

  const typeCie = (value: string, label = "Cédula de identidad y electoral (CIE)") =>
    fireEvent.change(screen.getByLabelText(label), { target: { value } });

  it("blocks a save with a blank CIE", () => {
    renderDominicanSeller({ individual_tax_id_entered: false });
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(blankError).length).toBeGreaterThan(0);
  });

  it("does not block when a CIE is already on file", () => {
    renderDominicanSeller({ individual_tax_id_entered: true });
    save();

    expect(screen.queryByText(blankError)).toBeNull();
    expect(mocks.put).toHaveBeenCalled();
  });

  it("does not block a PayPal payout that submits no CIE", () => {
    renderDominicanSeller(
      { individual_tax_id_entered: false },
      {},
      { bank_account_details: { ...bankDetails, show_bank_account: false, account_number_visual: null } },
    );
    save();

    expect(screen.queryByText(blankError)).toBeNull();
    expect(mocks.put).toHaveBeenCalled();
  });

  it.each([
    "00112345678",
    "001-12345678",
    "001-1234567-88",
    "P1234567",
    " 001-1234567-8",
    "001-1234567-8 ",
    "001 -1234567-8",
  ])("blocks the malformed CIE %j", (value) => {
    renderDominicanSeller({ individual_tax_id_entered: false });
    typeCie(value);
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(formatError).length).toBeGreaterThan(0);
  });

  it("blocks a malformed CIE when replacing one already on file", () => {
    renderDominicanSeller({ individual_tax_id_entered: true });
    fireEvent.click(screen.getByRole("button", { name: "Change" }));
    typeCie("00112345678");
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(formatError).length).toBeGreaterThan(0);
  });

  it("saves a dashed CIE", () => {
    renderDominicanSeller({ individual_tax_id_entered: false });
    typeCie("001-1234567-8");
    save();

    expect(screen.queryByText(blankError)).toBeNull();
    expect(screen.queryByText(formatError)).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put.mock.calls[0]?.[1]).toMatchObject({ user: { individual_tax_id: "001-1234567-8" } });
  });

  describe("for a Dominican business", () => {
    const business = {
      is_business: true,
      business_country: "DO",
      business_type: "corporation",
      business_name: "Example SRL",
      business_street_address: "Calle El Conde 1",
      business_city: "Santo Domingo",
      business_zip_code: "10101",
      business_phone: "+18095550100",
      job_title: "Director",
    };

    it("requires the CIE of a representative who lives in the Dominican Republic", () => {
      renderDominicanSeller({ individual_tax_id_entered: false, business_tax_id_entered: true }, business);
      save();

      expect(mocks.put).not.toHaveBeenCalled();
      expect(screen.getAllByText(blankError).length).toBeGreaterThan(0);
    });

    it("does not demand a CIE from a representative who lives elsewhere", () => {
      renderDominicanSeller(
        { individual_tax_id_entered: false, business_tax_id_entered: true },
        { ...business, country: "VN", phone: "+84912345678" },
      );
      typeCie("B1234567", "Personal tax ID");
      save();

      expect(screen.queryByText(formatError)).toBeNull();
      expect(mocks.put).toHaveBeenCalled();
    });
  });
});

describe("Bangladesh bank code validation", () => {
  const beftnError = "Enter your bank's 9-digit BEFTN routing number, digits only.";

  const renderBangladeshSeller = (bank_code: string, account_number: string) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps({ country_code: "BD", payout_currency: "bdt" }, { country: "BD" }),
        countries: { BD: "Bangladesh" },
        bank_account_details: {
          show_bank_account: true,
          show_paypal: false,
          is_a_card: false,
          routing_number: null,
          account_number_visual: null,
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
    render(<PaymentsPage />);
    fireEvent.change(screen.getByLabelText("Bank code"), { target: { value: bank_code } });
    fireEvent.change(screen.getByLabelText("Account #"), { target: { value: account_number } });
    save();
  };

  it("rejects a lettered bank code with the BEFTN message", () => {
    renderBangladeshSeller("SWIFTCODE1", "1234567890123");

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(beftnError).length).toBeGreaterThan(0);
  });

  // The account-number format check runs after the bank-code one, so it must not displace the
  // reason the banner and the scroll-to-first-invalid-field are pointing at.
  it("keeps the BEFTN message when the account number is also invalid", () => {
    renderBangladeshSeller("SWIFTCODE1", "123");

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(beftnError).length).toBeGreaterThan(0);
    expect(screen.queryByText("Enter your 13 to 17 character account number")).toBeNull();
  });
});

describe("copied example bank codes", () => {
  const renderSeller = (country: string, currency: string, fields: [string, string][], supportsIban = false) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps(
          { country_code: country, payout_currency: currency, country_supports_iban: supportsIban },
          { country },
        ),
        countries: { [country]: country },
        bank_account_details: {
          show_bank_account: true,
          show_paypal: false,
          is_a_card: false,
          routing_number: null,
          account_number_visual: null,
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
    render(<PaymentsPage />);
    for (const [label, value] of fields) fireEvent.change(screen.getByLabelText(label), { target: { value } });
    fireEvent.change(screen.getByLabelText("Pay to the order of"), { target: { value: "Test Seller" } });
    const accountNumber = supportsIban ? "AZ21NABZ00000000137010001944" : "0000123456789";
    fireEvent.change(screen.getByLabelText(supportsIban ? "IBAN" : "Account #"), { target: { value: accountNumber } });
    fireEvent.change(screen.getByLabelText(supportsIban ? "Confirm IBAN" : "Confirm account #"), {
      target: { value: accountNumber },
    });
    save();
  };

  it.each([
    ["BD", "bdt", [["Bank code", "123456789"]], "Enter your own bank's 9-digit BEFTN routing number."],
    ["VN", "vnd", [["Bank code", "12345678"]], "Enter the 8-digit code of your own bank."],
    [
      "JM",
      "jmd",
      [
        ["Bank code", "123"],
        ["Branch code", "00000"],
      ],
      "Enter the 3-digit code of your own bank.",
    ],
    [
      "JM",
      "jmd",
      [
        ["Bank code", "111"],
        ["Branch code", "12345"],
      ],
      "Enter the 5-digit branch code of your own bank branch.",
    ],
  ] as const)("%s refuses the old example before the request is sent", (country, currency, fields, message) => {
    renderSeller(
      country,
      currency,
      fields.map(([l, v]) => [l, v]),
    );

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(message).length).toBeGreaterThan(0);
  });

  it("JM names the bank code when both old examples are copied", () => {
    renderSeller("JM", "jmd", [
      ["Bank code", "123"],
      ["Branch code", "12345"],
    ]);

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText("Enter the 3-digit code of your own bank.").length).toBeGreaterThan(0);
    expect(screen.getByLabelText("Bank code").getAttribute("aria-invalid")).toBe("true");
    expect(screen.getByLabelText("Branch code").getAttribute("aria-invalid")).toBe("true");
  });

  it("AZ refuses the old branch example before the request is sent", () => {
    renderSeller(
      "AZ",
      "azn",
      [
        ["Bank code", "200004"],
        ["Branch code", "234567"],
      ],
      true,
    );

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText("Enter the 6-digit branch code of your own bank branch.").length).toBeGreaterThan(0);
  });

  it("AZ refuses the old bank example before the request is sent", () => {
    renderSeller(
      "AZ",
      "azn",
      [
        ["Bank code", "123456"],
        ["Branch code", "123456"],
      ],
      true,
    );

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText("Enter the 6-digit code of your own bank.").length).toBeGreaterThan(0);
    expect(screen.getByLabelText("Bank code").getAttribute("aria-invalid")).toBe("true");
  });

  it("saves an 8-digit Vietnam bank code", () => {
    renderSeller("VN", "vnd", [["Bank code", "01101100"]]);

    expect(mocks.put).toHaveBeenCalled();
  });
});

describe("Ghana bank code validation", () => {
  const sortCodeError = "Enter the 6-digit sort code of your own bank branch.";

  const renderGhanaSeller = (bank_code: string) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps({ country_code: "GH", payout_currency: "ghs" }, { country: "GH" }),
        countries: { GH: "Ghana" },
        bank_account_details: {
          show_bank_account: true,
          show_paypal: false,
          is_a_card: false,
          routing_number: null,
          account_number_visual: null,
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
    render(<PaymentsPage />);
    fireEvent.change(screen.getByLabelText("Bank code"), { target: { value: bank_code } });
    fireEvent.change(screen.getByLabelText("Pay to the order of"), { target: { value: "Test Seller" } });
    fireEvent.change(screen.getByLabelText("Account #"), { target: { value: "1234567890" } });
    fireEvent.change(screen.getByLabelText("Confirm account #"), { target: { value: "1234567890" } });
    save();
  };

  // The input's `pattern` is never enforced on save — the page validates and posts through Inertia
  // — so the refusal has to run here for the seller to see it before the request goes out.
  it("refuses the 123456 example before the request is sent", () => {
    renderGhanaSeller("123456");

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(sortCodeError).length).toBeGreaterThan(0);
  });

  it("saves a real 6-digit sort code", () => {
    renderGhanaSeller("040101");

    expect(mocks.put).toHaveBeenCalled();
    expect(screen.queryByText(sortCodeError)).toBeNull();
  });
});

describe("Algeria bank code example", () => {
  const exampleError = "That is the form's example, not a real code. Enter your own bank's SWIFT / BIC code.";

  const renderAlgeriaSeller = (bank_code: string) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps({ country_code: "DZ", payout_currency: "dzd" }, { country: "DZ" }),
        countries: { DZ: "Algeria" },
        bank_account_details: {
          show_bank_account: true,
          show_paypal: false,
          is_a_card: false,
          routing_number: null,
          account_number_visual: null,
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
    render(<PaymentsPage />);
    fireEvent.change(screen.getByLabelText("SWIFT / BIC Code"), { target: { value: bank_code } });
    fireEvent.change(screen.getByLabelText("Pay to the order of"), { target: { value: "Test Seller" } });
    fireEvent.change(screen.getByLabelText("Account #"), { target: { value: "12345678901234567890" } });
    fireEvent.change(screen.getByLabelText("Confirm account #"), { target: { value: "12345678901234567890" } });
    save();
  };

  it("refuses the old AAAADZDZXXX example before the request is sent", () => {
    renderAlgeriaSeller("AAAADZDZXXX");

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(exampleError).length).toBeGreaterThan(0);
  });

  it("refuses a lowercase example, which Stripe receives uppercased", () => {
    renderAlgeriaSeller("aaaadzdzxxx");

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(exampleError).length).toBeGreaterThan(0);
  });

  it("refuses an example padded with whitespace, which Stripe receives stripped", () => {
    renderAlgeriaSeller(" aaaadzdzxxx ");

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getAllByText(exampleError).length).toBeGreaterThan(0);
  });

  it("saves a real bank code", () => {
    renderAlgeriaSeller("EPALDZAL");

    expect(mocks.put).toHaveBeenCalled();
    expect(screen.queryByText(exampleError)).toBeNull();
  });
});

describe("switching to PayPal where the bank rail cannot be re-created", () => {
  // An India seller with a live bank account: the save deletes it and Stripe refuses a new IND
  // account, so the confirmation must fire even with nothing forfeitable.
  const renderIndiaSeller = (paypal_switch_loses_bank_rail: boolean, balance: string | null = null) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps({ country_code: "IN", payout_currency: "inr" }, { country: "IN" }),
        countries: { IN: "India" },
        paypal_switch_loses_bank_rail,
        formatted_balance_to_forfeit_on_payout_method_change: balance,
        paypal_address: null,
        bank_account_details: {
          show_bank_account: true,
          show_paypal: true,
          is_a_card: false,
          routing_number: "HDFC0004051",
          account_number_visual: "******6789",
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
    render(<PaymentsPage />);
    fireEvent.click(screen.getByRole("radio", { name: "PayPal" }));
    fireEvent.change(screen.getByLabelText("PayPal Email"), { target: { value: "paypal@example.com" } });
  };

  it("names the account being removed with the masked value the page already holds", () => {
    renderIndiaSeller(true);
    save();

    expect(screen.getByText(/will be removed from your payout settings/u)).toBeTruthy();
    expect(screen.getByText("******6789")).toBeTruthy();
  });

  it("opens the typed confirmation instead of saving, then saves with the confirmation flag", () => {
    renderIndiaSeller(true);
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getByText(/you will not be able to switch back/u)).toBeTruthy();
    const confirm = screen.getByRole("button", { name: "Confirm" });
    expect(confirm.hasAttribute("disabled")).toBe(true);

    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    expect(confirm.hasAttribute("disabled")).toBe(false);
    fireEvent.click(confirm);

    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payment_address: "paypal@example.com", confirm_bank_rail_loss: true }),
    );
  });

  it("shows both losses and requires typed confirmation when a balance is also forfeited", () => {
    renderIndiaSeller(true, "$123.45");
    save();

    expect(screen.getByText(/forfeit your existing balance of/u)).toBeTruthy();
    expect(screen.getByText("$123.45")).toBeTruthy();
    expect(screen.getByText(/you will not be able to switch back/u)).toBeTruthy();
    const confirm = screen.getByRole("button", { name: "Confirm" });
    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "understand" } });
    expect(confirm.hasAttribute("disabled")).toBe(true);
    expect(mocks.put).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    fireEvent.click(confirm);
    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payment_address: "paypal@example.com", confirm_bank_rail_loss: true }),
    );
  });

  it("names the account being removed when only a balance is forfeited and the rail can be re-created", () => {
    renderIndiaSeller(false, "$123.45");
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getByText(/forfeit your existing balance of/u)).toBeTruthy();
    expect(screen.getByText(/will also be removed from your payout settings/u)).toBeTruthy();
    expect(screen.getAllByText("******6789")).toHaveLength(1);
    expect(screen.queryByText(/you will not be able to switch back/u)).toBeNull();

    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirm" }));
    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payment_address: "paypal@example.com" }),
    );
    expect(JSON.stringify(mocks.put.mock.calls[0])).not.toContain("confirm_bank_rail_loss");
  });

  it("saves straight away where the rail can be re-created", () => {
    renderIndiaSeller(false);
    save();

    expect(screen.queryByText(/you will not be able to switch back/u)).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payment_address: "paypal@example.com" }),
    );
    expect(JSON.stringify(mocks.put.mock.calls[0])).not.toContain("confirm_bank_rail_loss");
  });
});

describe("switching from a saved debit card to PayPal", () => {
  // The saved payout method is a CardBankAccount: is_a_card true, account_number_visual nil.
  // Switching to PayPal forfeits an unpaid balance on the connected account, so the same typed
  // confirmation must fire as for a bank account (gumroad-private#6838).
  const mockCardSeller = (balance: string | null) =>
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps(),
        saved_card: null,
        paypal_address: null,
        formatted_balance_to_forfeit_on_payout_method_change: balance,
        paypal_switch_loses_bank_rail: false,
        bank_account_details: {
          show_bank_account: true,
          show_paypal: true,
          is_a_card: true,
          routing_number: null,
          account_number_visual: null,
          card: { type: "visa", number: "**** **** **** 4431", expiration_date: "11/26", requires_mandate: false },
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
  const renderCardSeller = (balance: string | null) => {
    mockCardSeller(balance);
    // The card tab renders CreditCardInput, which reads the design font from this context.
    render(
      <DesignContextProvider value={{ font: { name: "Mabry Pro", url: "" } }}>
        <PaymentsPage />
      </DesignContextProvider>,
    );
    fireEvent.click(screen.getByRole("radio", { name: "PayPal" }));
    fireEvent.change(screen.getByLabelText("PayPal Email"), { target: { value: "paypal@example.com" } });
  };

  it("names the card and the amount, waits for the typed confirmation, then sends the confirmed amount", () => {
    renderCardSeller("$331");
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    const dialog = screen.getByRole("dialog");
    expect(dialog.textContent).toContain("change your payout method from debit card to PayPal");
    expect(dialog.textContent).toContain("forfeit your existing balance of $331");
    // The card has no bank account to name, so the modal must not mention one.
    expect(dialog.textContent).not.toMatch(/bank account/iu);
    const confirm = screen.getByRole("button", { name: "Confirm" });
    expect(confirm.hasAttribute("disabled")).toBe(true);

    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    expect(confirm.hasAttribute("disabled")).toBe(false);
    fireEvent.click(confirm);

    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payment_address: "paypal@example.com", confirm_balance_forfeit: "$331" }),
    );
  });

  it("asks again with the new amount when the balance changed before the save", () => {
    renderCardSeller("$331");
    save();
    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    // The server refuses the old amount and the page gets the new one.
    mocks.put.mockImplementationOnce(() => {
      mockCardSeller("$531");
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirm" }));
    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole("dialog")).toBeNull();

    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(screen.getByRole("dialog").textContent).toContain("forfeit your existing balance of $531");
    expect(screen.getByRole("button", { name: "Confirm" }).hasAttribute("disabled")).toBe(true);
    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirm" }));

    expect(mocks.put).toHaveBeenCalledTimes(2);
    expect(mocks.put.mock.lastCall?.[1]).toMatchObject({ confirm_balance_forfeit: "$531" });
  });

  it("saves straight away without an amount when no balance would be forfeited", () => {
    renderCardSeller(null);
    save();

    expect(screen.queryByText("Confirm payout method change")).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payment_address: "paypal@example.com" }),
    );
    expect(JSON.stringify(mocks.put.mock.calls[0])).not.toContain("confirm_balance_forfeit");
  });
});

describe("saving PayPal with no payout method saved", () => {
  // The save forfeits the balance on the seller's own merchant account here too, so it needs the same
  // confirmation as a switch from a saved bank account or card.
  const renderSellerWithoutPayoutMethod = (balance: string | null, paypalConnectEmail: string | null = null) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps(),
        saved_card: null,
        paypal_address: null,
        paypal_connect_email: paypalConnectEmail,
        formatted_balance_to_forfeit_on_payout_method_change: balance,
        paypal_switch_loses_bank_rail: false,
        bank_account_details: {
          show_bank_account: true,
          show_paypal: true,
          is_a_card: false,
          routing_number: null,
          account_number_visual: null,
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
    render(<PaymentsPage />);
    fireEvent.click(screen.getByRole("radio", { name: "PayPal" }));
  };
  const enterPaypalEmail = () =>
    fireEvent.change(screen.getByLabelText("PayPal Email"), { target: { value: "paypal@example.com" } });

  it("shows the amount and waits for the typed confirmation, then sends the confirmed amount", () => {
    renderSellerWithoutPayoutMethod("$331");
    enterPaypalEmail();
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getByRole("dialog").textContent).toContain(
      "You will forfeit your existing balance of $331 if you save PayPal as your payout method.",
    );

    fireEvent.change(screen.getByLabelText('Type "I understand" to confirm'), { target: { value: "I understand" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirm" }));

    expect(mocks.put).toHaveBeenCalledWith(
      "/settings_payments",
      expect.objectContaining({ payment_address: "paypal@example.com", confirm_balance_forfeit: "$331" }),
    );
  });

  it("saves straight away when no balance would be forfeited", () => {
    renderSellerWithoutPayoutMethod(null);
    enterPaypalEmail();
    save();

    expect(screen.queryByText("Confirm payout method change")).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(JSON.stringify(mocks.put.mock.calls[0])).not.toContain("confirm_balance_forfeit");
  });

  it("saves straight away when the page sends no PayPal address, because nothing is forfeited then", () => {
    renderSellerWithoutPayoutMethod("$331", "connected@example.com");
    save();

    expect(screen.queryByText("Confirm payout method change")).toBeNull();
    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(JSON.stringify(mocks.put.mock.calls[0])).not.toContain("payment_address");
  });
});

describe("bank payout switch option on the payments page", () => {
  const renderSeller = (country_code: string, show_bank_account: boolean, is_form_disabled = false) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps({ country_code, payout_currency: "inr" }, { country: country_code }),
        countries: { [country_code]: country_code === "IN" ? "India" : "United States" },
        is_form_disabled,
        bank_account_details: {
          show_bank_account,
          show_paypal: true,
          is_a_card: false,
          routing_number: null,
          account_number_visual: null,
          card: null,
          card_data_handling_mode: null,
          bank_account: null,
        },
      },
    });
    render(<PaymentsPage />);
  };

  it("gives the unavailable India seller a plain restriction with no setup or help action", () => {
    renderSeller("IN", false);

    expect(screen.queryByRole("button", { name: /direct deposit/u })).toBeNull();
    const reason = screen.getByText(/new bank payout accounts cannot be set up in India/u);
    expect(reason.closest('[role="status"]')).toBeTruthy();
    expect(reason.closest('[role="status"]')?.querySelector("a, button")).toBeNull();
  });

  it.each(["US", "IN"])("opens the existing bank form in place for an eligible %s seller without saving", (country) => {
    renderSeller(country, true);
    fireEvent.click(screen.getByRole("radio", { name: "PayPal" }));
    fireEvent.change(screen.getByLabelText("PayPal Email"), { target: { value: "unsaved@example.com" } });

    const setup = screen.getByRole("button", { name: "Set up direct deposit" });
    expect(setup.closest('[role="status"]')).toBeTruthy();
    fireEvent.click(setup);

    expect(screen.getByRole("radio", { name: "Bank Account" }).getAttribute("aria-checked")).toBe("true");
    expect(screen.getByLabelText(country === "IN" ? "Account #" : "Account number")).toBeTruthy();
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(mocks.put).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("radio", { name: "PayPal" }));
    expect(screen.getByRole<HTMLInputElement>("textbox", { name: "PayPal Email" }).value).toBe("unsaved@example.com");
    expect(mocks.put).not.toHaveBeenCalled();
  });

  it("hides setup for an eligible seller without update permission", () => {
    renderSeller("IN", true, true);
    expect(screen.queryByRole("button", { name: /direct deposit/u })).toBeNull();
    expect(screen.queryByText(/cannot be set up in India/u)).toBeNull();
    expect(mocks.put).not.toHaveBeenCalled();
  });
});

// Stripe refuses an account whose ("Kanji") variation holds no Japanese characters, so the page
// must refuse it before saving.
describe("Japanese (Kanji) variation fields", () => {
  const jpCompliance = (overrides: Partial<ComplianceInfo> = {}) =>
    complianceInfo({
      country: "JP",
      street_address: null,
      building_number: "1-1",
      building_number_kana: "1-1",
      street_address_kanji: "千代田",
      street_address_kana: "チヨダ",
      city: "千代田区",
      city_kana: "チヨダク",
      state: "東京都",
      zip_code: "100-0001",
      first_name_kanji: "太郎",
      last_name_kanji: "山田",
      first_name_kana: "タロウ",
      last_name_kana: "ヤマダ",
      phone: "+819012345678",
      ...overrides,
    });

  const renderJpSeller = (complianceOverrides: Partial<ComplianceInfo> = {}, userOverrides: Partial<User> = {}) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps(
          { country_code: "JP", payout_currency: "jpy", ...userOverrides },
          jpCompliance(complianceOverrides),
        ),
        countries: { JP: "Japan" },
      },
    });
    render(<PaymentsPage />);
  };

  const jpBusiness = {
    is_business: true,
    business_country: "JP",
    business_type: "corporation",
    business_name: "Yamada KK",
    business_name_kanji: "山田株式会社",
    business_name_kana: "ヤマダカブシキガイシャ",
    business_building_number: "1-1",
    business_building_number_kana: "1-1",
    business_street_address_kanji: "千代田",
    business_street_address_kana: "チヨダ",
    business_city: "千代田区",
    business_city_kana: "チヨダク",
    business_state: "東京都",
    business_zip_code: "100-0001",
    business_phone: "+819012345678",
    job_title: "Owner",
  };

  const renderJpBusiness = (complianceOverrides: Partial<ComplianceInfo> = {}) =>
    renderJpSeller({ ...jpBusiness, ...complianceOverrides }, { business_tax_id_entered: true });

  // [field, name used in the banner, label rendered next to the input, business branch]
  const kanjiFields = [
    ["first_name_kanji", "First name (Kanji)", "First name / 名 (Kanji)", false],
    ["last_name_kanji", "Last name (Kanji)", "Last name / 姓 (Kanji)", false],
    ["street_address_kanji", "Town/Cho-me (Kanji)", "Town/Cho-me (Kanji)", false],
    ["city", "City/Ward (Kanji)", "City/Ward (Kanji)", false],
    ["business_name_kanji", "Business Name (Kanji)", "Business Name (Kanji)", true],
    ["business_street_address_kanji", "Business town/Cho-me (Kanji)", "Business town/Cho-me (Kanji)", true],
    ["business_city", "Business city/Ward (Kanji)", "Business city/Ward (Kanji)", true],
  ] as const;

  const noJapaneseLetters = [
    ["romaji", "Chiyoda"],
    ["only an ideographic space", "\u3000"],
    ["only fullwidth punctuation and marks", "「ー・」"],
    ["only halfwidth katakana marks", "ｰ･ﾞ"],
    ["only kanji iteration marks", "々〻"],
    ["only kana iteration marks", "ゝゞヽヾ"],
    ["only Kangxi and CJK radicals", "⼭⺅"],
    ["only enclosed and squared katakana", "㋐㌀"],
  ] as const;

  describe.each(kanjiFields)("%s", (field, bannerName, inputLabel, business) => {
    it.each(noJapaneseLetters)("blocks a value with %s", (_, value) => {
      if (business) renderJpBusiness({ [field]: value });
      else renderJpSeller({ [field]: value });
      save();

      expect(mocks.put).not.toHaveBeenCalled();
      expect(screen.getByText(`${bannerName} must include Japanese characters.`)).toBeTruthy();
      expect(screen.getByLabelText(inputLabel).getAttribute("aria-invalid")).toBe("true");
    });
  });

  it.each([
    ["first_name_kanji", "First name / 名 (Kanji)"],
    ["last_name_kanji", "Last name / 姓 (Kanji)"],
  ] as const)("requires %s for an individual", (field, inputLabel) => {
    renderJpSeller({ [field]: "" });
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getByText(`Please complete the required fields below: ${inputLabel}.`)).toBeTruthy();
    expect(screen.getByLabelText(inputLabel).getAttribute("aria-invalid")).toBe("true");
  });

  it.each([
    ["blank", ""],
    ["only spaces", "   "],
    ["missing", null],
  ] as const)("blocks an individual save when the kana block number is %s", (_, value) => {
    renderJpSeller({ building_number_kana: value });
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getByText("Please complete the required fields below: Block / Building number (Kana).")).toBeTruthy();
    expect(screen.getByLabelText("Block / Building number (Kana)").getAttribute("aria-invalid")).toBe("true");
  });

  it.each([
    ["blank", ""],
    ["only spaces", "   "],
  ] as const)("blocks a business save when the kana business block number is %s", (_, value) => {
    renderJpBusiness({ business_building_number_kana: value });
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getByText("Please complete the required fields below: Block / Building number (Kana).")).toBeTruthy();
    const [businessInput, individualInput] = screen.getAllByLabelText("Block / Building number (Kana)");
    expect(businessInput?.id).toContain("business-building-number-kana");
    expect(businessInput?.getAttribute("aria-invalid")).toBe("true");
    expect(individualInput?.getAttribute("aria-invalid")).toBe("false");
  });

  it("saves a Japanese seller whose variations hold Japanese characters", () => {
    renderJpSeller();
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
  });

  it("saves a Japanese business whose variations hold Japanese characters", () => {
    renderJpBusiness();
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
  });

  it.each([
    ["kanji with the 々 iteration mark", "佐々木"],
    ["hiragana with the ゞ iteration mark", "いすゞ"],
    ["katakana with the ヽ iteration mark", "ノスヽメ"],
    ["a CJK compatibility ideograph", "山﨑"],
    ["hiragana", "さくら"],
    ["katakana with the ー length mark", "ローラ"],
    ["halfwidth katakana", "ﾛｰﾗ"],
    ["an ideograph outside the BMP", "𠮷田"],
    ["kanji mixed with block numbers", "丸の内1丁目2-3"],
    ["kanji around an ideographic space", "山田\u3000太郎"],
  ])("saves when every (Kanji) field holds %s", (_, value) => {
    renderJpBusiness(Object.fromEntries(kanjiFields.map(([field]) => [field, value])));
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
  });

  it.each([
    ["between romaji words", "Yamada\u3000KK"],
    ["on its own", "\u3000"],
  ])("blocks a legal business name with an ideographic space %s", (_, value) => {
    renderJpBusiness({ business_name: value });
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(
      screen.getByText("Legal business name must be in romaji (latin characters) for Japanese accounts."),
    ).toBeTruthy();
    expect(screen.getByLabelText("Legal business name (Romaji)").getAttribute("aria-invalid")).toBe("true");
  });

  // A failed save focuses the first invalid field, scrolling the banner away, so the reason has to
  // sit in the input's own fieldset and be what the input is described by.
  const inlineMessage = (inputLabel: string) => {
    const input = screen.getByLabelText(inputLabel);
    const id = input.getAttribute("aria-describedby");
    if (!id) return null;
    const message = document.getElementById(id);
    expect(message).not.toBeNull();
    expect(input.closest("fieldset")?.contains(message)).toBe(true);
    return message?.textContent ?? null;
  };

  const renderJpSellerWith = (props: Record<string, unknown>, complianceOverrides: Partial<ComplianceInfo>) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps({ country_code: "JP", payout_currency: "jpy" }, jpCompliance(complianceOverrides)),
        countries: { JP: "Japan" },
        ...props,
      },
    });
    render(<PaymentsPage />);
  };

  describe.each(kanjiFields)("%s", (field, bannerName, inputLabel, business) => {
    it("explains the rejection beside the input as well as in the banner", () => {
      if (business) renderJpBusiness({ [field]: "Chiyoda" });
      else renderJpSeller({ [field]: "Chiyoda" });

      expect(inlineMessage(inputLabel)).toBeNull();
      save();

      expect(mocks.put).not.toHaveBeenCalled();
      expect(inlineMessage(inputLabel)).toBe("Must include Japanese characters.");
      expect(screen.getByText(`${bannerName} must include Japanese characters.`)).toBeTruthy();
    });
  });

  it.each([
    ["first_name_kanji", "First name / 名 (Kanji)"],
    ["last_name_kanji", "Last name / 姓 (Kanji)"],
  ] as const)("explains beside the input that a blank %s is required", (field, inputLabel) => {
    renderJpSeller({ [field]: "" });
    save();

    expect(inlineMessage(inputLabel)).toBe("Required.");
    expect(screen.getByText(`Please complete the required fields below: ${inputLabel}.`)).toBeTruthy();
  });

  it("tells a blank name apart from one without Japanese characters", () => {
    renderJpSeller({ first_name_kanji: "", last_name_kanji: "Yamada" });
    save();

    expect(inlineMessage("First name / 名 (Kanji)")).toBe("Required.");
    expect(inlineMessage("Last name / 姓 (Kanji)")).toBe("Must include Japanese characters.");
    expect(inlineMessage("City/Ward (Kanji)")).toBeNull();
  });

  it.each([
    ["street_address_kanji", "Town/Cho-me (Kanji)", false],
    ["city", "City/Ward (Kanji)", false],
    ["business_name_kanji", "Business Name (Kanji)", true],
    ["business_street_address_kanji", "Business town/Cho-me (Kanji)", true],
    ["business_city", "Business city/Ward (Kanji)", true],
  ] as const)("explains beside the input that a blank %s is required", (field, inputLabel, business) => {
    if (business) renderJpBusiness({ [field]: "" });
    else renderJpSeller({ [field]: "" });
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(inlineMessage(inputLabel)).toBe("Required.");
    expect(screen.getByLabelText(inputLabel).getAttribute("aria-invalid")).toBe("true");
    expect(screen.getByText(/^Please complete the required fields below:/u).textContent).toContain(inputLabel);
  });

  it("clears the reasons with the highlights on the next edit and keeps the banner", () => {
    renderJpSeller({ first_name_kanji: "Taro", last_name_kanji: "Yamada" });
    save();
    expect(inlineMessage("First name / 名 (Kanji)")).toBe("Must include Japanese characters.");
    expect(inlineMessage("Last name / 姓 (Kanji)")).toBe("Must include Japanese characters.");

    fireEvent.change(screen.getByLabelText("First name"), { target: { value: "Taro" } });

    for (const inputLabel of ["First name / 名 (Kanji)", "Last name / 姓 (Kanji)"]) {
      expect(inlineMessage(inputLabel)).toBeNull();
      expect(screen.getByLabelText(inputLabel).getAttribute("aria-invalid")).toBe("false");
    }
    expect(screen.getByText("Last name (Kanji) must include Japanese characters.")).toBeTruthy();
  });

  it("clears every reason when the account type changes", () => {
    renderJpSeller({ first_name_kanji: "Taro", last_name_kanji: "Yamada" });
    save();
    expect(inlineMessage("Last name / 姓 (Kanji)")).toBe("Must include Japanese characters.");

    fireEvent.click(screen.getByRole("radio", { name: /Business/u }));

    expect(inlineMessage("First name / 名 (Kanji)")).toBeNull();
    expect(inlineMessage("Last name / 姓 (Kanji)")).toBeNull();
  });

  it("clears every reason when the country changes", () => {
    renderJpSellerWith(
      { countries: { JP: "Japan", US: "United States" } },
      { first_name_kanji: "Taro", city: "Chiyoda" },
    );
    save();
    expect(inlineMessage("City/Ward (Kanji)")).toBe("Must include Japanese characters.");

    fireEvent.change(screen.getByLabelText("Country"), { target: { value: "US" } });

    expect(inlineMessage("First name / 名 (Kanji)")).toBeNull();
    expect(inlineMessage("City/Ward (Kanji)")).toBeNull();
  });

  it("clears every reason when the payout method changes", () => {
    renderJpSellerWith(
      { bank_account_details: { ...pageProps().bank_account_details, show_bank_account: true } },
      { first_name_kanji: "Taro" },
    );
    save();
    expect(inlineMessage("First name / 名 (Kanji)")).toBe("Must include Japanese characters.");

    fireEvent.click(screen.getByRole("radio", { name: /Bank Account/u }));

    expect(inlineMessage("First name / 名 (Kanji)")).toBeNull();
  });

  it("keeps a server error in the banner while the inline reason clears", () => {
    const serverMessage = "Stripe could not verify the account.";
    renderJpSellerWith({ errors: { base: [serverMessage] } }, { first_name_kanji: "Taro" });
    save();

    expect(inlineMessage("First name / 名 (Kanji)")).toBe("Must include Japanese characters.");
    expect(screen.getByText(serverMessage)).toBeTruthy();

    fireEvent.change(screen.getByLabelText("First name / 名 (Kanji)"), { target: { value: "太郎" } });

    expect(inlineMessage("First name / 名 (Kanji)")).toBeNull();
    expect(screen.getByText(serverMessage)).toBeTruthy();
  });

  it("leaves non-Japanese sellers' leftover (Kanji) values alone", () => {
    renderPage({}, { first_name_kanji: "\u3000", last_name_kanji: "", street_address_kanji: "ー" });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
  });
});

describe("Pause payouts switch under an internal hold", () => {
  const pauseSwitch = () => screen.getByRole<HTMLInputElement>("switch", { name: "Pause payouts" });
  const renderHeld = (overrides: Record<string, unknown>) => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps(),
        payouts_paused_internally: true,
        payouts_paused_by: "system",
        account_status: { ...pageProps().account_status, show_section: true },
        ...overrides,
      },
    });
    render(<PaymentsPage />);
  };

  it("lets a creator turn off their own pause when only the chargeback-rate hold applies", () => {
    renderHeld({
      automatic_payout_hold: { reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: 25 },
      payouts_paused_by_user: true,
    });

    expect(pauseSwitch().disabled).toBe(false);
    expect(pauseSwitch().checked).toBe(true);

    fireEvent.click(pauseSwitch());

    expect(pauseSwitch().disabled).toBe(false);
    expect(pauseSwitch().checked).toBe(false);
    expect(screen.getByText("Update settings", { selector: "b" })).toBeTruthy();
  });

  it("submits payouts_paused_by_user false when the creator turns the pause off", () => {
    renderHeld({
      automatic_payout_hold: { reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: 25 },
      payouts_paused_by_user: true,
    });

    fireEvent.click(pauseSwitch());
    save();

    expect(mocks.put).toHaveBeenCalledWith(
      expect.any(String),
      expect.objectContaining({ payouts_paused_by_user: false }),
    );
  });

  it("lets the creator set their own pause over a chargeback-rate hold they have not paused for", () => {
    renderHeld({
      automatic_payout_hold: { reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: 25 },
      payouts_paused_by_user: false,
    });

    // The reserve hold pays out once their own pause is off, so it is theirs to set and clear.
    expect(pauseSwitch().disabled).toBe(false);
    expect(pauseSwitch().checked).toBe(false);

    fireEvent.click(pauseSwitch());
    save();

    expect(pauseSwitch().checked).toBe(true);
    expect(mocks.put).toHaveBeenCalledWith(
      expect.any(String),
      expect.objectContaining({ payouts_paused_by_user: true }),
    );
  });

  it("keeps the switch locked and names the chargeback hold when the reserve is unavailable", () => {
    renderHeld({
      automatic_payout_hold: { reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: null },
      payouts_paused_by_user: true,
    });
    expect(pauseSwitch().disabled).toBe(true);
    expect(pauseSwitch().checked).toBe(true);
    expect(screen.getByText(/We paused all payouts because your chargeback rate exceeded/u)).toBeTruthy();
    expect(screen.queryByText(/security review/u)).toBeNull();
  });

  it("does not render a locked switch as on when the creator has not paused payouts", () => {
    renderHeld({ automatic_payout_hold: null, payouts_paused_by_user: false });

    expect(pauseSwitch().disabled).toBe(true);
    expect(pauseSwitch().checked).toBe(false);
  });

  it("keeps the switch locked for a security hold even when the creator also paused", () => {
    renderHeld({ automatic_payout_hold: null, payouts_paused_by_user: true });

    expect(pauseSwitch().disabled).toBe(true);
    expect(pauseSwitch().checked).toBe(true);
    expect(screen.queryByText("Update settings", { selector: "b" })).toBeNull();
  });

  it("keeps the switch locked for an admin hold", () => {
    renderHeld({ payouts_paused_by: "admin", automatic_payout_hold: null, payouts_paused_by_user: true });

    expect(pauseSwitch().disabled).toBe(true);
  });
});

// gumroad-private#6228: a bank save reached the server with no account number and was answered
// "Thanks! You're all set." with nothing stored.
describe("chargeback rate warning", () => {
  it("shows the warning above the payout settings", () => {
    mocks.usePage.mockReturnValue({
      props: {
        ...pageProps(),
        chargeback_rate_warning: { volume: "1.3%", window_days: 365, limit_percent: 1.5, reserve_percent: 25 },
      },
    });
    render(<PaymentsPage />);

    expect(screen.getByText("1.3%").closest("[role=status]")?.textContent).toContain(
      "If it is above 1.5% when a buyer opens a new dispute, we will hold 25% of your balance in reserve.",
    );
  });
});

describe("bank save without an account number", () => {
  const bankProps = (country: string, currency: string, countries: Record<string, string>) => ({
    ...pageProps({ country_code: country, payout_currency: currency }, { country }),
    countries,
    bank_account_details: {
      show_bank_account: true,
      show_paypal: false,
      is_a_card: false,
      routing_number: null,
      account_number_visual: null,
      card: null,
      card_data_handling_mode: null,
      bank_account: null,
    },
  });

  it("checks and resets the bank fields after a confirmed country change", () => {
    mocks.usePage.mockReturnValue({ props: bankProps("TH", "thb", { TH: "Thailand", VN: "Vietnam" }) });
    const { rerender } = render(<PaymentsPage />);

    fireEvent.change(screen.getByLabelText("Account #"), { target: { value: "1234567890" } });
    fireEvent.change(screen.getByLabelText("Country"), { target: { value: "VN" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirm" }));
    expect(mocks.put).toHaveBeenCalledTimes(1);

    // The server saved the country and sent the page back with it.
    mocks.usePage.mockReturnValue({ props: bankProps("VN", "vnd", { TH: "Thailand", VN: "Vietnam" }) });
    rerender(<PaymentsPage />);

    // The form no longer holds the old digits, so the input must not show them.
    expect(screen.getByLabelText<HTMLInputElement>("Account #").value).toBe("");

    fireEvent.change(screen.getByLabelText("Bank code"), { target: { value: "01203001" } });
    fireEvent.change(screen.getByLabelText("Pay to the order of"), { target: { value: "Test Seller" } });
    fireEvent.change(screen.getByLabelText("Confirm account #"), { target: { value: "0000123456789" } });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(screen.getByLabelText("Account #").getAttribute("aria-invalid")).toBe("true");

    fireEvent.change(screen.getByLabelText("Account #"), { target: { value: "0000123456789" } });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(2);
    expect(mocks.put).toHaveBeenLastCalledWith(
      expect.anything(),
      expect.objectContaining({
        bank_account: expect.objectContaining({ type: "VietnamBankAccount", account_number: "0000123456789" }),
      }),
    );
  });

  it("keeps the country warning through a failed retry and clears it on a successful save", () => {
    const props = bankProps("VN", "vnd", { VN: "Vietnam" });
    props.fee_info.merchant_account_fee_info.summary = "Your fees";
    const warning = "Your country is now Vietnam. We didn’t save your other changes.";
    mocks.usePage.mockReturnValue({ props: { ...props, country_change_warning: warning } });
    const { rerender } = render(<PaymentsPage />);

    const banner = screen.getByText(warning).closest('[role="alert"]');
    if (!banner) throw new Error("Missing country change warning");
    expect(banner.className).toContain("border-warning");
    expect(
      screen.getByText("Your fees").compareDocumentPosition(banner) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      banner.compareDocumentPosition(screen.getByLabelText("Pay to the order of")) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(banner.textContent).toContain("Enter your payout and personal details again. Then select Update settings.");

    mocks.usePage.mockReturnValue({ props: { ...props, errors: { base: ["Check your bank code."] } } });
    rerender(<PaymentsPage />);
    expect(screen.getByText(warning)).toBeTruthy();

    fireEvent.change(screen.getByLabelText("Bank code"), { target: { value: "01203001" } });
    fireEvent.change(screen.getByLabelText("Pay to the order of"), { target: { value: "Test Seller" } });
    fireEvent.change(screen.getByLabelText("Account #"), { target: { value: "0000123456789" } });
    fireEvent.change(screen.getByLabelText("Confirm account #"), { target: { value: "0000123456789" } });
    mocks.put.mockReturnValueOnce({ props: { ...props, country_change_warning: null } });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(screen.queryByText(warning)).toBeNull();
  });

  it("sends every bank field filled in one go", () => {
    mocks.usePage.mockReturnValue({ props: bankProps("VN", "vnd", { VN: "Vietnam" }) });
    render(<PaymentsPage />);

    act(() => {
      fireEvent.change(screen.getByLabelText("Bank code"), { target: { value: "01203001" } });
      fireEvent.change(screen.getByLabelText("Pay to the order of"), { target: { value: "Test Seller" } });
      fireEvent.change(screen.getByLabelText("Account #"), { target: { value: "0000123456789" } });
      fireEvent.change(screen.getByLabelText("Confirm account #"), { target: { value: "0000123456789" } });
    });
    save();

    expect(mocks.put).toHaveBeenCalledWith(
      expect.anything(),
      expect.objectContaining({
        bank_account: expect.objectContaining({
          bank_code: "01203001",
          account_holder_full_name: "Test Seller",
          account_number: "0000123456789",
          account_number_confirmation: "0000123456789",
        }),
      }),
    );
  });
});

describe("account details on the Stripe tab", () => {
  const incomplete = { first_name: "", street_address: "", phone: "", dob_day: 0, dob_month: 0, dob_year: 0 };
  const renderConnected = (showAccountDetails: boolean, complianceOverrides: Partial<ComplianceInfo> = {}) => {
    const props = pageProps(
      { country_code: "AU", payout_currency: "aud" },
      { country: "AU", state: "NSW", city: "Sydney", zip_code: "2000", phone: "+61412345678", ...complianceOverrides },
    );
    mocks.usePage.mockReturnValue({
      props: {
        ...props,
        countries: { AU: "Australia" },
        states: { ...props.states, au: [{ code: "NSW", name: "New South Wales" }] },
        stripe_connect: {
          ...props.stripe_connect,
          has_connected_stripe: true,
          show_account_details: showAccountDetails,
        },
      },
    });
    render(<PaymentsPage />);
  };
  const pickMonthlySchedule = () =>
    fireEvent.change(screen.getByLabelText("Schedule"), { target: { value: "monthly" } });

  it("saves the details a connected seller is asked for, without a payout method", () => {
    renderConnected(true, { first_name: "" });

    fireEvent.change(screen.getByLabelText("First name"), { target: { value: "Example" } });
    save();

    expect(mocks.put).toHaveBeenCalledTimes(1);
    expect(mocks.put).toHaveBeenCalledWith(
      expect.anything(),
      expect.objectContaining({ user: expect.objectContaining({ first_name: "Example" }) }),
    );
    const payload: unknown = mocks.put.mock.calls[0]?.[1];
    for (const key of ["bank_account", "card", "payment_address"]) expect(payload).not.toHaveProperty(key);
  });

  it("refuses edited details that are still incomplete", () => {
    renderConnected(true, incomplete);

    fireEvent.change(screen.getByLabelText("First name"), { target: { value: "Example" } });
    save();

    expect(mocks.put).not.toHaveBeenCalled();
    expect(screen.getByLabelText("Address").getAttribute("aria-invalid")).toBe("true");
  });

  it("saves the payout schedule while the untouched details are incomplete", () => {
    renderConnected(true, incomplete);

    pickMonthlySchedule();
    save();

    expect(mocks.put).toHaveBeenCalledWith(expect.anything(), expect.objectContaining({ payout_frequency: "monthly" }));
  });

  it("stays hidden for connected sellers Gumroad does not need the details from", () => {
    renderConnected(false, incomplete);

    expect(screen.queryByLabelText("First name")).toBeNull();
    pickMonthlySchedule();
    save();
    expect(mocks.put).toHaveBeenCalledTimes(1);
  });
});
