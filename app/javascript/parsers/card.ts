// NOTE: keep in sync with lib/utilities/card_type.rb
export type CreditCardType =
  | "discover"
  | "generic_card"
  | "visa"
  | "amex"
  | "mastercard"
  | "jcb"
  | "diners"
  | "unionpay"
  | "upi";

export const cardTypeNames: Record<CreditCardType, string> = {
  discover: "Discover",
  generic_card: "Card",
  visa: "Visa",
  amex: "American Express",
  mastercard: "Mastercard",
  jcb: "JCB",
  diners: "Diners Club",
  unionpay: "UnionPay",
  upi: "UPI",
};

export type SavedCreditCard = {
  id?: string;
  type: CreditCardType;
  number: string;
  expiration_date: string | null;
  requires_mandate: boolean;
};

export type SavedPayPal = { visual: string };
