import { stripVTControlCharacters } from "node:util";

/** A GitHub Actions job log as `gh api .../jobs/<id>/logs` returns it, without colors, BOM, or line timestamps. */
export const cleanActionsLog = (raw: string): string =>
  stripVTControlCharacters(raw)
    .replace(/^\uFEFF/, "")
    .replace(/^\d{4}-\d\d-\d\dT[\d:.]+Z /gm, "");
