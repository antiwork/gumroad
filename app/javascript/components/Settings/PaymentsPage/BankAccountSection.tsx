import * as React from "react";

import { SavedCreditCard } from "$app/parsers/card";
import type { FormFieldName, User } from "$app/types/payments";
import { COUNTRY_ACCOUNT_NUMBER_HINTS, COUNTRY_IBAN_PLACEHOLDERS } from "$app/utils/payoutAccountNumbers";

import { Button } from "$app/components/Button";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Select } from "$app/components/ui/Select";

const BOLIVIA_BANKS: [string, string][] = [
  ["001", "Banco Mercantil"],
  ["002", "Banco Nacional de Bolivia"],
  ["003", "Banco de Crédito de Bolivia"],
  ["004", "Banco Do Brasil"],
  ["005", "Banco BISA"],
  ["006", "Banco Unión"],
  ["007", "Banco Económico"],
  ["008", "Banco Solidario"],
  ["009", "Banco Ganadero"],
  ["010", "Banco Los Andes Pro Credit"],
  ["011", "Mutual la Primera"],
  ["012", "Mutual Guapay"],
  ["013", "Mutual la Promotora"],
  ["014", "Mutual el Progreso"],
  ["015", "Mutual La Plata"],
  ["016", "Mutual Potosí"],
  ["017", "Mutual la Tarija"],
  ["018", "Mutual Paititi"],
  ["019", "Mutual del Pueblo"],
  ["021", "Mutual Manutata"],
  ["022", "Cooperativa Jesús Nazareno"],
  ["023", "Cooperativa San Martin"],
  ["024", "Cooperativa Fátima"],
  ["025", "Cooperativa San Pedro"],
  ["026", "Cooperativa Loyola"],
  ["027", "Cooperativa Hospicio"],
  ["028", "Cooperativa San Antonio"],
  ["029", "Cooperativa PIO X"],
  ["030", "Cooperativa Incahuassi"],
  ["031", "Cooperativa Quillacollo"],
  ["032", "Cooperativa San Jose de Punata"],
  ["033", "Cooperativa Trinidad"],
  ["034", "Cooperativa Comarapa"],
  ["035", "Cooperativa San Mateo"],
  ["036", "Cooperativa El Chorolque"],
  ["037", "Cooperativa Educadores Gran Chaco"],
  ["038", "Cooperativa Catedral"],
  ["039", "Magisterio Rural"],
  ["040", "Cooperativa San Joaquín"],
  ["041", "Cooperativa Trapetrol Oriente"],
  ["042", "Nacional Financiera Boliviana SAN"],
  ["043", "Financiera Acceso La Paz"],
  ["044", "Fondo Financiero de la Comunidad"],
  ["045", "Banco FIE"],
  ["046", "Banco Fassil"],
  ["047", "Banco Ecofuturo"],
  ["049", "Banco Fortaleza"],
];

export type BankAccount =
  | {
      type: "AchAccount";
      account_holder_full_name: string;
      routing_number: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "UaeBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "AlgeriaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "AngolaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "AntiguaAndBarbudaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "ArgentinaBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "ArmeniaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "AustralianBankAccount";
      account_holder_full_name: string;
      bsb_number: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BoliviaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BahamasBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BangladeshBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BhutanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BruneiBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BeninBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BulgariaBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "CambodiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "CanadianBankAccount";
      account_holder_full_name: string;
      institution_number: string;
      transit_number: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "ChileBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
      account_type: string;
    }
  | {
      type: "ColombiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_type: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "CostaRicaBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "CoteDIvoireBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "DominicanRepublicBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SwissBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "CzechRepublicBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "DenmarkBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "EcuadorBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "EgyptBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "ElSalvadorBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "EthiopiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "EuropeanBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "GuatemalaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "GuyanaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "HongKongBankAccount";
      account_holder_full_name: string;
      clearing_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "HungaryBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "IcelandBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "IndianBankAccount";
      account_holder_full_name: string;
      ifsc: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "IndonesiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "IsraelBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BotswanaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "JamaicaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "JapanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "KazakhstanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "KenyaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "KoreaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "KuwaitBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "LaosBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MalaysiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MauritiusBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MozambiqueBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "LiechtensteinBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BosniaAndHerzegovinaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MacaoBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MexicoBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MoldovaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MongoliaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MoroccoBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "NewZealandBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "NigerBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "NorthMacedoniaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "NorwayBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "PanamaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "PakistanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "AzerbaijanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "BahrainBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "AlbaniaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "NigeriaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "JordanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "NamibiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "PeruBankAccount";
      account_holder_full_name: string;
      account_type: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "PhilippinesBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "PolandBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "QatarBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "RomaniaBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SerbiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SouthAfricaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SanMarinoBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SaudiArabiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SriLankaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SwedenBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "RwandaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SingaporeanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "TaiwanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "TanzaniaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "ThailandBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "TrinidadAndTobagoBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "TurkeyBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "UkBankAccount";
      account_holder_full_name: string;
      sort_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "UruguayBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "GhanaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "UzbekistanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      branch_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "VietnamBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "GibraltarBankAccount";
      account_holder_full_name: string;
      sort_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "OmanBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "TunisiaBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MadagascarBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "ParaguayBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SaintLuciaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "SenegalBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "GabonBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "GambiaBankAccount";
      account_holder_full_name: string;
      bank_code: string;
      account_number: string;
      account_number_confirmation: string;
    }
  | {
      type: "MonacoBankAccount";
      account_holder_full_name: string;
      account_number: string;
      account_number_confirmation: string;
    };

export type BankAccountDetails = {
  show_bank_account: boolean;
  show_paypal: boolean;
  is_a_card: boolean;
  routing_number: string | null;
  account_number_visual: string | null;
  card: SavedCreditCard | null;
  card_data_handling_mode: string | null;
  bank_account: Partial<BankAccount> | null;
};

const BankAccountSection = ({
  bankAccountDetails,
  bankAccount,
  updateBankAccount,
  isBlockedByStripeConnect,
  user,
  isFormDisabled,
  showNewBankAccount,
  setShowNewBankAccount,
  errorFieldNames,
}: {
  bankAccountDetails: BankAccountDetails;
  bankAccount: Partial<BankAccount> | null;
  updateBankAccount: (newBankAccount: Partial<BankAccount>) => void;
  isBlockedByStripeConnect: boolean;
  user: User;
  isFormDisabled: boolean;
  showNewBankAccount: boolean;
  setShowNewBankAccount: (showNewBankAccount: boolean) => void;
  errorFieldNames: Set<FormFieldName>;
}) => {
  const uid = React.useId();

  const BANK_AND_BRANCH_CODE_COUNTRIES = ["AZ", "SG", "JP", "DO", "UZ", "LK", "TT", "JM"];
  const BANK_CODE_COUNTRIES = ["BD", "BO", "CL", "CO", "GH", "ID", "KR", "PY", "TH", "UY", "VN"];
  const SWIFT_BIC_CODE_COUNTRIES = [
    "AG",
    "AL",
    "AM",
    "AO",
    "BA",
    "BH",
    "BN",
    "BS",
    "BT",
    "BW",
    "DZ",
    "EC",
    "EG",
    "ET",
    "GA",
    "GM",
    "GT",
    "GY",
    "JO",
    "KE",
    "KH",
    "KW",
    "KZ",
    "LA",
    "LC",
    "MA",
    "MD",
    "MG",
    "MK",
    "MN",
    "MO",
    "MU",
    "MY",
    "MZ",
    "NA",
    "NG",
    "OM",
    "PA",
    "PK",
    "QA",
    "RS",
    "RW",
    "SA",
    "SM",
    "SV",
    "TR",
    "TW",
    "TZ",
    "ZA",
  ];

  // No `maxLength` on the account-number inputs, here or in the hints table — see
  // COUNTRY_ACCOUNT_NUMBER_HINTS for why a length cap silently truncates a pasted number.
  type AccountNumberInputProps = Partial<
    Pick<React.ComponentPropsWithoutRef<"input">, "placeholder" | "pattern" | "inputMode" | "title">
  >;

  // Of the countries in COUNTRY_ACCOUNT_NUMBER_HINTS, these are the ones whose expected value really is an IBAN, so the
  // field should be labelled "IBAN" rather than "Account #". Gambia is deliberately excluded:
  // it has a country-specific format but it is an 18-character local account number, not an IBAN.
  // Mozambique is excluded for the same reason: Stripe wants the bare 21-character NIB, and the
  // full MZ IBAN is rejected. Qatar and North Macedonia are included because Stripe rejects a
  // bare local number for them with "must be an IBAN of the form ...".
  const IBAN_SHAPED_COUNTRY_CODES = ["MA", "SN", "RS", "MD", "QA", "MK"];

  const usesIbanShapedAccountNumber = !!user.country_code && IBAN_SHAPED_COUNTRY_CODES.includes(user.country_code);
  const nonIbanAccountNumberInputProps: AccountNumberInputProps = (user.country_code
    ? COUNTRY_ACCOUNT_NUMBER_HINTS[user.country_code]
    : undefined) ?? { placeholder: "1234567890" };

  const ibanPlaceholder = (user.country_code ? COUNTRY_IBAN_PLACEHOLDERS[user.country_code] : undefined) ?? "";

  const getRoutingNumberLabel = (countryCode: string) => {
    switch (true) {
      case countryCode === "CA":
        return "Transit and institution #";
      case countryCode === "AU":
        return "BSB";
      case countryCode === "GB":
        return "Sort code";
      case countryCode === "IN":
        return "IFSC";
      case countryCode === "HK":
        return "Clearing and branch code";
      case countryCode === "PH":
        return "Bank Identifier Code (BIC)";
      case countryCode === "GY":
        return "SWIFT/BIC and branch code";
      case BANK_AND_BRANCH_CODE_COUNTRIES.includes(countryCode):
        return "Bank and branch code";
      case countryCode === "BO":
        return "Bank";
      case BANK_CODE_COUNTRIES.includes(countryCode):
        return "Bank code";
      case SWIFT_BIC_CODE_COUNTRIES.includes(countryCode):
        return "SWIFT / BIC code";
      default:
        return "Routing number";
    }
  };

  // Runs again whenever the form's bank details lose their type: a saved country change resets them to
  // the props, which carry none, and a save without a type stores nothing (gumroad-private#6228).
  React.useEffect(() => {
    if (bankAccount?.type) return;
    const countryToBankAccountTypeMapping: Record<string, BankAccount["type"]> = {
      US: "AchAccount",
      AU: "AustralianBankAccount",
      CA: "CanadianBankAccount",
      GB: "UkBankAccount",
      MX: "MexicoBankAccount",
      AE: "UaeBankAccount",
      HK: "HongKongBankAccount",
      SG: "SingaporeanBankAccount",
      TH: "ThailandBankAccount",
      KR: "KoreaBankAccount",
      BA: "BosniaAndHerzegovinaBankAccount",
      TT: "TrinidadAndTobagoBankAccount",
      PH: "PhilippinesBankAccount",
      NZ: "NewZealandBankAccount",
      CH: "SwissBankAccount",
      PL: "PolandBankAccount",
      CZ: "CzechRepublicBankAccount",
      BG: "BulgariaBankAccount",
      DK: "DenmarkBankAccount",
      HU: "HungaryBankAccount",
      IN: "IndianBankAccount",
      NA: "NamibiaBankAccount",
      TZ: "TanzaniaBankAccount",
      AG: "AntiguaAndBarbudaBankAccount",
      AL: "AlbaniaBankAccount",
      AZ: "AzerbaijanBankAccount",
      BH: "BahrainBankAccount",
      NG: "NigeriaBankAccount",
      JO: "JordanBankAccount",
      IL: "IsraelBankAccount",
      BD: "BangladeshBankAccount",
      BT: "BhutanBankAccount",
      LA: "LaosBankAccount",
      MZ: "MozambiqueBankAccount",
      RO: "RomaniaBankAccount",
      SE: "SwedenBankAccount",
      AR: "ArgentinaBankAccount",
      BW: "BotswanaBankAccount",
      PE: "PeruBankAccount",
      VN: "VietnamBankAccount",
      TW: "TaiwanBankAccount",
      ID: "IndonesiaBankAccount",
      CR: "CostaRicaBankAccount",
      CL: "ChileBankAccount",
      PK: "PakistanBankAccount",
      TR: "TurkeyBankAccount",
      RW: "RwandaBankAccount",
      MO: "MacaoBankAccount",
      BJ: "BeninBankAccount",
      CI: "CoteDIvoireBankAccount",
      MA: "MoroccoBankAccount",
      NO: "NorwayBankAccount",
      AO: "AngolaBankAccount",
      NE: "NigerBankAccount",
      SM: "SanMarinoBankAccount",
      RS: "SerbiaBankAccount",
      ZA: "SouthAfricaBankAccount",
      KE: "KenyaBankAccount",
      EG: "EgyptBankAccount",
      CO: "ColombiaBankAccount",
      ET: "EthiopiaBankAccount",
      BN: "BruneiBankAccount",
      GY: "GuyanaBankAccount",
      GT: "GuatemalaBankAccount",
      SA: "SaudiArabiaBankAccount",
      JP: "JapanBankAccount",
      KZ: "KazakhstanBankAccount",
      EC: "EcuadorBankAccount",
      LI: "LiechtensteinBankAccount",
      MY: "MalaysiaBankAccount",
      GI: "GibraltarBankAccount",
      UY: "UruguayBankAccount",
      MU: "MauritiusBankAccount",
      JM: "JamaicaBankAccount",
      OM: "OmanBankAccount",
      DO: "DominicanRepublicBankAccount",
      MK: "NorthMacedoniaBankAccount",
      UZ: "UzbekistanBankAccount",
      BO: "BoliviaBankAccount",
      TN: "TunisiaBankAccount",
      MD: "MoldovaBankAccount",
      PA: "PanamaBankAccount",
      SV: "ElSalvadorBankAccount",
      MG: "MadagascarBankAccount",
      PY: "ParaguayBankAccount",
      GH: "GhanaBankAccount",
      AM: "ArmeniaBankAccount",
      LK: "SriLankaBankAccount",
      KW: "KuwaitBankAccount",
      IS: "IcelandBankAccount",
      QA: "QatarBankAccount",
      BS: "BahamasBankAccount",
      LC: "SaintLuciaBankAccount",
      SN: "SenegalBankAccount",
      KH: "CambodiaBankAccount",
      MN: "MongoliaBankAccount",
      GA: "GabonBankAccount",
      GM: "GambiaBankAccount",
      MC: "MonacoBankAccount",
      DZ: "AlgeriaBankAccount",
    };
    const bankAccountType = user.country_code && countryToBankAccountTypeMapping[user.country_code];
    if (bankAccountType) {
      // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
      updateBankAccount({ type: bankAccountType } as Partial<BankAccount>);
    } else if (user.is_from_europe) {
      updateBankAccount({ type: "EuropeanBankAccount" });
    }
  }, [bankAccount?.type]);

  const [holderNameTouched, setHolderNameTouched] = React.useState(false);
  const jpHolderNameClientError = (() => {
    if (user.country_code !== "JP") return null;
    if (!holderNameTouched) return null;
    const name = bankAccount?.account_holder_full_name?.trim() ?? "";
    if (name === "") return null;
    // Zengin-format account names also allow digits and the symbols ( ) . - / —
    // Japanese corporate accounts are registered with an entity-type abbreviation
    // and a parenthesis, e.g. カ)～ (株式会社), ド)～ (合同会社). Full-width variants
    // are accepted here and normalized server-side (JapanBankAccount).
    const isKatakanaOnly =
      /^(?=.*[\p{Script=Katakana}])[\p{Script=Katakana}ー・\uFF65-\uFF9F\u3000 0-9().\-/０-９（）．－／]+$/u.test(name);
    const isLatinOnly = /^(?=.*[A-Za-z])[A-Za-z 0-9().\-/０-９（）．－／]+$/u.test(name);
    if (isKatakanaOnly || isLatinOnly) return null;
    return "Use either katakana or Latin letters — not both.";
  })();

  return (
    <>
      <section className="grid gap-8 mobile-app:gap-4">
        <Fieldset
          state={errorFieldNames.has("account_holder_full_name") || jpHolderNameClientError ? "danger" : undefined}
        >
          <FieldsetTitle>
            <Label htmlFor={`${uid}-account-holder-full-name`}>Pay to the order of</Label>
          </FieldsetTitle>
          <Input
            id={`${uid}-account-holder-full-name`}
            value={bankAccount?.account_holder_full_name || ""}
            disabled={isFormDisabled}
            aria-invalid={errorFieldNames.has("account_holder_full_name") || Boolean(jpHolderNameClientError)}
            onChange={(evt) => {
              setHolderNameTouched(true);
              updateBankAccount({ account_holder_full_name: evt.target.value });
            }}
          />
          <FieldsetDescription>
            {jpHolderNameClientError ??
              `Must exactly match the name on your bank account${
                user.country_code === "JP" ? " (in katakana or Latin letters)" : ""
              }`}
          </FieldsetDescription>
        </Fieldset>
        <div className="grid gap-2">
          {showNewBankAccount ? (
            <div className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
              {/* A placeholder must not complete the country's Stripe test routing pair: live mode
                  refuses it outright and the seller cannot tell it apart from a real branch code. */}
              {user.country_code === "CA" ? (
                <>
                  <Fieldset state={errorFieldNames.has("transit_number") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-transit-number`}>Transit #</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-transit-number`}
                      placeholder="12345"
                      maxLength={5}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("transit_number")}
                      onChange={(evt) => updateBankAccount({ transit_number: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("institution_number") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-institution-number`}>Institution #</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-institution-number`}
                      placeholder="000"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("institution_number")}
                      onChange={(evt) => updateBankAccount({ institution_number: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "AU" ? (
                <Fieldset state={errorFieldNames.has("bsb_number") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bsb-number`}>BSB</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bsb-number`}
                    placeholder="123456"
                    maxLength={6}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bsb_number")}
                    onChange={(evt) => updateBankAccount({ bsb_number: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "GB" ? (
                <Fieldset state={errorFieldNames.has("sort_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-sort-code`}>Sort code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-sort-code`}
                    placeholder="12-34-56"
                    maxLength={8}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("sort_code")}
                    onChange={(evt) => updateBankAccount({ sort_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "GI" ? (
                <Fieldset state={errorFieldNames.has("sort_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-sort-code`}>Sort code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-sort-code`}
                    placeholder="12-34-56"
                    maxLength={8}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("sort_code")}
                    onChange={(evt) => updateBankAccount({ sort_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "IN" ? (
                <Fieldset state={errorFieldNames.has("ifsc") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-ifsc`}>IFSC</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-ifsc`}
                    placeholder="ICIC0123456"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("ifsc")}
                    onChange={(evt) => updateBankAccount({ ifsc: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "HK" ? (
                <>
                  <Fieldset state={errorFieldNames.has("clearing_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-clearing-code`}>Clearing Code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-clearing-code`}
                      placeholder="123"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("clearing_code")}
                      onChange={(evt) => updateBankAccount({ clearing_code: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>Branch code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      placeholder="456"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "SG" ? (
                <>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="1234"
                      maxLength={4}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>Branch code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      placeholder="567"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "JP" ? (
                <>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="1234"
                      maxLength={4}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>Branch code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      placeholder="567"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "TH" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="123"
                    maxLength={3}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "KR" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="NACFKRSEXXX"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                  <FieldsetDescription>
                    Your bank's SWIFT/BIC code, 8 or 11 uppercase characters (e.g. NACFKRSE or NACFKRSEXXX).
                  </FieldsetDescription>
                </Fieldset>
              ) : user.country_code === "VN" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    maxLength={8}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                  <FieldsetDescription>The 8-digit code of your own bank.</FieldsetDescription>
                </Fieldset>
              ) : user.country_code === "TW" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "ID" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="123"
                    maxLength={3}
                    inputMode="numeric"
                    pattern="[0-9]{3}"
                    title="Your bank's 3-digit Indonesian bank code (Sandi Bank), e.g. 014 for BCA"
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "MA" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "RS" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="BKCHRSBG"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "TT" ? (
                <>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="123"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>Branch code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      placeholder="45678"
                      maxLength={5}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "JM" ? (
                <>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                    <FieldsetDescription>The 3-digit code of your own bank.</FieldsetDescription>
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>Branch code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      maxLength={5}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                    <FieldsetDescription>The 5-digit code of your own bank branch.</FieldsetDescription>
                  </Fieldset>
                </>
              ) : user.country_code === "UY" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="091"
                    maxLength={3}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "AG" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "LC" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "TZ" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "NA" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "PH" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank Identifier Code (BIC)</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="BOPIPHMM"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                  <FieldsetDescription>
                    Your bank's 8 or 11 character SWIFT/BIC code, using letters and numbers.
                  </FieldsetDescription>
                </Fieldset>
              ) : user.country_code === "ZA" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="FIRNZAJJ"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "KE" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="BARCKENXMDR"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "MY" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="HBMBMYKL"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "CL" ? (
                <>
                  <Fieldset state={errorFieldNames.has("account_type") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-account-type`}>Bank account type</Label>
                    </FieldsetTitle>
                    <Select
                      id={`${uid}-bank-account-type`}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("account_type")}
                      onChange={(evt) => updateBankAccount({ account_type: evt.target.value })}
                      value={(bankAccount?.type === "ChileBankAccount" && bankAccount.account_type) || "Select"}
                    >
                      <option disabled>Select</option>
                      <option key="checking" value="checking">
                        Checking
                      </option>
                      <option key="savings" value="savings">
                        Savings
                      </option>
                    </Select>
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="123"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "PE" ? (
                <Fieldset state={errorFieldNames.has("account_type") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-account-type`}>Account Type</Label>
                  </FieldsetTitle>
                  <Select
                    id={`${uid}-account-type`}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("account_type")}
                    onChange={(evt) => updateBankAccount({ account_type: evt.target.value })}
                    value={(bankAccount?.type === "PeruBankAccount" && bankAccount.account_type) || "Select"}
                  >
                    <option disabled>Select</option>
                    <option key="savings" value="savings">
                      Savings
                    </option>
                    <option key="checking" value="checking">
                      Checking
                    </option>
                  </Select>
                </Fieldset>
              ) : user.country_code === "CO" ? (
                <>
                  <Fieldset state={errorFieldNames.has("account_type") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-account-type`}>Account Type</Label>
                    </FieldsetTitle>
                    <Select
                      id={`${uid}-account-type`}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("account_type")}
                      onChange={(evt) => updateBankAccount({ account_type: evt.target.value })}
                      value={(bankAccount?.type === "ColombiaBankAccount" && bankAccount.account_type) || "Select"}
                    >
                      <option disabled>Select</option>
                      <option key="savings" value="savings">
                        Savings
                      </option>
                      <option key="checking" value="checking">
                        Checking
                      </option>
                    </Select>
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>Bank Code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="060"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "RW" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "EC" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "BW" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "OM" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "PY" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="27"
                    maxLength={2}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "MG" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "GH" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    maxLength={6}
                    pattern="(?!123456$)[0-9]{6}"
                    title="Enter the 6-digit sort code of your own bank branch"
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                  <FieldsetDescription>The 6-digit sort code of your own bank branch.</FieldsetDescription>
                </Fieldset>
              ) : user.country_code === "US" ? (
                <Fieldset state={errorFieldNames.has("routing_number") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-routing-number`}>Routing number</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-routing-number`}
                    inputMode="numeric"
                    placeholder="121000497"
                    maxLength={9}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("routing_number")}
                    onChange={(evt) => updateBankAccount({ routing_number: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "MD" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "PA" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                  <FieldsetDescription>
                    Your bank's SWIFT/BIC code, 8 or 11 characters (e.g. BAGEPAPA or BAGEPAPAXXX).
                  </FieldsetDescription>
                </Fieldset>
              ) : user.country_code === "DO" ? (
                <>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="021"
                      maxLength={3}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>Branch code (optional)</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      placeholder="4232"
                      maxLength={5}
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "UZ" ? (
                <>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>SWIFT/BIC code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="KACHUZ22XXX"
                      maxLength={11}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                    <FieldsetDescription>
                      Your bank's SWIFT/BIC code. Codes shorter than 11 characters are padded to 11 with X (e.g.
                      KACHUZ22 becomes KACHUZ22XXX); 11-character codes are used as-is.
                    </FieldsetDescription>
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>MFO (branch code)</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      placeholder="01158"
                      maxLength={5}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                    <FieldsetDescription>Your bank's 5-digit MFO code.</FieldsetDescription>
                  </Fieldset>
                </>
              ) : user.country_code === "BO" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank</Label>
                  </FieldsetTitle>
                  <Select
                    id={`${uid}-bank-code`}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    value={(bankAccount?.type === "BoliviaBankAccount" && bankAccount.bank_code) || "Select"}
                  >
                    <option disabled>Select</option>
                    {BOLIVIA_BANKS.map(([code, name]) => (
                      <option key={code} value={code}>
                        {name}
                      </option>
                    ))}
                  </Select>
                </Fieldset>
              ) : user.country_code === "NG" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "AM" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "LK" ? (
                <>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="Your bank's SWIFT / BIC code"
                      maxLength={11}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>Branch code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      placeholder="7010999"
                      maxLength={7}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "ET" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "BN" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "GY" ? (
                <>
                  <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-bank-code`}
                      placeholder="Your bank's SWIFT / BIC code"
                      maxLength={11}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("bank_code")}
                      onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-branch-code`}>Branch code</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-branch-code`}
                      placeholder="12345678"
                      maxLength={8}
                      inputMode="numeric"
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("branch_code")}
                      onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : user.country_code === "MK" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "BD" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    maxLength={9}
                    pattern="[0-9]{9}"
                    inputMode="numeric"
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                  <FieldsetDescription>The 9-digit BEFTN routing number of your own bank.</FieldsetDescription>
                </Fieldset>
              ) : user.country_code === "BT" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "LA" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "MZ" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "QA" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="QNBAQAQAXXX"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                  <FieldsetDescription>
                    Your bank's SWIFT/BIC code, 8 or 11 characters (e.g. QNBAQAQA or QNBAQAQAXXX).
                  </FieldsetDescription>
                </Fieldset>
              ) : user.country_code === "GA" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "GM" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="AGIXGMGM"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "BS" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "KH" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "MN" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "DZ" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "MO" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : user.country_code === "SV" ? (
                <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                  </FieldsetTitle>
                  <Input
                    type="text"
                    id={`${uid}-bank-code`}
                    placeholder="Your bank's SWIFT / BIC code"
                    maxLength={11}
                    required
                    disabled={isFormDisabled}
                    aria-invalid={errorFieldNames.has("bank_code")}
                    onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                  />
                </Fieldset>
              ) : null}
              {user.country_supports_iban ? (
                <>
                  {user.country_code === "PK" || user.country_code === "TR" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "GT" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "BA" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="BIHBAHBOS"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "EG" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="NBEGEGCX"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "SA" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="NCBKSAJE"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        aria-describedby={`${uid}-bank-code-hint`}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                      <FieldsetDescription id={`${uid}-bank-code-hint`}>
                        Your bank's SWIFT/BIC code, 8 characters or 11 ending in XXX (e.g. NCBKSAJE or NCBKSAJEXXX).
                      </FieldsetDescription>
                    </Fieldset>
                  ) : user.country_code === "MU" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "KZ" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "AL" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "BH" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "JO" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "AZ" ? (
                    <>
                      <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-bank-code`}>Bank code</Label>
                        </FieldsetTitle>
                        <Input
                          type="text"
                          id={`${uid}-bank-code`}
                          maxLength={6}
                          required
                          disabled={isFormDisabled}
                          aria-invalid={errorFieldNames.has("bank_code")}
                          onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                        />
                        <FieldsetDescription>The 6-digit code of your own bank.</FieldsetDescription>
                      </Fieldset>
                      <Fieldset state={errorFieldNames.has("branch_code") ? "danger" : undefined}>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-branch-code`}>Branch code</Label>
                        </FieldsetTitle>
                        <Input
                          type="text"
                          id={`${uid}-branch-code`}
                          maxLength={6}
                          required
                          disabled={isFormDisabled}
                          aria-invalid={errorFieldNames.has("branch_code")}
                          onChange={(evt) => updateBankAccount({ branch_code: evt.target.value })}
                        />
                        <FieldsetDescription>The 6-digit code of your own bank branch.</FieldsetDescription>
                      </Fieldset>
                    </>
                  ) : user.country_code === "AO" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "SM" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : user.country_code === "KW" ? (
                    <Fieldset state={errorFieldNames.has("bank_code") ? "danger" : undefined}>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bank-code`}>SWIFT / BIC Code</Label>
                      </FieldsetTitle>
                      <Input
                        type="text"
                        id={`${uid}-bank-code`}
                        placeholder="Your bank's SWIFT / BIC code"
                        maxLength={11}
                        required
                        disabled={isFormDisabled}
                        aria-invalid={errorFieldNames.has("bank_code")}
                        onChange={(evt) => updateBankAccount({ bank_code: evt.target.value })}
                      />
                    </Fieldset>
                  ) : null}
                  <Fieldset state={errorFieldNames.has("account_number") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-account-number`}>IBAN</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-account-number`}
                      placeholder={ibanPlaceholder}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("account_number")}
                      onChange={(evt) => updateBankAccount({ account_number: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("account_number_confirmation") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-confirm-account-number`}>Confirm IBAN</Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-confirm-account-number`}
                      placeholder={ibanPlaceholder}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("account_number_confirmation")}
                      onChange={(evt) => updateBankAccount({ account_number_confirmation: evt.target.value })}
                    />
                  </Fieldset>
                </>
              ) : (
                <>
                  <Fieldset state={errorFieldNames.has("account_number") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-account-number`}>
                        {usesIbanShapedAccountNumber
                          ? "IBAN"
                          : user.country_code && ["US", "MX", "AR", "PE", "SV"].includes(user.country_code)
                            ? "Account number"
                            : "Account #"}
                      </Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-account-number`}
                      inputMode={user.country_code === "US" ? "numeric" : undefined}
                      {...nonIbanAccountNumberInputProps}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("account_number")}
                      onChange={(evt) => updateBankAccount({ account_number: evt.target.value })}
                    />
                  </Fieldset>
                  <Fieldset state={errorFieldNames.has("account_number_confirmation") ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-confirm-account-number`}>
                        {usesIbanShapedAccountNumber
                          ? "Confirm IBAN"
                          : user.country_code && ["US", "MX", "AR", "PE", "SV"].includes(user.country_code)
                            ? "Confirm account number"
                            : "Confirm account #"}
                      </Label>
                    </FieldsetTitle>
                    <Input
                      type="text"
                      id={`${uid}-confirm-account-number`}
                      inputMode={user.country_code === "US" ? "numeric" : undefined}
                      {...nonIbanAccountNumberInputProps}
                      required
                      disabled={isFormDisabled}
                      aria-invalid={errorFieldNames.has("account_number_confirmation")}
                      onChange={(evt) => updateBankAccount({ account_number_confirmation: evt.target.value })}
                    />
                  </Fieldset>
                </>
              )}
            </div>
          ) : (
            <>
              <section className="grid gap-5 md:auto-cols-fr md:grid-flow-col mobile-app:gap-y-4">
                {bankAccountDetails.routing_number !== null && (
                  <Fieldset>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-saved-routing-number`}>
                        {getRoutingNumberLabel(user.country_code || "")}
                      </Label>
                    </FieldsetTitle>
                    <Input
                      id={`${uid}-saved-routing-number`}
                      disabled
                      value={
                        (user.country_code === "BO" &&
                          BOLIVIA_BANKS.find(([code]) => code === bankAccountDetails.routing_number)?.[1]) ||
                        bankAccountDetails.routing_number ||
                        ""
                      }
                    />
                  </Fieldset>
                )}
                <Fieldset>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-saved-account-number`}>Account number</Label>
                  </FieldsetTitle>
                  <Input
                    id={`${uid}-saved-account-number`}
                    disabled
                    value={bankAccountDetails.account_number_visual || ""}
                  />
                </Fieldset>
              </section>
              <div>
                <Button disabled={isFormDisabled} onClick={() => setShowNewBankAccount(true)}>
                  Change account
                </Button>
              </div>
            </>
          )}
          <div className="text-sm text-muted">
            Payouts will be made in {user.payout_currency?.toUpperCase() || "your local currency"}.
          </div>
        </div>
      </section>

      {isBlockedByStripeConnect ? (
        <section>
          <Alert variant="warning">
            You cannot change your payout method to bank account because you have a stripe account connected.
          </Alert>
        </section>
      ) : null}
    </>
  );
};
export default BankAccountSection;
