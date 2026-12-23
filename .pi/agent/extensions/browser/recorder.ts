import type { CdpEvent } from "./devtools.ts";

export interface Recorder {
  readonly domains: readonly string[];
  handle(event: CdpEvent, sessionId: string): void;
}
