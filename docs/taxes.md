# Taxes

## Metadata

_Written by: @curtiseinsmann_

_Last updated: 2025-01-30_

## Purpose

This document is intended to be a reference for Gumroad's tax collection and compliance requirements as of the date of this writing. It will cover:

- A brief history of Gumroad's tax collection requirements
- The current state of Gumroad's tax collection requirements
- The future goals of Gumroad from a tax collection context

## A Brief History of Gumroad's Tax Collection Requirements

Gumroad has collected taxes in a multitude of ways over the years. Each jurisdiction has its own unique requirements and Gumroad has had to adapt to these requirements over time.

Here are some examples of things that Gumroad has supported in the past, that it doesn't anymore, but where ghosts of the past may still haunt the business logic within the codebase:

- Creator tax responsibility
- Taxation based on whether or not a product is recommended
- Allowing creators to set the tax rate for their products
- Allowing creators to decide which tax jurisdictions they'd like to collect taxes from
- Allowing creators to set tax exclusivity for their products
- Having a distinction on whether taxes are Gumroad's responsibility or the creator's responsibility

## The Current State of Gumroad's Tax Collection Requirements

As of 2025, Gumroad is a Merchant of Record. This means that Gumroad is responsible for collecting and remitting taxes on behalf of the creator. Gumroad will collect and remit taxes for all jurisdictions where Gumroad meets certain tax collection requirements. The creator no longer needs to worry about tax collection requirements.

Whether or not Gumroad qualifies for tax collection in a particular jurisdiction varies from jurisdiction to jurisdiction. These requirements can be quite complex, and are outside the scope of this document. Basically, from the engineer's perspective, if Steven Olson tells us that Gumroad needs to start collecting taxes in a particular jurisdiction, we should change Gumroad to do so. Steven Olson is in touch with various tax authorities, and is the point of contact for Gumroad's tax collection requirements.

### Technical Details

#### Tax Collection

One should be encouraged to use the codebase as a source of truth for how Gumroad collects taxes. This section describes the high-level technical details.

The key field on the `Purchase` model is `gumroad_tax_cents`. This field is used to store the tax amount that Gumroad is responsible for. In order to calculate this field, Gumroad uses the `SalesTaxCalculator` class. It is within this class that the logic for tax calculation is implemented. After tax calculation, the result is stored in the `gumroad_tax_cents` field on the `Purchase` model.

The exact logic for tax calculation depends on which jurisdiction the sale goes into. Those will be described in the following jurisdiction-specific sections.

#### Prices That Include Tax

Shops in the United States and Canada show prices without sales tax and add it at checkout. Almost everywhere else people expect the listed price to be the price they pay. A seller can do the same with the "Include tax in my prices" setting on the Checkout > Form page: outside the United States and Canada the tax is then inside the listed price, so it comes out of what the seller receives.

- The setting is `User#tax_inclusive_pricing_enabled`. It is on for every new account. Accounts that existed when it shipped have it off until the seller turns it on. The `tax_inclusive_pricing` feature flag releases the setting: without the flag it is hidden and has no effect.
- `TaxInclusivePricing.applies_to?` decides this for a new sale, and `Compliance::Countries.listed_price_includes_tax?` holds the country rule.
- The listed price stays the same. `SalesTaxCalculator` splits it when it gets `tax_inclusive: true`: the price without tax is the listed price divided by (1 + rate) and rounded to a cent, and the tax is the rest. The two always add up to the listed price.
- On the purchase, `displayed_price_cents` is the listed price, `price_cents` is the price without tax and `gumroad_tax_cents` is the tax. Gumroad's percentage fee and the shares of affiliates and collaborators are computed on `price_cents`.
- `was_priced_tax_inclusive` records the rule a sale was made under. Renewals, installments, preorder charges and commission completions follow the first sale, so changing the setting does not change what an existing subscriber pays. A subscriber who moves to the United States or Canada gets the tax added on top.
- A business with a valid tax ID owes no tax, so the tax is taken off the listed price. `business_tax_removed_cents` keeps the amount and `business_tax_removed_rate` its rate. The seller receives the same as from any other buyer in that country.
- Refund amounts that a seller, an admin or an API client enters are amounts of the listed price, with the tax in them.
- Shipping is added on top of the listed price.
- Without its tax, a price near $1 does not cover Gumroad's fee. Gumroad then lowers the fee so that the seller keeps $0.06, the same as from a $0.99 sale without tax.
- When a seller turns the setting off while a buyer has the checkout open, `Order::CreateService` refuses the order and the page loads the new total. The buyer is never charged more than the page showed.
- A buyer who pays in another currency sees the tax rate's share of the amount shown, paid or taken off. The tax that Gumroad remits is the US dollar amount in `gumroad_tax_cents`.

For example, a $10 product sold at 20% VAT with Gumroad's fee of 12.9% + $0.80:

|                   | Tax added at checkout | Tax in the listed price |
| ----------------- | --------------------- | ----------------------- |
| Buyer pays        | $12.00                | $10.00                  |
| Tax               | $2.00                 | $1.67                   |
| Price without tax | $10.00                | $8.33                   |
| Gumroad's fee     | $2.09                 | $1.87                   |
| Seller receives   | $7.91                 | $6.46                   |

#### Tax Reporting

Gumroad is required to report transactions and taxes to certain authorities, in various different formats. To understand what kinds of reports exist, and how they are generated, see sidekiq_schedule.yml, and the various classes that are scheduled. Searching for `report` case-insensitive within sidekiq_schedule.yml will give you a good starting point.

Up to this point, reporting formats vary, and are not consistent across jurisdictions. Steven Olson has different requirements for different jurisdictions, and thus the result is different reporting formats. As we start adding more jurisdictions, we may want to consider consolidating these reporting formats into a more unified format, so that we can scale as we add more jurisdictions.

For certain states in the United States (Ohio, Wisconsin, North Carolina, New Jersey, Pennsylvania, and Washington), we auto-file taxes through TaxJar. This is done by creating a TaxJar transaction record in an async job called `CreateDiscoverSalesReportsJob`. In 2025, we will need to add more states to this list, as we've started collecting taxes in more states. We will also need to adjust this job to include a broader scope of purchases into these states, because we've started collecting taxes on more types of purchases, rather than just Discover sales.

### United States

Gumroad collects taxes on sales into certain states. These are represented by `TAXABLE_US_STATE_CODES` in the codebase.

Gumroad uses TaxJar to calculate sales tax for the United States. TaxJar is a third-party tax calculation service.

### Canada

Gumroad collects taxes on all sales into Canada. Gumroad uses TaxJar to calculate sales tax for Canada.

### Tax on All Sales In Certain Countries

Gumroad collects taxes on all sales into certain countries. These countries include:

- Australia
- Singapore
- Norway
- Canada
- All countries in the European Union, represented by `EU_VAT_APPLICABLE_COUNTRY_CODES`
- Japan (by way of a feature flag, explained below - activated as of January 1, 2025)
- India (by way of a feature flag, explained below - activated as of January 1, 2025)
- Switzerland (by way of a feature flag, explained below - activated as of January 1, 2025)

Taxes for these countries are calculated by using `ZipTaxRate` entities as a lookup table.

### Tax on All Digital Sales In Certain Countries

Gumroad collects taxes on all _digital_ sales into certain countries. We assume that all sales are digital, except for physical products. Creators can no longer create physical products as of 2025. However, Gumroad still supports the sale of physical products that were created before 2025, and thus needs to support business logic that taxes these sales into account when making calculations.

These countries include:

- South Korea (by way of a feature flag, explained below)
- Mexico (by way of a feature flag, explained below)

Taxes for these countries are calculated by using `ZipTaxRate` entities as a lookup table.

### Stripe Countries (and feature flags)

When we rolled out Merchant of Record on January 1, 2025, the goal was to:

1. Collect taxes on sales into jurisdictions for which Gumroad has responsibility
2. Be prepared to collect taxes on sales into jurisdictions for which Gumroad may have responsibility in the near future

To satisfy (2), we created a feature flag for each country where Gumroad may have responsibility in the near future. We took a snapshot of the [countries listed on Stripe's supported countries](https://docs.stripe.com/tax/supported-countries) page in late December 2024.

The feature flag looks like this: `collect_tax_<country_code>`. For example, the feature flag for Chile is `collect_tax_cl`.

The feature flag is used to determine whether Gumroad should collect taxes on sales into a jurisdiction. The feature flag is used in the `SalesTaxCalculator` class.

When Steven Olson tells us that Gumroad needs to start collecting taxes in a particular jurisdiction, we enable the feature flag for that jurisdiction. For good measure, the engineer should proofread the codebase and understand the implications of enabling the feature flag. Those implications should be confirmed with Steven Olson before the feature flag is enabled.

### Tax Exemption

For certain jurisdictions, customers may be exempt from taxes if they provide some sort of valid tax identification number. To name a couple of examples, this would be the Australian Business Number (ABN) for Australia, or the GST Identification Number for Singapore.

Validation of these tax identification numbers is handled within the `SalesTaxCalculator` class, as well as a few other places. We use different validation services for different jurisdictions. Eventually, we will want to consolidate these validations into a single dependency, probably using Tax ID Pro, which is used for most jurisdictions as of this writing.

### Where Gumroad Does Not Register

Gumroad registers and remits tax in a jurisdiction only when it can register and file **directly**, as a non-resident, on that jurisdiction's own portal. Gumroad does not register through a resident tax representative, fiscal agent or local filing firm whose fees are out of proportion to Gumroad's sales into that jurisdiction. Where direct registration is not allowed, Gumroad does not register there.

Why: in a small market, a resident representative's yearly fee plus a fee per filing can cost a large share of the sales into that country before any tax is paid, and it adds a third party that answers to the authority for Gumroad's returns and payments. Taxes are owed on top of that cost whoever files.

Jurisdictions under this rule:

- **Uganda** (since December 2026). The Uganda Revenue Authority asked Gumroad to register for VAT and the digital services tax. A resident tax representative was quoted at a cost out of proportion to Gumroad's Ugandan sales, so Gumroad told the authority it would register directly or not at all. In December 2026 the authority confirmed in writing that non-resident suppliers of electronic services need no resident tax agent or representative, and may register, file and pay directly. Registration there therefore remains a direct-only decision, and Uganda is not in any tax collection list and has no `collect_tax_ug` flag until registration on that basis is done.

For engineers and agents: do not add a country listed here to `Compliance::Countries` tax lists, enable a `collect_tax_<code>` flag for it, or build tax reporting for it, unless this section has been updated first. When a new jurisdiction asks Gumroad to register, apply the same test: can Gumroad register and file directly, and is the cost of compliance proportionate to sales there?

## The Future Goals of Gumroad from a Tax Collection Context

The launch of Merchant of Record greatly simplified Gumroad's tax collection requirements, as well as the Gumroad offer to creators. It opened up the door for more simplification of the product. The following sections will enumerate over these opportunities.

All of these opportunities will only be possible if Gumroad is able to somehow remove its dependency on PayPal. PayPal was removed from Gumroad in late 2024, but has since been re-added.

### Migration to Stripe Tax

Stripe Tax is a third-party tax calculation service that Stripe offers. It is a powerful tool that Gumroad could use to simplify its tax collection requirements.

A migration to Stripe Tax would open up the opportunity to:

- Remove tax calculation logic from Gumroad's codebase
- Remove the dependency on TaxJar

### Tax Calculation Accuracy

A migration to Stripe Tax would also provide a better opportunity for more accurate tax calculation. In the current state, Gumroad assumes all products are digital, except for physical products. This is a simplification that may not always be accurate. Stripe Tax provides support for [product tax codes](https://docs.stripe.com/tax/tax-codes). Integrating these tax codes into Gumroad would allow Gumroad to more accurately calculate taxes on sales.

### Removal of creator-owned Merchant Accounts

Merchant of Record opens up the opportunity to remove creator-owned Merchant Account integrations from the platform.

With creator-owned Merchant Accounts removed, all transactions would be processed through Gumroad's Stripe account. This would simplify the Gumroad offer to creators, as well as the Gumroad codebase.
