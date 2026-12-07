import { formatIST } from "@/lib/time";
import { BUSINESS } from "@/lib/pos/business";
import { billName, formatQty } from "@/lib/pos/billing";

export type ReceiptData = {
  invoice_no: string | null;
  paid_at: string | null;
  payment_mode: string | null;
  total_qty: number;
  total_mrp: number;
  total_discount: number;
  payable: number;
  coupon_discount?: number;
  extra_discount?: number; // extra % the cashier gave on the whole bill
  extra_discount_pct?: number;
  location_name: string;
  location_address: string;
  items: { name: string; qty: number; price: number; discount_amt: number; amount: number }[];
};

function money(n: number) {
  return Number(n).toFixed(2);
}

// Item columns are narrow on 80mm paper: drop ".00" for whole rupees
function compact(n: number) {
  const v = Number(n);
  return Number.isInteger(v) ? String(v) : v.toFixed(2);
}

// 80mm thermal receipt. Also used (wider) for the public bill page.
// narrow: about 46mm wide, for printers that only print a 58mm-wide strip.
export function Receipt({
  data,
  cancelled = false,
  narrow = false,
}: {
  data: ReceiptData;
  cancelled?: boolean;
  narrow?: boolean;
}) {
  const discount = Number(data.total_discount) + Number(data.coupon_discount ?? 0);
  const extraDiscount = Number(data.extra_discount ?? 0);
  const savings = discount + extraDiscount;
  const small = narrow ? "text-[11px]" : "text-xs";
  const big = narrow ? "text-sm" : "text-base";

  return (
    <div className="receipt text-black bg-white" style={{ fontFamily: "'Segoe UI', system-ui, sans-serif" }}>
      <div className="text-center">
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src="/booksplaza-logo.png" alt={BUSINESS.name} className={`mx-auto w-auto ${narrow ? "h-10" : "h-14"}`} />
        <p className={`font-bold mt-2 ${big}`}>{data.location_name}</p>
        {data.location_address && <p className={small}>{data.location_address}</p>}
        <p className={`${small} mt-1`}>Ph: {BUSINESS.phone}</p>
        <p className={small}>{BUSINESS.email}</p>
        <p className={small}>GSTIN: {BUSINESS.gstin}</p>
      </div>

      {cancelled && (
        <p className="text-center font-bold text-sm border border-black my-2 py-1">CANCELLED</p>
      )}

      <div className="border-t border-dashed border-black my-2" />
      <div className={`flex justify-between ${small}`}>
        <span>Bill: <b>{data.invoice_no}</b></span>
        <span>{data.payment_mode}</span>
      </div>
      {data.paid_at && (
        <p className={small}>{formatIST(data.paid_at, "dd/MM/yyyy hh:mm a")}</p>
      )}
      <div className="border-t border-dashed border-black my-2" />

      {narrow ? (
        // 58mm: only the amount on the right; qty x rate goes under the book name
        <table className={`w-full table-fixed ${small}`}>
          <colgroup>
            <col />
            <col style={{ width: "34%" }} />
          </colgroup>
          <thead>
            <tr className="border-b border-black">
              <th className="text-left font-semibold py-1">Item</th>
              <th className="text-right font-semibold py-1 pl-1">Amt</th>
            </tr>
          </thead>
          <tbody>
            {data.items.map((item, i) => (
              <tr key={i} className="align-top">
                <td className="py-1 pr-1 break-words">
                  {billName(item.name)}
                  <div className="text-[10px] tabular-nums">
                    {formatQty(Number(item.qty))} x {compact(item.price)}
                    {Number(item.discount_amt) > 0 && <> · Disc -{compact(item.discount_amt)}</>}
                  </div>
                </td>
                <td className="py-1 pl-1 text-right whitespace-nowrap tabular-nums">{compact(item.amount)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      ) : (
        <table className="w-full table-fixed text-xs">
          <colgroup>
            <col />
            <col style={{ width: "11%" }} />
            <col style={{ width: "21%" }} />
            <col style={{ width: "23%" }} />
          </colgroup>
          <thead>
            <tr className="border-b border-black">
              <th className="text-left font-semibold py-1">Item</th>
              <th className="text-right font-semibold py-1 pl-2">Qty</th>
              <th className="text-right font-semibold py-1 pl-2">Rate</th>
              <th className="text-right font-semibold py-1 pl-2">Amt</th>
            </tr>
          </thead>
          <tbody>
            {data.items.map((item, i) => (
              <tr key={i} className="align-top">
                <td className="py-1 pr-1 break-words">
                  {billName(item.name)}
                  {Number(item.discount_amt) > 0 && (
                    <div className="text-[10px]">Disc -{compact(item.discount_amt)}</div>
                  )}
                </td>
                <td className="py-1 pl-2 text-right whitespace-nowrap tabular-nums">{formatQty(Number(item.qty))}</td>
                <td className="py-1 pl-2 text-right whitespace-nowrap tabular-nums">{compact(item.price)}</td>
                <td className="py-1 pl-2 text-right whitespace-nowrap tabular-nums">{compact(item.amount)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}

      <div className="border-t border-dashed border-black my-2" />
      <div className={`${small} space-y-0.5`}>
        <div className="flex justify-between"><span>Total qty</span><span>{formatQty(Number(data.total_qty))}</span></div>
        <div className="flex justify-between"><span>MRP total</span><span>{money(data.total_mrp)}</span></div>
        {discount > 0 && (
          <div className="flex justify-between"><span>Discount</span><span>-{money(discount)}</span></div>
        )}
        {extraDiscount > 0 && (
          <div className="flex justify-between">
            <span>Extra {Number(data.extra_discount_pct ?? 0)}% off</span>
            <span>-{money(extraDiscount)}</span>
          </div>
        )}
      </div>
      <div className={`flex justify-between font-bold ${big} border-t border-black mt-1 pt-1`}>
        <span>Total</span>
        <span>₹{money(data.payable)}</span>
      </div>
      {savings > 0 && (
        <p className={`text-center ${small} font-semibold mt-1`}>You saved ₹{money(savings)}</p>
      )}

      <div className="border-t border-dashed border-black my-2" />
      {BUSINESS.footer.map((line) => (
        <p key={line} className={`text-center ${small} font-semibold`}>{line}</p>
      ))}
    </div>
  );
}
