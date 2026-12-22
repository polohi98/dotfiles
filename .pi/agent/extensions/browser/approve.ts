import { execFile, spawn } from "node:child_process";
import { once } from "node:events";
import { createInterface } from "node:readline";
import { promisify } from "node:util";

const CLICK_ALLOW = `
using terms from application "System Events"
  on findNode(node, wantedRole, label)
    try
      if role of node is wantedRole and description of node is label then return node
    end try
    try
      repeat with child in UI elements of node
        set found to my findNode(child, wantedRole, label)
        if found is not missing value then return found
      end repeat
    end try
    return missing value
  end findNode
end using terms from

tell application "System Events"
  log (unix id of (first process whose frontmost is true)) as text
  repeat
    try
      repeat with helium in (processes whose name is "Helium")
        repeat with w in windows of helium
          repeat with s in sheets of w
            if my findNode(s, "AXHeading", "Allow remote debugging?") is not missing value then
              set allowButton to my findNode(s, "AXButton", "Allow")
              if allowButton is not missing value then
                perform action "AXPress" of allowButton
                log "clicked"
              end if
            end if
          end repeat
        end repeat
      end repeat
    end try
    delay 0.05
  end repeat
end tell`;

const restoreFocus = (pid: string) => `
tell application "System Events"
  if name of (first process whose frontmost is true) is "Helium" then
    set frontmost of (first process whose unix id is ${pid}) to true
  end if
end tell`;

/** Accepts the "Allow remote debugging?" sheet that Helium shows for each connection, until `connect` settles. Without macOS Accessibility access, the user must click it. */
export async function approveWhile<T>(connect: () => Promise<T>): Promise<T> {
  const child = spawn("osascript", ["-e", CLICK_ALLOW], { stdio: ["ignore", "ignore", "pipe"] });
  const exited = once(child, "exit");
  const lines: string[] = [];
  const output = createInterface({ input: child.stderr });
  output.on("line", (line) => lines.push(line));
  await Promise.race([once(output, "line"), exited]);

  try {
    return await connect();
  } finally {
    child.kill();
    await exited;
    const [pid, ...clicks] = lines;

    if (clicks.includes("clicked"))
      await promisify(execFile)("osascript", ["-e", restoreFocus(pid)]).catch(() => undefined);
  }
}
