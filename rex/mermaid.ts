import { contrastOn, render, resolveClassStyle } from "lovely-mermaid";
import { fitMermaid } from "../.pi/agent/extensions/shared/mermaid.ts";

const { sources, width }: { sources: string[]; width: number } = JSON.parse(
  await new Response(process.stdin as unknown as ReadableStream).text(),
);

const draw = (source: string) => {
  const art = render(source);

  if (!art) return { problem: "This diagram type has no text rendering." };
  const fitted = art.width <= width ? art : fitMermaid(source, width);

  if (!fitted) return { problem: `This diagram needs ${art.width} columns.` };

  return {
    rows: fitted.styled.map((row) =>
      row.map(({ text, role, classes, href }) => {
        const style = resolveClassStyle(classes, fitted.classDefs);
        const own = role === "border" ? (style?.stroke ?? style?.color) : style?.color;

        return {
          text,
          role,
          href,
          bg: style?.fill,
          fg: role === "edge" ? undefined : (own ?? (style?.fill && contrastOn(style.fill))),
          bold: style?.bold,
        };
      }),
    ),
    dropped: fitted.warnings,
  };
};

process.stdout.write(JSON.stringify(sources.map(draw)));
