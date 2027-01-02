import { Bank, CreditCard, Paypal, Stripe } from "@boxicons/react";
import { router, useForm, usePage } from "@inertiajs/react";
import parsePhoneNumberFromString, { CountryCode } from "libphonenumber-js";
import * as React from "react";

import { CardPayoutError, prepareCardTokenForPayouts, type CardPayoutToken } from "$app/data/card_payout_data";
import { SavedCreditCard } from "$app/parsers/card";
import { SettingPage } from "$app/parsers/settings";
import type { ComplianceInfo, PayoutMethod, FormFieldName, User, PayoutDebitCardData } from "$app/types/payments";
import { cast } from "$app/utils/cast";
import { COLOMBIA_ID_NUMBER_ERROR_MESSAGE, isValidColombiaIdNumber } from "$app/utils/colombiaIdNumbers";
import { formatPriceCentsWithCurrencySymbol, formatPriceCentsWithoutCurrencySymbol } from "$app/utils/currency";
import {
  DOMINICAN_REPUBLIC_CIE_BLANK_ERROR_MESSAGE,
  DOMINICAN_REPUBLIC_CIE_ERROR_MESSAGE,
  isValidDominicanRepublicCie,
} from "$app/utils/dominicanRepublicCie";
import { GUATEMALA_NIT_ERROR_MESSAGE, isValidGuatemalaNit } from "$app/utils/guatemalaNit";
import { accountNumberFormatError } from "$app/utils/payoutAccountNumbers";
import {
  normalizeUsTaxId,
  personalTaxIdError,
  usesHongKongPassport,
  usesUsTaxId,
  usEntityWithForeignRepresentative,
} from "$app/utils/personalTaxId";
import { countryRequiresPostalCode } from "$app/utils/postalCodes";
import { asyncVoid } from "$app/utils/promise";

import { Button } from "$app/components/Button";
import { ConfirmBalanceForfeitOnPayoutMethodChangeModal } from "$app/components/ConfirmBalanceForfeitOnPayoutMethodChangeModal";
import { CountrySelectionModal } from "$app/components/CountrySelectionModal";
import { FeeInfoDetails, type FeeInfo } from "$app/components/FeeInfo";
import type { AutomaticPayoutHold, ChargebackRateWarning } from "$app/components/Payouts";
import { PriceInput } from "$app/components/PriceInput";
import { CreditCardForm } from "$app/components/Settings/AdvancedPage/CreditCardForm";
import { Layout } from "$app/components/Settings/Layout";
import AccountDetailsSection, { getBusinessTypes } from "$app/components/Settings/PaymentsPage/AccountDetailsSection";
import AccountStatusSection, { type AccountStatus } from "$app/components/Settings/PaymentsPage/AccountStatusSection";
import AusBackTaxesSection, { type AusBacktaxDetails } from "$app/components/Settings/PaymentsPage/AusBackTaxesSection";
import BankAccountSection, {
  BankAccountDetails,
  type BankAccount,
} from "$app/components/Settings/PaymentsPage/BankAccountSection";
import BeneficialOwnersSection from "$app/components/Settings/PaymentsPage/BeneficialOwnersSection";
import DebitCardSection from "$app/components/Settings/PaymentsPage/DebitCardSection";
import LegalGuardianSection, {
  type LegalGuardianProps,
} from "$app/components/Settings/PaymentsPage/LegalGuardianSection";
import PayPalEmailSection from "$app/components/Settings/PaymentsPage/PayPalEmailSection";
import StripeConnectSection, { StripeConnect } from "$app/components/Settings/PaymentsPage/StripeConnectSection";
import { TypeSafeOptionSelect } from "$app/components/TypeSafeOptionSelect";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetDescription } from "$app/components/ui/Fieldset";
import { FormSection } from "$app/components/ui/FormSection";
import { Label } from "$app/components/ui/Label";
import { Switch } from "$app/components/ui/Switch";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { UpdateCountryConfirmationModal } from "$app/components/UpdateCountryConfirmationModal";
import { WithTooltip } from "$app/components/WithTooltip";

const KANA_NAME_REGEX = /^[\u30A0-\u30FF\u31F0-\u31FF\uFF65-\uFF9F\s\-.]*$/u;
const KANA_ADDRESS_REGEX = /^[\u30A0-\u30FF\u31F0-\u31FF\uFF65-\uFF9F\p{Script=Latin}\d\s\-.]*$/u;

// GambiaBankAccount's bank code is a SWIFT/BIC of 8 to 11 letters or digits
// (/^[0-9A-Za-z]{8,11}$/), e.g. AGIXGMGM. The input carries a matching `pattern`, but the Save
// button runs this page's own validation and posts through Inertia rather than submitting the form
// element, so the browser never enforces that pattern. Re-check the shape here so a malformed code
// is caught before the request goes out instead of coming back as a generic "The bank code is
// invalid." from the server.
const GAMBIA_SWIFT_BIC_REGEX = /^[0-9A-Za-z]{8,11}$/u;

// Same reason as Gambia above: the input's `pattern` is never enforced, and `maxLength` cannot see
// the difference between `014` and `BCA`. Stripe resolves the ID bank from its 3-digit Sandi Bank
// directory, so a letter code saves here and then fails bank-sync with routing_number_invalid.
const INDONESIA_BANK_CODE_REGEX = /^[0-9]{3}$/u;
const BANGLADESH_BANK_CODE_REGEX = /^[0-9]{9}$/u;

const BIC_EXAMPLE_MESSAGE = "That is the form's example, not a real code. Enter your own bank's SWIFT / BIC code.";

// Example codes these fields have shown as placeholders. None is a real bank, so a copied one saves a payout
// row that can never link. Keep the BIC entries in sync with BankAccount::EXAMPLE_BANK_CODES.
const COPIED_EXAMPLE_ERRORS: Partial<
  Record<BankAccount["type"], { field: "bank_code" | "branch_code"; example: string; message: string }[]>
> = {
  TaiwanBankAccount: [{ field: "bank_code", example: "AAAATWTXXXX", message: BIC_EXAMPLE_MESSAGE }],
  MoroccoBankAccount: [{ field: "bank_code", example: "AAAAMAMAXXX", message: BIC_EXAMPLE_MESSAGE }],
  AntiguaAndBarbudaBankAccount: [{ field: "bank_code", example: "AAAAAGAGXYZ", message: BIC_EXAMPLE_MESSAGE }],
  SaintLuciaBankAccount: [{ field: "bank_code", example: "AAAALCLCXYZ", message: BIC_EXAMPLE_MESSAGE }],
  TanzaniaBankAccount: [{ field: "bank_code", example: "AAAATZTXXXX", message: BIC_EXAMPLE_MESSAGE }],
  NamibiaBankAccount: [{ field: "bank_code", example: "AAAANANXXYZ", message: BIC_EXAMPLE_MESSAGE }],
  RwandaBankAccount: [{ field: "bank_code", example: "AAAARWRWXXX", message: BIC_EXAMPLE_MESSAGE }],
  EcuadorBankAccount: [{ field: "bank_code", example: "AAAAECE1XXX", message: BIC_EXAMPLE_MESSAGE }],
  BotswanaBankAccount: [{ field: "bank_code", example: "AAAABWBWXXX", message: BIC_EXAMPLE_MESSAGE }],
  OmanBankAccount: [{ field: "bank_code", example: "AAAAOMOMXXX", message: BIC_EXAMPLE_MESSAGE }],
  MadagascarBankAccount: [{ field: "bank_code", example: "AAAAMGMGXXX", message: BIC_EXAMPLE_MESSAGE }],
  MoldovaBankAccount: [{ field: "bank_code", example: "AAAAMDMDXXX", message: BIC_EXAMPLE_MESSAGE }],
  PanamaBankAccount: [{ field: "bank_code", example: "AAAAPAPAXXX", message: BIC_EXAMPLE_MESSAGE }],
  NigeriaBankAccount: [{ field: "bank_code", example: "AAAANGLAXXX", message: BIC_EXAMPLE_MESSAGE }],
  ArmeniaBankAccount: [{ field: "bank_code", example: "AAAAAMNNXXX", message: BIC_EXAMPLE_MESSAGE }],
  EthiopiaBankAccount: [{ field: "bank_code", example: "AAAAETETXXX", message: BIC_EXAMPLE_MESSAGE }],
  BruneiBankAccount: [{ field: "bank_code", example: "AAAABNBBXXX", message: BIC_EXAMPLE_MESSAGE }],
  NorthMacedoniaBankAccount: [{ field: "bank_code", example: "AAAAMK2XXXX", message: BIC_EXAMPLE_MESSAGE }],
  BhutanBankAccount: [{ field: "bank_code", example: "AAAABTBTXXX", message: BIC_EXAMPLE_MESSAGE }],
  LaosBankAccount: [{ field: "bank_code", example: "AAAALALAXXX", message: BIC_EXAMPLE_MESSAGE }],
  MozambiqueBankAccount: [{ field: "bank_code", example: "AAAAMZMXXXX", message: BIC_EXAMPLE_MESSAGE }],
  GabonBankAccount: [{ field: "bank_code", example: "AAAAGAGAXXX", message: BIC_EXAMPLE_MESSAGE }],
  BahamasBankAccount: [{ field: "bank_code", example: "AAAABSNSXXX", message: BIC_EXAMPLE_MESSAGE }],
  MongoliaBankAccount: [{ field: "bank_code", example: "AAAAMNUBXXX", message: BIC_EXAMPLE_MESSAGE }],
  AlgeriaBankAccount: [{ field: "bank_code", example: "AAAADZDZXXX", message: BIC_EXAMPLE_MESSAGE }],
  MacaoBankAccount: [{ field: "bank_code", example: "AAAAMOMXXXX", message: BIC_EXAMPLE_MESSAGE }],
  ElSalvadorBankAccount: [{ field: "bank_code", example: "AAAASVS1XXX", message: BIC_EXAMPLE_MESSAGE }],
  PakistanBankAccount: [{ field: "bank_code", example: "AAAAPKKAXXX", message: BIC_EXAMPLE_MESSAGE }],
  GuatemalaBankAccount: [{ field: "bank_code", example: "AAAAGTGCXYZ", message: BIC_EXAMPLE_MESSAGE }],
  MauritiusBankAccount: [{ field: "bank_code", example: "AAAAMUMUXYZ", message: BIC_EXAMPLE_MESSAGE }],
  KazakhstanBankAccount: [{ field: "bank_code", example: "AAAAKZKZXXX", message: BIC_EXAMPLE_MESSAGE }],
  AlbaniaBankAccount: [{ field: "bank_code", example: "AAAAALTXXXX", message: BIC_EXAMPLE_MESSAGE }],
  BahrainBankAccount: [{ field: "bank_code", example: "AAAABHBMXYZ", message: BIC_EXAMPLE_MESSAGE }],
  JordanBankAccount: [{ field: "bank_code", example: "AAAAJOJOXXX", message: BIC_EXAMPLE_MESSAGE }],
  AngolaBankAccount: [{ field: "bank_code", example: "AAAAAOAOXXX", message: BIC_EXAMPLE_MESSAGE }],
  KuwaitBankAccount: [{ field: "bank_code", example: "AAAAKWKWXYZ", message: BIC_EXAMPLE_MESSAGE }],
  TurkeyBankAccount: [{ field: "bank_code", example: "AAAAPKKAXXX", message: BIC_EXAMPLE_MESSAGE }],
  BangladeshBankAccount: [
    { field: "bank_code", example: "123456789", message: "Enter your own bank's 9-digit BEFTN routing number." },
  ],
  VietnamBankAccount: [
    { field: "bank_code", example: "12345678", message: "Enter the 8-digit code of your own bank." },
  ],
  JamaicaBankAccount: [
    { field: "bank_code", example: "123", message: "Enter the 3-digit code of your own bank." },
    { field: "branch_code", example: "12345", message: "Enter the 5-digit branch code of your own bank branch." },
  ],
  AzerbaijanBankAccount: [
    { field: "bank_code", example: "123456", message: "Enter the 6-digit code of your own bank." },
    { field: "branch_code", example: "234567", message: "Enter the 6-digit branch code of your own bank branch." },
  ],
};

// Same reason as Gambia above. 123456 is not a Ghanaian sort code: Stripe has no bank for it, so the
// payout account can never link.
const GHANA_NOT_A_SORT_CODE = "123456";

const KANA_NAME_ERROR = "may only contain katakana characters, spaces, dashes, and dots.";
const KANA_ADDRESS_ERROR = "may only contain katakana, latin characters, digits, spaces, dashes, and dots.";

// Keep ideographic spaces in the romaji check; the server ignores space-only edits.
const HAS_JAPANESE_CHARS = /[\u3000-\u303F\u3040-\u309F\u30A0-\u30FF\u4E00-\u9FFF\uFF65-\uFF9F]/u;
// Require a base letter: script properties also include iteration marks, radicals, and enclosed kana.
const HAS_JAPANESE_LETTERS = /(?=\p{Lo})[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u;
const HAS_KATAKANA = /[\u30A0-\u30FF\u31F0-\u31FF\uFF65-\uFF9F]/u;

const PAYOUT_FREQUENCIES = ["daily", "weekly", "monthly", "quarterly"] as const;

// Human-readable names for every field the client-side validation can reject, so a failed save
// can tell the seller exactly which fields are blocking it. Without this the only signal was a red
// outline on the field itself, which is normally scrolled off-screen: the save button lives in the
// sticky header at the top of the page while the compliance and bank fields sit far below the fold,
// so sellers pressed "Update settings", saw nothing happen, and reported the button as dead. See
// antiwork/gumroad-private#1388.
const FIELD_LABELS: Record<FormFieldName, string> = {
  first_name: "First name",
  last_name: "Last name",
  first_name_kanji: "First name (Kanji)",
  last_name_kanji: "Last name (Kanji)",
  first_name_kana: "First name (Kana)",
  last_name_kana: "Last name (Kana)",
  building_number: "Block / Building number",
  building_number_kana: "Block / Building number (Kana)",
  street_address_kanji: "Town/Cho-me (Kanji)",
  street_address_kana: "Town/Cho-me (Kana)",
  street_address: "Address",
  city: "City",
  city_kana: "City (Kana)",
  state: "State or province",
  zip_code: "Postal code",
  dob_year: "Date of birth",
  dob_month: "Date of birth",
  dob_day: "Date of birth",
  phone: "Phone number",
  nationality: "Nationality",
  individual_tax_id: "Tax ID",
  business_type: "Business type",
  business_name: "Legal business name",
  business_name_kanji: "Business name (Kanji)",
  business_name_kana: "Business name (Kana)",
  business_street_address: "Business address",
  business_building_number: "Business block / building number",
  business_building_number_kana: "Business block / building number (Kana)",
  business_street_address_kanji: "Business town/Cho-me (Kanji)",
  business_street_address_kana: "Business town/Cho-me (Kana)",
  business_city: "Business city",
  business_city_kana: "Business city (Kana)",
  business_state: "Business state or province",
  business_zip_code: "Business postal code",
  business_phone: "Business phone number",
  job_title: "Job title",
  business_tax_id: "Business tax ID",
  routing_number: "Routing number",
  transit_number: "Transit number",
  institution_number: "Institution number",
  bsb_number: "BSB number",
  bank_code: "Bank code",
  branch_code: "Branch code",
  clearing_code: "Clearing code",
  sort_code: "Sort code",
  ifsc: "IFSC",
  account_type: "Account type",
  account_holder_full_name: "Pay to the order of",
  account_number: "Account number",
  account_number_confirmation: "Confirm account number",
  paypal_email_address: "PayPal email address",
};

const missingFieldsErrorMessage = (fieldNames: Set<FormFieldName>) => {
  // Deduplicate labels: the three date-of-birth inputs share one label, and several country-specific
  // bank fields reuse the same one too.
  const labels = [...new Set([...fieldNames].map((fieldName) => FIELD_LABELS[fieldName]))];
  if (labels.length === 0) return null;
  return `Please complete the required fields below: ${labels.join(", ")}.`;
};

// Names the invalid fields from the labels actually rendered next to them, so the banner matches
// what the seller is looking at. Several labels change with the seller's country — a US seller sees
// "ZIP code" where everyone else sees "Postal code", and the state field is variously labelled
// State, Province, County or Prefecture — so a hardcoded list would name a field they cannot find.
// Falls back to FIELD_LABELS for any input with no label element, and always uses it for the three
// date-of-birth selects, whose own labels ("Month", "Day", "Year") only make sense together.
const missingFieldsErrorMessageFromDom = (form: HTMLElement, fieldNames: Set<FormFieldName>) => {
  const labels: string[] = [];
  let usedDobLabel = false;

  for (const field of form.querySelectorAll<HTMLElement>('[aria-invalid="true"]')) {
    if (field.id.includes("-dob-")) {
      if (usedDobLabel) continue;
      usedDobLabel = true;
      labels.push(FIELD_LABELS.dob_year);
      continue;
    }
    const label = field.id ? form.querySelector(`label[for="${CSS.escape(field.id)}"]`) : null;
    const text = label?.textContent.trim();
    if (text) labels.push(text);
  }

  const deduplicated = [...new Set(labels)];
  // No labelled invalid inputs in the DOM (a field rendered without a label, or an error that isn't
  // tied to a visible input) — fall back to the curated names so the banner still says something.
  if (deduplicated.length === 0) return missingFieldsErrorMessage(fieldNames);
  return `Please complete the required fields below: ${deduplicated.join(", ")}.`;
};

const PERU_DNI_DIGIT_COUNT = 9;
const FULL_SSN_DIGIT_COUNT = 9;
// A Singapore NRIC/FIN is a leading letter (S/T/F/G/M), seven digits, and a trailing checksum
// letter — e.g. S1234567A. Mirrors the authoritative server-side check in
// UpdateUserComplianceInfo; this one just gives the seller fast inline feedback.
const SINGAPORE_NRIC_FIN_REGEX = /^[STFGM]\d{7}[A-Z]$/iu;
type PayoutFrequency = (typeof PAYOUT_FREQUENCIES)[number];

type PaymentsPageProps = {
  settings_pages: SettingPage[];
  is_form_disabled: boolean;
  should_show_country_modal: boolean;
  country_change_warning: string | null;
  aus_backtax_details: AusBacktaxDetails & {
    show_au_backtax_prompt: boolean;
  };
  countries: Record<string, string>;
  person_countries: Record<string, string>;
  representative_countries: Record<string, string>;
  ip_country_code: string | null;
  bank_account_details: BankAccountDetails;
  paypal_address: string | null;
  paypal_connect_email: string | null;
  stripe_connect: StripeConnect;
  fee_info: {
    merchant_account_fee_info: FeeInfo;
    connect_account_fee_info: FeeInfo;
  };
  min_dob_year: number;
  user: User;
  compliance_info: ComplianceInfo;
  us_business_types: { code: string; name: string }[];
  uae_business_types: { code: string; name: string }[];
  india_business_types: { code: string; name: string }[];
  canada_business_types: { code: string; name: string }[];
  states: {
    us: { code: string; name: string }[];
    ca: { code: string; name: string }[];
    au: { code: string; name: string }[];
    mx: { code: string; name: string }[];
    ae: { code: string; name: string }[];
    ir: { code: string; name: string }[];
    br: { code: string; name: string }[];
    jp: { value: string; label: string; kana: string }[];
  };
  saved_card: SavedCreditCard | null;
  formatted_balance_to_forfeit_on_country_change: string | null;
  formatted_balance_to_forfeit_on_payout_method_change: string | null;
  paypal_switch_loses_bank_rail: boolean;
  payouts_paused_internally: boolean;
  automatic_payout_hold: AutomaticPayoutHold | null;
  chargeback_rate_warning: ChargebackRateWarning | null;
  payouts_paused_by: "stripe" | "admin" | "system" | "user" | null;
  account_status: AccountStatus;
  payouts_paused_by_user: boolean;
  payout_threshold_cents: number;
  minimum_payout_threshold_cents: number;
  // Set when the minimum is defined in the seller's payout currency, such as "$10 (based on ₹1,000)".
  formatted_minimum_payout_threshold?: string;
  payout_country_name: string | null;
  payout_frequency: PayoutFrequency;
  payout_frequency_daily_supported: boolean;
  instant_payout_fee_percent: number;
  buyer_local_currency_enabled: boolean;
  disable_buyer_local_currency: boolean;
  buyer_currency_charging_enabled: boolean;
  buyer_currency_clean_prices_enabled: boolean;
  disable_buyer_currency_rounding: boolean;
  can_manage_beneficial_owners: boolean;
  legal_guardian: LegalGuardianProps;
  errors?: {
    base?: string[];
    field?: string;
    status?: "info";
  };
};

type ErrorMessageInfo = {
  message: string;
  code?: string | null;
};

const isFormFieldName = (value: string): value is FormFieldName => value in FIELD_LABELS;

export default function PaymentsPage() {
  const page = usePage();
  const props = cast<PaymentsPageProps>(page.props);
  const errors = cast<{ base?: string[]; field?: string; status?: "info" } | undefined>(page.props.errors);
  const cleanPricesLabel = props.buyer_currency_clean_prices_enabled
    ? "Show rounded prices in local currency"
    : "Keep price endings in local currency";

  const [clientErrorMessage, setClientErrorMessage] = React.useState<ErrorMessageInfo | null>(null);
  const formRef = React.useRef<HTMLDivElement & HTMLFormElement>(null);
  const [errorFieldNames, setErrorFieldNames] = React.useState(() => new Set<FormFieldName>());
  // The authoritative set of fields the current validation pass has rejected. It lives in a ref as
  // well as in state because validateForm both writes it (through markFieldInvalid, from a dozen
  // nested helpers) and reads it back within the same synchronous call, before React has re-rendered.
  const errorFieldNamesRef = React.useRef(errorFieldNames);
  // Reasons shown beside the (Kanji) variation fields. Focusing the first invalid field scrolls the
  // banner out of view, so without these the seller sees a red border and no reason. They clear with
  // the highlights so a reason never outlives its field's aria-invalid.
  const [fieldErrorMessages, setFieldErrorMessages] = React.useState(() => new Map<FormFieldName, string>());
  const setFieldErrorMessage = (fieldName: FormFieldName, message: string) =>
    setFieldErrorMessages((messages) => new Map(messages).set(fieldName, message));
  const resetErrorFieldNames = () => {
    errorFieldNamesRef.current = new Set();
    setErrorFieldNames(errorFieldNamesRef.current);
    setFieldErrorMessages(new Map());
  };
  // Counts failed save attempts. The scroll-to-first-invalid-field effect keys off this rather than
  // off errorFieldNames, so it fires once per press of "Update settings" and never again while the
  // seller is typing their way through the fields it pointed them at.
  const [failedSaveAttempts, setFailedSaveAttempts] = React.useState(0);
  const markFieldInvalid = (fieldName: FormFieldName) => {
    errorFieldNamesRef.current = new Set(errorFieldNamesRef.current).add(fieldName);
    setErrorFieldNames(errorFieldNamesRef.current);
  };

  // The redirect carries the warning only once. A failed retry must not clear it.
  const [countryChangeWarning, setCountryChangeWarning] = React.useState(props.country_change_warning);
  const countryChangeWarningRef = React.useRef<HTMLDivElement>(null);
  React.useEffect(() => {
    if (!countryChangeWarning) return;
    // Wait for Inertia to restore the previous scroll position.
    let frame = requestAnimationFrame(() => {
      frame = requestAnimationFrame(() => countryChangeWarningRef.current?.scrollIntoView({ block: "start" }));
    });
    return () => cancelAnimationFrame(frame);
  }, [countryChangeWarning]);

  const [isUpdateCountryConfirmed, setIsUpdateCountryConfirmed] = React.useState(false);
  const [isPayoutMethodChangeConfirmed, setIsPayoutMethodChangeConfirmed] = React.useState(false);
  const [saveCounter, setSaveCounter] = React.useState(0);
  const [hasIdDocumentAlternativeFromOwners, setHasIdDocumentAlternativeFromOwners] = React.useState(false);

  const form = useForm<{
    user: ComplianceInfo;
    payouts_paused_by_user: boolean;
    payout_threshold_cents: number | null;
    payout_frequency: PayoutFrequency;
    disable_buyer_local_currency: boolean;
    disable_buyer_currency_rounding: boolean;
    bank_account: Partial<BankAccount> | null;
    payment_address: string | null;
  }>({
    user: props.compliance_info,
    payouts_paused_by_user: props.payouts_paused_by_user,
    payout_threshold_cents: props.payout_threshold_cents,
    payout_frequency: props.payout_frequency,
    disable_buyer_local_currency: props.disable_buyer_local_currency,
    disable_buyer_currency_rounding: props.disable_buyer_currency_rounding,
    bank_account: props.bank_account_details.bank_account,
    payment_address: props.paypal_address,
  });

  // Only a US company's non-US representative may save without the full SSN, so only they are offered
  // the document instead. The sync also opens document requests for other fields, hence the SSN pairing.
  const hasIdDocumentAlternative =
    (usEntityWithForeignRepresentative(form.data.user) &&
      props.user.has_outstanding_identity_document_requirement &&
      props.user.has_outstanding_full_ssn_requirement) ||
    hasIdDocumentAlternativeFromOwners;

  const [selectedPayoutMethod, setSelectedPayoutMethod] = React.useState<PayoutMethod>(() =>
    props.stripe_connect.has_connected_stripe
      ? "stripe"
      : props.bank_account_details.show_bank_account && props.bank_account_details.is_a_card
        ? "card"
        : props.bank_account_details.account_number_visual !== null
          ? "bank"
          : props.bank_account_details.show_paypal
            ? "paypal"
            : "bank",
  );

  const updatePayoutMethod = (newPayoutMethod: PayoutMethod) => {
    setSelectedPayoutMethod(newPayoutMethod);
    resetErrorFieldNames();
    if (props.user.country_code === "AE") {
      if (newPayoutMethod === "paypal") {
        form.setData("user", { ...form.data.user, is_business: false });
      } else if (newPayoutMethod === "bank") {
        form.setData("user", { ...form.data.user, is_business: true });
      }
    }
  };

  const updateComplianceInfo = (newComplianceInfo: Partial<ComplianceInfo>) => {
    if (
      props.user.country_code &&
      newComplianceInfo.updated_country_code &&
      props.user.country_code !== newComplianceInfo.updated_country_code
    ) {
      setIsUpdateCountryConfirmed(false);
      setShowUpdateCountryConfirmationModal(true);
    }
    form.setData("user", { ...form.data.user, ...newComplianceInfo });
    resetErrorFieldNames();
  };

  const updateBankAccount = (newBankAccount: Partial<BankAccount>) => {
    // Merge into the latest data, not this render's copy: when autofill fills several bank fields
    // before a re-render, each change would otherwise overwrite the one before it.
    form.setData((data) => ({ ...data, bank_account: { ...data.bank_account, ...newBankAccount } }));
    resetErrorFieldNames();
  };

  const [debitCard, setDebitCard] = React.useState<PayoutDebitCardData | null>(null);

  // The guardian is added by its own endpoint, not by this page's form, so the page's own props go
  // stale the moment it saves. Reloading only `legal_guardian` is what refreshes them — and the
  // reason not to merge the endpoint's response into local state instead is `blocking_payouts`: it
  // is derived server-side from the same predicate the payout gate reads, and recomputing it here
  // would let the page tell a seller their payouts are running while Payouts.is_user_payable
  // disagrees.
  const refreshLegalGuardian = () => router.reload({ only: ["legal_guardian"] });

  // The guardian is a person on the seller's own payout account, so they are in the seller's country
  // and pick from its subdivisions. Empty for a country with no subdivision list, which is what
  // hides the field — the guardian path is US-only today, so in practice this is always the US list.
  const guardianStates = React.useMemo(() => {
    switch (props.user.country_code) {
      case "US":
        return props.states.us;
      case "CA":
        return props.states.ca;
      case "AU":
        return props.states.au;
      case "MX":
        return props.states.mx;
      case "AE":
        return props.states.ae;
      case "IE":
        return props.states.ir;
      case "BR":
        return props.states.br;
      default:
        return [];
    }
  }, [props.user.country_code, props.states]);

  const [showNewBankAccount, setShowNewBankAccount] = React.useState(!props.bank_account_details.account_number_visual);
  const previousCountryRef = React.useRef<string | null>(
    props.compliance_info.is_business ? props.compliance_info.business_country : props.compliance_info.country,
  );

  // Reset form data when country changes
  React.useEffect(() => {
    const currentCountry = props.compliance_info.is_business
      ? props.compliance_info.business_country
      : props.compliance_info.country;

    if (previousCountryRef.current !== currentCountry) {
      form.setData({
        user: props.compliance_info,
        payouts_paused_by_user: props.payouts_paused_by_user,
        payout_threshold_cents: props.payout_threshold_cents,
        payout_frequency: props.payout_frequency,
        disable_buyer_local_currency: props.disable_buyer_local_currency,
        disable_buyer_currency_rounding: props.disable_buyer_currency_rounding,
        bank_account: props.bank_account_details.bank_account,
        payment_address: props.paypal_address,
      });
      resetErrorFieldNames();
      setClientErrorMessage(null);
      previousCountryRef.current = currentCountry;
    }
  }, [props.compliance_info.country, props.compliance_info.business_country]);

  // A save can move the seller's minimum, such as a switch from bank to PayPal. Follow it unless they
  // edited the field; otherwise the old minimum looks like their edit and the next save stores it.
  const previousPayoutThresholdRef = React.useRef(props.payout_threshold_cents);
  React.useEffect(() => {
    if (form.data.payout_threshold_cents === previousPayoutThresholdRef.current)
      form.setData("payout_threshold_cents", props.payout_threshold_cents);
    previousPayoutThresholdRef.current = props.payout_threshold_cents;
  }, [props.payout_threshold_cents]);

  // Sync showNewBankAccount when bank account details change (e.g., after successful save or country change)
  React.useEffect(() => {
    setShowNewBankAccount(!props.bank_account_details.account_number_visual);
  }, [props.bank_account_details.account_number_visual]);

  // A server-side rejection that names a field (the bank code Stripe's directory could not resolve)
  // is flagged on that input like a client-side failure, and counted as a failed attempt so the
  // scroll effect below runs again once the input carries aria-invalid.
  React.useEffect(() => {
    if (!errors?.field || !isFormFieldName(errors.field)) return;
    markFieldInvalid(errors.field);
    setFailedSaveAttempts((count) => count + 1);
  }, [errors]);

  React.useEffect(() => {
    const hasServerError = Boolean(errors?.base && errors.base.length > 0);
    // failedSaveAttempts increments on a client-side validation failure, or on a server error that
    // names a field, so a non-zero value here means the last press of "Update settings" was rejected.
    if (!hasServerError && !clientErrorMessage && failedSaveAttempts === 0) return;
    // The effect above has flagged the server-named field, but the input only carries aria-invalid
    // after the re-render that flag causes; this effect runs again then, via failedSaveAttempts.
    const serverNamedField = errors?.field && isFormFieldName(errors.field) ? errors.field : null;
    const firstInvalidField = formRef.current?.querySelector<HTMLElement>('[aria-invalid="true"]');
    if (serverNamedField && !firstInvalidField) return;

    // The individual checks in validateForm set a specific message for the cases they know about
    // (P.O. Box address, phone format, Kana character sets, and so on). When none of them did, fill
    // in a generic list of the fields that are blocking the save, read from the labels next to them.
    if (!hasServerError && !clientErrorMessage && formRef.current) {
      const message = missingFieldsErrorMessageFromDom(formRef.current, errorFieldNames);
      if (message) setClientErrorMessage({ message });
    }

    // Prefer scrolling to the first field that actually failed validation — the seller needs to see
    // the input, not just the banner at the top of the form. Falls back to the form itself for
    // server-side errors that aren't tied to a specific field.
    //
    // This deliberately keys off failedSaveAttempts rather than the set of invalid fields. Typing in
    // any field clears that set (see updateComplianceInfo), which would re-run this effect with no
    // invalid field left and scroll the seller back to the top of the form mid-keystroke — away from
    // the very field the banner just told them to fill in.
    //
    // The scroll waits two frames: a server-rejected save arrives through an Inertia visit that
    // restores the preserved scroll position a frame after this effect, cancelling an earlier scroll.
    let frame = requestAnimationFrame(() => {
      frame = requestAnimationFrame(() => {
        if (firstInvalidField) firstInvalidField.scrollIntoView({ behavior: "smooth", block: "center" });
        else formRef.current?.scrollIntoView({ behavior: "smooth" });
      });
    });
    firstInvalidField?.focus({ preventScroll: true });
    return () => cancelAnimationFrame(frame);
    // errorFieldNames is deliberately NOT a dependency — see the comment above.
  }, [errors, clientErrorMessage, failedSaveAttempts]);

  // Mirrors PoBoxAddress.match? in app/services/po_box_address.rb — the two have to stay in step.
  const isStreetAddressPOBox = (input: string) =>
    input
      .replace(/[^\w]*/gu, "")
      .toLocaleLowerCase()
      .includes("pobox") || /post[^a-z0-9]*office[^a-z0-9]*box(?![a-z])/iu.test(input);

  const poBoxAddressErrorMessage = (countryCode: CountryCode) => {
    if (countryCode === "US") {
      return "We require a valid physical US address. We cannot accept a P.O. Box as a valid address.";
    }

    if (countryCode === "GH") {
      return "We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.";
    }

    return "We require a valid physical address. We cannot accept a P.O. Box as a valid address.";
  };

  const countryRequiresPhysicalAddress = (countryCode: CountryCode) => ["US", "GH"].includes(countryCode);

  const isPhysicalAddressRequiredAndPOBox = (countryCode: CountryCode, input: string) =>
    countryRequiresPhysicalAddress(countryCode) && isStreetAddressPOBox(input);

  const validatePhoneNumber = (input: string | null, country_code: string | null) => {
    const countryCode: CountryCode = cast<CountryCode>(country_code);
    // Use isPossible() (length/structure) rather than isValid() (exact allocated-range
    // membership). isValid() depends on bundled libphonenumber-js metadata that lags the
    // real numbering plan, so legitimately-allocated numbers in newly-added ranges (e.g.
    // AU 0494 6x) get wrongly rejected. Stripe performs the authoritative KYC validation
    // downstream. See antiwork/gumroad-private#733.
    return input && parsePhoneNumberFromString(input, countryCode)?.isPossible();
  };

  const validateKanaField = (
    fieldName: FormFieldName,
    value: string | null | undefined,
    regex: RegExp,
    label: string,
    errorSuffix: string,
  ) => {
    if (value && !regex.test(value)) {
      markFieldInvalid(fieldName);
      setClientErrorMessage({ message: `${label} ${errorSuffix}` });
    }
  };

  // Each (Kanji) field is Stripe's Japanese-script variation of the value beside it, and an account
  // whose variation carries no Japanese character is refused later, naming neither the field nor the
  // rule. Kana counts: a seller whose name has no kanji form can use its katakana rendering.
  const validateJapaneseScriptField = (fieldName: FormFieldName, value: string | null | undefined, label: string) => {
    if (value && !HAS_JAPANESE_LETTERS.test(value)) {
      markFieldInvalid(fieldName);
      setClientErrorMessage({ message: `${label} must include Japanese characters.` });
      setFieldErrorMessage(fieldName, "Must include Japanese characters.");
    }
  };

  const validateBankAccountFields = () => {
    if (!form.data.bank_account) {
      return;
    }

    if (!form.data.bank_account.account_holder_full_name) {
      markFieldInvalid("account_holder_full_name");
    }
    if (form.data.bank_account.type === "AchAccount" && !form.data.bank_account.routing_number) {
      markFieldInvalid("routing_number");
    }
    if (form.data.bank_account.type === "AustralianBankAccount" && !form.data.bank_account.bsb_number) {
      markFieldInvalid("bsb_number");
    }
    if (form.data.bank_account.type === "CanadianBankAccount" && !form.data.bank_account.transit_number) {
      markFieldInvalid("transit_number");
    }
    if (form.data.bank_account.type === "CanadianBankAccount" && !form.data.bank_account.institution_number) {
      markFieldInvalid("institution_number");
    }
    if (form.data.bank_account.type === "HongKongBankAccount" && !form.data.bank_account.clearing_code) {
      markFieldInvalid("clearing_code");
    }
    if (form.data.bank_account.type === "HongKongBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    if (form.data.bank_account.type === "KoreaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "PhilippinesBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "SingaporeanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "SingaporeanBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    if (form.data.bank_account.type === "ThailandBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "TrinidadAndTobagoBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "TrinidadAndTobagoBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    if (
      (form.data.bank_account.type === "UkBankAccount" || form.data.bank_account.type === "GibraltarBankAccount") &&
      !form.data.bank_account.sort_code
    ) {
      markFieldInvalid("sort_code");
    }
    if (form.data.bank_account.type === "IndianBankAccount" && !form.data.bank_account.ifsc) {
      markFieldInvalid("ifsc");
    }
    if (form.data.bank_account.type === "VietnamBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "TaiwanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "IndonesiaBankAccount") {
      if (!form.data.bank_account.bank_code) {
        markFieldInvalid("bank_code");
      } else if (!INDONESIA_BANK_CODE_REGEX.test(form.data.bank_account.bank_code)) {
        markFieldInvalid("bank_code");
        setClientErrorMessage({ message: "Enter your bank's 3-digit Indonesian bank code, digits only." });
      }
    }
    if (form.data.bank_account.type === "ChileBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "ChileBankAccount" && !form.data.bank_account.account_type) {
      markFieldInvalid("account_type");
    }
    if (form.data.bank_account.type === "PakistanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "TurkeyBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "MoroccoBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "JapanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "MalaysiaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "BosniaAndHerzegovinaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "JapanBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    if (form.data.bank_account.type === "BotswanaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "SerbiaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "SouthAfricaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "KenyaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "NorthMacedoniaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "EgyptBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "AntiguaAndBarbudaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "TanzaniaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "NamibiaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "EthiopiaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "BruneiBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "GuyanaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "GuyanaBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    if (form.data.bank_account.type === "GuatemalaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "ColombiaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "ColombiaBankAccount" && !form.data.bank_account.account_type) {
      markFieldInvalid("account_type");
    }
    if (form.data.bank_account.type === "PeruBankAccount" && !form.data.bank_account.account_type) {
      markFieldInvalid("account_type");
    }
    if (form.data.bank_account.type === "SaudiArabiaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "UruguayBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "MauritiusBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "JamaicaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "JamaicaBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    if (form.data.bank_account.type === "EcuadorBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "KazakhstanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "OmanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "RwandaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "DominicanRepublicBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "UzbekistanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "UzbekistanBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    if (form.data.bank_account.type === "BoliviaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "GhanaBankAccount") {
      if (!form.data.bank_account.bank_code) {
        markFieldInvalid("bank_code");
      } else if (form.data.bank_account.bank_code === GHANA_NOT_A_SORT_CODE) {
        markFieldInvalid("bank_code");
        setClientErrorMessage({ message: "Enter the 6-digit sort code of your own bank branch." });
      }
    }
    if (form.data.bank_account.type === "AlbaniaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "BahrainBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "JordanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "NigeriaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "AngolaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "SanMarinoBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "AzerbaijanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "AzerbaijanBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    if (form.data.bank_account.type === "MoldovaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "PanamaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "ElSalvadorBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "ParaguayBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "ArmeniaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "SriLankaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "SriLankaBankAccount" && !form.data.bank_account.branch_code) {
      markFieldInvalid("branch_code");
    }
    const account = form.data.bank_account;
    for (const { field, example, message } of (account.type && COPIED_EXAMPLE_ERRORS[account.type]) || []) {
      if (
        Object.entries<unknown>(account).some(
          ([key, value]) => key === field && typeof value === "string" && value.trim().toUpperCase() === example,
        )
      ) {
        markFieldInvalid(field);
        // A country can match both fields: keep the first one's reason.
        setClientErrorMessage((current: ErrorMessageInfo | null) => current ?? { message });
      }
    }
    if (form.data.bank_account.type === "BangladeshBankAccount") {
      if (!form.data.bank_account.bank_code) {
        markFieldInvalid("bank_code");
      } else if (!BANGLADESH_BANK_CODE_REGEX.test(form.data.bank_account.bank_code)) {
        markFieldInvalid("bank_code");
        setClientErrorMessage({ message: "Enter your bank's 9-digit BEFTN routing number, digits only." });
      }
    }
    if (form.data.bank_account.type === "BhutanBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "LaosBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "MozambiqueBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "KuwaitBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "QatarBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "BahamasBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "SaintLuciaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "CambodiaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "MongoliaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "AlgeriaBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "MacaoBankAccount" && !form.data.bank_account.bank_code) {
      markFieldInvalid("bank_code");
    }
    if (form.data.bank_account.type === "GambiaBankAccount") {
      if (!form.data.bank_account.bank_code) {
        markFieldInvalid("bank_code");
      } else if (!GAMBIA_SWIFT_BIC_REGEX.test(form.data.bank_account.bank_code)) {
        markFieldInvalid("bank_code");
        setClientErrorMessage({ message: "SWIFT / BIC code must be 8 to 11 letters or digits." });
      }
    }
    if (!form.data.bank_account.account_number) {
      markFieldInvalid("account_number");
    } else {
      // The account-number inputs advertise a per-country `pattern`, but the browser never enforces
      // it here (this page posts through Inertia instead of submitting the form), so run the same
      // check ourselves. Countries with no entry in the hints table fall through to the server.
      const formatError = accountNumberFormatError(props.user.country_code, form.data.bank_account.account_number);
      if (formatError) {
        markFieldInvalid("account_number");
        // Keep a reason an earlier check already set for a field above this one: the banner and the
        // scroll-to-first-invalid-field both address that first field, not this one.
        setClientErrorMessage((current: ErrorMessageInfo | null) => current ?? { message: formatError });
      }
    }
    if (!form.data.bank_account.account_number_confirmation) {
      markFieldInvalid("account_number_confirmation");
    }
  };

  const validateComplianceInfoFields = () => {
    const streetAddressValidationContextChanged =
      form.data.user.street_address !== props.compliance_info.street_address ||
      form.data.user.country !== props.compliance_info.country ||
      form.data.user.is_business !== props.compliance_info.is_business;
    const businessStreetAddressValidationContextChanged =
      form.data.user.business_street_address !== props.compliance_info.business_street_address ||
      form.data.user.business_country !== props.compliance_info.business_country ||
      form.data.user.is_business !== props.compliance_info.is_business;

    if (!form.data.user.first_name) {
      markFieldInvalid("first_name");
    }
    if (!form.data.user.last_name) {
      markFieldInvalid("last_name");
    }
    if (form.data.user.country === "JP") {
      if (!form.data.user.building_number) {
        markFieldInvalid("building_number");
      }
      if (!form.data.user.building_number_kana?.trim()) {
        markFieldInvalid("building_number_kana");
      }
      if (!form.data.user.street_address_kanji) {
        markFieldInvalid("street_address_kanji");
        setFieldErrorMessage("street_address_kanji", "Required.");
      }
      if (!form.data.user.street_address_kana) {
        markFieldInvalid("street_address_kana");
      }
      if (!form.data.user.city) {
        markFieldInvalid("city");
        setFieldErrorMessage("city", "Required.");
      }
      if (!form.data.user.city_kana) {
        markFieldInvalid("city_kana");
      }
      validateKanaField(
        "first_name_kana",
        form.data.user.first_name_kana,
        KANA_NAME_REGEX,
        "First name (Kana)",
        KANA_NAME_ERROR,
      );
      validateKanaField(
        "last_name_kana",
        form.data.user.last_name_kana,
        KANA_NAME_REGEX,
        "Last name (Kana)",
        KANA_NAME_ERROR,
      );
      validateKanaField(
        "building_number_kana",
        form.data.user.building_number_kana,
        KANA_ADDRESS_REGEX,
        "Building number (Kana)",
        KANA_ADDRESS_ERROR,
      );
      validateKanaField(
        "street_address_kana",
        form.data.user.street_address_kana,
        KANA_ADDRESS_REGEX,
        "Street address (Kana)",
        KANA_ADDRESS_ERROR,
      );
      validateKanaField(
        "street_address_kana",
        form.data.user.street_address_kana,
        HAS_KATAKANA,
        "Street address (Kana)",
        "must include katakana characters.",
      );
      validateKanaField("city_kana", form.data.user.city_kana, KANA_ADDRESS_REGEX, "City (Kana)", KANA_ADDRESS_ERROR);
      validateKanaField(
        "city_kana",
        form.data.user.city_kana,
        HAS_KATAKANA,
        "City (Kana)",
        "must include katakana characters.",
      );
      if (!form.data.user.first_name_kanji) {
        markFieldInvalid("first_name_kanji");
        setFieldErrorMessage("first_name_kanji", "Required.");
      }
      if (!form.data.user.last_name_kanji) {
        markFieldInvalid("last_name_kanji");
        setFieldErrorMessage("last_name_kanji", "Required.");
      }
      validateJapaneseScriptField("first_name_kanji", form.data.user.first_name_kanji, "First name (Kanji)");
      validateJapaneseScriptField("last_name_kanji", form.data.user.last_name_kanji, "Last name (Kanji)");
      validateJapaneseScriptField("street_address_kanji", form.data.user.street_address_kanji, "Town/Cho-me (Kanji)");
      validateJapaneseScriptField("city", form.data.user.city, "City/Ward (Kanji)");
    } else if (
      !form.data.user.street_address ||
      (streetAddressValidationContextChanged &&
        form.data.user.country !== null &&
        isPhysicalAddressRequiredAndPOBox(cast<CountryCode>(form.data.user.country), form.data.user.street_address))
    ) {
      markFieldInvalid("street_address");
      if (form.data.user.street_address) {
        setClientErrorMessage({
          message: poBoxAddressErrorMessage(cast<CountryCode>(form.data.user.country)),
        });
      }
    }
    if (form.data.user.country !== "JP" && !form.data.user.city) {
      markFieldInvalid("city");
    }
    if (
      form.data.user.country !== null &&
      form.data.user.country.toLowerCase() in props.states &&
      !form.data.user.state
    ) {
      markFieldInvalid("state");
      setClientErrorMessage({ message: "Please select a valid state or province." });
    }
    if (!form.data.user.zip_code && countryRequiresPostalCode(form.data.user.country)) {
      markFieldInvalid("zip_code");
    }
    if (!validatePhoneNumber(form.data.user.phone, form.data.user.country)) {
      markFieldInvalid("phone");
      setClientErrorMessage({
        message: 'Please enter your full phone number, starting with a "+" and your country code.',
      });
    }
    if (form.data.user.dob_day === 0) {
      markFieldInvalid("dob_day");
    }
    if (form.data.user.dob_month === 0) {
      markFieldInvalid("dob_month");
    }
    if (form.data.user.dob_year === 0) {
      markFieldInvalid("dob_year");
    }
    if (
      form.data.user.country !== null &&
      // Note: `in` tests object keys, and an array's keys are its indexes, so this branch never
      // matches a country code and the check is effectively inert. Switching it to includes() is a
      // behavior change, not a cleanup: it starts blocking saves the server still accepts (a KZ
      // PayPal payout needs no tax ID), so it needs its own change with the server rule aligned.
      form.data.user.country in props.user.individual_tax_id_needed_countries &&
      !props.user.individual_tax_id_entered &&
      !form.data.user.individual_tax_id
    ) {
      markFieldInvalid("individual_tax_id");
    }
    const taxIdError = personalTaxIdError(form.data.user, props.user, form.data.user.individual_tax_id ?? "");
    if (taxIdError) {
      markFieldInvalid("individual_tax_id");
      setClientErrorMessage({ message: taxIdError });
    }
    // Stripe's id_number requirement follows the account country — business_country for
    // businesses (same rule as the Peru DNI check below).
    const ssnRequirementCountry = form.data.user.is_business ? form.data.user.business_country : form.data.user.country;
    if (props.user.has_outstanding_full_ssn_requirement && ssnRequirementCountry === "US") {
      const typedSsnDigits = (form.data.user.individual_tax_id ?? "").replace(/\D/gu, "");
      // Only last-4 (or nothing) on file can never satisfy Stripe's id_number requirement, so the
      // seller must type a fresh full SSN; and any newly typed value must itself be 9 digits so a
      // fresh 4-digit entry can't be saved into a full-SSN requirement. A US company's non-US
      // representative has no number Stripe would accept, so they are not held to it — Stripe's
      // alternative for that account is a verification document, offered next to the field.
      const mustReenterFullSsn =
        !usEntityWithForeignRepresentative(form.data.user) &&
        (props.user.individual_tax_id_is_last_four || !props.user.individual_tax_id_entered);
      if ((mustReenterFullSsn || form.data.user.individual_tax_id) && typedSsnDigits.length !== FULL_SSN_DIGIT_COUNT) {
        markFieldInvalid("individual_tax_id");
        setClientErrorMessage({
          message: "Our payments provider requires your full 9-digit Social Security Number.",
        });
      }
    }
    // A personal tax ID belongs to the representative, so its shape is only knowable from the
    // representative's country — the same pairing UpdateUserComplianceInfo enforces. An SG
    // business whose representative lives elsewhere has no NRIC/FIN to enter.
    const representativeCountry = form.data.user.country ?? props.compliance_info.country;
    const individualIdCountryMatches = (country: string) =>
      representativeCountry === country && (!form.data.user.is_business || form.data.user.business_country === country);

    if (usesHongKongPassport(form.data.user) && form.data.user.individual_tax_id && !form.data.user.nationality) {
      markFieldInvalid("nationality");
      setClientErrorMessage({ message: "Choose the country that issued your passport." });
    }

    const peruDniRequired = individualIdCountryMatches("PE");
    if (
      peruDniRequired &&
      form.data.user.individual_tax_id &&
      form.data.user.individual_tax_id.replace(/\D/gu, "").length !== PERU_DNI_DIGIT_COUNT
    ) {
      markFieldInvalid("individual_tax_id");
      setClientErrorMessage({
        message: "Your DNI must include the verification digit (for example, 12345678-9).",
      });
    }
    const singaporeNricRequired = individualIdCountryMatches("SG");
    if (
      singaporeNricRequired &&
      form.data.user.individual_tax_id &&
      !SINGAPORE_NRIC_FIN_REGEX.test(form.data.user.individual_tax_id.replace(/[\s-]/gu, ""))
    ) {
      markFieldInvalid("individual_tax_id");
      setClientErrorMessage({
        message:
          "Your NRIC/FIN must start with S, T, F, G or M and end with a letter (for example, S1234567A). Please enter it exactly as it appears on your ID.",
      });
    }
    const colombiaIdRequired = individualIdCountryMatches("CO");
    if (
      colombiaIdRequired &&
      form.data.user.individual_tax_id &&
      !isValidColombiaIdNumber(form.data.user.individual_tax_id)
    ) {
      markFieldInvalid("individual_tax_id");
      setClientErrorMessage({ message: COLOMBIA_ID_NUMBER_ERROR_MESSAGE });
    }
    if (
      individualIdCountryMatches("GT") &&
      form.data.user.individual_tax_id &&
      !isValidGuatemalaNit(form.data.user.individual_tax_id)
    ) {
      markFieldInvalid("individual_tax_id");
      setClientErrorMessage({ message: GUATEMALA_NIT_ERROR_MESSAGE });
    }
    if (individualIdCountryMatches("DO")) {
      const cie = form.data.user.individual_tax_id;
      if (cie && !isValidDominicanRepublicCie(cie)) {
        markFieldInvalid("individual_tax_id");
        setClientErrorMessage({ message: DOMINICAN_REPUBLIC_CIE_ERROR_MESSAGE });
      } else if (!cie && !props.user.individual_tax_id_entered && selectedPayoutMethod !== "paypal") {
        markFieldInvalid("individual_tax_id");
        setClientErrorMessage({ message: DOMINICAN_REPUBLIC_CIE_BLANK_ERROR_MESSAGE });
      }
    }
    if (form.data.user.is_business) {
      const businessTypes = getBusinessTypes(form.data.user.business_country, {
        US: props.us_business_types,
        AE: props.uae_business_types,
        IN: props.india_business_types,
        CA: props.canada_business_types,
      });
      if (!businessTypes.some(({ code }) => code === form.data.user.business_type)) {
        markFieldInvalid("business_type");
      }
      if (!form.data.user.business_name) {
        markFieldInvalid("business_name");
      }
      if (form.data.user.business_country === "JP") {
        if (!form.data.user.business_name_kanji) {
          markFieldInvalid("business_name_kanji");
          setFieldErrorMessage("business_name_kanji", "Required.");
        }
        if (!form.data.user.business_name_kana) {
          markFieldInvalid("business_name_kana");
        }
        if (!form.data.user.business_building_number) {
          markFieldInvalid("business_building_number");
        }
        if (!form.data.user.business_building_number_kana?.trim()) {
          markFieldInvalid("business_building_number_kana");
        }
        if (!form.data.user.business_street_address_kanji) {
          markFieldInvalid("business_street_address_kanji");
          setFieldErrorMessage("business_street_address_kanji", "Required.");
        }
        if (!form.data.user.business_street_address_kana) {
          markFieldInvalid("business_street_address_kana");
        }
        if (!form.data.user.business_city) {
          markFieldInvalid("business_city");
          setFieldErrorMessage("business_city", "Required.");
        }
        if (!form.data.user.business_city_kana) {
          markFieldInvalid("business_city_kana");
        }
        validateKanaField(
          "business_name_kana",
          form.data.user.business_name_kana,
          KANA_NAME_REGEX,
          "Business name (Kana)",
          KANA_NAME_ERROR,
        );
        validateKanaField(
          "business_building_number_kana",
          form.data.user.business_building_number_kana,
          KANA_ADDRESS_REGEX,
          "Business building number (Kana)",
          KANA_ADDRESS_ERROR,
        );
        validateKanaField(
          "business_street_address_kana",
          form.data.user.business_street_address_kana,
          KANA_ADDRESS_REGEX,
          "Business street address (Kana)",
          KANA_ADDRESS_ERROR,
        );
        validateKanaField(
          "business_street_address_kana",
          form.data.user.business_street_address_kana,
          HAS_KATAKANA,
          "Business street address (Kana)",
          "must include katakana characters.",
        );
        validateKanaField(
          "business_city_kana",
          form.data.user.business_city_kana,
          KANA_ADDRESS_REGEX,
          "Business city (Kana)",
          KANA_ADDRESS_ERROR,
        );
        validateKanaField(
          "business_city_kana",
          form.data.user.business_city_kana,
          HAS_KATAKANA,
          "Business city (Kana)",
          "must include katakana characters.",
        );
        validateJapaneseScriptField("business_name_kanji", form.data.user.business_name_kanji, "Business Name (Kanji)");
        validateJapaneseScriptField(
          "business_street_address_kanji",
          form.data.user.business_street_address_kanji,
          "Business town/Cho-me (Kanji)",
        );
        validateJapaneseScriptField("business_city", form.data.user.business_city, "Business city/Ward (Kanji)");
        if (form.data.user.business_name && HAS_JAPANESE_CHARS.test(form.data.user.business_name)) {
          markFieldInvalid("business_name");
          setClientErrorMessage({
            message: "Legal business name must be in romaji (latin characters) for Japanese accounts.",
          });
        }
      } else if (
        !form.data.user.business_street_address ||
        (businessStreetAddressValidationContextChanged &&
          form.data.user.business_country !== null &&
          isPhysicalAddressRequiredAndPOBox(
            cast<CountryCode>(form.data.user.business_country),
            form.data.user.business_street_address,
          ))
      ) {
        markFieldInvalid("business_street_address");
        if (form.data.user.business_street_address) {
          setClientErrorMessage({
            message: poBoxAddressErrorMessage(cast<CountryCode>(form.data.user.business_country)),
          });
        }
      }
      if (!form.data.user.business_city) {
        markFieldInvalid("business_city");
      }
      if (
        form.data.user.business_country !== null &&
        form.data.user.business_country.toLowerCase() in props.states &&
        !form.data.user.business_state
      ) {
        markFieldInvalid("business_state");
        setClientErrorMessage({ message: "Please select a valid state or province." });
      }
      if (!form.data.user.business_zip_code && countryRequiresPostalCode(props.user.country_code)) {
        markFieldInvalid("business_zip_code");
      }
      if (!validatePhoneNumber(form.data.user.business_phone, form.data.user.business_country)) {
        markFieldInvalid("business_phone");
        setClientErrorMessage({
          message: 'Please enter your full phone number, starting with a "+" and your country code.',
        });
      }
      if (
        (props.user.country_supports_native_payouts || form.data.user.business_country === "AE") &&
        !props.user.business_tax_id_entered &&
        !form.data.user.business_tax_id
      ) {
        markFieldInvalid("business_tax_id");
      }
    }
  };

  // A threshold stored before the platform minimum rose sits below it forever and changes no
  // payout (`minimum_payout_amount_cents` takes the max server-side), so flag it only once the
  // seller edits the field too low — otherwise it blocks every unrelated save with a red box.
  const payoutThresholdEdited = form.data.payout_threshold_cents !== props.payout_threshold_cents;
  const payoutThresholdBelowMinimum =
    form.data.payout_threshold_cents != null && form.data.payout_threshold_cents < props.minimum_payout_threshold_cents;
  const payoutThresholdError = payoutThresholdEdited && payoutThresholdBelowMinimum;
  const formattedMinimumPayoutThreshold =
    props.formatted_minimum_payout_threshold ??
    formatPriceCentsWithCurrencySymbol("usd", props.minimum_payout_threshold_cents, { symbolFormat: "long" });

  // Sending the Connect email on an unrelated save would pin it as the payout address.
  const paypalEmailAddress = form.data.payment_address ?? props.paypal_connect_email;

  const showAccountDetails = selectedPayoutMethod !== "stripe" || props.stripe_connect.show_account_details;
  const savedAccountDetails = new Map<string, unknown>(Object.entries(props.compliance_info));
  // Empty values count as equal: the form turns a missing value into "", 0 or false as it is used.
  const accountDetailsEdited = Object.entries(form.data.user).some(
    ([field, value]) => (value || null) !== (savedAccountDetails.get(field) || null),
  );

  const validateForm = () => {
    setClientErrorMessage(null);
    // Start from a clean slate every attempt. Not every input clears the set as it changes (the
    // PayPal email field and the saved-bank-account toggle don't), so a leftover entry from a
    // previous attempt would otherwise block a save and name a field the seller has since filled in.
    resetErrorFieldNames();

    // The country-change confirmation and the mobile-app save call handleSave past the disabled
    // button, so a below-minimum edit has to be refused here too.
    if (payoutThresholdError) return false;

    // The confirmed country change only saves the country (the server stops there), so it skips the
    // field checks while that change is still pending. Once the props carry the new country, later
    // saves are checked again; skipping them let a bank save with no account number through
    // (gumroad-private#6228).
    const countryChangePending =
      !!form.data.user.updated_country_code && form.data.user.updated_country_code !== props.user.country_code;
    if (isUpdateCountryConfirmed && countryChangePending) {
      return true;
    }

    if (selectedPayoutMethod === "bank" && showNewBankAccount) {
      validateBankAccountFields();
    } else if (selectedPayoutMethod === "paypal" && !paypalEmailAddress) {
      markFieldInvalid("paypal_email_address");
    }

    // A connected Stripe account is paid without these details, so leaving them incomplete must not
    // block an unrelated save.
    if (selectedPayoutMethod !== "stripe" || (showAccountDetails && accountDetailsEdited)) {
      validateComplianceInfoFields();
    }

    if (errorFieldNamesRef.current.size === 0) return true;

    // Some individual checks above (P.O. Box address, phone format, Kana character sets, and so on)
    // already set a specific message explaining what is wrong. The effect below fills in a generic
    // "these fields are missing" list when none of them did, so the save always says something.
    setFailedSaveAttempts((count) => count + 1);

    return false;
  };

  const handleSave = asyncVoid(async () => {
    if (!validateForm()) return;

    setClientErrorMessage(null);
    // The save is going out, so the previous failed attempt is no longer what the page is showing.
    setFailedSaveAttempts(0);

    let cardData: CardPayoutToken | { stripe_error: unknown } | null = null;
    if (selectedPayoutMethod === "card") {
      if (!debitCard || debitCard.type === "saved") {
        cardData = null;
      } else {
        try {
          cardData = await prepareCardTokenForPayouts({ cardElement: debitCard.element });
        } catch (e) {
          if (!(e instanceof CardPayoutError)) throw e;
          cardData = { stripe_error: e.stripeError };
        }
      }
    } else if (
      selectedPayoutMethod === "paypal" &&
      // With no address in the form (a connected PayPal account), the save changes no payout method.
      form.data.payment_address &&
      (props.formatted_balance_to_forfeit_on_payout_method_change !== null || props.paypal_switch_loses_bank_rail) &&
      !isPayoutMethodChangeConfirmed
    ) {
      setShowPayoutMethodChangeConfirmationModal(true);
      return;
    }

    form.transform((data) => {
      const transformed: Record<string, unknown> = {
        user: {
          ...data.user,
          ...(usesUsTaxId(data.user, props.user) && data.user.individual_tax_id
            ? { individual_tax_id: normalizeUsTaxId(data.user.individual_tax_id) }
            : {}),
        },
        payouts_paused_by_user: data.payouts_paused_by_user,
        payout_frequency: data.payout_frequency,
        disable_buyer_local_currency: data.disable_buyer_local_currency,
        disable_buyer_currency_rounding: data.disable_buyer_currency_rounding,
      };

      // The minimum can move above a stored threshold. Submitting an untouched one would fail the save
      // or replace the seller's choice.
      if (payoutThresholdEdited) transformed.payout_threshold_cents = data.payout_threshold_cents;

      if (selectedPayoutMethod === "bank") {
        transformed.bank_account = data.bank_account;
      } else if (selectedPayoutMethod === "card") {
        transformed.card = cardData;
      } else if (selectedPayoutMethod === "paypal") {
        if (data.payment_address !== null) transformed.payment_address = data.payment_address;
        // The server refuses a rail-losing switch without this (UpdatePayoutMethod).
        if (props.paypal_switch_loses_bank_rail) transformed.confirm_bank_rail_loss = isPayoutMethodChangeConfirmed;
        // The server refuses a save that forfeits an unpaid balance unless this is still the amount.
        if (isPayoutMethodChangeConfirmed && props.formatted_balance_to_forfeit_on_payout_method_change !== null) {
          transformed.confirm_balance_forfeit = props.formatted_balance_to_forfeit_on_payout_method_change;
        }
      }

      return transformed;
    });

    form.put(Routes.settings_payments_path(), {
      preserveScroll: true,
      onSuccess: (page) => {
        setCountryChangeWarning(cast<PaymentsPageProps>(page.props).country_change_warning);
        setSaveCounter((counter) => counter + 1);
      },
      // A confirmation covers one save. The amount can be different the next time.
      onFinish: () => setIsPayoutMethodChangeConfirmed(false),
    });
  });

  const [showUpdateCountryConfirmationModal, setShowUpdateCountryConfirmationModal] = React.useState(false);
  const cancelUpdateCountry = () => {
    setShowUpdateCountryConfirmationModal(false);
    setIsUpdateCountryConfirmed(false);
    updateComplianceInfo({ updated_country_code: null });
  };
  const confirmUpdateCountry = () => {
    setShowUpdateCountryConfirmationModal(false);
    setIsUpdateCountryConfirmed(true);
  };
  React.useEffect(() => {
    if (isUpdateCountryConfirmed) {
      handleSave();
    }
  }, [isUpdateCountryConfirmed]);
  const updatedCountry = form.data.user.updated_country_code
    ? props.countries[form.data.user.updated_country_code]
    : null;

  const [showPayoutMethodChangeConfirmationModal, setShowPayoutMethodChangeConfirmationModal] = React.useState(false);
  const cancelPayoutMethodChange = () => {
    setShowPayoutMethodChangeConfirmationModal(false);
    setIsPayoutMethodChangeConfirmed(false);
  };
  const confirmPayoutMethodChange = () => {
    setShowPayoutMethodChangeConfirmationModal(false);
    setIsPayoutMethodChangeConfirmed(true);
  };
  const savedPayoutMethod = props.bank_account_details.is_a_card
    ? "card"
    : props.bank_account_details.account_number_visual !== null
      ? "bank"
      : null;
  React.useEffect(() => {
    if (isPayoutMethodChangeConfirmed) {
      handleSave();
    }
  }, [isPayoutMethodChangeConfirmed]);

  const handlePayoutThresholdBlur = () => {
    if (!form.data.payout_threshold_cents) {
      form.setData("payout_threshold_cents", props.minimum_payout_threshold_cents);
    }
  };

  const hold = props.automatic_payout_hold;
  const reserveAvailable = hold?.reason === "chargeback_rate" && hold.reserve_percent != null;
  const isPayoutsPausedToggleLocked = props.payouts_paused_internally && !reserveAvailable;

  const payoutsPausedToggle = (
    <Fieldset>
      <Switch
        checked={form.data.payouts_paused_by_user}
        onChange={(e) => form.setData("payouts_paused_by_user", e.target.checked)}
        aria-label="Pause payouts"
        disabled={props.is_form_disabled || isPayoutsPausedToggleLocked}
        label="Pause payouts"
      />
      <FieldsetDescription>
        By pausing payouts, they won't be processed until you decide to resume them, and your balance will remain in
        your account until then.
      </FieldsetDescription>
    </Fieldset>
  );

  return (
    <Layout
      currentPage="payments"
      pages={props.settings_pages}
      onSave={handleSave}
      canUpdate={!props.is_form_disabled && !form.processing && !payoutThresholdError}
    >
      {props.should_show_country_modal ? (
        <CountrySelectionModal country={props.ip_country_code} countries={props.countries} />
      ) : null}
      {updatedCountry ? (
        <UpdateCountryConfirmationModal
          country={updatedCountry}
          balance={props.formatted_balance_to_forfeit_on_country_change}
          open={showUpdateCountryConfirmationModal}
          onConfirm={confirmUpdateCountry}
          onClose={cancelUpdateCountry}
        />
      ) : null}
      {showPayoutMethodChangeConfirmationModal ? (
        <ConfirmBalanceForfeitOnPayoutMethodChangeModal
          balance={props.formatted_balance_to_forfeit_on_payout_method_change}
          losesBankRail={props.paypal_switch_loses_bank_rail}
          bankAccountNumberVisual={props.bank_account_details.account_number_visual}
          savedPayoutMethod={savedPayoutMethod}
          open={showPayoutMethodChangeConfirmationModal}
          onConfirm={confirmPayoutMethodChange}
          onClose={cancelPayoutMethodChange}
        />
      ) : null}
      <form ref={formRef}>
        <AccountStatusSection
          accountStatus={props.account_status}
          payoutsPausedBy={props.payouts_paused_by}
          hold={hold}
          chargebackRateWarning={props.chargeback_rate_warning}
          pausedByUser={props.payouts_paused_by_user}
          canEditSettings={!props.is_form_disabled}
        />

        {props.aus_backtax_details.show_au_backtax_prompt ? (
          <AusBackTaxesSection
            total_amount_to_au={props.aus_backtax_details.total_amount_to_au}
            au_backtax_amount={props.aus_backtax_details.au_backtax_amount}
            credit_creation_date={props.aus_backtax_details.credit_creation_date}
            opt_in_date={props.aus_backtax_details.opt_in_date}
            opted_in_to_au_backtax={props.aus_backtax_details.opted_in_to_au_backtax}
            legal_entity_name={props.aus_backtax_details.legal_entity_name}
            are_au_backtaxes_paid={props.aus_backtax_details.are_au_backtaxes_paid}
            au_backtaxes_paid_date={props.aus_backtax_details.au_backtaxes_paid_date}
          />
        ) : null}

        {/* The banner uses the same padding as every FormSection on this page (see
            components/ui/FormSection.tsx), so it lines up with the form fields below it and keeps an
            even gap on all four sides. The old `mb-12 px-8` left it flush against the tabs above and
            inset further than the content on mobile. */}
        {(errors?.base && errors.base.length > 0) || clientErrorMessage ? (
          <div className="p-4! md:p-8!">
            <Alert variant={errors?.status === "info" ? "info" : "danger"} role="status">
              {errors?.base?.[0] ?? clientErrorMessage?.message}
            </Alert>
          </div>
        ) : null}
        <FormSection
          header={
            <>
              <h2>Payout schedule</h2>
              <p>
                Payouts will only happen on your chosen schedule once the minimum balance of{" "}
                {formattedMinimumPayoutThreshold} is reached.
              </p>
            </>
          }
        >
          <section className="flex flex-col gap-4">
            <Fieldset>
              <Label htmlFor="payout_frequency">Schedule</Label>
              <TypeSafeOptionSelect
                id="payout_frequency"
                name="Schedule"
                value={form.data.payout_frequency}
                onChange={(value) => form.setData("payout_frequency", value)}
                options={PAYOUT_FREQUENCIES.map((frequency) => ({
                  id: frequency,
                  label: frequency.charAt(0).toUpperCase() + frequency.slice(1),
                  disabled: frequency === "daily" && !props.payout_frequency_daily_supported,
                }))}
              />
              <FieldsetDescription>
                Daily payouts are only available for US users with eligible bank accounts and more than 4 previous
                payouts.
              </FieldsetDescription>
            </Fieldset>
            {form.data.payout_frequency === "daily" && props.payout_frequency_daily_supported ? (
              <Alert variant="info" role="status">
                <div>
                  Every day, your balance from the previous day will be sent to you via instant payouts, subject to a{" "}
                  <b>{props.instant_payout_fee_percent}% fee</b> — the same fee as a one-off instant payout.
                </div>
              </Alert>
            ) : null}
            {form.data.payout_frequency === "daily" && !props.payout_frequency_daily_supported && (
              <Alert variant="danger" role="status">
                <div>Your account is no longer eligible for daily payouts. Please update your schedule.</div>
              </Alert>
            )}
            <Fieldset state={payoutThresholdError ? "danger" : undefined}>
              <Label htmlFor="payout_threshold_cents">Minimum payout threshold</Label>
              <PriceInput
                id="payout_threshold_cents"
                currencyCode="usd"
                cents={form.data.payout_threshold_cents}
                disabled={props.is_form_disabled}
                onChange={(value) => form.setData("payout_threshold_cents", value)}
                onBlur={handlePayoutThresholdBlur}
                placeholder={formatPriceCentsWithoutCurrencySymbol("usd", props.minimum_payout_threshold_cents)}
                ariaLabel="Minimum payout threshold"
                hasError={!!payoutThresholdError}
              />
              <FieldsetDescription>
                The minimum payout threshold for {props.payout_country_name ?? "your country"} is{" "}
                {formattedMinimumPayoutThreshold}.
                {payoutThresholdBelowMinimum && !payoutThresholdEdited
                  ? " Until you enter a higher amount, your payouts use that minimum."
                  : null}
              </FieldsetDescription>
            </Fieldset>
            {isPayoutsPausedToggleLocked ? (
              <WithTooltip
                tip={
                  props.payouts_paused_by === "stripe"
                    ? "Your payouts have been paused by Stripe."
                    : props.payouts_paused_by === "admin"
                      ? "Your payouts have been paused by Gumroad."
                      : hold?.reason === "failed_payout"
                        ? "We paused payouts after a payout failed."
                        : hold?.reason === "chargeback_rate"
                          ? "We paused payouts because of your chargeback rate."
                          : props.payouts_paused_by === "system"
                            ? "Your payouts have been paused for a security review."
                            : null
                }
              >
                {payoutsPausedToggle}
              </WithTooltip>
            ) : (
              payoutsPausedToggle
            )}
          </section>
        </FormSection>

        {props.buyer_local_currency_enabled ? (
          <FormSection header={<h2>Product pages</h2>}>
            <Fieldset>
              <Switch
                checked={!form.data.disable_buyer_local_currency}
                onChange={(e) => form.setData("disable_buyer_local_currency", !e.target.checked)}
                aria-label="Show buyers their local currency on product pages"
                disabled={props.is_form_disabled}
                label="Show buyers their local currency on product pages"
              />
              <FieldsetDescription>
                {props.buyer_currency_clean_prices_enabled
                  ? "Buyers see prices in their local currency in place of your set price."
                  : "Buyers see an approximate price in their local currency in place of your set price."}{" "}
                {props.buyer_currency_charging_enabled
                  ? "When this is on, buyers can also choose the currency they pay in at checkout. Your earnings and payouts are unchanged."
                  : "Checkout still uses USD."}
              </FieldsetDescription>
            </Fieldset>
            {props.buyer_currency_charging_enabled && !form.data.disable_buyer_local_currency ? (
              <Fieldset>
                <Switch
                  checked={!form.data.disable_buyer_currency_rounding}
                  onChange={(e) => form.setData("disable_buyer_currency_rounding", !e.target.checked)}
                  aria-label={cleanPricesLabel}
                  disabled={props.is_form_disabled}
                  label={cleanPricesLabel}
                />
                <FieldsetDescription>
                  {props.buyer_currency_clean_prices_enabled
                    ? "A $9.99 product shows as €8.99 instead of €8.53. Your earnings from the sale stay the same whether the price is rounded up or down. Turn this off to show the exact converted amount."
                    : "Buyers charged in their own currency see the ending of the USD total rather than the exact converted amount: a $9.99 total shows €8.99 instead of €8.53, and a $10 total shows €9. When tax is added, the ending mirrored is the taxed total's, so a buyer paying in their own currency sees the same ending a buyer paying in USD would. Your earnings, taxes and payouts are unchanged — the difference is absorbed on our side."}
                </FieldsetDescription>
              </Fieldset>
            ) : null}
          </FormSection>
        ) : null}

        <FormSection
          header={
            <>
              <h2>Payout method</h2>
              <div>
                <a href="/help/article/260-your-payout-settings-page" target="_blank" rel="noreferrer">
                  Any questions about these payout settings?
                </a>
              </div>
            </>
          }
        >
          <section className="grid gap-8 mobile-app:gap-4">
            <Tabs variant="buttons" className="gap-4" role="radiogroup" aria-label="Payout method">
              {props.bank_account_details.show_bank_account ? (
                <>
                  <Tab key="bank" isSelected={selectedPayoutMethod === "bank"} asChild>
                    <Button
                      role="radio"
                      aria-checked={selectedPayoutMethod === "bank"}
                      onClick={() => updatePayoutMethod("bank")}
                      disabled={props.is_form_disabled}
                      className="items-start justify-start text-left"
                    >
                      <Bank className="size-5" />
                      <div>
                        <h4 className="font-bold">Bank Account</h4>
                      </div>
                    </Button>
                  </Tab>
                  {props.user.country_code === "US" ? (
                    <Tab key="card" isSelected={selectedPayoutMethod === "card"} asChild>
                      <Button
                        role="radio"
                        aria-checked={selectedPayoutMethod === "card"}
                        onClick={() => updatePayoutMethod("card")}
                        disabled={props.is_form_disabled}
                        className="items-start justify-start text-left"
                      >
                        <CreditCard className="size-5" />
                        <div>
                          <h4 className="font-bold">Debit Card</h4>
                        </div>
                      </Button>
                    </Tab>
                  ) : null}
                </>
              ) : null}
              {props.bank_account_details.show_paypal ? (
                <Tab key="paypal" isSelected={selectedPayoutMethod === "paypal"} asChild>
                  <Button
                    role="radio"
                    aria-checked={selectedPayoutMethod === "paypal"}
                    onClick={() => updatePayoutMethod("paypal")}
                    disabled={props.is_form_disabled}
                    className="items-start justify-start text-left"
                  >
                    <Paypal pack="brands" className="size-5" />
                    <div>
                      <h4 className="font-bold">PayPal</h4>
                    </div>
                  </Button>
                </Tab>
              ) : null}
              {props.user.country_code === "BR" || props.stripe_connect.has_connected_stripe ? (
                <Tab key="stripe" isSelected={selectedPayoutMethod === "stripe"} asChild>
                  <Button
                    role="radio"
                    aria-checked={selectedPayoutMethod === "stripe"}
                    onClick={() => updatePayoutMethod("stripe")}
                    disabled={props.is_form_disabled}
                    className="items-start justify-start text-left"
                  >
                    <Stripe pack="brands" className="size-5" />
                    <div>
                      <h4 className="font-bold">Connect to Stripe</h4>
                    </div>
                  </Button>
                </Tab>
              ) : null}
            </Tabs>
            {selectedPayoutMethod === "paypal" && props.user.is_charged_paypal_payout_fee ? (
              <Alert role="status" variant="info">
                PayPal payouts have a 2% payout fee.
              </Alert>
            ) : null}
            <FeeInfoDetails
              feeInfo={
                selectedPayoutMethod === "stripe"
                  ? props.fee_info.connect_account_fee_info
                  : props.fee_info.merchant_account_fee_info
              }
            />
            {countryChangeWarning ? (
              <Alert ref={countryChangeWarningRef} variant="warning" className="scroll-mt-4">
                <strong className="block">{countryChangeWarning}</strong>
                Enter your payout and personal details again. Then select <strong>Update settings</strong>.
              </Alert>
            ) : null}
            {selectedPayoutMethod === "bank" ? (
              <BankAccountSection
                // A saved country change resets the form's bank details to the props. Remounting sets the
                // new country's account type again and clears the bank inputs that are not controlled,
                // which otherwise keep showing digits the form no longer holds (gumroad-private#6228).
                key={props.user.country_code ?? ""}
                bankAccountDetails={props.bank_account_details}
                bankAccount={form.data.bank_account}
                updateBankAccount={updateBankAccount}
                isBlockedByStripeConnect={props.stripe_connect.blocks_managed_account}
                user={props.user}
                isFormDisabled={props.is_form_disabled}
                showNewBankAccount={showNewBankAccount}
                setShowNewBankAccount={setShowNewBankAccount}
                errorFieldNames={errorFieldNames}
              />
            ) : selectedPayoutMethod === "card" ? (
              <DebitCardSection
                isFormDisabled={props.is_form_disabled}
                isBlockedByStripeConnect={props.stripe_connect.blocks_managed_account}
                savedCard={props.bank_account_details.card}
                setDebitCard={setDebitCard}
              />
            ) : selectedPayoutMethod === "paypal" ? (
              <PayPalEmailSection
                canSetupBankPayouts={props.bank_account_details.show_bank_account}
                isFormDisabled={props.is_form_disabled}
                paypalEmailAddress={paypalEmailAddress}
                setPaypalEmailAddress={(value) => form.setData("payment_address", value)}
                hasConnectedStripe={props.stripe_connect.has_connected_stripe}
                updatePayoutMethod={updatePayoutMethod}
                errorFieldNames={errorFieldNames}
                user={props.user}
                countryName={props.payout_country_name}
              />
            ) : null}
            {selectedPayoutMethod === "stripe" ? (
              <StripeConnectSection stripeConnect={props.stripe_connect} isFormDisabled={props.is_form_disabled} />
            ) : null}
            {showAccountDetails ? (
              <AccountDetailsSection
                user={props.user}
                complianceInfo={form.data.user}
                updateComplianceInfo={updateComplianceInfo}
                minDobYear={props.min_dob_year}
                isFormDisabled={props.is_form_disabled}
                countries={props.countries}
                personCountries={props.person_countries}
                representativeCountries={props.representative_countries}
                usBusinessTypes={props.us_business_types}
                uaeBusinessTypes={props.uae_business_types}
                indiaBusinessTypes={props.india_business_types}
                canadaBusinessTypes={props.canada_business_types}
                states={props.states}
                errorFieldNames={errorFieldNames}
                fieldErrorMessages={fieldErrorMessages}
                saveCounter={saveCounter}
                hasIdDocumentAlternative={hasIdDocumentAlternative}
              />
            ) : null}
          </section>
          {/* Not tied to the selected payout tab: the guardian requirement is a property of the
              seller, not of the rail they picked, and the presenter already decides who is asked.
              Gating it on a tab hid the form from exactly the sellers the payout gate blocks. */}
          <LegalGuardianSection
            legalGuardian={props.legal_guardian}
            sellerCountry={props.user.country_code}
            states={guardianStates}
            isFormDisabled={props.is_form_disabled}
            onSaved={refreshLegalGuardian}
          />
          {selectedPayoutMethod !== "stripe" && props.can_manage_beneficial_owners ? (
            <BeneficialOwnersSection
              countries={props.person_countries}
              states={props.states}
              defaultCountry={form.data.user.business_country ?? form.data.user.country}
              onIdDocumentAlternativeChange={setHasIdDocumentAlternativeFromOwners}
              minDobYear={props.min_dob_year}
              isFormDisabled={props.is_form_disabled}
            />
          ) : null}
        </FormSection>
        <FormSection
          header={
            <>
              <h2>PayPal</h2>
              <a href="/help/article/275-paypal-connect" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </>
          }
        >
          <p>
            Looking for PayPal Connect? It moved to <a href={Routes.checkout_form_path()}>Checkout settings</a> — it
            lets buyers pay with PayPal at checkout and is separate from how you receive payouts.
          </p>
        </FormSection>
        {props.saved_card ? (
          <CreditCardForm
            card={props.saved_card}
            can_remove={!props.is_form_disabled && !props.user.requires_credit_card}
            read_only={props.is_form_disabled}
          />
        ) : null}
      </form>
    </Layout>
  );
}
