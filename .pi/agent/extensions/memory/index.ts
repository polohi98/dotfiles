import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { fuzzyFilter, Loader } from "@earendil-works/pi-tui";
import { Type } from "typebox";
import { Value } from "typebox/value";
import { errorMessage } from "../shared/error";
import * as db from "./db";
import {
  addLog,
  adoptInherited,
  closeTask,
  dropTask,
  ensureTask,
  linkTo,
  logRecent,
  bindWorktreeOrAddCandidate,
  pendingReport,
  placeOf,
  review,
  sessionTask,
  statusText,
  unlink,
  updateFields,
  type Ensured,
} from "./ops";
import { PERIOD_KINDS } from "./time";
import { registerMemoryTool } from "./tool";
import { taskId } from "./vault";

const STATUS_KEY = "memory";

const Created = Type.Object({
  path: Type.String(),
  branch: Type.String(),
  spawned: Type.Boolean(),
});

const Finishing = Type.Object({
  path: Type.String(),
  branch: Type.Optional(Type.String()),
  waitFor: Type.Function([Type.Any()], Type.Void()),
});

const LOG_SUBCOMMANDS = {
  done: "Close a task: write its summary, outcome, and impact from all its sessions",
  link: "Add ticket, MR, PR, or doc URLs to this session's task",
  pending: "List pending tasks",
  off: "Unlink this session from its task",
  drop: "Delete a task file",
};

const taskNumber = (reference: string | undefined, ctx: ExtensionContext): number => {
  const match = reference && /^T-?(\d+)$/i.exec(reference);

  if (reference && !match) throw new Error(`Name a task by its ID, such as T-42, not ${reference}`);
  const number = match ? Number(match[1]) : sessionTask(ctx);

  if (!number) throw new Error("This session has no task. Name one, such as T-42.");

  return number;
};

async function busy<T>(ctx: ExtensionContext, label: string, work: () => Promise<T>): Promise<T> {
  ctx.ui.setWidget(STATUS_KEY, (tui, theme) => {
    const loader = new Loader(
      tui,
      (s) => theme.fg("accent", s),
      (s) => theme.fg("muted", s),
      `memory: ${label}`,
    );

    return Object.assign(loader, { dispose: () => loader.stop() });
  });

  try {
    return await work();
  } finally {
    ctx.ui.setWidget(STATUS_KEY, undefined);
  }
}

const describe = ({ task, how }: Ensured) =>
  `${how === "started" ? "Started" : how === "joined" ? "Joined" : "Logged to"} ${taskId(task.number)} ${task.title}`;

export default function (pi: ExtensionAPI) {
  if (process.env.PI_IS_SUBAGENT === "1") return;

  let current: ExtensionContext | undefined;

  const showStatus = async (ctx: ExtensionContext) => {
    try {
      ctx.ui.setStatus(STATUS_KEY, await statusText(ctx));
    } catch (e) {
      ctx.ui.notify(`memory: ${errorMessage(e)}`, "warning");
    }
  };

  registerMemoryTool(pi, showStatus);

  pi.on("session_start", async (_event, ctx) => {
    current = ctx;

    try {
      const problems = db.refresh();
      await adoptInherited({ pi, ctx });

      if (problems.length) ctx.ui.notify(`memory: ${problems.join("; ")}`, "warning");
    } catch (e) {
      ctx.ui.notify(`memory: ${errorMessage(e)}`, "warning");
    }

    await showStatus(ctx);
  });

  pi.on("session_tree", async (_event, ctx) => showStatus(ctx));

  pi.events.on("worktree:created", async (data) => {
    const ctx = current;

    if (!ctx || !Value.Check(Created, data)) return;

    try {
      await bindWorktreeOrAddCandidate({ pi, ctx }, data.path, data.branch, data.spawned);
      await showStatus(ctx);
    } catch (e) {
      ctx.ui.notify(`memory: ${errorMessage(e)}`, "warning");
    }
  });

  const finishWorktree = async (path: string, branch: string | undefined) => {
    const ctx = current;

    if (!ctx) return;
    const writer = { pi, ctx };

    try {
      db.refresh();
      const linked = sessionTask(ctx);
      const linkedRow = linked ? db.task(linked) : undefined;
      const inside = (await placeOf(ctx.cwd)).worktree === path;

      const task =
        db.pendingAt(path) ?? (inside && linkedRow?.status === "pending" ? linkedRow : undefined);

      if (task) {
        const closed = await busy(ctx, `closing ${taskId(task.number)}`, () =>
          closeTask(writer, task.number),
        );

        ctx.ui.notify(`Closed ${taskId(closed.number)} ${closed.title}`);

        return;
      }

      const candidate = db.candidateAt(path);

      db.removeCandidate(path);

      if (!candidate || !inside) return;

      const wanted = await ctx.ui.confirm(
        "Log this work?",
        `Branch ${branch ?? candidate.branch} has no task. Create one from this session and close it?`,
        { blockedKind: "question" },
      );

      if (!wanted) return;

      const closed = await busy(ctx, "writing the task", async () =>
        closeTask(writer, (await ensureTask(writer)).task.number),
      );

      ctx.ui.notify(`Closed ${taskId(closed.number)} ${closed.title}`);
    } catch (e) {
      ctx.ui.notify(`memory: ${errorMessage(e)}`, "error");
    }
  };

  pi.events.on("worktree:finishing", (data) => {
    if (Value.Check(Finishing, data)) data.waitFor(finishWorktree(data.path, data.branch));
  });

  pi.registerCommand("log", {
    description:
      "Link this session to a task and log its latest work; /log T-42 joins a task, /log <text> logs that line, /log done|link|pending|off|drop",
    getArgumentCompletions: (prefix) => {
      const typed = prefix.trimStart();
      const taskArg = /^(done|drop)\s+(.*)$/.exec(typed);

      const tasks = (command: string) => {
        try {
          db.refresh();

          return db.search({ status: "pending", limit: 50 }).map((row) => ({
            value: `${command}${taskId(row.number)}`,
            label: taskId(row.number),
            description: [row.title, row.repo].filter(Boolean).join(" · "),
          }));
        } catch {
          return [];
        }
      };

      const matchingTasks = (command: string, query: string) =>
        fuzzyFilter(tasks(command), query, (item) => `${item.label} ${item.description}`);

      const items = taskArg
        ? matchingTasks(`${taskArg[1]} `, taskArg[2])
        : [
            ...matchingTasks("", typed),
            ...fuzzyFilter(
              Object.entries(LOG_SUBCOMMANDS).map(([value, description]) => ({
                value,
                label: value,
                description,
              })),
              typed,
              (item) => item.value,
            ),
          ];

      return items.length ? items : null;
    },
    handler: async (args, ctx) => {
      const writer = { pi, ctx };
      const text = args.trim();
      const [first = "", ...rest] = text.split(/\s+/);

      try {
        if (first === "pending") {
          ctx.ui.notify(pendingReport());

          return;
        }

        if (first === "off") {
          const number = await unlink(writer);

          ctx.ui.notify(number ? `Unlinked from ${taskId(number)}` : "This session has no task.");

          return;
        }

        if (first === "done") {
          const number = taskNumber(rest[0], ctx);

          const task = await busy(ctx, `closing ${taskId(number)}`, () =>
            closeTask(writer, number),
          );

          ctx.ui.notify(
            `Closed ${taskId(task.number)} ${task.title}${task.impact ? `\nImpact: ${task.impact}` : ""}`,
          );

          return;
        }

        if (first === "drop") {
          const number = taskNumber(rest[0], ctx);

          if (!(await ctx.ui.confirm(`Delete ${taskId(number)}?`, "The task file is removed.")))
            return;
          ctx.ui.notify(`Deleted ${await dropTask(writer, number)}`);

          return;
        }

        if (first === "link") {
          if (!rest.length) throw new Error("Usage: /log link <url> [url…]");
          const task = await updateFields(taskNumber(undefined, ctx), { links: rest });

          ctx.ui.notify(`Linked ${rest.length} URL(s) to ${taskId(task.number)} ${task.title}`);

          return;
        }

        if (/^T-?\d+$/i.test(first) && rest.length === 0) {
          const task = await linkTo(writer, taskNumber(first, ctx));
          const line = await busy(ctx, "writing a log line", () => logRecent(writer, task.number));

          ctx.ui.notify(`Linked to ${taskId(task.number)} ${task.title}${line ? `\n${line}` : ""}`);

          return;
        }

        const ensured = await ensureTask(writer);

        if (text) {
          await addLog(writer, ensured.task.number, text);
          ctx.ui.notify(`${describe(ensured)}\n${text}`);

          return;
        }

        const line = await busy(ctx, "writing a log line", () =>
          logRecent(writer, ensured.task.number),
        );

        ctx.ui.notify(`${describe(ensured)}${line ? `\n${line}` : ""}`);
      } catch (e) {
        ctx.ui.notify(`memory: ${errorMessage(e)}`, "error");
      } finally {
        await showStatus(ctx);
      }
    },
  });

  pi.registerCommand("review", {
    description:
      "Write the review of a week, month, or year into the vault: /review week|month|year [2026-W51|2026-12|2026|last]",
    getArgumentCompletions: (prefix) => {
      const items = PERIOD_KINDS.flatMap((kind) =>
        kind.startsWith(prefix.trim()) ? [{ value: kind, label: kind }] : [],
      );

      return items.length ? items : null;
    },
    handler: async (args, ctx) => {
      const [word = "", spec] = args.trim().split(/\s+/);
      const kind = PERIOD_KINDS.find((k) => k === word);

      if (!kind) {
        ctx.ui.notify("Usage: /review week|month|year [2026-W51|2026-12|2026|last]", "warning");

        return;
      }

      try {
        const written = await busy(ctx, `writing the ${kind} review`, () =>
          review({ pi, ctx }, kind, spec),
        );

        ctx.ui.notify(
          `Wrote ${written.period.title} review (${written.tasks} tasks)\n${written.file}`,
        );
      } catch (e) {
        ctx.ui.notify(`memory: ${errorMessage(e)}`, "error");
      }
    },
  });
}
