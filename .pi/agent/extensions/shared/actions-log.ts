import { stripVTControlCharacters } from "node:util";

export const cleanActionsLog = (raw: string): string =>
  stripVTControlCharacters(raw)
    .replace(/^\uFEFF/, "")
    .replace(/^\d{4}-\d\d-\d\dT[\d:.]+Z /gm, "");
