import { randomBytes } from "node:crypto";
import { glob, mkdir, rm, stat, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { type Static, type TProperties, Type } from "typebox";
import { Value } from "typebox/value";
import type { CdpEvent } from "./devtools.ts";
import type { Recorder } from "./recorder.ts";

export const ResponseBody = Type.Object({ body: Type.String(), base64Encoded: Type.Boolean() });

type ResponseBody = Static<typeof ResponseBody>;

const Headers = Type.Record(Type.String(), Type.String());

type Headers = Static<typeof Headers>;

const Request = Type.Object({
  method: Type.String(),
  url: Type.String(),
  headers: Headers,
  postData: Type.Optional(Type.String()),
});

const Response = Type.Object({
  status: Type.Number(),
  statusText: Type.String(),
  headers: Headers,
  mimeType: Type.String(),
  protocol: Type.Optional(Type.String()),
});

const event = <M extends string, P extends TProperties>(method: M, params: P) =>
  Type.Object({
    method: Type.Literal(method),
    params: Type.Object({ requestId: Type.String(), ...params }),
  });

const NetworkEvent = Type.Union([
  event("Network.requestWillBeSent", {
    request: Request,
    timestamp: Type.Number(),
    wallTime: Type.Number(),
    type: Type.Optional(Type.String()),
    redirectResponse: Type.Optional(Response),
    redirectHasExtraInfo: Type.Optional(Type.Boolean()),
  }),
  event("Network.requestWillBeSentExtraInfo", { headers: Headers }),
  event("Network.responseReceived", { response: Response, hasExtraInfo: Type.Boolean() }),
  event("Network.responseReceivedExtraInfo", { headers: Headers }),
  event("Network.loadingFinished", { timestamp: Type.Number(), encodedDataLength: Type.Number() }),
  event("Network.loadingFailed", { timestamp: Type.Number(), errorText: Type.String() }),
]);

interface Hop {
  key: string;
  type: string;
  request: Static<typeof Request>;
  wallTime: number;
  start: number;
  end?: number;
  response?: Static<typeof Response>;
  hasExtraInfo?: boolean;
  bytes?: number;
  failure?: string;
  body?: Promise<ResponseBody | undefined>;
}

export const RUNS_DIR = join(homedir(), ".cache/pi-reverse-api");

const KEEP_RUNS_MS = 7 * 24 * 60 * 60_000;

async function deleteOldRuns() {
  for await (const entry of glob("*/*", { cwd: RUNS_DIR })) {
    const path = join(RUNS_DIR, entry);

    if (Date.now() - (await stat(path)).mtimeMs > KEEP_RUNS_MS)
      await rm(path, { recursive: true, force: true });
  }
}

const BODY_TYPES = new Set(["Document", "XHR", "Fetch", "EventSource"]);
const RECORDED_TYPES = new Set([...BODY_TYPES, "Script"]);

// CDP joins repeated headers, such as Set-Cookie, with a newline.
const headerList = (headers: Headers) =>
  Object.entries(headers).flatMap(([name, value]) =>
    value.split("\n").map((line) => ({ name, value: line })),
  );

const headerValues = (headers: Headers, wanted: string) =>
  headerList(headers).flatMap(({ name, value }) => (name.toLowerCase() === wanted ? [value] : []));

const cookie = (pair: string) => {
  const [name, ...value] = pair.split("=");

  return { name: name.trim(), value: value.join("=") };
};

const harEntry = async (hop: Hop, sentHeaders?: Headers, receivedHeaders?: Headers) => {
  const { request, response } = hop;
  const requestHeaders = sentHeaders ?? request.headers;
  const responseHeaders = receivedHeaders ?? response?.headers ?? {};
  const body = await hop.body;
  const time = hop.end === undefined ? 0 : Math.round((hop.end - hop.start) * 1000);
  const httpVersion = response?.protocol ?? "";

  return {
    startedDateTime: new Date(hop.wallTime * 1000).toISOString(),
    time,
    _resourceType: hop.type.toLowerCase(),
    request: {
      method: request.method,
      url: request.url,
      httpVersion,
      headers: headerList(requestHeaders),
      cookies: headerValues(requestHeaders, "cookie").flatMap((line) =>
        line.split("; ").map(cookie),
      ),
      queryString: [...new URL(request.url).searchParams].map(([name, value]) => ({ name, value })),
      ...(request.postData !== undefined && {
        postData: {
          mimeType: headerValues(requestHeaders, "content-type")[0] ?? "",
          text: request.postData,
        },
      }),
      headersSize: -1,
      bodySize: request.postData === undefined ? 0 : Buffer.byteLength(request.postData),
    },
    response: {
      status: response?.status ?? 0,
      statusText: response?.statusText ?? "",
      httpVersion,
      headers: headerList(responseHeaders),
      cookies: headerValues(responseHeaders, "set-cookie").map((line) =>
        cookie(line.split(";")[0]),
      ),
      content: {
        size: body ? Buffer.byteLength(body.body, body.base64Encoded ? "base64" : "utf-8") : 0,
        mimeType: response?.mimeType ?? "",
        ...(body && { text: body.body }),
        ...(body?.base64Encoded && { encoding: "base64" }),
      },
      redirectURL: headerValues(responseHeaders, "location")[0] ?? "",
      headersSize: -1,
      bodySize: hop.bytes ?? -1,
      ...(hop.failure && { _error: hop.failure }),
    },
    cache: {},
    timings: { send: 0, wait: time, receive: 0 },
  };
};

export class HarRecorder implements Recorder {
  readonly domains = ["Network"];
  private readonly hops: Hop[] = [];
  private readonly current = new Map<string, Hop>();
  private readonly sentHeaders = new Map<string, Headers[]>();
  private readonly receivedHeaders = new Map<string, Headers[]>();

  constructor(
    private readonly readBody: (requestId: string, sessionId: string) => Promise<ResponseBody>,
  ) {}

  handle(raw: CdpEvent, sessionId: string) {
    const event = { method: raw.method, params: raw.params };

    if (!Value.Check(NetworkEvent, event)) return;
    const { requestId } = event.params;
    const key = `${sessionId}:${requestId}`;
    const hop = this.current.get(key);

    switch (event.method) {
      case "Network.requestWillBeSent": {
        const { params } = event;

        if (hop && params.redirectResponse) {
          hop.response = params.redirectResponse;
          hop.hasExtraInfo = params.redirectHasExtraInfo;
          hop.end = params.timestamp;
        }

        const next: Hop = {
          key,
          type: params.type ?? "Other",
          request: params.request,
          wallTime: params.wallTime,
          start: params.timestamp,
        };

        this.hops.push(next);
        this.current.set(key, next);
        break;
      }

      case "Network.requestWillBeSentExtraInfo":
        this.sentHeaders.set(key, [...(this.sentHeaders.get(key) ?? []), event.params.headers]);
        break;

      case "Network.responseReceivedExtraInfo":
        this.receivedHeaders.set(key, [
          ...(this.receivedHeaders.get(key) ?? []),
          event.params.headers,
        ]);
        break;

      case "Network.responseReceived":
        if (!hop) break;
        hop.response = event.params.response;
        hop.hasExtraInfo = event.params.hasExtraInfo;
        break;

      case "Network.loadingFinished":
        if (!hop) break;
        hop.end = event.params.timestamp;
        hop.bytes = event.params.encodedDataLength;

        if (BODY_TYPES.has(hop.type))
          hop.body = this.readBody(requestId, sessionId).catch(() => undefined);
        break;

      case "Network.loadingFailed":
        if (!hop) break;
        hop.end = event.params.timestamp;
        hop.failure = event.params.errorText;
        break;
    }
  }

  async save() {
    const entries = await Promise.all(
      this.hops.flatMap((hop) => {
        const hasExtraInfo = hop.hasExtraInfo !== false;
        const sent = hasExtraInfo ? this.sentHeaders.get(hop.key)?.shift() : undefined;
        const received = hasExtraInfo ? this.receivedHeaders.get(hop.key)?.shift() : undefined;

        return RECORDED_TYPES.has(hop.type) ? [harEntry(hop, sent, received)] : [];
      }),
    );

    await deleteOldRuns();
    const run_id = randomBytes(6).toString("hex");
    const dir = join(RUNS_DIR, "har", run_id);
    const path = join(dir, "recording.har");
    await mkdir(dir, { recursive: true, mode: 0o700 });
    await writeFile(
      path,
      JSON.stringify({
        log: { version: "1.2", creator: { name: "pi-browser", version: "1" }, entries },
      }),
      { mode: 0o600 },
    );

    return { run_id, path, requests: entries.length };
  }
}
