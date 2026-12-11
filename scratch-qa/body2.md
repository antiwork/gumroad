## What this does

**Named failure reasons.** When a payment processor rejects a request as invalid, checkout told the buyer "There is a temporary problem, please try again." For most of these a retry cannot work. The buyer now sees the actual reason:

- PayPal declined the buyer's funding source (`INSTRUMENT_DECLINED`, `TRANSACTION_REFUSED`, `TRANSACTION_LIMIT_EXCEEDED`, payer account restricted or closed): "PayPal couldn't complete this payment, and your PayPal account was not charged. Choose a different card or bank in PayPal, or use another payment method."
- The buyer is paying with the creator's own PayPal account (`CANNOT_PAY_SELF`): "This PayPal account belongs to the creator, so it can't be used to pay. It was not charged — please use a different PayPal account or another payment method."
- The creator's PayPal account cannot receive money (`PAYEE_ACCOUNT_LOCKED_OR_CLOSED`, `PAYEE_ACCOUNT_RESTRICTED`): the existing creator-side PayPal message is reused.
- Any other invalid request, which is a fault on our side: "Something went wrong on our end, and you were not charged. Please try again in a moment — if it fails again, use a different payment method."

`PurchaseErrorCode.buyer_facing_message` takes the processor code as an optional second argument. Every place that rescues `ChargeProcessorInvalidRequestError` passes it: purchase charge and confirm, `Charge::CreateService`, `Order::PreparePaymentIntentService`, the free-trial setup path in `Order::ChargeService`, and card save in `CreditCard`.

Only the buyer copy changes. The stored `error_code`, the retry policy and the monitoring stay the same. The generic text stays for real outages, rate limits and generic processor errors, where a retry can work. Risk-check messages stay vague on purpose, and card declines already show the processor's own message.

**Copy-link button in the in-app browser notice.** Checkout opened inside another app (Instagram, TikTok and similar) shows a notice that card and wallet payments can fail there. It now has a "Copy link" button, so the buyer can paste the page into Safari or Chrome. It uses the Clipboard API with a ClipboardJS fallback, shows "Copied" for 2 seconds, says so when copying fails, and announces the result in a screen-reader status region. The notice text: "This page is open inside another app, where card and wallet payments can fail. Copy the link and open it in Safari or Chrome to pay."

## Verified

- `spec/modules/purchase_error_code_spec.rb`, the PayPal rejection examples in `spec/models/purchase/purchase_process_spec.rb` (new examples for a declined funding source and for paying with the creator's own account), `spec/services/order/charge_service_spec.rb` free-trial setup, `spec/models/credit_card_spec.rb`: all pass.
- The wider payment spec files (create, prepare payment intent, charge, purchase process, recurring charge): the same examples fail with and without this change, all from local factory and environment errors. No example fails only on this branch.
- vitest: `InAppBrowserNotice.test.tsx` and `inAppBrowser` tests pass. tsc and eslint clean on the changed files. rubocop clean.

## QA steps

1. Open a product checkout in a phone's in-app browser (for example a link opened from Instagram), or set a desktop browser's user agent to an in-app one. The notice shows a "Copy link" button. Tap it: it shows "Copied", and the page URL is on the clipboard.
2. Pay with a PayPal sandbox buyer whose funding source is declined: checkout shows the PayPal declined message instead of "temporary problem".
3. Pay with the creator's own PayPal sandbox account: checkout shows the "belongs to the creator" message.

No screenshot: the notice reuses the existing alert and button components, and a local checkout in an in-app user agent needs a full dev lane that was not run for this change.

## Screenshots

From this branch running locally, with an Instagram user agent. After the tap the clipboard held the checkout URL and the status region read "Link copied"; the label went back to "Copy link" after 2 seconds.

| Phone, before the tap | Phone, after the tap |
|---|---|
| ![Phone, before the tap](./notice-1-initial.png) | ![Phone, after the tap](./notice-2-copied.png) |

Wide layout:

![Wide layout](./notice-3-wide.png)

Tapping Copy link:

./copy-link-instagram.mp4

Not shown: the new payment-failure copy. The local app has no PayPal or Stripe processor keys, so those rejections cannot be produced there. The copy shows in the same failure message slot as before, and the specs above cover each message.

## Stages

- [x] Scope
- [x] Design
- [x] Build
- [x] QA
- [ ] Shipped
- [ ] Market
- [ ] Sell

Fixes antiwork/gumroad-private#5807

Premerge review: clean @ 28510d1e92117bd3a236324b78c86163d539847c (one seat: the codex seat was unavailable, the Claude seat reported 0 findings)

Verification: verified @ 28510d1e92117bd3a236324b78c86163d539847c (ran: bundle exec rspec on the error code spec and the PayPal rejection, free-trial setup and card save examples, plus vitest on InAppBrowserNotice and inAppBrowser tests; saw: all pass, and the wider payment spec files fail the same examples with and without this change)

Marketing: exempt (checkout error copy and a small notice button, no new feature to announce) @ 28510d1e92117bd3a236324b78c86163d539847c

---

AI disclosure: written by Gumclaw (Claude Opus 5.5), an AI agent, from the task in antiwork/gumroad-private#5807. The notice copy and the InAppBrowserNotice component were drafted by Claude Fable 5.2 from a brief with the current notice, the checkout files and the goal. A person reviews and merges it.

![Phone, before the tap](https://github.com/user-attachments/assets/df7e87a1-5339-420d-951a-ce68266d12f0)

![Phone, after the tap](https://github.com/user-attachments/assets/69f816cf-50d3-4b2b-a163-43094ae5517e)

![Wide layout](https://github.com/user-attachments/assets/08aea048-5ee3-4dea-ade2-c6aa24a2bfdf)

https://github.com/user-attachments/assets/3610da85-cd22-40ea-9f57-a9d58b82cb89
