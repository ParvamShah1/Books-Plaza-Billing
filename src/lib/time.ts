import { format } from "date-fns";
import { tz } from "@date-fns/tz";

// The whole app runs on India time. Vercel's servers are on UTC, so a plain format() would
// show bills 5½ hours behind; these give the same answer on the server and in any browser.
const IST = tz("Asia/Kolkata");

export function formatIST(date: string | Date, pattern: string) {
  return format(new Date(date), pattern, { in: IST });
}

// Today's date in India, as yyyy-MM-dd
export function todayIST() {
  return formatIST(new Date(), "yyyy-MM-dd");
}

// The range for a ledger date filter, with days and months starting and ending in India time
export function dateFilterRange(filters?: {
  filter?: string;
  year?: string;
  startDate?: string;
  endDate?: string;
}): { from?: string; to?: string } {
  if (!filters?.filter || filters.filter === "all") return {};

  const start = (day: string) => new Date(`${day}T00:00:00+05:30`).toISOString();
  const end = (day: string) => new Date(`${day}T23:59:59+05:30`).toISOString();
  const now = new Date();

  if (filters.filter === "last7days") {
    return { from: new Date(now.getTime() - 7 * 86400000).toISOString(), to: now.toISOString() };
  }

  const thisMonth = `${todayIST().slice(0, 7)}-01`;

  if (filters.filter === "thisMonth") {
    return { from: start(thisMonth), to: now.toISOString() };
  }

  if (filters.filter === "lastMonth") {
    const lastDay = formatIST(new Date(new Date(start(thisMonth)).getTime() - 1000), "yyyy-MM-dd");
    return { from: start(`${lastDay.slice(0, 7)}-01`), to: end(lastDay) };
  }

  if (filters.filter === "year" && filters.year) {
    return { from: start(`${filters.year}-01-01`), to: end(`${filters.year}-12-31`) };
  }

  if (filters.filter === "custom") {
    return {
      from: filters.startDate ? start(filters.startDate) : undefined,
      to: filters.endDate ? end(filters.endDate) : undefined,
    };
  }

  return {};
}
