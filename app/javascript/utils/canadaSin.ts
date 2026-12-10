// Keep in step with lib/utilities/compliance/canada_sin.rb, including the message.
export const CANADA_SIN_DIGITS = 9;

// 9 digits, or the 3-3-3 grouping printed on the card. Whitespace from a paste is ignored.
const CANADA_SIN_PATTERN = /^(?:\d{9}|\d{3}-\d{3}-\d{3}|\d{3} \d{3} \d{3})$/u;
// \s plus U+0085, the same set as the server's [[:space:]\uFEFF].
const CANADA_SIN_WHITESPACE = /[\s\u0085]/gu;

const stripWhitespace = (value: string) => value.replace(CANADA_SIN_WHITESPACE, "");

export const isValidCanadaSin = (value: string) => CANADA_SIN_PATTERN.test(stripWhitespace(value));

export const CANADA_SIN_HELP_TEXT = `${CANADA_SIN_DIGITS} digits, spaces and dashes optional`;

export const CANADA_SIN_ERROR_MESSAGE = `Your Social Insurance Number must be exactly ${CANADA_SIN_DIGITS} digits (for example, 123-456-789). Spaces and dashes are optional, but every digit has to be there.`;
