import { existsSync, readFileSync } from "node:fs";
import { basename, dirname } from "node:path";
import type { ExtensionContext } from "@earendil-works/pi-coding-agent";
import { run } from "../shared/exec";
import { customEntries } from "../shared/session";
import * as db from "./db";
import { branchSaid, entrySaid, locateSessions, type Said } from "./sessions";
import { period, today, type Period, type PeriodKind } from "./time";
import {
  appendLog,
  createTask,
  deleteTask,
  findTask,
  formatLog,
  LOG,
  logDate,
  logLines,
  noteLink,
  OPEN_ITEMS,
  OUTCOME,
  readTask,
  renderTask,
  sectionText,
  SUMMARY,
  taskAlias,
  taskId,
  taskLink,
  updateTask,
  wikilinkNumber,
  withSection,
  writeReview,
  type Task,
} from "./vault";
import {
  hasSecret,
  writeClose,
  writeLogLine,
  writeReviewText,
  type CloseRecord,
  type ReviewText,
  type Writer,
} from "./writer";

export const LINK_ENTRY = "memory-link";
const LOGGED_ENTRY = "memory-logged";

interface LinkEntry {
  task: number | null;
}

/** The task this session is linked to, carried along forks, clones, and worktree moves. */
export const sessionTask = (ctx: ExtensionContext): number | undefined =>
  customEntries<LinkEntry>(ctx.sessionManager.getBranch(), LINK_ENTRY).at(-1)?.data?.task ??
  undefined;

interface Place {
  repo?: string;
  branch?: string;
  worktree?: string;
}

const places = new Map<string, Promise<Place>>();

async function git(cwd: string, args: string[]): Promise<string | undefined> {
  const result = await run("git", args, undefined, cwd, 5_000);

  return result.code === 0 ? result.stdout.trim() : undefined;
}

async function findPlace(cwd: string): Promise<Place> {
  const [top, gitDir, commonDir, branch, originHead] = await Promise.all([
    git(cwd, ["rev-parse", "--show-toplevel"]),
    git(cwd, ["rev-parse", "--path-format=absolute", "--git-dir"]),
    git(cwd, ["rev-parse", "--path-format=absolute", "--git-common-dir"]),
    git(cwd, ["branch", "--show-current"]),
    git(cwd, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]),
  ]);

  if (!commonDir) return {};
  const onDefault = originHead?.replace(/^origin\//, "") === branch;

  return {
    repo: basename(dirname(commonDir)),
    branch: branch || undefined,
    worktree: top && gitDir !== commonDir && !onDefault ? top : undefined,
  };
}

/** The repository, branch, and branch worktree of a folder. The default branch has no worktree here, because many tasks share it. */
export function placeOf(cwd: string): Promise<Place> {
  const known = places.get(cwd);

  if (known) return known;
  const found = findPlace(cwd);
  places.set(cwd, found);

  return found;
}

const sessionId = (ctx: ExtensionContext) => ctx.sessionManager.getSessionId();

const withSession = (sessions: string[], id: string) =>
  sessions.includes(id) ? sessions : [...sessions, id];

function defaultTitle(writer: Writer, place: Place): string {
  const name = writer.pi.getSessionName();

  if (name) return name;

  const firstRequest = writer.ctx.sessionManager
    .getBranch()
    .flatMap(entrySaid)
    .find((m) => m.role === "user");

  return firstRequest?.text.split(/\s+/).slice(0, 10).join(" ") || place.branch || "Untitled task";
}

export interface TaskFields {
  title?: string;
  project?: string;
  tags?: string[];
  parent?: string;
  related?: string[];
  links?: string[];
}

const URL = /^https?:\/\/\S+$/;

const merged = (current: string[], added: string[] = []) => [...new Set([...current, ...added])];

function parentLink(reference: string, number?: number): string {
  const link = noteLink(reference);
  const parent = wikilinkNumber(link);

  if (parent === undefined)
    throw new Error(`The parent must be a task such as T-40, not ${reference}`);

  if (parent === number) throw new Error("A task cannot be its own parent.");

  return link;
}

function applyFields(task: Task, fields: TaskFields): Task {
  const badLink = fields.links?.find((link) => !URL.test(link));

  if (badLink) throw new Error(`Links are full http(s) URLs, not ${badLink}`);

  return {
    ...task,
    title: fields.title?.trim() || task.title,
    project: fields.project?.trim() || task.project,
    tags: merged(
      task.tags,
      fields.tags?.map((tag) => tag.trim().toLowerCase()),
    ),
    parent: fields.parent ? parentLink(fields.parent, task.number) : task.parent,
    related: merged(task.related, fields.related?.map(noteLink)),
    links: merged(task.links, fields.links),
  };
}

async function startTask(writer: Writer, fields: TaskFields, parent?: number): Promise<Task> {
  const place = await placeOf(writer.ctx.cwd);

  const created = await createTask({
    number: db.claimNumber(),
    title: fields.title?.trim() || defaultTitle(writer, place),
    created: today(),
    parent: parent ? parentLink(taskId(parent)) : undefined,
    ...place,
    sessions: [sessionId(writer.ctx)],
  });

  const task = await updateTask(created.number, (t) =>
    applyFields(t, { ...fields, title: undefined }),
  );

  if (place.worktree) db.removeCandidate(place.worktree);
  writer.pi.appendEntry<LinkEntry>(LINK_ENTRY, { task: task.number });

  return task;
}

/** Links this session to a task, and reopens the task if it was done. */
export async function linkTo(writer: Writer, number: number): Promise<Task> {
  const place = await placeOf(writer.ctx.cwd);
  const id = sessionId(writer.ctx);

  const task = await updateTask(number, (t) => ({
    ...t,
    status: "pending",
    closed: undefined,
    repo: t.repo ?? place.repo,
    branch: t.branch ?? place.branch,
    worktree: t.worktree ?? place.worktree,
    sessions: withSession(t.sessions, id),
  }));

  writer.pi.appendEntry<LinkEntry>(LINK_ENTRY, { task: number });

  return task;
}

export interface Ensured {
  task: Task;
  how: "linked" | "joined" | "started";
}

/** The pending task of this session; else the pending task of this worktree, joined; else a new task, a child when the worktree was spawned from one. */
export async function ensureTask(writer: Writer, fields: TaskFields = {}): Promise<Ensured> {
  db.refresh();
  const linked = sessionTask(writer.ctx);

  if (linked && db.task(linked)?.status === "pending") {
    const task = Object.keys(fields).length
      ? await updateTask(linked, (t) => applyFields(t, fields))
      : findTask(linked);

    return { task, how: "linked" };
  }

  const { worktree } = await placeOf(writer.ctx.cwd);
  const here = worktree ? db.pendingAt(worktree) : undefined;

  if (here) {
    await linkTo(writer, here.number);

    return { task: await updateTask(here.number, (t) => applyFields(t, fields)), how: "joined" };
  }

  const parent = worktree ? (db.candidateAt(worktree)?.parent ?? undefined) : undefined;

  return { task: await startTask(writer, fields, parent), how: "started" };
}

/** Adds the session to the task it inherited from the session it was forked, cloned, or moved from. */
export async function adoptInherited(writer: Writer): Promise<void> {
  const number = sessionTask(writer.ctx);

  if (!number || db.task(number)?.status !== "pending") return;
  const id = sessionId(writer.ctx);

  if (findTask(number).sessions.includes(id)) return;
  await updateTask(number, (t) => ({ ...t, sessions: withSession(t.sessions, id) }));
}

/** A new branch worktree becomes the worktree of this session's task when the session moves there, and else a candidate that /log or /wt done turns into a task. */
export async function noteNewWorktree(
  writer: Writer,
  path: string,
  branch: string,
  spawned: boolean,
): Promise<void> {
  db.refresh();
  const linked = sessionTask(writer.ctx);
  const row = linked ? db.task(linked) : undefined;
  const pending = row?.status === "pending" ? row : undefined;

  if (pending && !spawned && !pending.worktree) {
    await updateTask(pending.number, (t) => ({ ...t, worktree: path, branch }));

    return;
  }

  db.addCandidate(path, branch, pending?.number);
}

export async function unlink(writer: Writer): Promise<number | undefined> {
  const number = sessionTask(writer.ctx);

  if (!number) return undefined;
  const id = sessionId(writer.ctx);

  if (db.task(number))
    await updateTask(number, (t) => ({ ...t, sessions: t.sessions.filter((s) => s !== id) }));
  writer.pi.appendEntry<LinkEntry>(LINK_ENTRY, { task: null });

  return number;
}

export async function addLog(writer: Writer, number: number, text: string): Promise<Task> {
  if (hasSecret(text))
    throw new Error("The log line contains a secret. Write its variable name instead.");

  const task = await updateTask(number, (t) => appendLog(t, [formatLog(today(), text)]));

  writer.pi.appendEntry(LOGGED_ENTRY, {});

  return task;
}

/** The messages on this session's branch since its last log line. */
export function unloggedSaid(ctx: ExtensionContext): Said[] {
  const branch = ctx.sessionManager.getBranch();
  const lastLog = customEntries(branch, LOGGED_ENTRY).at(-1);

  return branch.slice(lastLog ? branch.indexOf(lastLog) + 1 : 0).flatMap(entrySaid);
}

/** Writes one log line for the messages since the last one. Returns the line, or undefined when nothing is worth keeping. */
export async function logRecent(writer: Writer, number: number): Promise<string | undefined> {
  const said = unloggedSaid(writer.ctx);

  if (!said.length) return undefined;
  const line = await writeLogLine(writer, said);

  if (line) await addLog(writer, number, line);

  return line;
}

export const updateFields = (number: number, fields: TaskFields) =>
  updateTask(number, (t) => applyFields(t, fields));

const byDate = (lines: string[]) =>
  lines
    .map((line, i) => ({ line, i, date: logDate(line) ?? "" }))
    .sort((a, b) => a.date.localeCompare(b.date) || a.i - b.i)
    .map(({ line }) => line);

function applyRecord(task: Task, record: CloseRecord): Task {
  const written = withSection(
    withSection(withSection(task, SUMMARY, record.summary), OUTCOME, record.outcome),
    OPEN_ITEMS,
    record.open_items.map((item) => `- ${item}`).join("\n"),
  );

  const logged = appendLog(
    written,
    record.log.map((line) => formatLog(line.date, line.text, line.kind)),
  );

  return {
    ...withSection(logged, LOG, byDate(logLines(logged)).join("\n")),
    title: record.title,
    status: "done",
    closed: today(),
    impact: record.impact || undefined,
    tags: merged(task.tags, record.tags),
    links: merged(task.links, record.links),
  };
}

/** Writes the summary, outcome, and impact of a task from all its sessions, and marks it done. */
export async function closeTask(writer: Writer, number: number): Promise<Task> {
  db.refresh();
  const task = findTask(number);
  const indexed = new Map(db.sessionsOf(number).map((s) => [s.id, s.file]));
  const located = locateSessions(new Set(task.sessions.filter((id) => !indexed.get(id))));

  const transcripts = task.sessions.flatMap((session) => {
    const file = indexed.get(session) || located.get(session);

    return file && existsSync(file) ? [{ session, said: branchSaid(file) }] : [];
  });

  const record = await writeClose(writer, renderTask(task), transcripts);
  const closed = await updateTask(number, (t) => applyRecord(t, record));

  if (closed.worktree) db.removeCandidate(closed.worktree);

  return closed;
}

export async function dropTask(writer: Writer, number: number): Promise<string> {
  const file = await deleteTask(number);

  if (sessionTask(writer.ctx) === number)
    writer.pi.appendEntry<LinkEntry>(LINK_ENTRY, { task: null });

  return file;
}

/** What the footer shows: the linked task, a pending task in this worktree that /log joins, or a new branch that /log starts a task for. */
export async function statusText(ctx: ExtensionContext): Promise<string | undefined> {
  db.refresh();
  const linked = sessionTask(ctx);

  if (linked && db.task(linked)?.status === "pending") return `log:${taskId(linked)}`;
  const { worktree } = await placeOf(ctx.cwd);

  if (!worktree) return undefined;
  const here = db.pendingAt(worktree);

  if (here) return `log:${taskId(here.number)}?`;

  return db.candidateAt(worktree) ? "log:new?" : undefined;
}

export function pendingReport(): string {
  db.refresh();
  const now = Date.parse(today());

  const lines = db.search({ status: "pending", limit: 200 }).map((row) => {
    const idle = Math.round((now - Date.parse(row.last_active)) / 86_400_000);

    return `${taskId(row.number)} ${row.title}${row.repo ? ` · ${row.repo}` : ""} · last active ${row.last_active}${idle > 14 ? ` (idle ${idle} days)` : ""}`;
  });

  return lines.length ? lines.join("\n") : "No pending tasks.";
}

export function taskDetails(number: number) {
  db.refresh();
  const row = db.task(number);

  if (!row) throw new Error(`No task ${taskId(number)}`);

  return {
    row,
    content: readFileSync(row.file, "utf8"),
    subtasks: db.search({ parent: number, limit: 200 }),
    sessions: db.sessionsOf(number),
  };
}

const count = (n: number, noun: string) => `${n} ${noun}${n === 1 ? "" : "s"}`;

const firstSentence = (text: string) => /^[^.!?]*[.!?]?/.exec(text)?.[0].trim() ?? "";

function taskBrief(task: Task, p: Period): string {
  const log = logLines(task).filter((line) => {
    const date = logDate(line);

    return date !== undefined && date >= p.start && date <= p.end;
  });

  return [
    `${taskId(task.number)} ${task.title} [${task.status}${task.closed ? ` ${task.closed}` : ""}]${task.project ? ` project: ${task.project}` : ""}`,
    task.impact && `impact: ${task.impact}`,
    sectionText(task, SUMMARY) && `summary: ${sectionText(task, SUMMARY)}`,
    sectionText(task, OUTCOME) && `outcome: ${sectionText(task, OUTCOME)}`,
    ...(log.length ? ["log:", ...log] : []),
  ]
    .filter(Boolean)
    .join("\n");
}

function renderReview(p: Period, tasks: Task[], text: ReviewText): string {
  const stats = db.activity(p.start, p.end);
  const byNumber = new Map(tasks.map((t) => [t.number, t]));

  const linkified = (line: string) =>
    line.replace(/\bT-(\d+)\b/g, (id, n: string) => {
      const task = byNumber.get(Number(n));

      return task ? taskAlias(task) : id;
    });

  const isDone = (t: Task) =>
    t.status === "done" && t.closed !== undefined && t.closed >= p.start && t.closed <= p.end;

  const entry = (t: Task) => {
    const stat = stats.get(t.number);
    const note = t.impact || firstSentence(sectionText(t, SUMMARY));

    return [
      `- ${taskLink(t)}`,
      !isDone(t) && t.created >= p.start ? " (new)" : "",
      note ? `: ${note}` : "",
      stat ? ` · ${count(stat.sessions, "session")}, ${count(stat.days, "day")}` : "",
    ].join("");
  };

  const done = tasks.filter(isDone);
  const open = tasks.filter((t) => !isDone(t));
  const group = (t: Task) => t.project ?? t.repo ?? "other";

  const rows = [...new Set(tasks.map(group))].sort().map((name) => {
    const own = tasks.filter((t) => group(t) === name);
    const sessions = own.reduce((total, t) => total + (stats.get(t.number)?.sessions ?? 0), 0);

    return `| ${name} | ${own.filter(isDone).length} | ${own.filter((t) => !isDone(t)).length} | ${sessions} |`;
  });

  return [
    "---",
    "type: review",
    `period: ${p.kind}`,
    `start: ${p.start}`,
    `end: ${p.end}`,
    `created: ${today()}`,
    "tasks:",
    ...tasks.map((t) => `  - ${JSON.stringify(taskLink(t))}`),
    "---",
    "",
    `# ${p.title}`,
    "",
    linkified(text.summary),
    "",
    "## Highlights",
    "",
    ...text.highlights.map((line) => `- ${linkified(line)}`),
    ...(done.length ? ["", "## Done", "", ...done.map(entry)] : []),
    ...(open.length ? ["", "## In progress", "", ...open.map(entry)] : []),
    "",
    "## Stats",
    "",
    "| Project | Done | In progress | Sessions |",
    "| --- | --- | --- | --- |",
    ...rows,
    "",
    `Active days: ${db.activeDays(p.start, p.end)}`,
    "",
  ].join("\n");
}

/** Writes the review of a week, month, or year into the vault. */
export async function review(
  writer: Writer,
  kind: PeriodKind,
  spec?: string,
): Promise<{ file: string; period: Period; tasks: number }> {
  const p = period(kind, spec);

  db.refresh();

  const tasks = db
    .search({ since: p.start, until: p.end, limit: 10_000 })
    .sort((a, b) => a.number - b.number)
    .map((row) => readTask(row.file));

  if (!tasks.length) throw new Error(`No task has activity in ${p.title}.`);
  const text = await writeReviewText(writer, p, tasks.map((t) => taskBrief(t, p)).join("\n\n"));

  return {
    file: await writeReview(p.name, renderReview(p, tasks, text)),
    period: p,
    tasks: tasks.length,
  };
}
