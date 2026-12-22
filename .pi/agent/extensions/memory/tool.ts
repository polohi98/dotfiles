import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type, type Static } from "typebox";
import * as db from "./db";
import {
  addLog,
  closeTask,
  ensureTask,
  linkTo,
  review,
  sessionTask,
  taskDetails,
  updateFields,
  type TaskFields,
} from "./ops";
import { parseDayOrSpan, PERIOD_KINDS } from "./time";
import { taskId, type Task } from "./vault";

const TaskSummary = Type.Object({
  id: Type.String(),
  title: Type.String(),
  status: Type.Enum(["pending", "done"]),
  created: Type.String(),
  closed: Type.Optional(Type.String()),
  repo: Type.Optional(Type.String()),
  project: Type.Optional(Type.String()),
  impact: Type.Optional(Type.String()),
  file: Type.String(),
  last_active: Type.Optional(Type.String()),
  match: Type.Optional(
    Type.Object({
      source: Type.Enum(["task", "session"]),
      at: Type.Optional(Type.String()),
      snippet: Type.String(),
    }),
  ),
});

type TaskSummary = Static<typeof TaskSummary>;

const Output = Type.Object({
  task: Type.Optional(TaskSummary),
  how: Type.Optional(Type.String({ description: "log: linked, joined, or started" })),
  tasks: Type.Optional(Type.Array(TaskSummary)),
  subtasks: Type.Optional(Type.Array(TaskSummary)),
  sessions: Type.Optional(
    Type.Array(
      Type.Object({
        id: Type.String(),
        file: Type.String(),
        last_at: Type.Optional(Type.String()),
        messages: Type.Number(),
      }),
    ),
  ),
  content: Type.Optional(Type.String()),
  file: Type.Optional(Type.String()),
  problems: Type.Optional(Type.Array(Type.String())),
});

type Output = Static<typeof Output>;

const fromRow = (row: db.Hit): TaskSummary => ({
  id: taskId(row.number),
  title: row.title,
  status: row.status,
  created: row.created,
  closed: row.closed ?? undefined,
  repo: row.repo ?? undefined,
  project: row.project ?? undefined,
  impact: row.impact ?? undefined,
  file: row.file,
  last_active: row.last_active,
  match: row.match,
});

const fromTask = (task: Task): TaskSummary => ({
  id: taskId(task.number),
  title: task.title,
  status: task.status,
  created: task.created,
  closed: task.closed,
  repo: task.repo,
  project: task.project,
  impact: task.impact,
  file: task.file,
});

const line = (t: TaskSummary) =>
  [
    `${t.id} ${t.title} [${t.status}${t.closed ? ` ${t.closed}` : ""}]`,
    t.repo,
    t.project,
    t.impact,
    t.last_active && `last active ${t.last_active}`,
  ]
    .filter(Boolean)
    .join(" · ") +
  (t.match ? `\n  ${t.match.source}${t.match.at ? ` ${t.match.at}` : ""}: ${t.match.snippet}` : "");

const reply = (text: string, structuredContent: Output) => ({
  content: [{ type: "text" as const, text }],
  details: undefined,
  structuredContent,
});

function parseTask(reference: string): number {
  const match = /^T-?(\d+)$/i.exec(reference.trim());

  if (!match) throw new Error(`Name a task by its ID, such as T-42, not ${reference}`);

  return Number(match[1]);
}

export function registerMemoryTool(
  pi: ExtensionAPI,
  onChange: (ctx: ExtensionContext) => Promise<void>,
): void {
  pi.registerTool({
    name: "memory",
    label: "Memory",
    executionMode: "sequential",
    annotations: {
      readOnlyHint: false,
      destructiveHint: true,
      idempotentHint: false,
      openWorldHint: false,
    },
    description:
      "The user's work memory: numbered tasks such as T-42 in their Obsidian vault, each linked to the pi sessions that worked on it. `log`, `update`, `close`, and `review` write to the vault, so call them only at the user's request. `log`: when the user asks to log or remember work, add the dated line `text` to `task` or this session's task, and link this session to it. A session without a task starts one, and a done task reopens. `update`: set the title or project, or add tags, a parent, related tasks or notes, and links. `close`: when the user says a task is finished, write its summary, outcome, and impact from all its sessions, and mark it done. `review`: write the review of a week, month, or year into the vault. `search` and `get` only read, for any request about past work. `search`: tasks by time range, status, repo, project, tag, and free text over the tasks and their sessions. `get`: one task with its file, subtasks, and sessions.",
    parameters: Type.Object({
      action: Type.Enum(["log", "update", "close", "get", "search", "review"]),
      task: Type.Optional(
        Type.String({ description: "Task ID such as T-42. Default: this session's task" }),
      ),
      text: Type.Optional(
        Type.String({
          description:
            "log: one line of at most 25 words, past tense with no subject, exact identifiers such as ticket numbers and paths, no secrets",
        }),
      ),
      title: Type.Optional(Type.String({ description: "log, update: at most 10 words" })),
      project: Type.Optional(
        Type.String({
          description: "log, update, search: grouping across repositories, such as eks-platform",
        }),
      ),
      tags: Type.Optional(
        Type.Array(Type.String(), { description: "log, update: lowercase kebab-case tags to add" }),
      ),
      parent: Type.Optional(
        Type.String({ description: "log, update: parent task ID. search: list its subtasks" }),
      ),
      related: Type.Optional(
        Type.Array(Type.String(), {
          description: "log, update: task IDs or vault note names to add",
        }),
      ),
      links: Type.Optional(
        Type.Array(Type.String(), {
          description: "log, update: full URLs of tickets, MRs, PRs, docs, or dashboards to add",
        }),
      ),
      query: Type.Optional(Type.String({ description: "search: free text" })),
      since: Type.Optional(
        Type.String({
          description: "search: YYYY-MM-DD, or a span back from today such as 2w, 3m, or 1y",
        }),
      ),
      until: Type.Optional(Type.String({ description: "search: YYYY-MM-DD or a span" })),
      status: Type.Optional(Type.Enum(["pending", "done"], { description: "search" })),
      repo: Type.Optional(
        Type.String({ description: "search: repository folder name, such as infra" }),
      ),
      tag: Type.Optional(Type.String({ description: "search: one tag" })),
      limit: Type.Optional(
        Type.Number({ minimum: 1, maximum: 200, description: "search: default 20" }),
      ),
      period: Type.Optional(Type.Enum(PERIOD_KINDS, { description: "review" })),
      at: Type.Optional(
        Type.String({
          description: "review: 2026-W51, 2026-12, 2026, or last. Default: the current period",
        }),
      ),
    }),
    outputSchema: Output,
    async execute(_id, params, signal, _onUpdate, ctx) {
      const writer = { pi, ctx, signal };
      const named = params.task ? parseTask(params.task) : undefined;

      const fields: TaskFields = {
        title: params.title,
        project: params.project,
        tags: params.tags,
        parent: params.parent,
        related: params.related,
        links: params.links,
      };

      const target = () => {
        const number = named ?? sessionTask(ctx);

        if (!number) throw new Error("This session has no task. Pass `task`, such as T-42.");

        return number;
      };

      if (params.action === "log") {
        if (!params.text?.trim()) throw new Error("Pass `text`, the line to log.");

        const ensured = named
          ? { task: await linkTo(writer, named), how: "linked" }
          : await ensureTask(writer, fields);

        const task = await addLog(writer, ensured.task.number, params.text);

        await onChange(ctx);

        return reply(
          `Logged to ${taskId(task.number)} ${task.title} (${ensured.how}): ${task.file}`,
          {
            task: fromTask(task),
            how: ensured.how,
          },
        );
      }

      if (params.action === "update") {
        const task = await updateFields(target(), fields);

        return reply(`Updated ${taskId(task.number)} ${task.title}: ${task.file}`, {
          task: fromTask(task),
        });
      }

      if (params.action === "close") {
        const task = await closeTask(writer, target());

        await onChange(ctx);

        return reply(
          `Closed ${taskId(task.number)} ${task.title}${task.impact ? `. Impact: ${task.impact}` : ""}\n${task.file}`,
          { task: fromTask(task) },
        );
      }

      if (params.action === "get") {
        const details = taskDetails(target());
        const subtasks = details.subtasks.map(fromRow);

        return reply(
          [
            details.content,
            ...(subtasks.length ? ["Subtasks:", ...subtasks.map(line)] : []),
            `Sessions: ${details.sessions.map((s) => `${s.id} (${s.messages} messages, last ${s.last_at ?? "unknown"})`).join(", ") || "none"}`,
          ].join("\n"),
          {
            task: fromRow(details.row),
            subtasks,
            sessions: details.sessions.map((s) => ({ ...s, last_at: s.last_at ?? undefined })),
            content: details.content,
          },
        );
      }

      if (params.action === "search") {
        const problems = db.refresh();

        const tasks = db
          .search({
            query: params.query,
            since: params.since ? parseDayOrSpan(params.since) : undefined,
            until: params.until ? parseDayOrSpan(params.until) : undefined,
            status: params.status,
            repo: params.repo,
            project: params.project,
            tag: params.tag,
            parent: params.parent ? parseTask(params.parent) : undefined,
            limit: params.limit,
          })
          .map(fromRow);

        return reply(
          [
            tasks.length ? tasks.map(line).join("\n") : "No task matches.",
            ...(problems.length ? [`Unreadable task files: ${problems.join("; ")}`] : []),
          ].join("\n"),
          { tasks, problems: problems.length ? problems : undefined },
        );
      }

      if (!params.period) throw new Error("Pass `period`: week, month, or year.");
      const written = await review(writer, params.period, params.at);

      return reply(
        `Wrote ${written.period.title} review with ${written.tasks} tasks: ${written.file}`,
        {
          file: written.file,
        },
      );
    },
  });
}
