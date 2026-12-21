import { closeSync, existsSync, openSync, readdirSync, readSync, statSync } from "node:fs";
import { join } from "node:path";
import { getAgentDir, SessionManager, type SessionEntry } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { Value } from "typebox/value";

/** One user or assistant message, as text. */
export interface Said {
  at: number;
  role: "user" | "assistant";
  text: string;
}

const MessageLine = Type.Object({
  type: Type.Literal("message"),
  message: Type.Object({
    role: Type.Union([Type.Literal("user"), Type.Literal("assistant")]),
    content: Type.Union([
      Type.String(),
      Type.Array(Type.Object({ type: Type.String(), text: Type.Optional(Type.String()) })),
    ]),
    timestamp: Type.Number(),
  }),
});

type Content = string | { type: string; text?: string }[];

const plainText = (content: Content) =>
  (typeof content === "string"
    ? content
    : content
        .flatMap((block) => (block.type === "text" && block.text ? [block.text] : []))
        .join("\n")
  )
    .replace(/<skill\b[^>]*>[\s\S]*?<\/skill>/g, "")
    .trim();

function lineSaid(line: string): Said[] {
  if (!line.includes('"role":"user"') && !line.includes('"role":"assistant"')) return [];

  let entry;

  try {
    entry = JSON.parse(line);
  } catch {
    return [];
  }

  if (!Value.Check(MessageLine, entry)) return [];
  const text = plainText(entry.message.content);

  return text ? [{ at: entry.message.timestamp, role: entry.message.role, text }] : [];
}

/** Messages in the complete lines after byte `from`, and the byte offset after the last complete line. */
export function readSaid(file: string, from: number): { said: Said[]; offset: number } {
  const size = statSync(file).size;

  if (size <= from) return { said: [], offset: from };
  const buffer = Buffer.alloc(size - from);
  const fd = openSync(file, "r");

  try {
    readSync(fd, buffer, 0, buffer.length, from);
  } finally {
    closeSync(fd);
  }

  const end = buffer.lastIndexOf(0x0a) + 1;

  return {
    said: buffer.subarray(0, end).toString("utf8").split("\n").flatMap(lineSaid),
    offset: from + end,
  };
}

export const entrySaid = (entry: SessionEntry): Said[] => {
  if (entry.type !== "message") return [];
  const { message } = entry;

  if (message.role !== "user" && message.role !== "assistant") return [];
  const text = plainText(message.content);

  return text ? [{ at: message.timestamp, role: message.role, text }] : [];
};

/** The messages on the session's current branch, without abandoned branches. */
export const branchSaid = (file: string): Said[] =>
  SessionManager.open(file).getBranch().flatMap(entrySaid);

/** Finds the files of the given session ids among all pi sessions. */
export function locateSessions(ids: ReadonlySet<string>): Map<string, string> {
  const root = join(getAgentDir(), "sessions");

  if (!ids.size || !existsSync(root)) return new Map();

  return new Map(
    readdirSync(root, { withFileTypes: true }).flatMap((dir) =>
      dir.isDirectory()
        ? readdirSync(join(root, dir.name)).flatMap((name) => {
            const id = /_([^_]+)\.jsonl$/.exec(name)?.[1];

            return id && ids.has(id) ? [[id, join(root, dir.name, name)] as const] : [];
          })
        : [],
    ),
  );
}
