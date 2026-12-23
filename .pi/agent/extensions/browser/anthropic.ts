import type { ExtensionContext } from "@earendil-works/pi-coding-agent";

export async function resolveAnthropic(ctx: ExtensionContext) {
  const model = ctx.modelRegistry.find("anthropic", "claude-haiku-5-5");
  const auth = model && (await ctx.modelRegistry.getApiKeyAndHeaders(model));

  if (!model || !auth?.ok || !auth.apiKey)
    throw new Error("anthropic/claude-haiku-5-5 is unavailable. Log in to Anthropic with /login.");

  return { model: model.id, key: auth.apiKey, oauth: ctx.modelRegistry.isUsingOAuth(model) };
}
