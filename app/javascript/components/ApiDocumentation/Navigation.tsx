import React from "react";

export const Navigation = () => (
  <div
    role="navigation"
    aria-label="API Reference"
    className="lg:sticky lg:top-8 lg:h-full lg:max-h-[calc(100vh-4rem)] lg:overflow-auto"
  >
    <menu className="grid list-none gap-3">
      <li>
        <a href="#api-cli">Command line</a>
      </li>
      <li>
        <a href="#api-intro">Introduction</a>
      </li>
      <li>
        <a href="#api-authentication">Authentication</a>
      </li>
      <li>
        <a href="#api-scopes">Scopes</a>
      </li>
      <li>
        <a href="#api-errors">Errors</a>
      </li>
      <li>
        <a href="#api-methods">Methods</a>
        <menu className="mt-3 grid list-none gap-3 pl-4 text-sm">
          <li>
            <a href="#products">Products</a>
          </li>
          <li>
            <a href="#public-product-page">Public product page</a>
          </li>
          <li>
            <a href="#reviews">Reviews</a>
          </li>
          <li>
            <a href="#categories">Categories</a>
          </li>
          <li>
            <a href="#files">Files</a>
          </li>
          <li>
            <a href="#covers">Covers</a>
          </li>
          <li>
            <a href="#thumbnails">Thumbnails</a>
          </li>
          <li>
            <a href="#media">Media library</a>
          </li>
          <li>
            <a href="#variant-categories">Variant categories</a>
          </li>
          <li>
            <a href="#offer-codes">Offer codes</a>
          </li>
          <li>
            <a href="#checkout-links">Checkout links</a>
          </li>
          <li>
            <a href="#utm-links">UTM links</a>
          </li>
          <li>
            <a href="#emails">Emails</a>
          </li>
          <li>
            <a href="#workflows">Workflows</a>
          </li>
          <li>
            <a href="#custom-fields">Custom fields</a>
          </li>
          <li>
            <a href="#user">User</a>
          </li>
          <li>
            <a href="#public-profile">Public profile</a>
          </li>
          <li>
            <a href="#refund-policy">Refund policy</a>
          </li>
          <li>
            <a href="#resource-subscriptions">Resource subscriptions</a>
          </li>
          <li>
            <a href="#sales">Sales</a>
          </li>
          <li>
            <a href="#subscribers">Subscribers</a>
          </li>
          <li>
            <a href="#licenses">Licenses</a>
          </li>
          <li>
            <a href="#payouts">Payouts</a>
          </li>
          <li>
            <a href="#tax-forms">Tax forms</a>
          </li>
          <li>
            <a href="#earnings">Earnings</a>
          </li>
        </menu>
      </li>
    </menu>
  </div>
);
