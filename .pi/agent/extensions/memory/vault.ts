import { existsSync, readdirSync, readFileSync } from "node:fs";
import { mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, join } from "node:path";
import { parseFrontmatter, withFileMutationQueue } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { Value } from "typebox/value";

export const VAULT = join(homedir(), "vault", "obsidian");
const WORK_DIR = join(VAULT, "work");
const REVIEW_DIR = join(VAULT, "reviews");

export const SUMMARY = "Summary";
export const OUTCOME = "Outcome";
export const OPEN_ITEMS = "Open items";
export const LOG = "Log";
const SECTION_ORDER = [SUMMARY, OUTCOME, OPEN_ITEMS, LOG];

const DATE = "^\\d{4}-\\d{2}-\\d{2}$";
const TASK_FILE = /^T-(\d+)(?: .*)?\.md$/;

export type Status = "pending" | "done";

interface Section {
  heading: string;
  text: string;
}

export interface Task {
  file: string;
  number: number;
  title: string;
  status: Status;
  created: string;
  closed?: string;
  parent?: string;
  related: string[];
  repo?: string;
  branch?: string;
  worktree?: string;
  project?: string;
  tags: string[];
  links: string[];
  impact?: string;
  sessions: string[];
  sections: Section[];
}

const Frontmatter = Type.Object({
  id: Type.String({ pattern: "^T-\\d+$" }),
  title: Type.String({ minLength: 1 }),
  status: Type.Union([Type.Literal("pending"), Type.Literal("done")]),
  created: Type.String({ pattern: DATE }),
  closed: Type.Optional(Type.String({ pattern: DATE })),
  parent: Type.Optional(Type.String()),
  related: Type.Optional(Type.Array(Type.String())),
  repo: Type.Optional(Type.String()),
  branch: Type.Optional(Type.String()),
  worktree: Type.Optional(Type.String()),
  project: Type.Optional(Type.String()),
  tags: Type.Optional(Type.Array(Type.String())),
  links: Type.Optional(Type.Array(Type.String())),
  impact: Type.Optional(Type.String()),
  sessions: Type.Optional(Type.Array(Type.String())),
});

export const taskId = (number: number) => `T-${number}`;

const fileTitle = (title: string) =>
  title
    .replace(/[\\/:*?"<>|#^[\]]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 80)
    .trim();

const taskFile = (number: number, title: string) =>
  join(WORK_DIR, `${`${taskId(number)} ${fileTitle(title)}`.trim()}.md`);

const noteName = (file: string) => basename(file, ".md");

/** The wikilink Obsidian resolves to this task. */
export const taskLink = (task: Pick<Task, "file">) => `[[${noteName(task.file)}]]`;

/** The task wikilink, shown as its ID. */
export const taskAlias = (task: Pick<Task, "file" | "number">) =>
  `[[${noteName(task.file)}|${taskId(task.number)}]]`;

/** The task number a wikilink such as `[[T-42 Title]]` points to. */
export const wikilinkNumber = (link: string): number | undefined => {
  const match = /^\[\[T-(\d+)(?=[\s\]|#^])/.exec(link);

  return match ? Number(match[1]) : undefined;
};

export const sectionText = (task: Task, heading: string) =>
  task.sections.find((s) => s.heading === heading)?.text ?? "";

export const withSection = (task: Task, heading: string, text: string): Task => ({
  ...task,
  sections: task.sections.some((s) => s.heading === heading)
    ? task.sections.map((s) => (s.heading === heading ? { heading, text } : s))
    : [...task.sections, { heading, text }],
});

export const logLines = (task: Task) =>
  sectionText(task, LOG)
    .split("\n")
    .filter((line) => line.startsWith("- "));

export const logDate = (line: string) => /^- (\d{4}-\d{2}-\d{2})/.exec(line)?.[1];

export const appendLog = (task: Task, lines: string[]): Task =>
  withSection(task, LOG, [...logLines(task), ...lines].join("\n"));

export const formatLog = (date: string, text: string, kind?: string) =>
  `- ${date}${kind ? ` [${kind}]` : ""} ${text.replace(/\s+/g, " ").trim()}`;

function parseSections(body: string): Section[] {
  const sections: Section[] = [];
  let heading = "";
  let lines: string[] = [];

  const flush = () => {
    const text = lines.join("\n").trim();

    if (heading || text) sections.push({ heading, text });
  };

  for (const line of body.split("\n")) {
    const match = /^## (.+)$/.exec(line);

    if (!match) {
      lines.push(line);
      continue;
    }

    flush();
    heading = match[1].trim();
    lines = [];
  }

  flush();

  return sections;
}

export function parseTask(file: string, content: string): Task {
  const { frontmatter, body } = parseFrontmatter(content);

  const present = Object.fromEntries(
    Object.entries(frontmatter).filter(([, value]) => value !== null && value !== ""),
  );

  const fields = Value.Convert(Frontmatter, present);

  if (!Value.Check(Frontmatter, fields)) {
    const [error] = Value.Errors(Frontmatter, fields);

    throw new Error(
      `${basename(file)}: frontmatter ${error?.instancePath || ""} ${error?.message ?? "is invalid"}`,
    );
  }

  const number = Number(fields.id.slice(2));
  const named = TASK_FILE.exec(basename(file))?.[1];

  if (Number(named) !== number)
    throw new Error(`${basename(file)}: id ${fields.id} does not match the file name`);

  return {
    file,
    number,
    title: fields.title,
    status: fields.status,
    created: fields.created,
    closed: fields.closed,
    parent: fields.parent,
    related: fields.related ?? [],
    repo: fields.repo,
    branch: fields.branch,
    worktree: fields.worktree,
    project: fields.project,
    tags: fields.tags ?? [],
    links: fields.links ?? [],
    impact: fields.impact,
    sessions: fields.sessions ?? [],
    sections: parseSections(body),
  };
}

const quote = (value: string) => JSON.stringify(value);

const scalar = (name: string, value: string | undefined) =>
  value ? [`${name}: ${quote(value)}`] : [];

const list = (name: string, values: string[]) =>
  values.length ? [`${name}:`, ...values.map((value) => `  - ${quote(value)}`)] : [];

export function renderTask(task: Task): string {
  const frontmatter = [
    `id: ${taskId(task.number)}`,
    `title: ${quote(task.title)}`,
    "type: task",
    `status: ${task.status}`,
    `created: ${task.created}`,
    ...(task.closed ? [`closed: ${task.closed}`] : []),
    ...scalar("parent", task.parent),
    ...list("related", task.related),
    ...scalar("repo", task.repo),
    ...scalar("branch", task.branch),
    ...scalar("worktree", task.worktree),
    ...scalar("project", task.project),
    ...list("tags", task.tags),
    ...list("links", task.links),
    ...scalar("impact", task.impact),
    ...list("sessions", task.sessions),
  ];

  const known = SECTION_ORDER.flatMap((heading) => {
    const text = sectionText(task, heading);

    return text ? [`## ${heading}\n\n${text}`] : [];
  });

  const other = task.sections.filter((s) => !SECTION_ORDER.includes(s.heading));
  const preamble = other.filter((s) => !s.heading).map((s) => s.text);
  const extra = other.filter((s) => s.heading).map((s) => `## ${s.heading}\n\n${s.text}`.trim());
  const body = [...preamble, ...known, ...extra].join("\n\n");

  return `---\n${frontmatter.join("\n")}\n---\n${body ? `\n${body}\n` : ""}`;
}

/** Every task file in the vault, by task number. */
export function taskFiles(): Map<number, string> {
  if (!existsSync(WORK_DIR)) return new Map();

  return new Map(
    readdirSync(WORK_DIR).flatMap((name) => {
      const number = TASK_FILE.exec(name)?.[1];

      return number ? [[Number(number), join(WORK_DIR, name)] as const] : [];
    }),
  );
}

export const readTask = (file: string) => parseTask(file, readFileSync(file, "utf8"));

export function findTask(number: number): Task {
  const file = taskFiles().get(number);

  if (!file) throw new Error(`No task ${taskId(number)} in ${WORK_DIR}`);

  return readTask(file);
}

export interface NewTask {
  number: number;
  title: string;
  created: string;
  parent?: string;
  repo?: string;
  branch?: string;
  worktree?: string;
  project?: string;
  sessions: string[];
}

export async function createTask(fields: NewTask): Promise<Task> {
  const task: Task = {
    ...fields,
    file: taskFile(fields.number, fields.title),
    status: "pending",
    related: [],
    tags: [],
    links: [],
    sections: [],
  };

  await mkdir(WORK_DIR, { recursive: true });
  await writeFile(task.file, renderTask(task), { flag: "wx" });

  return task;
}

/** Reads, changes, and writes a task file under the same lock the edit tools use. A changed title renames the file and every wikilink to it. */
export async function updateTask(number: number, change: (task: Task) => Task): Promise<Task> {
  const file = taskFiles().get(number);

  if (!file) throw new Error(`No task ${taskId(number)} in ${WORK_DIR}`);

  const next = await withFileMutationQueue(file, async () => {
    const changed = change(parseTask(file, await readFile(file, "utf8")));

    await writeFile(file, renderTask(changed));

    return changed;
  });

  const renamed = taskFile(next.number, next.title);

  if (renamed === file) return next;

  await rename(file, renamed);
  await rewriteLinks(noteName(file), noteName(renamed));

  return { ...next, file: renamed };
}

export async function deleteTask(number: number): Promise<string> {
  const file = taskFiles().get(number);

  if (!file) throw new Error(`No task ${taskId(number)} in ${WORK_DIR}`);
  await withFileMutationQueue(file, () => rm(file));

  return file;
}

function markdownFiles(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    if (entry.name.startsWith(".") || entry.name === "node_modules") return [];
    const path = join(dir, entry.name);

    if (entry.isDirectory()) return markdownFiles(path);

    return entry.name.endsWith(".md") ? [path] : [];
  });
}

const escapeRegExp = (text: string) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

async function rewriteLinks(from: string, to: string): Promise<void> {
  const link = new RegExp(`\\[\\[${escapeRegExp(from)}(?=\\]\\]|[|#^])`, "g");

  for (const file of markdownFiles(VAULT)) {
    await withFileMutationQueue(file, async () => {
      const content = await readFile(file, "utf8");
      const next = content.replace(link, `[[${to}`);

      if (next !== content) await writeFile(file, next);
    });
  }
}

/** Resolves `T-31` to its task wikilink and any other name to a wikilink of that note. */
export function noteLink(reference: string): string {
  const trimmed = reference.trim().replace(/^\[\[|\]\]$/g, "");
  const number = /^T-(\d+)$/i.exec(trimmed)?.[1];

  if (!number) return `[[${trimmed}]]`;

  const file = taskFiles().get(Number(number));

  if (!file) throw new Error(`No task T-${number} in ${WORK_DIR}`);

  return `[[${noteName(file)}]]`;
}

export async function writeReview(name: string, content: string): Promise<string> {
  const file = join(REVIEW_DIR, `${name}.md`);

  await mkdir(REVIEW_DIR, { recursive: true });
  await withFileMutationQueue(file, () => writeFile(file, content));

  return file;
}
