import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { customEntries } from "./session";

type RunMark = { state: "start" | "end" };

export const runMarks = (pi: ExtensionAPI, customType: string) => ({
  start: () => pi.appendEntry<RunMark>(customType, { state: "start" }),
  end: () => pi.appendEntry<RunMark>(customType, { state: "end" }),
  takeInterrupted: (ctx: ExtensionContext): boolean => {
    const last = customEntries<RunMark>(ctx.sessionManager.getBranch(), customType).at(-1);

    if (last?.data?.state !== "start") return false;
    pi.appendEntry<RunMark>(customType, { state: "end" });

    return true;
  },
});
