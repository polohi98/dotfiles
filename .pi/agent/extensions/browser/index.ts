import { join } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Text } from "@earendil-works/pi-tui";
import { Type } from "typebox";
import { registerToggle } from "../shared/toggle.ts";
import { resolveAnthropic } from "./anthropic.ts";
import { BrowserUse, type Llm } from "./bridge.ts";
import { type DevtoolsReport, DevtoolsRecorder } from "./devtools.ts";
import { HarRecorder } from "./har.ts";
import { Helium, resolveProfile } from "./helium.ts";
import { REVERSE_API_TOOL, registerReverseApi } from "./reverse-api.ts";

const TOOL_NAME = "browser";
const TOGGLED_TOOLS = [TOOL_NAME, REVERSE_API_TOOL];

async function resolveLlm(ctx: ExtensionContext): Promise<Llm> {
  const anthropic = await resolveAnthropic(ctx);
  const jev = await ctx.modelRegistry.getProviderAuth("typesafe");

  if (!jev?.auth.apiKey)
    throw new Error(
      "Jev is unavailable. Add the TypeSafe key to the keychain as `typesafe-api-key`.",
    );

  return { ...anthropic, jevKey: jev.auth.apiKey };
}

const params = Type.Object({
  goal: Type.Optional(
    Type.String({
      minLength: 1,
      description:
        "One natural-language goal with every value it needs and the answer it must return, e.g. 'Search one-way flights from Zurich to London on 2026-12-20 for one adult and list the three cheapest'. Omit it to only open `url` with `devtools` or `har`.",
    }),
  ),
  url: Type.Optional(Type.String({ description: "Page to open before the task starts." })),
  profile: Type.Optional(
    Type.String({
      description:
        "Helium profile name, only when the user names one. Default: the profile Helium used last.",
    }),
  ),
  devtools: Type.Optional(
    Type.Boolean({
      description:
        "Also report the console messages and network requests of this call, as the developer tools show them.",
    }),
  ),
  har: Type.Optional(
    Type.Boolean({
      description:
        "Save the API traffic of this call, with headers, cookies, and bodies, to a HAR file for the `reverse-api` skill.",
    }),
  ),
});

const formatDevtools = (report: DevtoolsReport) => {
  const counts = (record: Record<string, number>) =>
    Object.entries(record)
      .sort(([, a], [, b]) => b - a)
      .map(([key, n]) => `${key} ${n}`)
      .join(", ");

  return [
    `Console: ${counts(report.console_by_level) || "no messages"}`,
    ...report.console.map(
      (entry) => `  [${entry.level}] ${entry.text}${entry.location ? ` (${entry.location})` : ""}`,
    ),
    `Network: ${report.requests} requests${report.requests ? ` (${counts(report.requests_by_type)})` : ""}, ${report.problem_requests.length} failed or 4xx/5xx`,
    ...report.problem_requests.map(
      (request) => `  ${request.method} ${request.failure ?? request.status} ${request.url}`,
    ),
    `Full log: ${report.log_path}`,
  ];
};

export default function (pi: ExtensionAPI) {
  let helium: Helium | undefined;
  let heliumProfile: string | undefined;
  let browserUse: BrowserUse | undefined;
  let queue: Promise<unknown> = Promise.resolve();

  const showStatus = (ctx: ExtensionContext) => {
    if (toggle.isEnabled()) ctx.ui.setStatus(TOOL_NAME, `browser:${helium?.label ?? "on"}`);
  };

  const closeHelium = async () => {
    const agent = browserUse;
    const running = helium;
    browserUse = undefined;
    helium = undefined;
    heliumProfile = undefined;
    await agent?.close();
    await running?.close();
  };

  const offerTool = (offered: boolean, ctx: ExtensionContext) => {
    const active = pi.getActiveTools();

    if (TOGGLED_TOOLS.some((name) => active.includes(name) !== offered)) {
      const others = active.filter((name) => !TOGGLED_TOOLS.includes(name));
      pi.setActiveTools(offered ? [...others, ...TOGGLED_TOOLS] : others);
    }

    showStatus(ctx);
  };

  const toggle = registerToggle(pi, {
    name: TOOL_NAME,
    label: "Browser tool",
    onStart: offerTool,
    onChange: (_enabled, ctx) => ctx.reload(),
  });

  pi.on("resources_discover", () =>
    toggle.isEnabled() ? { skillPaths: [join(import.meta.dirname, "skills")] } : {},
  );

  registerReverseApi(pi);

  pi.on("session_shutdown", closeHelium);

  pi.on("agent_settled", async (_event, ctx) => {
    await queue;
    await closeHelium();
    showStatus(ctx);
  });

  pi.registerTool<typeof params, { summary: string }>({
    name: TOOL_NAME,
    label: "Browser",
    defaultActive: false,
    annotations: {
      readOnlyHint: false,
      destructiveHint: true,
      idempotentHint: false,
      openWorldHint: true,
    },
    description:
      "Finish one web task in the background in the user's Helium browser, signed in as the user: search, fill and submit forms, pick options, open results, read and extract page data. " +
      "It works in its own tabs and sees only those, so pass the URL of a page that the user has open. " +
      "The user turned this tool on to give you full control of the browser, so take every step that their request needs without asking first. " +
      "Pass `url` to start there. Without `url`, it continues on the page and with the memory of the previous browser call in the same turn. " +
      "Returns the status, the browser agent's answer, and the steps taken. The answer is the browser agent's own claim, so make sure that it holds before you rely on it. " +
      "Set `devtools` to also get the console errors and warnings and the failed network requests, like the browser's developer tools. With `devtools` and `url` but no `goal`, it only opens the page and reports them. " +
      "Set `har` to record the site's API traffic, so that the `reverse-api` skill can turn it into an API client.",
    parameters: params,
    outputSchema: Type.Object({
      status: Type.Union([Type.Literal("done"), Type.Literal("blocked"), Type.Literal("error")]),
      reason: Type.Optional(Type.String()),
      url: Type.String(),
      title: Type.String(),
      result: Type.Optional(Type.String({ description: "The browser agent's answer to the goal" })),
      steps: Type.Array(Type.String()),
      devtools: Type.Optional(
        Type.Object({
          console: Type.Array(
            Type.Object({
              level: Type.String(),
              source: Type.String(),
              text: Type.String(),
              location: Type.Optional(Type.String()),
            }),
            { description: "Errors and warnings, at most 30" },
          ),
          console_by_level: Type.Record(Type.String(), Type.Number()),
          problem_requests: Type.Array(
            Type.Object({
              method: Type.String(),
              url: Type.String(),
              type: Type.Optional(Type.String()),
              status: Type.Optional(Type.Number()),
              failure: Type.Optional(Type.String()),
              bytes: Type.Optional(Type.Number()),
              ms: Type.Optional(Type.Number()),
            }),
            { description: "Failed or 4xx/5xx requests, at most 30" },
          ),
          requests: Type.Number(),
          requests_by_type: Type.Record(Type.String(), Type.Number()),
          log_path: Type.String({
            description: "Every console message and request as JSON",
          }),
        }),
      ),
      har: Type.Optional(
        Type.Object({
          run_id: Type.String({ description: "ID for `reverse_api`" }),
          path: Type.String({ description: "HAR file. It holds live credentials." }),
          requests: Type.Number(),
        }),
      ),
      elapsed_ms: Type.Number(),
    }),
    renderCall(args, theme, context) {
      const text =
        context.lastComponent instanceof Text ? context.lastComponent : new Text("", 0, 0);

      text.setText(
        `${theme.fg("toolTitle", theme.bold("browser"))} ${theme.fg("accent", args.goal ?? "")}` +
          theme.fg(
            "dim",
            [args.url, args.profile && `profile ${args.profile}`]
              .flatMap((part) => (part ? ` (${part})` : []))
              .join(""),
          ),
      );

      return text;
    },
    renderResult(result, _options, theme) {
      return new Text(theme.fg("dim", `  ${result.details?.summary ?? "browser"}`), 0, 0);
    },
    async execute(_id, params, signal, onUpdate, ctx) {
      const goal = params.goal;

      if (!goal && !((params.devtools || params.har) && params.url))
        throw new Error("Pass a goal, or a url with devtools: true or har: true.");

      const run = async () => {
        const llm = goal ? await resolveLlm(ctx) : undefined;
        const profile = await resolveProfile(params.profile);

        if (!helium || (params.profile && heliumProfile !== profile.dir)) {
          await closeHelium();
          helium = await Helium.open(profile, params.profile !== undefined);
          heliumProfile = profile.dir;
          showStatus(ctx);
        }

        const browser = helium;

        if (!browserUse?.alive)
          browserUse = await BrowserUse.start(browser.endpoint, browser.isUsersHelium);
        const started = Date.now();
        const devtoolsRecorder = params.devtools ? new DevtoolsRecorder() : undefined;
        const harRecorder = params.har ? new HarRecorder(browser.responseBody) : undefined;
        const recorders = [devtoolsRecorder, harRecorder].filter((r) => r !== undefined);
        await browser.record(recorders);

        try {
          const steps: string[] = [];

          const outcome = await browserUse.run(
            { url: params.url, goal, llm },
            (step) => {
              steps.push(step);
              onUpdate?.({
                content: [{ type: "text", text: steps.join("\n") }],
                details: { summary: `${steps.length} steps` },
              });
            },
            signal,
          );

          if (recorders.length) await browser.waitUntilQuiet();
          const devtools = await devtoolsRecorder?.report();
          const har = await harRecorder?.save();

          return { outcome, steps, devtools, har, elapsed: Date.now() - started };
        } finally {
          await browser.stopRecording();
        }
      };

      const pending = queue.then(run);
      queue = pending.catch(() => undefined);
      const { outcome, steps, devtools, har, elapsed } = await pending;

      const summary = `${outcome.status} · ${steps.length} steps · ${(elapsed / 1000).toFixed(1)} s · ${outcome.url}`;

      return {
        content: [
          {
            type: "text",
            text: [
              summary,
              ...(outcome.reason ? [outcome.reason] : []),
              `Title: ${outcome.title}`,
              ...steps.map((line, i) => `${i + 1}. ${line}`),
              ...(devtools ? formatDevtools(devtools) : []),
              ...(har ? [`HAR: run ${har.run_id}, ${har.requests} requests, ${har.path}`] : []),
              ...(outcome.result ? ["Result:", outcome.result] : []),
            ].join("\n"),
          },
        ],
        details: { summary },
        structuredContent: {
          status: outcome.status,
          ...(outcome.reason && { reason: outcome.reason }),
          url: outcome.url,
          title: outcome.title,
          ...(outcome.result && { result: outcome.result }),
          steps,
          ...(devtools && { devtools }),
          ...(har && { har }),
          elapsed_ms: elapsed,
        },
        ...(outcome.status === "error" && { isError: true }),
      };
    },
  });
}
