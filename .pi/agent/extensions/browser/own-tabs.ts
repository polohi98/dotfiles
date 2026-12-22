import { randomUUID } from "node:crypto";
import { once } from "node:events";
import { type Static, Type } from "typebox";
import { Value } from "typebox/value";
import { type WebSocket, WebSocketServer } from "ws";
import type { CdpEvent } from "./devtools.ts";

const CdpRequest = Type.Object({
  id: Type.Number(),
  method: Type.String(),
  params: Type.Optional(Type.Object({ targetId: Type.Optional(Type.String()) })),
  sessionId: Type.Optional(Type.String()),
});

export type CdpRequest = Static<typeof CdpRequest>;

export const CdpResponse = Type.Object({
  id: Type.Number(),
  result: Type.Optional(Type.Unknown()),
  error: Type.Optional(Type.Object({ message: Type.String() })),
});

export type CdpResponse = Static<typeof CdpResponse>;

const TargetInfo = Type.Object({
  targetId: Type.String(),
  openerId: Type.Optional(Type.String()),
  parentFrameId: Type.Optional(Type.String()),
});

const WithTargetId = Type.Object({ targetId: Type.String() });
const WithTargetInfo = Type.Object({ targetInfo: TargetInfo });
const WithTargetInfos = Type.Object({ targetInfos: Type.Array(TargetInfo) });
const WithSessionId = Type.Object({ sessionId: Type.String() });

const BROWSER_LEVEL_METHODS = new Set([
  "Browser.getVersion",
  "Target.activateTarget",
  "Target.attachToTarget",
  "Target.closeTarget",
  "Target.createTarget",
  "Target.detachFromTarget",
  "Target.getTargetInfo",
  "Target.getTargets",
  "Target.setDiscoverTargets",
]);

const WHOLE_BROWSER_METHODS = new Set([
  "Browser.close",
  "Browser.crash",
  "Browser.crashGpuProcess",
  "Target.attachToBrowserTarget",
  "Target.exposeDevToolsProtocol",
]);

/** A CDP endpoint for the browser agent that shows and controls only the tabs that the agent opened, and the popups and frames of those tabs. */
export class OwnTabs {
  private readonly targets = new Set<string>();
  private readonly sessions = new Set<string>();
  private readonly foreign = new Map<string, CdpEvent>();
  private readonly requests = new Map<number, string>();
  private client: WebSocket | undefined;

  private constructor(
    private readonly server: WebSocketServer,
    readonly endpoint: string,
    private readonly forward: (request: CdpRequest) => void,
    private readonly prepare: (targetId: string) => Promise<void>,
  ) {
    server.on("connection", (client) => {
      this.client?.terminate();
      this.client = client;
      this.sessions.clear();
      this.requests.clear();
      client.on("message", (data) => {
        const request = JSON.parse(String(data));

        if (Value.Check(CdpRequest, request)) this.request(request);
        else client.terminate();
      });
    });
  }

  static async serve(
    forward: (request: CdpRequest) => void,
    prepare: (targetId: string) => Promise<void>,
  ): Promise<OwnTabs> {
    const path = `/${randomUUID()}`;
    const server = new WebSocketServer({ host: "127.0.0.1", port: 0, path });
    await once(server, "listening");
    const address = server.address();

    if (!address || typeof address === "string") throw new Error("The tab filter has no port.");

    return new OwnTabs(server, `ws://127.0.0.1:${address.port}${path}`, forward, prepare);
  }

  private request(request: CdpRequest) {
    const refusal = this.refusal(request);

    if (refusal) {
      this.send({ id: request.id, sessionId: request.sessionId, error: { message: refusal } });

      return;
    }

    this.requests.set(request.id, request.method);
    this.forward(request);
  }

  private refusal({ method, params, sessionId }: CdpRequest): string | undefined {
    if (sessionId !== undefined && !this.sessions.has(sessionId))
      return "Session with given id not found.";

    if (
      WHOLE_BROWSER_METHODS.has(method) ||
      (sessionId === undefined && !BROWSER_LEVEL_METHODS.has(method))
    )
      return `${method} affects the user's whole browser, so it is not available.`;

    if (params?.targetId !== undefined && !this.targets.has(params.targetId))
      return "No target with given id found";

    return undefined;
  }

  /** Passes on the answer to one of the agent's requests. */
  async respond(response: CdpResponse) {
    const method = this.requests.get(response.id);
    this.requests.delete(response.id);

    if (!method) return;
    const { result } = response;

    if (method === "Target.createTarget" && Value.Check(WithTargetId, result))
      await this.claim(result.targetId);
    else if (method === "Target.attachToTarget" && Value.Check(WithSessionId, result))
      this.sessions.add(result.sessionId);
    else if (method === "Target.getTargets" && Value.Check(WithTargetInfos, result)) {
      this.send({
        ...response,
        result: { targetInfos: result.targetInfos.filter((t) => this.targets.has(t.targetId)) },
      });

      return;
    }

    this.send(response);
  }

  /** Passes on an event of the agent's tabs. */
  notify(event: CdpEvent) {
    const { method, params, sessionId } = event;

    if (sessionId !== undefined) {
      if (!this.sessions.has(sessionId)) return;

      if (
        method === "Target.attachedToTarget" &&
        Value.Check(WithSessionId, params) &&
        Value.Check(WithTargetInfo, params)
      ) {
        this.sessions.add(params.sessionId);
        this.targets.add(params.targetInfo.targetId);
      }

      this.send(event);

      return;
    }

    if (method === "Target.targetCreated" && Value.Check(WithTargetInfo, params)) {
      const { targetId, openerId, parentFrameId } = params.targetInfo;
      this.foreign.set(targetId, event);

      if ([openerId, parentFrameId].some((id) => id !== undefined && this.targets.has(id)))
        void this.claim(targetId);
    } else if (method === "Target.targetInfoChanged" && Value.Check(WithTargetInfo, params)) {
      if (this.targets.has(params.targetInfo.targetId)) this.send(event);
    } else if (method === "Target.detachedFromTarget" && Value.Check(WithSessionId, params)) {
      if (this.sessions.delete(params.sessionId)) this.send(event);
    } else if (method === "Target.targetCrashed" && Value.Check(WithTargetId, params)) {
      if (this.targets.has(params.targetId)) this.send(event);
    } else if (method === "Target.targetDestroyed" && Value.Check(WithTargetId, params)) {
      this.foreign.delete(params.targetId);

      if (this.targets.delete(params.targetId)) this.send(event);
    }
  }

  private async claim(targetId: string) {
    this.targets.add(targetId);
    const created = this.foreign.get(targetId);
    this.foreign.delete(targetId);

    if (created) this.send(created);
    await this.prepare(targetId).catch(() => undefined);
  }

  private send(message: CdpResponse | CdpEvent) {
    this.client?.send(JSON.stringify(message));
  }

  close() {
    this.client?.terminate();
    this.server.close();
  }
}
