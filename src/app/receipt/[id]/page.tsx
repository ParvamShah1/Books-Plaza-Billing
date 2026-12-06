import { notFound } from "next/navigation";
import { cookies } from "next/headers";
import { getSale } from "@/lib/actions/sales";
import { Receipt } from "@/components/pos/receipt";
import { AutoPrint } from "@/components/pos/auto-print";
import { RECEIPT_WIDTH_COOKIE, parseReceiptWidth } from "@/lib/pos/receipt-width";

export default async function ReceiptPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ print?: string }>;
}) {
  const { id } = await params;
  const { print } = await searchParams;
  const [sale, cookieStore] = await Promise.all([getSale(id), cookies()]);
  if (!sale || sale.status === "HELD") notFound();
  // 58: keep everything inside the left ~46mm, where narrow printers print. Left-aligned, not
  // centred, since the printable strip starts at the left edge.
  const narrow = parseReceiptWidth(cookieStore.get(RECEIPT_WIDTH_COOKIE)?.value) === "58";

  return (
    <div className="bg-white min-h-screen">
      <style>{`
        @page { size: ${narrow ? "58mm" : "80mm"} auto; margin: 0; }
        body { background: white !important; }
      `}</style>
      <div
        className={narrow ? "px-[1mm] py-[3mm]" : "mx-auto p-[4mm]"}
        style={{ width: narrow ? "46mm" : "80mm" }}
      >
        <Receipt
          narrow={narrow}
          cancelled={sale.status === "CANCELLED"}
          data={{
            invoice_no: sale.invoice_no,
            paid_at: sale.paid_at,
            payment_mode: sale.payment_mode,
            total_qty: sale.total_qty,
            total_mrp: sale.total_mrp,
            total_discount: sale.total_discount,
            payable: sale.payable,
            coupon_discount: sale.coupon_discount,
            location_name: sale.location?.name ?? "",
            location_address: sale.location?.address ?? "",
            items: sale.items ?? [],
          }}
        />
      </div>
      {print === "1" && <AutoPrint />}
    </div>
  );
}
