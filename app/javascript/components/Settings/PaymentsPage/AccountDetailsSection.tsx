import { Eye, EyeSlash, Store, User as UserIcon } from "@boxicons/react";
import parsePhoneNumberFromString, { CountryCode } from "libphonenumber-js";
import * as React from "react";

import type { ComplianceInfo, FormFieldName, User } from "$app/types/payments";
import { cast } from "$app/utils/cast";
import {
  getIndividualTaxIdConfig,
  PERSONAL_ID_NUMBER_CONFIG,
  personalTaxIdError,
  type TaxIdConfig,
  usEntityWithForeignRepresentative,
  usesHongKongPassport,
} from "$app/utils/personalTaxId";
import { countryRequiresPostalCode } from "$app/utils/postalCodes";

import { Button } from "$app/components/Button";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Select } from "$app/components/ui/Select";
import { Tab, Tabs } from "$app/components/ui/Tabs";

type StateConfig = {
  states: { code: string; name: string }[];
  label: string;
  idSuffix: string;
};

type PrefectureConfig = {
  states: { value: string; label: string; kana: string }[];
  label: string;
  idSuffix: string;
};

// The longest reason Show.tsx sets beside a (Kanji) field; keep the two in step.
const LONGEST_FIELD_ERROR_MESSAGE = "Must include Japanese characters.";

// Stripe caps an address's line1 at 200 characters and rejects the save behind a message naming no
// field, so an over-long address looks accepted and never reaches the payout rail.
const STRIPE_LINE1_MAX_LENGTH = 200;

export const getBusinessTypes = (country: string | null, lists: Record<string, { code: string; name: string }[]>) =>
  (country ? lists[country] : null) ?? [
    { code: "llc", name: "LLC" },
    { code: "partnership", name: "Partnership" },
    { code: "profit", name: "Non Profit" },
    { code: "sole_proprietorship", name: "Sole Proprietorship" },
    { code: "corporation", name: "Corporation" },
  ];

const AccountDetailsSection = ({
  user,
  complianceInfo,
  updateComplianceInfo,
  isFormDisabled,
  minDobYear,
  countries,
  personCountries,
  representativeCountries,
  usBusinessTypes,
  uaeBusinessTypes,
  indiaBusinessTypes,
  canadaBusinessTypes,
  states,
  errorFieldNames,
  fieldErrorMessages = new Map(),
  saveCounter,
  hasIdDocumentAlternative = false,
}: {
  user: User;
  complianceInfo: ComplianceInfo;
  updateComplianceInfo: (newComplianceInfo: Partial<ComplianceInfo>) => void;
  isFormDisabled: boolean;
  minDobYear: number;
  countries: Record<string, string>;
  personCountries?: Record<string, string>;
  representativeCountries?: Record<string, string>;
  usBusinessTypes: { code: string; name: string }[];
  uaeBusinessTypes: { code: string; name: string }[];
  indiaBusinessTypes: { code: string; name: string }[];
  canadaBusinessTypes: { code: string; name: string }[];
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
  errorFieldNames: Set<FormFieldName>;
  fieldErrorMessages?: Map<FormFieldName, string>;
  saveCounter: number;
  hasIdDocumentAlternative?: boolean;
}) => {
  const uid = React.useId();
  const [isEditingIndividualTaxId, setIsEditingIndividualTaxId] = React.useState(false);
  const [isEditingBusinessTaxId, setIsEditingBusinessTaxId] = React.useState(false);
  const [individualTaxIdInput, setIndividualTaxIdInput] = React.useState("");
  const individualTaxIdValidationError = personalTaxIdError(complianceInfo, user, individualTaxIdInput);
  const [showIndividualTaxId, setShowIndividualTaxId] = React.useState(false);
  const [showBusinessTaxId, setShowBusinessTaxId] = React.useState(false);
  const [businessStateInputShown, setBusinessStateInputShown] = React.useState(false);
  const [individualStateInputShown, setIndividualStateInputShown] = React.useState(false);

  React.useEffect(() => {
    if (user.individual_tax_id_entered) {
      setIsEditingIndividualTaxId(false);
      setIndividualTaxIdInput("");
    }
    if (!user.individual_tax_id_entered && complianceInfo.clear_individual_tax_id) {
      updateComplianceInfo({ clear_individual_tax_id: false });
    }
    if (user.business_tax_id_entered) setIsEditingBusinessTaxId(false);
  }, [saveCounter]);

  React.useEffect(() => {
    if (!isEditingIndividualTaxId && complianceInfo.individual_tax_id) {
      updateComplianceInfo({ individual_tax_id: null });
    }
  }, [isEditingIndividualTaxId]);

  React.useEffect(() => {
    if (!isEditingBusinessTaxId && complianceInfo.business_tax_id) {
      updateComplianceInfo({ business_tax_id: null });
    }
  }, [isEditingBusinessTaxId]);

  const formatPhoneNumber = (phoneNumber: string, country_code: string | null): string => {
    const countryCode: CountryCode = cast<CountryCode>(country_code);
    return parsePhoneNumberFromString(phoneNumber, countryCode)?.format("E.164") ?? phoneNumber;
  };

  const getBusinessStateConfig = (): StateConfig | PrefectureConfig | null => {
    switch (complianceInfo.business_country) {
      case "US":
        return { states: states.us, label: "State", idSuffix: "business-state" };
      case "CA":
        return { states: states.ca, label: "Province", idSuffix: "business-province" };
      case "AU":
        return { states: states.au, label: "State", idSuffix: "business-state" };
      case "MX":
        return { states: states.mx, label: "State", idSuffix: "business-state" };
      case "AE":
        return { states: states.ae, label: "Province", idSuffix: "business-state" };
      case "IE":
        return { states: states.ir, label: "County", idSuffix: "business-county" };
      case "JP":
        return { states: states.jp, label: "Prefecture", idSuffix: "business-prefecture" };
      case "BR":
        return { states: states.br, label: "State", idSuffix: "business-state" };
      default:
        return null;
    }
  };

  const getIndividualStateConfig = (): StateConfig | PrefectureConfig | null => {
    switch (complianceInfo.country) {
      case "US":
        return { states: states.us, label: "State", idSuffix: "creator-state" };
      case "CA":
        return { states: states.ca, label: "Province", idSuffix: "creator-province" };
      case "AU":
        return { states: states.au, label: "State", idSuffix: "creator-state" };
      case "MX":
        return { states: states.mx, label: "State", idSuffix: "creator-state" };
      case "AE":
        return { states: states.ae, label: "Province", idSuffix: "creator-province" };
      case "IE":
        return { states: states.ir, label: "County", idSuffix: "creator-county" };
      case "BR":
        return { states: states.br, label: "State", idSuffix: "creator-state" };
      default:
        return null;
    }
  };

  const getBusinessTaxIdConfig = (): TaxIdConfig => {
    const configs: Record<string, { label: string; placeholder: string; minLength?: number; maxLength?: number }> = {
      US: {
        label: "Business Tax ID (EIN, or SSN for sole proprietors)",
        placeholder: "12-3456789",
        minLength: 9,
        maxLength: 10,
      },
      CA: { label: "Business Number (BN)", placeholder: "123456789" },
      AU: { label: "Australian Business Number (ABN)", placeholder: "12 123 456 789" },
      GB: { label: "Company Number (CRN)", placeholder: "12345678" },
      MX: { label: "Business RFC", placeholder: "12345678" },
    };

    const config = complianceInfo.business_country ? configs[complianceInfo.business_country] : null;
    return {
      label: config?.label ?? "Company tax ID",
      placeholder: config?.placeholder ?? "12345678",
      ...(config?.minLength != null && { minLength: config.minLength }),
      ...(config?.maxLength != null && { maxLength: config.maxLength }),
      idSuffix: "business-tax-id",
    };
  };

  const fieldErrorMessageId = (fieldName: FormFieldName) =>
    fieldErrorMessages.has(fieldName) ? `${uid}-${fieldName}-error` : undefined;
  // The slot always holds an invisible copy of the longest reason, so a reason appearing or clearing
  // never changes the field's height. Both share one grid cell, so a wrapped reason is still covered.
  const renderFieldErrorMessage = (fieldName: FormFieldName) => {
    const message = fieldErrorMessages.get(fieldName);
    return (
      <div className="grid">
        <FieldsetDescription aria-hidden="true" className="invisible col-start-1 row-start-1">
          {LONGEST_FIELD_ERROR_MESSAGE}
        </FieldsetDescription>
        {message ? (
          <FieldsetDescription id={`${uid}-${fieldName}-error`} className="col-start-1 row-start-1">
            {message}
          </FieldsetDescription>
        ) : null}
      </div>
    );
  };

  const isPrefectureConfig = (config: StateConfig | PrefectureConfig): config is PrefectureConfig =>
    "value" in (config.states[0] || {});

  const renderStateSelect = (
    config: StateConfig | PrefectureConfig,
    value: string | null,
    onChange: (value: string) => void,
    fieldName: FormFieldName,
  ): React.ReactNode => {
    if (isPrefectureConfig(config)) {
      return (
        <Fieldset state={errorFieldNames.has(fieldName) ? "danger" : undefined}>
          <FieldsetTitle>
            <Label htmlFor={`${uid}-${config.idSuffix}`}>{config.label}</Label>
          </FieldsetTitle>
          <Select
            id={`${uid}-${config.idSuffix}`}
            required={complianceInfo.is_business}
            disabled={isFormDisabled}
            aria-invalid={errorFieldNames.has(fieldName)}
            value={value || ""}
            onChange={(evt) => onChange(evt.target.value)}
          >
            <option value="" disabled>
              {config.label}
            </option>
            {config.states.map((prefecture) => (
              <option key={prefecture.value} value={prefecture.value}>
                {prefecture.label}
              </option>
            ))}
          </Select>
        </Fieldset>
      );
    }

    return (
      <Fieldset state={errorFieldNames.has(fieldName) ? "danger" : undefined}>
        <FieldsetTitle>
          <Label htmlFor={`${uid}-${config.idSuffix}`}>{config.label}</Label>
        </FieldsetTitle>
        <Select
          id={`${uid}-${config.idSuffix}`}
          required={complianceInfo.is_business}
          disabled={isFormDisabled}
          aria-invalid={errorFieldNames.has(fieldName)}
          value={value || ""}
          onChange={(evt) => onChange(evt.target.value)}
        >
          <option value="" disabled>
            {config.label}
          </option>
          {config.states.map((state) => (
            <option key={state.code} value={state.code}>
              {state.name}
            </option>
          ))}
        </Select>
      </Fieldset>
    );
  };

  const renderStateInput = (
    value: string | null,
    onChange: (value: string) => void,
    fieldName: FormFieldName,
    idSuffix: string,
  ): React.ReactNode => (
    <Fieldset state={errorFieldNames.has(fieldName) ? "danger" : undefined}>
      <FieldsetTitle>
        <Label htmlFor={`${uid}-${idSuffix}`}>State / region</Label>
      </FieldsetTitle>
      <Input
        id={`${uid}-${idSuffix}`}
        type="text"
        value={value || ""}
        disabled={isFormDisabled}
        aria-invalid={errorFieldNames.has(fieldName)}
        onChange={(evt) => onChange(evt.target.value)}
      />
    </Fieldset>
  );

  const getMaskedValue = (placeholder: string, lastFour: string | null, showLastFour: boolean): string => {
    const fullyMasked = placeholder.replace(/[a-zA-Z0-9]/gu, "\u2022");
    if (!showLastFour || !lastFour) return fullyMasked;
    // Fill the rightmost digit slots so separators, like the CNIC's 5-7-1 dashes, stay in place.
    // A saved last four can carry its own dash ("78-9"); the mask already has it.
    const shown = lastFour.replace(/[^a-zA-Z0-9]/gu, "");
    const chars = [...fullyMasked];
    let remaining = shown.length;
    for (let i = chars.length - 1; i >= 0 && remaining > 0; i--) {
      if (chars[i] === "\u2022") chars[i] = shown[--remaining] ?? "";
    }
    return chars.join("");
  };

  const businessTypes = getBusinessTypes(complianceInfo.business_country, {
    US: usBusinessTypes,
    AE: uaeBusinessTypes,
    IN: indiaBusinessTypes,
    CA: canadaBusinessTypes,
  });
  const hasUnsupportedBusinessType =
    Boolean(complianceInfo.business_type) && !businessTypes.some(({ code }) => code === complianceInfo.business_type);
  const selectedBusinessType = businessTypes.some(({ code }) => code === complianceInfo.business_type)
    ? complianceInfo.business_type
    : "";
  const businessStateConfig = getBusinessStateConfig();
  const individualStateConfig = getIndividualStateConfig();
  if (
    !businessStateInputShown &&
    (user.has_outstanding_business_state_requirement || Boolean(complianceInfo.business_state))
  ) {
    setBusinessStateInputShown(true);
  }
  if (!individualStateInputShown && (user.has_outstanding_state_requirement || Boolean(complianceInfo.state))) {
    setIndividualStateInputShown(true);
  }
  const showBusinessStateInput = !businessStateConfig && businessStateInputShown;
  const showIndividualStateInput = !individualStateConfig && individualStateInputShown;
  const businessTaxIdConfig = getBusinessTaxIdConfig();
  const individualTaxIdConfig = getIndividualTaxIdConfig(complianceInfo, user);

  const showAccountTypeSection = complianceInfo.is_business
    ? complianceInfo.business_country !== "AE"
    : complianceInfo.country !== "AE";

  // Stripe's requirement set decides when it wants individual.nationality, so the field cannot
  // be gated on the four countries it used to be hardcoded to — those keep showing it.
  const hongKongPassport = usesHongKongPassport(complianceInfo);
  const showNationalityField =
    hongKongPassport ||
    user.has_outstanding_nationality_requirement ||
    user.country_code === "AE" ||
    user.country_code === "SG" ||
    user.country_code === "PK" ||
    user.country_code === "BD";

  const needsIndividualTaxId =
    (complianceInfo.is_business &&
      complianceInfo.business_country !== null &&
      user.individual_tax_id_needed_countries.includes(complianceInfo.business_country)) ||
    (complianceInfo.country !== null && user.individual_tax_id_needed_countries.includes(complianceInfo.country));

  // Stripe currently requires the full 9-digit SSN (individual.id_number) but we only hold the
  // last 4, so the sync job can never clear the requirement — the masked "done" display would
  // strand the seller. Force the input open with an explanation instead. Gated on the OUTSTANDING
  // requirement (not need_full_ssn, which is ever-requested) so sellers who satisfied an old
  // request another way aren't forced to re-enter an SSN Stripe no longer wants. Stripe's
  // requirement follows the account country — business_country for businesses (same rule as the
  // Peru DNI check).
  const ssnRequirementCountry = complianceInfo.is_business ? complianceInfo.business_country : complianceInfo.country;
  // A US company can have a representative who lives elsewhere, and Stripe matches `id_number`
  // against the ACCOUNT country — so that seller has no number Stripe would accept and cannot clear
  // a required 9-digit field. Stripe's declared alternative for this account is a verification
  // document, so the field must stay optional for them while the requirement is open.
  const ssnBlockApplies =
    user.has_outstanding_full_ssn_requirement &&
    ssnRequirementCountry === "US" &&
    !usEntityWithForeignRepresentative(complianceInfo);
  const mustReenterFullSsn = ssnBlockApplies && user.individual_tax_id_is_last_four;
  // The page rejects a blank id_number while that requirement is open, so the hint must not invite one.
  const blankIndividualTaxIdRejected =
    ssnBlockApplies && (user.individual_tax_id_is_last_four || !user.individual_tax_id_entered);

  // A Hong Kong company's foreign representative types the passport number before the country that
  // issued it, so the issuing country renders after the number instead of above it.
  const issuingCountryField = showNationalityField ? (
    <Fieldset state={errorFieldNames.has("nationality") ? "danger" : undefined}>
      <FieldsetTitle>
        <Label htmlFor={`${uid}-nationality`}>{hongKongPassport ? "Passport issuing country" : "Nationality"}</Label>
      </FieldsetTitle>
      {/* No wrapper div: a plain block around the Select keeps its `inline-grid`
          root at content width, so the control renders narrower than the fields
          beside it. As a direct child of the flex column it stretches like they do. */}
      <Select
        id={`${uid}-nationality`}
        disabled={isFormDisabled}
        aria-invalid={errorFieldNames.has("nationality")}
        aria-describedby={`${uid}-nationality-note`}
        value={complianceInfo.nationality || ""}
        onChange={(evt) => updateComplianceInfo({ nationality: evt.target.value })}
      >
        <option value="" disabled>
          Select country
        </option>
        {Object.entries(personCountries ?? countries).map(([code, name]) => (
          <option key={code} value={code} disabled={name.includes("(not supported)")}>
            {name}
          </option>
        ))}
      </Select>
      <FieldsetDescription id={`${uid}-nationality-note`}>
        {hongKongPassport
          ? "Nationals of Cuba, Iran, North Korea and Syria cannot be verified, so those countries are not listed."
          : "Nationals of Cuba, Iran, North Korea and Syria cannot be verified, so their nationalities are not listed."}
      </FieldsetDescription>
    </Fieldset>
  ) : null;

  return (
    <section className="grid gap-8 mobile-app:gap-4">
      {showAccountTypeSection ? (
        <section>
          <Fieldset>
            <FieldsetTitle>
              <Label>Account type</Label>
              <a href="/help/article/260-your-payout-settings-page" target="_blank" rel="noreferrer">
                What type of account should I choose?
              </a>
            </FieldsetTitle>
          </Fieldset>
          <Tabs
            variant="buttons"
            className="grid-cols-1 gap-4 sm:grid-cols-2"
            role="radiogroup"
            aria-label="Account type"
          >
            <Tab key="individual" isSelected={!complianceInfo.is_business} asChild>
              <Button
                role="radio"
                aria-checked={!complianceInfo.is_business}
                onClick={() => updateComplianceInfo({ is_business: false })}
                disabled={isFormDisabled}
                className="items-start justify-start text-left"
              >
                <UserIcon className="size-5" />
                <div>
                  <h4 className="font-bold">Individual</h4>
                  When you are selling as yourself
                </div>
              </Button>
            </Tab>
            <Tab key="business" isSelected={complianceInfo.is_business} asChild>
              <Button
                role="radio"
                aria-checked={complianceInfo.is_business}
                onClick={() =>
                  updateComplianceInfo({
                    is_business: true,
                    business_country: complianceInfo.business_country ?? complianceInfo.country,
                  })
                }
                disabled={isFormDisabled}
                className="items-start justify-start text-left"
              >
                <Store className="size-5" />
                <div>
                  <h4 className="font-bold">Business</h4>
                  When you are selling as a business
                </div>
              </Button>
            </Tab>
          </Tabs>
        </section>
      ) : null}
      {complianceInfo.is_business ? (
        <section className="grid gap-8 mobile-app:gap-4">
          <div
            className="mobile-app:gap-y-4!"
            style={{
              display: "grid",
              gap: "var(--spacer-5)",
              gridTemplateColumns: "repeat(auto-fit, minmax(var(--dynamic-grid), 1fr))",
            }}
          >
            <Fieldset state={errorFieldNames.has("business_name") ? "danger" : undefined}>
              <FieldsetTitle>
                <Label htmlFor={`${uid}-business-legal-name`}>
                  {complianceInfo.business_country === "JP" ? "Legal business name (Romaji)" : "Legal business name"}
                </Label>
              </FieldsetTitle>
              <Input
                id={`${uid}-business-legal-name`}
                required={complianceInfo.is_business}
                value={complianceInfo.business_name || ""}
                disabled={isFormDisabled}
                aria-invalid={errorFieldNames.has("business_name")}
                onChange={(evt) => updateComplianceInfo({ business_name: evt.target.value })}
              />
            </Fieldset>
            <Fieldset state={errorFieldNames.has("business_type") ? "danger" : undefined}>
              <FieldsetTitle>
                <Label htmlFor={`${uid}-business-type`}>Type</Label>
              </FieldsetTitle>
              <Select
                id={`${uid}-business-type`}
                value={selectedBusinessType || ""}
                disabled={isFormDisabled}
                required={complianceInfo.is_business}
                aria-invalid={errorFieldNames.has("business_type")}
                onChange={(evt) => updateComplianceInfo({ business_type: evt.target.value })}
              >
                <option value="" disabled>
                  Select a type
                </option>
                {businessTypes.map(({ code, name }) => (
                  <option key={code} value={code}>
                    {name}
                  </option>
                ))}
              </Select>
              {hasUnsupportedBusinessType ? (
                <FieldsetDescription>
                  Your saved type is no longer offered. Choose a new one before saving.
                </FieldsetDescription>
              ) : null}
            </Fieldset>
          </div>
          {complianceInfo.business_country === "JP" ? (
            <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
              <Fieldset state={errorFieldNames.has("business_name_kanji") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-business-name-kanji`}>Business Name (Kanji)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-business-name-kanji`}
                  type="text"
                  value={complianceInfo.business_name_kanji || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("business_name_kanji")}
                  aria-describedby={fieldErrorMessageId("business_name_kanji")}
                  required
                  onChange={(evt) => updateComplianceInfo({ business_name_kanji: evt.target.value })}
                />
                {renderFieldErrorMessage("business_name_kanji")}
              </Fieldset>
              <Fieldset state={errorFieldNames.has("business_name_kana") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-business-name-kana`}>Legal Business Name (Kana)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-business-name-kana`}
                  type="text"
                  placeholder="カタカナ"
                  value={complianceInfo.business_name_kana || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("business_name_kana")}
                  required
                  onChange={(evt) => updateComplianceInfo({ business_name_kana: evt.target.value })}
                />
              </Fieldset>
            </div>
          ) : null}
          {complianceInfo.business_country === "JP" ? (
            <>
              <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col md:items-end mobile-app:gap-y-4">
                <Fieldset state={errorFieldNames.has("business_building_number") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-business-building-number`}>Block / Building number</Label>
                  </FieldsetTitle>
                  <Input
                    id={`${uid}-business-building-number`}
                    type="text"
                    maxLength={STRIPE_LINE1_MAX_LENGTH}
                    placeholder="1-1"
                    value={complianceInfo.business_building_number || ""}
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("business_building_number")}
                    required
                    onChange={(evt) => updateComplianceInfo({ business_building_number: evt.target.value })}
                  />
                </Fieldset>
                <Fieldset state={errorFieldNames.has("business_building_number_kana") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-business-building-number-kana`}>Block / Building number (Kana)</Label>
                  </FieldsetTitle>
                  <Input
                    id={`${uid}-business-building-number-kana`}
                    type="text"
                    maxLength={STRIPE_LINE1_MAX_LENGTH}
                    placeholder="イチノイチ"
                    value={complianceInfo.business_building_number_kana || ""}
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("business_building_number_kana")}
                    required
                    onChange={(evt) => updateComplianceInfo({ business_building_number_kana: evt.target.value })}
                  />
                </Fieldset>
              </div>
              <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
                <Fieldset state={errorFieldNames.has("business_street_address_kanji") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-business-street-address-kanji`}>Business town/Cho-me (Kanji)</Label>
                  </FieldsetTitle>
                  <Input
                    id={`${uid}-business-street-address-kanji`}
                    type="text"
                    placeholder="千代田"
                    value={complianceInfo.business_street_address_kanji || ""}
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("business_street_address_kanji")}
                    aria-describedby={fieldErrorMessageId("business_street_address_kanji")}
                    required
                    onChange={(evt) => updateComplianceInfo({ business_street_address_kanji: evt.target.value })}
                  />
                  {renderFieldErrorMessage("business_street_address_kanji")}
                </Fieldset>
                <Fieldset state={errorFieldNames.has("business_street_address_kana") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-business-street-address-kana`}>Business town/Cho-me (Kana)</Label>
                  </FieldsetTitle>
                  <Input
                    id={`${uid}-business-street-address-kana`}
                    type="text"
                    placeholder="チヨダ"
                    value={complianceInfo.business_street_address_kana || ""}
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("business_street_address_kana")}
                    required
                    onChange={(evt) => updateComplianceInfo({ business_street_address_kana: evt.target.value })}
                  />
                </Fieldset>
              </div>
              <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
                <Fieldset state={errorFieldNames.has("business_city") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-business-city-kanji`}>Business city/Ward (Kanji)</Label>
                  </FieldsetTitle>
                  <Input
                    id={`${uid}-business-city-kanji`}
                    type="text"
                    placeholder="千代田区"
                    value={complianceInfo.business_city || ""}
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("business_city")}
                    aria-describedby={fieldErrorMessageId("business_city")}
                    required
                    onChange={(evt) => updateComplianceInfo({ business_city: evt.target.value })}
                  />
                  {renderFieldErrorMessage("business_city")}
                </Fieldset>
                <Fieldset state={errorFieldNames.has("business_city_kana") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-business-city-kana`}>Business city/Ward (Kana)</Label>
                  </FieldsetTitle>
                  <Input
                    id={`${uid}-business-city-kana`}
                    type="text"
                    placeholder="チヨダク"
                    value={complianceInfo.business_city_kana || ""}
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("business_city_kana")}
                    required
                    onChange={(evt) => updateComplianceInfo({ business_city_kana: evt.target.value })}
                  />
                </Fieldset>
              </div>
            </>
          ) : (
            <Fieldset state={errorFieldNames.has("business_street_address") ? "danger" : undefined}>
              <FieldsetTitle>
                <Label htmlFor={`${uid}-business-street-address`}>Address</Label>
              </FieldsetTitle>
              <Input
                id={`${uid}-business-street-address`}
                maxLength={STRIPE_LINE1_MAX_LENGTH}
                placeholder="123 smith street"
                value={complianceInfo.business_street_address || ""}
                disabled={isFormDisabled}
                aria-invalid={errorFieldNames.has("business_street_address")}
                onChange={(evt) => updateComplianceInfo({ business_street_address: evt.target.value })}
              />
            </Fieldset>
          )}
          <div
            className="mobile-app:gap-y-4!"
            style={{
              display: "grid",
              gap: "var(--spacer-5)",
              gridTemplateColumns: "repeat(auto-fit, minmax(var(--dynamic-grid), 1fr))",
            }}
          >
            {complianceInfo.business_country === "JP" ? null : (
              <Fieldset state={errorFieldNames.has("business_city") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-business-city`}>City</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-business-city`}
                  placeholder="Springfield"
                  value={complianceInfo.business_city || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("business_city")}
                  onChange={(evt) => updateComplianceInfo({ business_city: evt.target.value })}
                />
              </Fieldset>
            )}
            {businessStateConfig
              ? renderStateSelect(
                  businessStateConfig,
                  complianceInfo.business_state,
                  (value) => updateComplianceInfo({ business_state: value }),
                  "business_state",
                )
              : showBusinessStateInput
                ? renderStateInput(
                    complianceInfo.business_state,
                    (value) => updateComplianceInfo({ business_state: value }),
                    "business_state",
                    "business-state",
                  )
                : null}
            {countryRequiresPostalCode(complianceInfo.business_country) ? (
              <Fieldset state={errorFieldNames.has("business_zip_code") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-business-zip-code`}>
                    {complianceInfo.business_country === "US" ? "ZIP code" : "Postal code"}
                  </Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-business-zip-code`}
                  placeholder="12345"
                  required={complianceInfo.is_business}
                  value={complianceInfo.business_zip_code || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("business_zip_code")}
                  onChange={(evt) => updateComplianceInfo({ business_zip_code: evt.target.value })}
                />
              </Fieldset>
            ) : null}
          </div>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-business-country`}>Country</Label>
            </FieldsetTitle>
            <Select
              id={`${uid}-business-country`}
              value={complianceInfo.business_country || ""}
              disabled={isFormDisabled}
              required={complianceInfo.is_business}
              onChange={(evt) => updateComplianceInfo({ updated_country_code: evt.target.value })}
            >
              {Object.entries(countries).map(([code, name]) => (
                <option key={code} value={code} disabled={name.includes("(not supported)")}>
                  {name}
                </option>
              ))}
            </Select>
          </Fieldset>
          <Fieldset state={errorFieldNames.has("business_phone") ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-business-phone-number`}>Business phone number</Label>
            </FieldsetTitle>
            <Input
              id={`${uid}-business-phone-number`}
              type="tel"
              placeholder="555-555-5555"
              required={complianceInfo.is_business}
              value={complianceInfo.business_phone || ""}
              disabled={isFormDisabled}
              aria-invalid={errorFieldNames.has("business_phone")}
              onChange={(evt) =>
                updateComplianceInfo({
                  business_phone: formatPhoneNumber(evt.target.value, complianceInfo.business_country),
                })
              }
            />
          </Fieldset>
          {user.country_supports_native_payouts || complianceInfo.business_country === "AE" ? (
            <Fieldset state={errorFieldNames.has("business_tax_id") ? "danger" : undefined}>
              <FieldsetTitle>
                <Label htmlFor={`${uid}-${businessTaxIdConfig.idSuffix}`}>{businessTaxIdConfig.label}</Label>
                {complianceInfo.business_country === "US" ? (
                  <div className="small">
                    <a href="/help/article/260-your-payout-settings-page" target="_blank" rel="noreferrer">
                      I'm not sure what my Tax ID is.
                    </a>
                  </div>
                ) : null}
              </FieldsetTitle>
              {user.business_tax_id_entered && !isEditingBusinessTaxId ? (
                <div className="flex flex-col gap-2">
                  <div className="flex items-center gap-2">
                    <Input
                      id={`${uid}-${businessTaxIdConfig.idSuffix}`}
                      type="text"
                      value={getMaskedValue(
                        businessTaxIdConfig.placeholder,
                        user.business_tax_id_last_four,
                        showBusinessTaxId,
                      )}
                      disabled
                      readOnly
                    />
                    {user.business_tax_id_last_four ? (
                      <button
                        type="button"
                        className="border-none bg-transparent p-0 text-muted hover:text-primary"
                        onClick={() => setShowBusinessTaxId(!showBusinessTaxId)}
                        aria-label={showBusinessTaxId ? "Hide tax ID" : "Show last 4 digits"}
                      >
                        {showBusinessTaxId ? <EyeSlash className="size-5" /> : <Eye className="size-5" />}
                      </button>
                    ) : null}
                  </div>
                  <LinkButton
                    className="self-start text-sm"
                    onClick={() => setIsEditingBusinessTaxId(true)}
                    disabled={isFormDisabled}
                  >
                    Change
                  </LinkButton>
                </div>
              ) : (
                <Input
                  id={`${uid}-${businessTaxIdConfig.idSuffix}`}
                  type="text"
                  inputMode={complianceInfo.business_country === "US" ? "numeric" : undefined}
                  placeholder={businessTaxIdConfig.placeholder}
                  minLength={businessTaxIdConfig.minLength}
                  maxLength={businessTaxIdConfig.maxLength}
                  required={complianceInfo.is_business}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("business_tax_id")}
                  onChange={(evt) => updateComplianceInfo({ business_tax_id: evt.target.value })}
                />
              )}
            </Fieldset>
          ) : null}
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-personal-address-is-business-address`}>
                <Checkbox
                  id={`${uid}-personal-address-is-business-address`}
                  disabled={isFormDisabled}
                  onChange={(e) =>
                    e.target.checked &&
                    updateComplianceInfo({
                      street_address: complianceInfo.business_street_address,
                      city: complianceInfo.business_city,
                      state: complianceInfo.business_state,
                      zip_code: complianceInfo.business_zip_code,
                    })
                  }
                />
                Same as business
              </Label>
            </FieldsetTitle>
          </Fieldset>
        </section>
      ) : null}
      <section className="grid gap-8 mobile-app:gap-4">
        <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
          <Fieldset state={errorFieldNames.has("first_name") ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-creator-first-name`}>First name</Label>
            </FieldsetTitle>
            <Input
              id={`${uid}-creator-first-name`}
              type="text"
              value={complianceInfo.first_name || ""}
              disabled={isFormDisabled}
              aria-invalid={errorFieldNames.has("first_name")}
              required
              onChange={(evt) => updateComplianceInfo({ first_name: evt.target.value })}
            />
            <FieldsetDescription>Include your middle name if it appears on your ID.</FieldsetDescription>
          </Fieldset>
          <Fieldset state={errorFieldNames.has("last_name") ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-creator-last-name`}>Last name</Label>
            </FieldsetTitle>
            <Input
              id={`${uid}-creator-last-name`}
              type="text"
              value={complianceInfo.last_name || ""}
              disabled={isFormDisabled}
              aria-invalid={errorFieldNames.has("last_name")}
              required
              onChange={(evt) => updateComplianceInfo({ last_name: evt.target.value })}
            />
          </Fieldset>
        </div>
        {complianceInfo.country === "JP" ? (
          <>
            <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
              <Fieldset state={errorFieldNames.has("first_name_kanji") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-first-name-kanji`}>First name / 名 (Kanji)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-first-name-kanji`}
                  type="text"
                  placeholder="太郎"
                  value={complianceInfo.first_name_kanji || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("first_name_kanji")}
                  aria-describedby={fieldErrorMessageId("first_name_kanji")}
                  required
                  onChange={(evt) => updateComplianceInfo({ first_name_kanji: evt.target.value })}
                />
                {renderFieldErrorMessage("first_name_kanji")}
              </Fieldset>
              <Fieldset state={errorFieldNames.has("last_name_kanji") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-last-name-kanji`}>Last name / 姓 (Kanji)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-last-name-kanji`}
                  type="text"
                  placeholder="山田"
                  value={complianceInfo.last_name_kanji || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("last_name_kanji")}
                  aria-describedby={fieldErrorMessageId("last_name_kanji")}
                  required
                  onChange={(evt) => updateComplianceInfo({ last_name_kanji: evt.target.value })}
                />
                {renderFieldErrorMessage("last_name_kanji")}
              </Fieldset>
            </div>
            <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
              <Fieldset state={errorFieldNames.has("first_name_kana") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-first-name-kana`}>First name / メイ (Kana)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-first-name-kana`}
                  type="text"
                  placeholder="タロウ"
                  value={complianceInfo.first_name_kana || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("first_name_kana")}
                  required
                  onChange={(evt) => updateComplianceInfo({ first_name_kana: evt.target.value })}
                />
              </Fieldset>
              <Fieldset state={errorFieldNames.has("last_name_kana") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-last-name-kana`}>Last name / セイ (Kana)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-last-name-kana`}
                  type="text"
                  placeholder="ヤマダ"
                  value={complianceInfo.last_name_kana || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("last_name_kana")}
                  required
                  onChange={(evt) => updateComplianceInfo({ last_name_kana: evt.target.value })}
                />
              </Fieldset>
            </div>
          </>
        ) : null}
        {complianceInfo.country === "JP" ? (
          <>
            <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col md:items-end mobile-app:gap-y-4">
              <Fieldset state={errorFieldNames.has("building_number") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-building-number`}>Block / Building number</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-building-number`}
                  type="text"
                  maxLength={STRIPE_LINE1_MAX_LENGTH}
                  placeholder="1-1"
                  value={complianceInfo.building_number || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("building_number")}
                  required
                  onChange={(evt) => updateComplianceInfo({ building_number: evt.target.value })}
                />
              </Fieldset>
              <Fieldset state={errorFieldNames.has("building_number_kana") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-building-number-kana`}>Block / Building number (Kana)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-building-number-kana`}
                  type="text"
                  maxLength={STRIPE_LINE1_MAX_LENGTH}
                  placeholder="イチノイチ"
                  value={complianceInfo.building_number_kana || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("building_number_kana")}
                  required
                  onChange={(evt) => updateComplianceInfo({ building_number_kana: evt.target.value })}
                />
              </Fieldset>
            </div>
            <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
              <Fieldset state={errorFieldNames.has("street_address_kanji") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-street-address-kanji`}>Town/Cho-me (Kanji)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-street-address-kanji`}
                  type="text"
                  placeholder="千代田"
                  value={complianceInfo.street_address_kanji || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("street_address_kanji")}
                  aria-describedby={fieldErrorMessageId("street_address_kanji")}
                  required
                  onChange={(evt) => updateComplianceInfo({ street_address_kanji: evt.target.value })}
                />
                {renderFieldErrorMessage("street_address_kanji")}
              </Fieldset>
              <Fieldset state={errorFieldNames.has("street_address_kana") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-street-address-kana`}>Town/Cho-me (Kana)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-street-address-kana`}
                  type="text"
                  placeholder="チヨダ"
                  value={complianceInfo.street_address_kana || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("street_address_kana")}
                  required
                  onChange={(evt) => updateComplianceInfo({ street_address_kana: evt.target.value })}
                />
              </Fieldset>
            </div>
            <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
              <Fieldset state={errorFieldNames.has("city") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-city-kanji`}>City/Ward (Kanji)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-city-kanji`}
                  type="text"
                  placeholder="千代田区"
                  value={complianceInfo.city || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("city")}
                  aria-describedby={fieldErrorMessageId("city")}
                  required
                  onChange={(evt) => updateComplianceInfo({ city: evt.target.value })}
                />
                {renderFieldErrorMessage("city")}
              </Fieldset>
              <Fieldset state={errorFieldNames.has("city_kana") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-creator-city-kana`}>City/Ward (Kana)</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-creator-city-kana`}
                  type="text"
                  placeholder="チヨダク"
                  value={complianceInfo.city_kana || ""}
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("city_kana")}
                  required
                  onChange={(evt) => updateComplianceInfo({ city_kana: evt.target.value })}
                />
              </Fieldset>
            </div>
          </>
        ) : (
          <Fieldset state={errorFieldNames.has("street_address") ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-creator-street-address`}>Address</Label>
            </FieldsetTitle>
            <Input
              id={`${uid}-creator-street-address`}
              type="text"
              maxLength={STRIPE_LINE1_MAX_LENGTH}
              required
              value={complianceInfo.street_address || ""}
              disabled={isFormDisabled}
              aria-invalid={errorFieldNames.has("street_address")}
              onChange={(evt) => updateComplianceInfo({ street_address: evt.target.value })}
            />
          </Fieldset>
        )}
      </section>
      {complianceInfo.country === "JP" ? (
        <div
          className="mobile-app:gap-y-4!"
          style={{
            display: "grid",
            gap: "var(--spacer-5)",
            gridTemplateColumns: "repeat(auto-fit, minmax(var(--dynamic-grid), 1fr))",
          }}
        >
          <Fieldset state={errorFieldNames.has("state") ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-creator-prefecture`}>Prefecture</Label>
            </FieldsetTitle>
            <Select
              id={`${uid}-creator-prefecture`}
              required
              disabled={isFormDisabled}
              aria-invalid={errorFieldNames.has("state")}
              value={complianceInfo.state || ""}
              onChange={(evt) => updateComplianceInfo({ state: evt.target.value })}
            >
              <option value="" disabled>
                Prefecture
              </option>
              {states.jp.map((prefecture) => (
                <option key={prefecture.value} value={prefecture.value}>
                  {prefecture.label}
                </option>
              ))}
            </Select>
          </Fieldset>
          <Fieldset state={errorFieldNames.has("zip_code") ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-creator-zip-code`}>Postal code</Label>
            </FieldsetTitle>
            <Input
              id={`${uid}-creator-zip-code`}
              type="text"
              placeholder="100-0000"
              value={complianceInfo.zip_code || ""}
              disabled={isFormDisabled}
              aria-invalid={errorFieldNames.has("zip_code")}
              required
              onChange={(evt) => updateComplianceInfo({ zip_code: evt.target.value })}
            />
          </Fieldset>
        </div>
      ) : (
        <div
          className="mobile-app:gap-y-4!"
          style={{
            display: "grid",
            gap: "var(--spacer-5)",
            gridTemplateColumns: "repeat(auto-fit, minmax(var(--dynamic-grid), 1fr))",
          }}
        >
          <Fieldset state={errorFieldNames.has("city") ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-creator-city`}>City</Label>
            </FieldsetTitle>
            <Input
              id={`${uid}-creator-city`}
              type="text"
              value={complianceInfo.city || ""}
              disabled={isFormDisabled}
              aria-invalid={errorFieldNames.has("city")}
              required
              onChange={(evt) => updateComplianceInfo({ city: evt.target.value })}
            />
          </Fieldset>
          {individualStateConfig
            ? renderStateSelect(
                individualStateConfig,
                complianceInfo.state,
                (value) => updateComplianceInfo({ state: value }),
                "state",
              )
            : showIndividualStateInput
              ? renderStateInput(
                  complianceInfo.state,
                  (value) => updateComplianceInfo({ state: value }),
                  "state",
                  "creator-state",
                )
              : null}
          {countryRequiresPostalCode(complianceInfo.country) ? (
            <Fieldset state={errorFieldNames.has("zip_code") ? "danger" : undefined}>
              <FieldsetTitle>
                <Label htmlFor={`${uid}-creator-zip-code`}>
                  {complianceInfo.country === "US" ? "ZIP code" : "Postal code"}
                </Label>
              </FieldsetTitle>
              <Input
                id={`${uid}-creator-zip-code`}
                type="text"
                value={complianceInfo.zip_code || ""}
                disabled={isFormDisabled}
                aria-invalid={errorFieldNames.has("zip_code")}
                required
                onChange={(evt) => updateComplianceInfo({ zip_code: evt.target.value })}
              />
            </Fieldset>
          ) : null}
        </div>
      )}
      <Fieldset>
        <FieldsetTitle>
          <Label htmlFor={`${uid}-creator-country`}>Country</Label>
        </FieldsetTitle>
        <Select
          id={`${uid}-creator-country`}
          disabled={isFormDisabled}
          value={complianceInfo.country || ""}
          onChange={(evt) =>
            updateComplianceInfo(
              complianceInfo.is_business ? { country: evt.target.value } : { updated_country_code: evt.target.value },
            )
          }
        >
          {Object.entries(complianceInfo.is_business ? (representativeCountries ?? countries) : countries).map(
            ([code, name]) => (
              <option key={code} value={code} disabled={name.includes("(not supported)")}>
                {name}
              </option>
            ),
          )}
        </Select>
      </Fieldset>
      <Fieldset state={errorFieldNames.has("phone") ? "danger" : undefined}>
        <FieldsetTitle>
          <Label htmlFor={`${uid}-creator-phone`}>Phone number</Label>
        </FieldsetTitle>
        <Input
          id={`${uid}-creator-phone`}
          type="tel"
          value={complianceInfo.phone || ""}
          disabled={isFormDisabled}
          aria-invalid={errorFieldNames.has("phone")}
          required
          onChange={(evt) =>
            updateComplianceInfo({ phone: formatPhoneNumber(evt.target.value, complianceInfo.country) })
          }
        />
      </Fieldset>
      <Fieldset>
        <FieldsetTitle>
          <Label>Date of Birth</Label>
          <a href="/help/article/260-your-payout-settings-page" target="_blank" rel="noreferrer">
            Why does Gumroad need this information?
          </a>
        </FieldsetTitle>
        <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
          <Fieldset state={errorFieldNames.has("dob_month") ? "danger" : undefined}>
            <Select
              id={`${uid}-creator-dob-month`}
              disabled={isFormDisabled}
              required
              aria-label="Month"
              aria-invalid={errorFieldNames.has("dob_month")}
              value={complianceInfo.dob_month || "Month"}
              onChange={(evt) => updateComplianceInfo({ dob_month: Number(evt.target.value) })}
            >
              <option disabled>Month</option>
              {Array.from({ length: 12 }, (_, i) => i + 1).map((month) => (
                <option key={month} value={month}>
                  {new Date(2000, month - 1, 1).toLocaleString("en-US", { month: "long" })}
                </option>
              ))}
            </Select>
          </Fieldset>
          <Fieldset
            style={complianceInfo.country !== "US" ? { gridRow: 1, gridColumn: 1 } : {}}
            state={errorFieldNames.has("dob_day") ? "danger" : undefined}
          >
            <Select
              id={`${uid}-creator-dob-day`}
              disabled={isFormDisabled}
              required
              aria-label="Day"
              aria-invalid={errorFieldNames.has("dob_day")}
              value={complianceInfo.dob_day || "Day"}
              onChange={(evt) => updateComplianceInfo({ dob_day: Number(evt.target.value) })}
            >
              <option disabled>Day</option>
              {Array.from({ length: 31 }, (_, i) => i + 1).map((day) => (
                <option key={day} value={day}>
                  {day}
                </option>
              ))}
            </Select>
          </Fieldset>
          <Fieldset state={errorFieldNames.has("dob_year") ? "danger" : undefined}>
            <Select
              id={`${uid}-creator-dob-year`}
              disabled={isFormDisabled}
              required
              aria-label="Year"
              aria-invalid={errorFieldNames.has("dob_year")}
              value={complianceInfo.dob_year || "Year"}
              onChange={(evt) => updateComplianceInfo({ dob_year: Number(evt.target.value) })}
            >
              <option disabled>Year</option>
              {Array.from({ length: minDobYear - 1900 + 1 }, (_, i) => i + 1900).map((year) => (
                <option key={year} value={year}>
                  {year}
                </option>
              ))}
            </Select>
          </Fieldset>
        </div>
      </Fieldset>
      {hongKongPassport ? null : issuingCountryField}
      {needsIndividualTaxId && individualTaxIdConfig ? (
        <Fieldset
          state={errorFieldNames.has("individual_tax_id") || individualTaxIdValidationError ? "danger" : undefined}
        >
          <div>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-${individualTaxIdConfig.idSuffix}`}>{individualTaxIdConfig.label}</Label>
            </FieldsetTitle>
            {individualTaxIdConfig === PERSONAL_ID_NUMBER_CONFIG &&
            complianceInfo.is_business &&
            complianceInfo.business_country === "US" ? (
              <FieldsetDescription className="text-muted">
                To verify this US company's representative, enter a US ITIN or SSN (9 digits) if you have one.
                {!hasIdDocumentAlternative && !blankIndividualTaxIdRejected
                  ? " If you have neither, leave this blank — Stripe will ask for a document when it needs one."
                  : null}
              </FieldsetDescription>
            ) : null}
            {hongKongPassport ? (
              <FieldsetDescription className="text-muted">
                Enter your passport number instead of a Hong Kong ID number, since you live outside Hong Kong.
              </FieldsetDescription>
            ) : null}
            {complianceInfo.is_business &&
            complianceInfo.business_country === "HK" &&
            complianceInfo.country === "HK" ? (
              <FieldsetDescription className="text-muted">
                No Hong Kong ID? Set the country above to where you live, and enter your passport number instead.
              </FieldsetDescription>
            ) : null}
            {hasIdDocumentAlternative && !isFormDisabled ? (
              <FieldsetDescription className="text-muted">
                <a href={Routes.remediation_settings_payments_path()}>
                  {complianceInfo.country !==
                  (complianceInfo.is_business ? complianceInfo.business_country : complianceInfo.country)
                    ? "Upload a passport via Stripe instead"
                    : "Upload an identity document via Stripe instead"}
                </a>
              </FieldsetDescription>
            ) : null}
            {user.individual_tax_id_entered && !isEditingIndividualTaxId && !mustReenterFullSsn ? (
              <div className="flex flex-col gap-2">
                <div className="flex items-center gap-2">
                  <Input
                    id={`${uid}-${individualTaxIdConfig.idSuffix}`}
                    type="text"
                    value={getMaskedValue(
                      complianceInfo.country === "US" ? "•••-••-••••" : individualTaxIdConfig.placeholder,
                      user.individual_tax_id_last_four,
                      showIndividualTaxId,
                    )}
                    disabled
                    readOnly
                  />
                  {user.individual_tax_id_last_four ? (
                    <button
                      type="button"
                      className="border-none bg-transparent p-0 text-muted hover:text-primary"
                      onClick={() => setShowIndividualTaxId(!showIndividualTaxId)}
                      aria-label={showIndividualTaxId ? "Hide tax ID" : "Show last 4 digits"}
                    >
                      {showIndividualTaxId ? <EyeSlash className="size-5" /> : <Eye className="size-5" />}
                    </button>
                  ) : null}
                </div>
                {complianceInfo.clear_individual_tax_id ? (
                  <FieldsetDescription className="text-foreground">
                    This tax ID will be removed when you save.{" "}
                    <LinkButton
                      className="text-sm"
                      onClick={() => updateComplianceInfo({ clear_individual_tax_id: false })}
                      disabled={isFormDisabled}
                    >
                      Undo
                    </LinkButton>
                  </FieldsetDescription>
                ) : (
                  <div className="flex gap-3">
                    <LinkButton
                      className="self-start text-sm"
                      onClick={() => setIsEditingIndividualTaxId(true)}
                      disabled={isFormDisabled}
                    >
                      Change
                    </LinkButton>
                    {usEntityWithForeignRepresentative(complianceInfo) ? (
                      <LinkButton
                        className="self-start text-sm"
                        onClick={() => updateComplianceInfo({ clear_individual_tax_id: true })}
                        disabled={isFormDisabled}
                      >
                        Remove
                      </LinkButton>
                    ) : null}
                  </div>
                )}
              </div>
            ) : (
              <div className="flex flex-col gap-2">
                <Input
                  id={`${uid}-${individualTaxIdConfig.idSuffix}`}
                  type="text"
                  inputMode={complianceInfo.country === "US" ? "numeric" : undefined}
                  minLength={individualTaxIdConfig.minLength}
                  maxLength={individualTaxIdConfig.maxLength}
                  placeholder={individualTaxIdConfig.placeholder}
                  required={
                    blankIndividualTaxIdRejected ||
                    (!user.individual_tax_id_entered && !usEntityWithForeignRepresentative(complianceInfo))
                  }
                  disabled={isFormDisabled}
                  aria-invalid={errorFieldNames.has("individual_tax_id") || !!individualTaxIdValidationError}
                  aria-describedby={individualTaxIdValidationError ? `${uid}-tax-id-error` : undefined}
                  onChange={(evt) => {
                    updateComplianceInfo({ individual_tax_id: evt.target.value });
                    setIndividualTaxIdInput(evt.target.value);
                  }}
                />
                {individualTaxIdValidationError ? (
                  <FieldsetDescription id={`${uid}-tax-id-error`} role="alert">
                    {individualTaxIdValidationError}
                  </FieldsetDescription>
                ) : individualTaxIdConfig.helpText ? (
                  // The muted default measures under 4.5:1 here; a server-flagged field keeps its danger color.
                  <FieldsetDescription
                    className={errorFieldNames.has("individual_tax_id") ? undefined : "text-foreground"}
                  >
                    {individualTaxIdConfig.helpText}
                  </FieldsetDescription>
                ) : null}
                {mustReenterFullSsn ? (
                  <div className="small">
                    Our payments provider now requires your full 9-digit Social Security Number. Please re-enter it to
                    continue receiving payouts.
                  </div>
                ) : null}
              </div>
            )}
          </div>
        </Fieldset>
      ) : null}
      {hongKongPassport ? issuingCountryField : null}
    </section>
  );
};
export default AccountDetailsSection;
