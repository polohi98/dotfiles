const pad = (n: number) => String(n).padStart(2, "0");

const localDate = (date: Date) =>
  `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;

export const today = () => localDate(new Date());

export const localMinute = (ms: number) => {
  const date = new Date(ms);

  return `${localDate(date)} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
};

/** A day as `YYYY-MM-DD`, or a span back from today such as `10d`, `2w`, `3m`, or `1y`. */
export function parseDay(value: string): string {
  const trimmed = value.trim();

  if (/^\d{4}-\d{2}-\d{2}$/.test(trimmed)) return trimmed;
  const match = /^(\d+)([dwmy])$/.exec(trimmed);

  if (!match)
    throw new Error(`Expected YYYY-MM-DD or a span such as 10d, 2w, 3m, 1y, not ${value}`);
  const count = Number(match[1]);
  const date = new Date();

  if (match[2] === "d") date.setDate(date.getDate() - count);

  if (match[2] === "w") date.setDate(date.getDate() - 7 * count);

  if (match[2] === "m") date.setMonth(date.getMonth() - count);

  if (match[2] === "y") date.setFullYear(date.getFullYear() - count);

  return localDate(date);
}

export const PERIOD_KINDS = ["week", "month", "year"] as const;

export type PeriodKind = (typeof PERIOD_KINDS)[number];

export interface Period {
  kind: PeriodKind;
  name: string;
  title: string;
  start: string;
  end: string;
}

function isoWeek(date: Date): { year: number; week: number } {
  const thursday = new Date(Date.UTC(date.getFullYear(), date.getMonth(), date.getDate()));
  thursday.setUTCDate(thursday.getUTCDate() + 4 - (thursday.getUTCDay() || 7));
  const yearStart = Date.UTC(thursday.getUTCFullYear(), 0, 1);

  return {
    year: thursday.getUTCFullYear(),
    week: Math.ceil(((thursday.getTime() - yearStart) / 86_400_000 + 1) / 7),
  };
}

function weekPeriod(year: number, week: number): Period {
  const jan4 = new Date(year, 0, 4);
  const monday = new Date(year, 0, 4 - (jan4.getDay() || 7) + 1 + (week - 1) * 7);
  const sunday = new Date(monday.getFullYear(), monday.getMonth(), monday.getDate() + 6);
  const name = `${year}-W${pad(week)}`;

  return {
    kind: "week",
    name,
    title: `Week ${week}, ${year} (${localDate(monday)} to ${localDate(sunday)})`,
    start: localDate(monday),
    end: localDate(sunday),
  };
}

function monthPeriod(year: number, month: number): Period {
  const first = new Date(year, month, 1);

  return {
    kind: "month",
    name: `${first.getFullYear()}-${pad(first.getMonth() + 1)}`,
    title: first.toLocaleString("en", { month: "long", year: "numeric" }),
    start: localDate(first),
    end: localDate(new Date(first.getFullYear(), first.getMonth() + 1, 0)),
  };
}

const yearPeriod = (year: number): Period => ({
  kind: "year",
  name: String(year),
  title: String(year),
  start: `${year}-01-01`,
  end: `${year}-12-31`,
});

/** The period that contains today, the one before it for `last`, or the one `spec` names, such as `2026-W51`, `2026-12`, or `2026`. */
export function period(kind: PeriodKind, spec = ""): Period {
  const now = new Date();
  const last = spec === "last";

  if (kind === "week") {
    const named = /^(\d{4})-W(\d{1,2})$/i.exec(spec);

    if (named) return weekPeriod(Number(named[1]), Number(named[2]));

    if (spec && !last) throw new Error(`Name a week as YYYY-Www, such as 2026-W51, not ${spec}`);

    const { year, week } = isoWeek(
      last ? new Date(now.getFullYear(), now.getMonth(), now.getDate() - 7) : now,
    );

    return weekPeriod(year, week);
  }

  if (kind === "month") {
    const named = /^(\d{4})-(\d{2})$/.exec(spec);

    if (named) return monthPeriod(Number(named[1]), Number(named[2]) - 1);

    if (spec && !last) throw new Error(`Name a month as YYYY-MM, such as 2026-12, not ${spec}`);

    return monthPeriod(now.getFullYear(), now.getMonth() - (last ? 1 : 0));
  }

  if (/^\d{4}$/.test(spec)) return yearPeriod(Number(spec));

  if (spec && !last) throw new Error(`Name a year as YYYY, such as 2026, not ${spec}`);

  return yearPeriod(now.getFullYear() - (last ? 1 : 0));
}
