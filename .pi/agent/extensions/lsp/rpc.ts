import type { Socket } from "node:net";
import { decodeMultiStream, encode } from "@msgpack/msgpack";
import { type Static, Type } from "typebox";
import { Value } from "typebox/value";
import type { Json } from "../shared/json";

const Response = Type.Tuple([
  Type.Literal(1),
  Type.Number(),
  Type.Union([Type.Null(), Type.Tuple([Type.Number(), Type.String()])]),
  Type.Unsafe<Json>(Type.Unknown()),
]);

type Response = Static<typeof Response>;

export class NvimClient {
  private nextId = 0;
  private closed = false;
  private readonly pending = new Map<number, PromiseWithResolvers<Json>>();

  constructor(private readonly socket: Socket) {
    void this.read();
  }

  lua(code: string, args: readonly Json[] = []): Promise<Json> {
    return this.request("nvim_exec_lua", code, args);
  }

  request(method: string, ...params: Json[]): Promise<Json> {
    if (this.closed) return Promise.reject(new Error("nvim closed the connection"));
    const id = this.nextId++;
    const call = Promise.withResolvers<Json>();
    this.pending.set(id, call);
    this.socket.write(encode([0, id, method, params]));

    return call.promise;
  }

  private async read() {
    try {
      for await (const message of decodeMultiStream(this.socket))
        if (Value.Check(Response, message)) this.settle(message);
    } catch {
      this.socket.destroy();
    }

    this.closed = true;

    for (const call of this.pending.values()) call.reject(new Error("nvim closed the connection"));
    this.pending.clear();
  }

  private settle([, id, error, result]: Response) {
    const call = this.pending.get(id);
    this.pending.delete(id);

    if (error) call?.reject(new Error(error[1]));
    else call?.resolve(result);
  }
}
