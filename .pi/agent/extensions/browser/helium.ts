import { spawn, type ChildProcess } from "node:child_process";
import { once } from "node:events";
import { readFile, readlink, rm } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { type Static, type TSchema, Type } from "typebox";
import { Value } from "typebox/value";
import type { Json } from "../shared/json.ts";
import { surviveReload } from "../shared/reload.ts";
import { approveRemoteDebuggingWhile } from "./approve.ts";
import type { CdpEvent } from "./devtools.ts";
import { ResponseBody } from "./har.ts";
import { type CdpRequest, CdpResponse, OwnTabs } from "./own-tabs.ts";
import type { Recorder } from "./recorder.ts";

const USER_DATA_DIR = join(homedir(), "Library/Application Support/net.imput.helium");
const MAX_POST_DATA_BYTES = 10_000_000;

const children = surviveReload("browser-helium-children", () => {
  const set = new Set<ChildProcess>();
  process.on("exit", () => {
    for (const child of set) child.kill();
  });

  return set;
});

const CdpEventMessage = Type.Object({
  method: Type.String(),
  params: Type.Unknown(),
  sessionId: Type.Optional(Type.String()),
});

interface Pending {
  resolve: (response: CdpResponse) => void;
  reject: (error: Error) => void;
}

const DetachedFromTarget = Type.Object({ sessionId: Type.String() });

const LocalState = Type.Object({
  profile: Type.Object({
    info_cache: Type.Record(Type.String(), Type.Object({ name: Type.String() })),
    last_used: Type.Optional(Type.String()),
  }),
});

class Cdp {
  // The agent's requests share this connection and count up from 1.
  private next = 1_000_000_000;
  private readonly pending = new Map<number, Pending>();
  onEvent?: (event: CdpEvent) => void;
  onForwardedResponse?: (response: CdpResponse) => void;
  onClose?: () => void;

  private constructor(private readonly ws: WebSocket) {
    ws.onmessage = (event) => {
      const message = JSON.parse(String(event.data));

      if (Value.Check(CdpEventMessage, message)) {
        this.onEvent?.(message);

        return;
      }

      if (!Value.Check(CdpResponse, message)) return;
      const waiter = this.pending.get(message.id);

      if (!waiter) {
        this.onForwardedResponse?.(message);

        return;
      }

      this.pending.delete(message.id);
      waiter.resolve(message);
    };

    ws.onclose = () => {
      for (const waiter of this.pending.values())
        waiter.reject(new Error("Helium closed the CDP connection"));
      this.pending.clear();
      this.onClose?.();
    };
  }

  static connect(url: string): Promise<Cdp> {
    return new Promise((resolve, reject) => {
      const ws = new WebSocket(url);

      const timer = setTimeout(() => {
        ws.close();
        reject(new Error(`No CDP connection to Helium within 30 s`));
      }, 30_000);

      ws.onopen = () => {
        clearTimeout(timer);
        resolve(new Cdp(ws));
      };

      ws.onerror = () => {
        clearTimeout(timer);
        reject(new Error(`Cannot connect to ${url}`));
      };
    });
  }

  private call(method: string, params: Json, sessionId?: string) {
    const id = this.next++;

    return new Promise<CdpResponse>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`${method} got no answer within 15 s`));
      }, 15_000);

      this.pending.set(id, {
        resolve: (response) => {
          clearTimeout(timer);

          if (response.error) reject(new Error(response.error.message));
          else resolve(response);
        },
        reject: (error) => {
          clearTimeout(timer);
          reject(error);
        },
      });
      this.ws.send(JSON.stringify({ id, method, params, sessionId }));
    });
  }

  forward(request: CdpRequest) {
    this.ws.send(JSON.stringify(request));
  }

  async send(method: string, params: Json = {}, sessionId?: string): Promise<void> {
    await this.call(method, params, sessionId);
  }

  async query<S extends TSchema>(
    method: string,
    schema: S,
    params: Json = {},
    sessionId?: string,
  ): Promise<Static<S>> {
    const { result } = await this.call(method, params, sessionId);

    if (Value.Check(schema, result)) return result;

    throw new Error(`${method} returned an unexpected result`);
  }

  close() {
    this.ws.close();
  }
}

export interface Profile {
  dir: string;
  name: string;
}

export async function resolveProfile(requested?: string): Promise<Profile> {
  const state = Value.Parse(
    LocalState,
    JSON.parse(await readFile(join(USER_DATA_DIR, "Local State"), "utf-8")),
  );

  const profiles = Object.entries(state.profile.info_cache).map(([dir, info]) => ({
    dir,
    name: info.name,
  }));

  const wanted = (requested ?? state.profile.last_used ?? "Default").toLowerCase();

  const profile = profiles.find(
    (p) => p.name.toLowerCase() === wanted || p.dir.toLowerCase() === wanted,
  );

  if (!profile)
    throw new Error(
      `Helium has no profile "${requested}". Profiles: ${profiles.map((p) => p.name).join(", ")}.`,
    );

  return profile;
}

async function runningHeliumPid(): Promise<number | undefined> {
  const lock = await readlink(join(USER_DATA_DIR, "SingletonLock")).catch(() => undefined);
  const pid = Number(lock?.split("-").at(-1));

  if (!Number.isInteger(pid)) return undefined;

  try {
    process.kill(pid, 0);

    return pid;
  } catch {
    return undefined;
  }
}

async function readEndpoint(): Promise<string | undefined> {
  const lines = await readFile(join(USER_DATA_DIR, "DevToolsActivePort"), "utf-8").then(
    (text) => text.split("\n"),
    () => [],
  );

  return lines[1] ? `ws://127.0.0.1:${lines[0]}${lines[1]}` : undefined;
}

export class Helium {
  private recorders: readonly Recorder[] = [];
  private lastRecorded = 0;
  private readonly sessions = new Set<string>();
  private ownTabs: OwnTabs | undefined;

  private constructor(
    private readonly cdp: Cdp,
    readonly label: string,
    private readonly child?: ChildProcess,
    private readonly userAgent?: string,
  ) {}

  get isUsersHelium() {
    return this.child === undefined;
  }

  static async open(profile: Profile, explicit: boolean): Promise<Helium> {
    if (await runningHeliumPid()) {
      if (explicit)
        throw new Error(
          `Helium is open, so the browser tool cannot switch to the "${profile.name}" profile. Quit Helium and try again.`,
        );
      const endpoint = await readEndpoint();

      const cdp =
        endpoint &&
        (await approveRemoteDebuggingWhile(() => Cdp.connect(endpoint)).catch(() => undefined));

      if (!endpoint || !cdp)
        throw new Error(
          "Helium is open without remote debugging. Turn it on at chrome://inspect/#remote-debugging in Helium, or quit Helium.",
        );
      const helium = new Helium(cdp, "open Helium");
      await helium.serveOwnTabs();

      return helium;
    }

    await rm(join(USER_DATA_DIR, "DevToolsActivePort"), { force: true });

    const child = spawn(
      "/Applications/Helium.app/Contents/MacOS/Helium",
      [
        "--headless=new",
        "--disable-blink-features=AutomationControlled",
        "--remote-debugging-port=0",
        `--user-data-dir=${USER_DATA_DIR}`,
        `--profile-directory=${profile.dir}`,
        "--no-first-run",
        "--no-default-browser-check",
        "about:blank",
      ],
      { stdio: "ignore" },
    );

    children.add(child);
    let exit: string | undefined;
    child.once("exit", (code) => {
      exit = `Helium exited with code ${code}`;
      children.delete(child);
    });
    child.once("error", (error) => (exit = error.message));

    let endpoint: string | undefined;

    for (let waited = 0; !endpoint && !exit && waited < 15_000; waited += 50) {
      endpoint = await readEndpoint();

      if (!endpoint) await sleep(50);
    }

    if (!endpoint) {
      child.kill();
      throw new Error(exit ?? "Helium did not open a CDP port within 15 s.");
    }

    const cdp = await Cdp.connect(endpoint);

    const { userAgent } = await cdp.query(
      "Browser.getVersion",
      Type.Object({ userAgent: Type.String() }),
    );

    const helium = new Helium(
      cdp,
      profile.name,
      child,
      userAgent.replace("HeadlessChrome", "Chrome"),
    );

    await helium.serveOwnTabs();

    return helium;
  }

  get endpoint() {
    if (!this.ownTabs) throw new Error("Helium is not ready.");

    return this.ownTabs.endpoint;
  }

  private async serveOwnTabs() {
    const ownTabs = await OwnTabs.serve(
      (request) => this.cdp.forward(request),
      (targetId) => this.prepare(targetId),
    );

    this.ownTabs = ownTabs;
    this.cdp.onForwardedResponse = (response) => void ownTabs.respond(response);
    this.cdp.onClose = () => ownTabs.close();
    this.cdp.onEvent = (event) => {
      const { method, params, sessionId } = event;

      if (sessionId && this.sessions.has(sessionId)) {
        this.lastRecorded = Date.now();

        for (const recorder of this.recorders) recorder.handle(event, sessionId);

        return;
      }

      if (method === "Target.detachedFromTarget" && Value.Check(DetachedFromTarget, params))
        this.sessions.delete(params.sessionId);
      ownTabs.notify(event);
    };
  }

  private async prepare(targetId: string) {
    const { sessionId } = await this.cdp.query(
      "Target.attachToTarget",
      Type.Object({ sessionId: Type.String() }),
      { targetId, flatten: true },
    );

    this.sessions.add(sessionId);
    // Chromium throttles rendering in background tabs.
    await this.cdp.send("Emulation.setFocusEmulationEnabled", { enabled: true }, sessionId);

    if (this.userAgent)
      await this.cdp.send(
        "Emulation.setUserAgentOverride",
        { userAgent: this.userAgent },
        sessionId,
      );

    await this.enableRecording(sessionId);
  }

  private get recordedDomains() {
    return [...new Set(this.recorders.flatMap((recorder) => recorder.domains))];
  }

  private enableRecording(sessionId: string) {
    return Promise.all(
      this.recordedDomains.map((domain) =>
        this.cdp
          .send(
            `${domain}.enable`,
            domain === "Network" ? { maxPostDataSize: MAX_POST_DATA_BYTES } : {},
            sessionId,
          )
          .catch(() => undefined),
      ),
    );
  }

  async record(recorders: readonly Recorder[]) {
    this.recorders = recorders;
    this.lastRecorded = Date.now();
    await Promise.all([...this.sessions].map((id) => this.enableRecording(id)));
  }

  async waitUntilQuiet(quietMs = 500, capMs = 5_000) {
    const deadline = Date.now() + capMs;

    while (Date.now() < deadline && Date.now() - this.lastRecorded < quietMs) await sleep(100);
  }

  async stopRecording() {
    const domains = this.recordedDomains;
    this.recorders = [];
    await Promise.all(
      [...this.sessions].flatMap((id) =>
        domains.map((domain) => this.cdp.send(`${domain}.disable`, {}, id).catch(() => undefined)),
      ),
    );
  }

  readonly responseBody = (requestId: string, sessionId: string) =>
    this.cdp.query("Network.getResponseBody", ResponseBody, { requestId }, sessionId);

  async close() {
    const child = this.child;

    if (child && child.exitCode === null && child.signalCode === null) {
      const exited = once(child, "exit");
      await this.cdp.send("Browser.close").catch(() => child.kill());
      await Promise.race([exited, sleep(5_000)]);
      child.kill();
    }

    this.cdp.close();
  }
}
