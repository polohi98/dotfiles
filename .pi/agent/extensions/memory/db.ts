import { existsSync, mkdirSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { DatabaseSync, type SQLInputValue, type SQLOutputValue } from "node:sqlite";
import { Type, type Static, type TSchema } from "typebox";
import { Value } from "typebox/value";
import { errorMessage } from "../shared/error";
import { locateSessions, readSaid } from "./sessions";
import { localMinute } from "./time";
import {
  logDate,
  logLines,
  readTask,
  taskFiles,
  wikilinkNumber,
  type Status,
  type Task,
} from "./vault";

const VERSION = 1;

const INDEX = `
CREATE TABLE tasks (
  number INTEGER PRIMARY KEY,
  file TEXT NOT NULL,
  mtime REAL NOT NULL,
  title TEXT NOT NULL,
  status TEXT NOT NULL,
  created TEXT NOT NULL,
  closed TEXT,
  parent INTEGER,
  repo TEXT,
  branch TEXT,
  worktree TEXT,
  project TEXT,
  impact TEXT,
  tags TEXT NOT NULL,
  last_log TEXT,
  last_active TEXT NOT NULL
);
CREATE VIRTUAL TABLE task_text USING fts5 (number UNINDEXED, title, body, tags, links);
CREATE TABLE sessions (
  id TEXT NOT NULL,
  task INTEGER NOT NULL,
  file TEXT NOT NULL DEFAULT '',
  size INTEGER NOT NULL DEFAULT -1,
  mtime REAL NOT NULL DEFAULT 0,
  offset INTEGER NOT NULL DEFAULT 0,
  last_at TEXT,
  PRIMARY KEY (id, task)
);
CREATE VIRTUAL TABLE messages USING fts5 (session UNINDEXED, task UNINDEXED, at UNINDEXED, role UNINDEXED, text);
`;

const STATE = `
CREATE TABLE IF NOT EXISTS claims (number INTEGER PRIMARY KEY);
CREATE TABLE IF NOT EXISTS candidates (worktree TEXT PRIMARY KEY, branch TEXT NOT NULL, parent INTEGER);
`;

let connection: DatabaseSync | undefined;

function db(): DatabaseSync {
  if (connection) return connection;
  const dir = join(homedir(), ".local", "state", "pi-memory");
  mkdirSync(dir, { recursive: true });
  const opened = new DatabaseSync(join(dir, "index.db"));
  opened.exec("PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 5000;");
  opened.exec(STATE);

  const version = opened.prepare("PRAGMA user_version").get()?.user_version;

  if (version !== VERSION) {
    opened.exec(
      `DROP TABLE IF EXISTS tasks; DROP TABLE IF EXISTS task_text; DROP TABLE IF EXISTS sessions; DROP TABLE IF EXISTS messages; ${INDEX} PRAGMA user_version = ${VERSION};`,
    );
  }

  connection = opened;

  return opened;
}

function checked<S extends TSchema>(schema: S, row: Record<string, SQLOutputValue>): Static<S> {
  if (Value.Check(schema, row)) return row;

  throw new Error(`memory index: unexpected row ${JSON.stringify(row)}`);
}

const all = <S extends TSchema>(schema: S, sql: string, ...params: SQLInputValue[]) =>
  db()
    .prepare(sql)
    .all(...params)
    .map((row) => checked(schema, row));

const run = (sql: string, ...params: SQLInputValue[]) =>
  db()
    .prepare(sql)
    .run(...params);

function transaction<T>(work: () => T): T {
  db().exec("BEGIN IMMEDIATE");

  try {
    const result = work();
    db().exec("COMMIT");

    return result;
  } catch (e) {
    db().exec("ROLLBACK");
    throw e;
  }
}

const Text = Type.String();
const MaybeText = Type.Union([Type.String(), Type.Null()]);
const MaybeNumber = Type.Union([Type.Number(), Type.Null()]);

const TaskRow = Type.Object({
  number: Type.Number(),
  file: Text,
  title: Text,
  status: Type.Union([Type.Literal("pending"), Type.Literal("done")]),
  created: Text,
  closed: MaybeText,
  parent: MaybeNumber,
  repo: MaybeText,
  branch: MaybeText,
  worktree: MaybeText,
  project: MaybeText,
  impact: MaybeText,
  last_active: Text,
});

export type TaskRow = Static<typeof TaskRow>;

const TASK_COLUMNS =
  "t.number, t.file, t.title, t.status, t.created, t.closed, t.parent, t.repo, t.branch, t.worktree, t.project, t.impact, t.last_active";

function indexTask(task: Task, mtime: number): void {
  const dates = logLines(task).flatMap((line) => logDate(line) ?? []);

  run(
    `INSERT OR REPLACE INTO tasks (number, file, mtime, title, status, created, closed, parent, repo, branch, worktree, project, impact, tags, last_log, last_active)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    task.number,
    task.file,
    mtime,
    task.title,
    task.status,
    task.created,
    task.closed ?? null,
    (task.parent && wikilinkNumber(task.parent)) ?? null,
    task.repo ?? null,
    task.branch ?? null,
    task.worktree ?? null,
    task.project ?? null,
    task.impact ?? null,
    JSON.stringify(task.tags),
    dates.sort().at(-1) ?? null,
    task.created,
  );
  run("DELETE FROM task_text WHERE number = ?", task.number);
  run(
    "INSERT INTO task_text (number, title, body, tags, links) VALUES (?, ?, ?, ?, ?)",
    task.number,
    task.title,
    [
      task.impact,
      task.project,
      task.repo,
      task.branch,
      ...task.related,
      ...task.sections.map((s) => s.text),
    ]
      .filter(Boolean)
      .join("\n"),
    task.tags.join(" "),
    task.links.join(" "),
  );

  const placeholders = task.sessions.map(() => "?").join(", ");

  run(
    `DELETE FROM messages WHERE task = ? AND session NOT IN (${placeholders})`,
    task.number,
    ...task.sessions,
  );
  run(
    `DELETE FROM sessions WHERE task = ? AND id NOT IN (${placeholders})`,
    task.number,
    ...task.sessions,
  );

  for (const id of task.sessions)
    run("INSERT OR IGNORE INTO sessions (id, task) VALUES (?, ?)", id, task.number);
}

function forgetTask(number: number): void {
  run("DELETE FROM tasks WHERE number = ?", number);
  run("DELETE FROM task_text WHERE number = ?", number);
  run("DELETE FROM sessions WHERE task = ?", number);
  run("DELETE FROM messages WHERE task = ?", number);
}

const SessionRow = Type.Object({
  id: Text,
  task: Type.Number(),
  file: Text,
  size: Type.Number(),
  mtime: Type.Number(),
  offset: Type.Number(),
});

function syncSessions(): void {
  const rows = all(SessionRow, "SELECT id, task, file, size, mtime, offset FROM sessions");
  const lost = new Set(rows.filter((r) => !r.file || !existsSync(r.file)).map((r) => r.id));
  const located = locateSessions(lost);

  for (const row of rows) {
    const file = lost.has(row.id) ? located.get(row.id) : row.file;

    if (!file) continue;
    const { size, mtimeMs } = statSync(file);

    if (file === row.file && size === row.size && mtimeMs === row.mtime) continue;
    const from = file === row.file && size >= row.offset ? row.offset : 0;

    if (from === 0) run("DELETE FROM messages WHERE session = ? AND task = ?", row.id, row.task);
    const { said, offset } = readSaid(file, from);

    for (const message of said)
      run(
        "INSERT INTO messages (session, task, at, role, text) VALUES (?, ?, ?, ?, ?)",
        row.id,
        row.task,
        localMinute(message.at),
        message.role,
        message.text,
      );

    const newest = said.at(-1);

    run(
      "UPDATE sessions SET file = ?, size = ?, mtime = ?, offset = ?, last_at = coalesce(?, last_at) WHERE id = ? AND task = ?",
      file,
      size,
      mtimeMs,
      offset,
      newest ? localMinute(newest.at) : null,
      row.id,
      row.task,
    );
  }
}

const Indexed = Type.Object({ number: Type.Number(), file: Text, mtime: Type.Number() });

/** Brings the index up to date with the task files and their linked sessions, and returns the files it could not read. */
export function refresh(): string[] {
  const files = taskFiles();

  const indexed = new Map(
    all(Indexed, "SELECT number, file, mtime FROM tasks").map((r) => [r.number, r]),
  );

  const problems: string[] = [];

  transaction(() => {
    for (const [number, file] of files) {
      const mtime = statSync(file).mtimeMs;
      const row = indexed.get(number);

      if (row?.file === file && row.mtime === mtime) continue;

      try {
        indexTask(readTask(file), mtime);
      } catch (e) {
        forgetTask(number);
        problems.push(errorMessage(e));
      }
    }

    for (const number of indexed.keys()) if (!files.has(number)) forgetTask(number);
    syncSessions();
    run(
      `UPDATE tasks SET last_active = max(created, coalesce(closed, ''), coalesce(last_log, ''),
         coalesce((SELECT max(substr(last_at, 1, 10)) FROM sessions WHERE task = tasks.number), ''))`,
    );
  });

  return problems;
}

export interface Filters {
  query?: string;
  since?: string;
  until?: string;
  status?: Status;
  repo?: string;
  project?: string;
  tag?: string;
  parent?: number;
  limit?: number;
}

export interface Hit extends TaskRow {
  match?: { source: "task" | "session"; at?: string; snippet: string };
}

const TaskHit = Type.Object({ number: Type.Number(), snippet: Text });
const SessionHit = Type.Object({ number: Type.Number(), at: Text, snippet: Text });

function filtered(filters: Filters): Map<number, TaskRow> {
  const clauses: string[] = [];
  const params: SQLInputValue[] = [];

  const where = (sql: string, value: string | number | undefined) => {
    if (value === undefined || value === "") return;
    clauses.push(sql);
    params.push(value);
  };

  where("t.status = ?", filters.status);
  where("t.repo = ?", filters.repo);
  where("t.project = ?", filters.project);
  where("t.parent = ?", filters.parent);
  where("t.last_active >= ?", filters.since);
  where("t.created <= ?", filters.until);
  where("EXISTS (SELECT 1 FROM json_each(t.tags) WHERE value = ?)", filters.tag);

  return new Map(
    all(
      TaskRow,
      `SELECT ${TASK_COLUMNS} FROM tasks t ${clauses.length ? `WHERE ${clauses.join(" AND ")}` : ""}
       ORDER BY t.last_active DESC, t.number DESC`,
      ...params,
    ).map((row) => [row.number, row]),
  );
}

function ftsQuery(text: string, joiner: " " | " OR "): string {
  return text
    .split(/\s+/)
    .filter(Boolean)
    .map((term) => `"${term.replaceAll('"', '""')}"`)
    .join(joiner);
}

function textHits(candidates: Map<number, TaskRow>, query: string): Hit[] {
  const inTasks = all(
    TaskHit,
    `SELECT CAST(number AS INTEGER) AS number, snippet(task_text, -1, '«', '»', '…', 16) AS snippet
     FROM task_text WHERE task_text MATCH ? ORDER BY bm25(task_text, 0, 10, 1, 5, 2)`,
    query,
  );

  const inSessions = all(
    SessionHit,
    `SELECT CAST(task AS INTEGER) AS number, at, snippet(messages, 4, '«', '»', '…', 16) AS snippet
     FROM messages WHERE messages MATCH ? ORDER BY rank LIMIT 500`,
    query,
  );

  const hits = new Map<number, Hit>();

  for (const hit of inTasks) {
    const row = candidates.get(hit.number);

    if (row && !hits.has(hit.number))
      hits.set(hit.number, { ...row, match: { source: "task", snippet: hit.snippet } });
  }

  for (const hit of inSessions) {
    const row = candidates.get(hit.number);

    if (row && !hits.has(hit.number))
      hits.set(hit.number, {
        ...row,
        match: { source: "session", at: hit.at, snippet: hit.snippet },
      });
  }

  return [...hits.values()];
}

/** Tasks that match the filters, ranked by the free-text query when there is one, else by latest activity. */
export function search(filters: Filters): Hit[] {
  const candidates = filtered(filters);
  const limit = filters.limit ?? 20;
  const text = filters.query?.trim();

  if (!text) return [...candidates.values()].slice(0, limit);
  const strict = textHits(candidates, ftsQuery(text, " "));

  return (strict.length ? strict : textHits(candidates, ftsQuery(text, " OR "))).slice(0, limit);
}

export const task = (number: number): TaskRow | undefined =>
  all(TaskRow, `SELECT ${TASK_COLUMNS} FROM tasks t WHERE t.number = ?`, number)[0];

export const pendingAt = (worktree: string): TaskRow | undefined =>
  all(
    TaskRow,
    `SELECT ${TASK_COLUMNS} FROM tasks t WHERE t.worktree = ? AND t.status = 'pending' ORDER BY t.number DESC LIMIT 1`,
    worktree,
  )[0];

const SessionSummary = Type.Object({
  id: Text,
  file: Text,
  last_at: MaybeText,
  messages: Type.Number(),
});

export type SessionSummary = Static<typeof SessionSummary>;

export const sessionsOf = (number: number): SessionSummary[] =>
  all(
    SessionSummary,
    `SELECT s.id, s.file, s.last_at, (SELECT count(*) FROM messages m WHERE m.session = s.id AND m.task = s.task) AS messages
     FROM sessions s WHERE s.task = ? ORDER BY s.last_at`,
    number,
  );

const Activity = Type.Object({
  number: Type.Number(),
  sessions: Type.Number(),
  days: Type.Number(),
});

/** Per task, the linked sessions with messages in the period and the days those messages fall on. */
export function activity(
  start: string,
  end: string,
): Map<number, { sessions: number; days: number }> {
  return new Map(
    all(
      Activity,
      `SELECT CAST(task AS INTEGER) AS number, count(DISTINCT session) AS sessions, count(DISTINCT substr(at, 1, 10)) AS days
       FROM messages WHERE substr(at, 1, 10) BETWEEN ? AND ? GROUP BY task`,
      start,
      end,
    ).map((row) => [row.number, { sessions: row.sessions, days: row.days }]),
  );
}

const Count = Type.Object({ count: Type.Number() });

export const activeDays = (start: string, end: string): number =>
  all(
    Count,
    "SELECT count(DISTINCT substr(at, 1, 10)) AS count FROM messages WHERE substr(at, 1, 10) BETWEEN ? AND ?",
    start,
    end,
  )[0]?.count ?? 0;

const Highest = Type.Object({ highest: Type.Number() });

/** Reserves the next task number, so two pi processes never take the same one. */
export function claimNumber(): number {
  const highestFile = Math.max(0, ...taskFiles().keys());

  return transaction(() => {
    const [{ highest }] = all(Highest, "SELECT coalesce(max(number), 0) AS highest FROM claims");
    const number = Math.max(highest, highestFile) + 1;

    run("INSERT INTO claims (number) VALUES (?)", number);

    return number;
  });
}

const Candidate = Type.Object({ branch: Text, parent: MaybeNumber });

export type Candidate = Static<typeof Candidate>;

export const addCandidate = (worktree: string, branch: string, parent?: number) =>
  run(
    "INSERT OR REPLACE INTO candidates (worktree, branch, parent) VALUES (?, ?, ?)",
    worktree,
    branch,
    parent ?? null,
  );

export const candidateAt = (worktree: string): Candidate | undefined =>
  all(Candidate, "SELECT branch, parent FROM candidates WHERE worktree = ?", worktree)[0];

export const removeCandidate = (worktree: string) =>
  run("DELETE FROM candidates WHERE worktree = ?", worktree);
