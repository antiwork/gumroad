import { usePage } from "@inertiajs/react";
import React from "react";

import { default as FormPage, FormPageProps } from "$app/components/CheckoutDashboard/FormPage";

function Form() {
  const {
    pages,
    user,
    checkout_design_options,
    cart_item,
    card_product,
    custom_fields,
    products,
    paypal_connect,
    connect_account_fee_info,
  } = usePage<FormPageProps>().props;

  return (
    <FormPage
      pages={pages}
      user={user}
      checkout_design_options={checkout_design_options}
      cart_item={cart_item}
      card_product={card_product}
      custom_fields={custom_fields}
      products={products}
      paypal_connect={paypal_connect}
      connect_account_fee_info={connect_account_fee_info}
    />
  );
}

export default Form;
