import { type ClassValue, clsx } from "clsx";
import { extendTailwindMerge } from "tailwind-merge";

// tailwind-merge only knows Tailwind's own radii: without this it keeps two radii when one is from app/global.css.
const twMerge = extendTailwindMerge({ extend: { theme: { radius: ["surface", "media"] } } });

export const cn = (...inputs: ClassValue[]) => twMerge(clsx(inputs));
