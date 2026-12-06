// Receipt paper width, saved per billing computer in a cookie so the receipt page can lay out
// for that computer's printer. 58 is for printers that print only ~48mm wide (58mm rolls,
// or an 80mm printer whose head prints only the left part).
export type ReceiptWidth = "80" | "58";

export const RECEIPT_WIDTH_COOKIE = "receipt_width";

export function parseReceiptWidth(value: string | undefined): ReceiptWidth {
  return value === "58" ? "58" : "80";
}

export function readReceiptWidth(): ReceiptWidth {
  if (typeof document === "undefined") return "80";
  const match = document.cookie.match(new RegExp(`(?:^|; )${RECEIPT_WIDTH_COOKIE}=([^;]*)`));
  return parseReceiptWidth(match?.[1]);
}

export function saveReceiptWidth(width: ReceiptWidth) {
  document.cookie = `${RECEIPT_WIDTH_COOKIE}=${width}; path=/; max-age=31536000; samesite=lax`;
}
