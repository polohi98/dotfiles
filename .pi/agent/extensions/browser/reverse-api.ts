import { existsSync } from "node:fs";
import { cp, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Text } from "@earendil-works/pi-tui";
import { Type } from "typebox";
import { Value } from "typebox/value";
import { run } from "../shared/exec.ts";
import { resolveAnthropic } from "./anthropic.ts";
import { RUNS_DIR } from "./har.ts";

export const REVERSE_API_TOOL = "reverse_api";

const TIMEOUT_MS = 20 * 60_000;
const INSTALLED_DEPENDENCIES = new Set(["node_modules", "__pycache__", ".venv"]);

const params = Type.Object({
  run_id: Type.String({
    pattern: "^[0-9a-f]{12}$",
    description: "The `run_id` that `browser` returned for a call with `har`.",
  }),
  goal: Type.String({
    minLength: 1,
    description: "The data the client must return, its inputs, and the endpoints to use.",
  }),
  folder: Type.String({ minLength: 1, description: "New folder for the client." }),
  language: Type.Optional(
    Type.Union(
      [
        Type.Literal("python"),
        Type.Literal("typescript"),
        Type.Literal("javascript"),
        Type.Literal("go"),
        Type.Literal("java"),
        Type.Literal("csharp"),
        Type.Literal("php"),
        Type.Literal("ruby"),
        Type.Literal("c"),
        Type.Literal("powershell"),
      ],
      { description: "Default: python" },
    ),
  ),
});

const EngineerResult = Type.Object({
  script_path: Type.Union([Type.String(), Type.Null()]),
  error: Type.Union([Type.String(), Type.Null()]),
  usage: Type.Object({ total_cost_usd: Type.Optional(Type.Number()) }),
});

const parseResult = (stdout: string, stderr: string) => {
  try {
    return Value.Parse(EngineerResult, JSON.parse(stdout));
  } catch (cause) {
    throw new Error(`reverse-api-engineer gave no result.\n${stderr.slice(-2_000)}`, { cause });
  }
};

export function registerReverseApi(pi: ExtensionAPI) {
  pi.registerTool<typeof params, { summary: string }>({
    name: REVERSE_API_TOOL,
    label: "Reverse API",
    defaultActive: false,
    annotations: {
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: false,
      openWorldHint: true,
    },
    description:
      "Write and test an API client from the traffic that `browser` recorded with `har`. Follow the `reverse-api` skill. It takes several minutes.",
    parameters: params,
    outputSchema: Type.Object({
      client: Type.String({ description: "The client's main file, next to its README.md" }),
      cost_usd: Type.Optional(Type.Number()),
    }),
    renderCall: (args, theme) =>
      new Text(
        `${theme.fg("toolTitle", theme.bold("reverse api"))} ${theme.fg("accent", args.goal ?? "")}`,
        0,
        0,
      ),
    renderResult: (result, _options, theme) =>
      new Text(theme.fg("dim", `  ${result.details?.summary ?? "writing the client"}`), 0, 0),
    async execute(_id, { run_id, goal, folder, language = "python" }, signal, _onUpdate, ctx) {
      const target = resolve(ctx.cwd, folder);

      if (existsSync(target)) throw new Error(`${target} exists. Pass a new folder.`);

      if (!existsSync(join(RUNS_DIR, "har", run_id, "recording.har")))
        throw new Error(`No capture ${run_id}. Call browser with har: true first.`);

      const { key, oauth } = await resolveAnthropic(ctx);
      const home = join(homedir(), ".reverse-api", language);
      await mkdir(home, { recursive: true });
      await writeFile(join(home, "config.json"), JSON.stringify({ output_language: language }));
      const workDir = await mkdtemp(join(tmpdir(), "pi-reverse-api-"));

      try {
        const { stdout, stderr } = await run(
          "mise",
          [
            "x",
            "pipx:reverse-api-engineer",
            "--",
            "reverse-api-engineer",
            "engineer",
            run_id,
            "--fresh",
            "--json",
            "--output-dir",
            RUNS_DIR,
            "--prompt",
            goal,
          ],
          signal,
          workDir,
          TIMEOUT_MS,
          {
            ...process.env,
            RAE_HOME: home,
            ANTHROPIC_API_KEY: oauth ? undefined : key,
            CLAUDE_CODE_OAUTH_TOKEN: oauth ? key : undefined,
          },
        );

        signal?.throwIfAborted();
        const result = parseResult(stdout, stderr);

        if (result.error || !result.script_path)
          throw new Error(result.error ?? "reverse-api-engineer wrote no client.");

        await cp(dirname(result.script_path), target, {
          recursive: true,
          filter: (source) => !INSTALLED_DEPENDENCIES.has(basename(source)),
        });

        const client = join(target, basename(result.script_path));
        const cost_usd = result.usage.total_cost_usd;
        const summary = `${client}${cost_usd === undefined ? "" : ` · $${cost_usd.toFixed(2)}`}`;

        return {
          content: [{ type: "text", text: summary }],
          details: { summary },
          structuredContent: { client, ...(cost_usd !== undefined && { cost_usd }) },
        };
      } finally {
        await rm(workDir, { recursive: true, force: true });
      }
    },
  });
}
