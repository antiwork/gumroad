import { type SellerProduct } from "@/components/products/use-products";
import { useRouter } from "expo-router";

export const useEditProduct = () => {
  const router = useRouter();

  return (product: SellerProduct) => {
    if (!product.can_edit) return;
    router.push({ pathname: "/edit-product", params: { permalink: product.permalink, name: product.name } });
  };
};
