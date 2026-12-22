import { diagramKind, render, type MermaidArt } from "lovely-mermaid";

const MIN_LABEL_WIDTH = 6;

const shortenLabel = (label: string, max: number) => {
  const text = label.replace(/<br\s*\/?>/gi, " ").trim();
  const chars = [...text];

  return chars.length <= max ? text : `${chars.slice(0, max - 1).join("")}…`;
};

const PARTICIPANT = /^(\s*(?:participant|actor)\s+\S+\s+as\s+)(.+)$/;

const sequenceLabels = (src: string) =>
  src.split("\n").flatMap((line) => {
    const participant = PARTICIPANT.exec(line);

    if (participant) return [participant[2]];
    const colon = line.indexOf(":");

    return colon === -1 ? [] : [line.slice(colon + 1)];
  });

const shortenSequence = (src: string, max: number) =>
  src
    .split("\n")
    .map((line) => {
      const participant = PARTICIPANT.exec(line);

      if (participant) return `${participant[1]}${shortenLabel(participant[2], max)}`;
      const colon = line.indexOf(":");

      return colon === -1
        ? line
        : `${line.slice(0, colon)}: ${shortenLabel(line.slice(colon + 1), max)}`;
    })
    .join("\n");

const turnDiagram = (src: string) =>
  src.replace(
    /^(\s*(?:flowchart|graph|direction)\s+)(LR|RL|TD|TB|BT)\b/m,
    (_line, start: string, direction: string) =>
      `${start}${direction === "LR" || direction === "RL" ? "TD" : "LR"}`,
  );

export const fitMermaid = (src: string, width: number): MermaidArt | undefined => {
  const fitting = (candidate: string) => {
    const art = render(candidate);

    return art && art.width <= width ? art : undefined;
  };

  const kind = diagramKind(src);

  if (kind === "flowchart" || kind === "state" || kind === "class") {
    const turned = turnDiagram(src);

    return turned === src ? undefined : fitting(turned);
  }

  if (kind !== "sequence") return undefined;
  let best: MermaidArt | undefined;
  let low = MIN_LABEL_WIDTH;
  let high = Math.max(...sequenceLabels(src).map((l) => [...l].length));

  while (low <= high) {
    const max = Math.floor((low + high) / 2);
    const art = fitting(shortenSequence(src, max));

    if (art) {
      best = art;
      low = max + 1;
    } else {
      high = max - 1;
    }
  }

  return best;
};
