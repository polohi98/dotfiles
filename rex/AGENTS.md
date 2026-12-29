# Rex

`rex/extensions` builds one dylib that `just rex` injects into `/Applications/Rex.app`, then reloads `init.lua` and reopens Rex. Each extension is a Swift target in `Sources/` with a public `start()` that `RexExtensions/Start.swift` calls. Shared code lives in `RexKit`.

<!-- AGENT: when you add or remove an extension, update this list. -->

- `PendingPRs`: the ⇧⌘S card of open PRs and branches without a PR.
- `ClaudeUsage`: Claude 5h and 7d usage above the sidebar buttons.
- `Cafe`: the cherry tree that `cafe` in `zsh/.zshrc` shows over its pane while `caffeinate` runs. It draws in a transparent Metal layer over the terminal view. `CafeTree` holds the tree, its renderer, and the pointer play. `TreeView` reads the pointer on each frame instead of from events, because the lock screen takes the events of a screen saver. The keys (`1`-`4` season, `n` new tree, `q` quit) work only over a pane. `CafeSaver` shows the same tree as a screen saver. `just rex saver` installs that saver and selects it. `cafe -f` starts it through `zsh/scripts/cafe-lock`, and macOS locks the screen above it.
- `Toast`: a short in-app notice at Rex's notification position, for example after ⌘Y copies the pane directory.

## Extensions use private Rex internals

The Rex app has no extension API, so a Rex update can break an extension without warning:

- A Rex update removes the patch. Run `just rex` after each Rex update.
- `patch-rex` re-signs Sparkle's `Autoupdate` ad hoc so that updates work. If an update fails, run `just rex unpatch`, update, then run `just rex`.
- `ClaudeUsage` finds `SidebarFooterView` and its `NSScrollView` by class name and reads their private properties by reflection. If the panel disappears, get the current names with `strings -a "/Applications/Rex.app/Contents/MacOS/Rex" | grep Sidebar`.
- `ClaudeLogin.swift` copies pi's OAuth refresh protocol, because a refresh rotates the token for both. After a pi update, compare it with `pi-ai/dist/auth/oauth/anthropic.js` and `pi-ai/dist/auth/resolve.js`.
- `Cafe` finds the pane by the class name `GhosttyTerminal.SurfaceView` and reads its private `inputSourceIdentity`, which holds the block ID. Rex reuses that view for other tabs, so `Cafe` checks the ID on each frame. If `cafe` prints that Rex does not load the tree, look for new names in `strings -a "/Applications/Rex.app/Contents/MacOS/Rex"`.
- `Toast` reads Rex's `Workspace.notificationPosition` default and falls back to the bottom right. If the toast ignores Settings => Notifications => Notification position, get the current key with `strings -a "/Applications/Rex.app/Contents/MacOS/Rex" | grep -i notificationPosition`.
- To start Rex without extensions, set `REX_EXTENSIONS_DISABLE=1`.

## Lua blocks

`mdview.lua` is the markdown viewer, a custom block type that the Rex server runs as a plugin. `init.lua` declares it with `rex.plugin` and opens it with ⌃M in a split, ⌃⇧M in a floating pane, or `<leader>tm` in nvim over the whole tab. HTML files open in the browser. `markdown.lua` holds the parser and the layout, and knows nothing about the block. Its `color` table is the Kanagawa Wave palette of the blog at `/Users/polo/app/blog`, and the layout follows GitHub: a rule under `#` and `##` headings, borderless code blocks, and alerts with an icon. `mermaid.ts` draws Mermaid as text with `lovely-mermaid`, which `node_modules` links to pi's packages. Diagram fitting is shared with pi in `.pi/agent/extensions/shared/mermaid.ts`. The parser does not support math, emoji shortcodes, or HTML tables and lists. After an edit, run `touch rex/mdview.lua && rex config reload`: open viewers restart in place. Rex detects a change only in `mdview.lua`, so without the `touch` an edit to `markdown.lua` does not load.

| Input | Does |
| --- | --- |
| drag, then Space Space | comment on the selected blocks, sent to a pi in the session through `.pi/agent/extensions/rex-bridge.ts` |
| click | follow a link, jump to an outline heading, open or close a `<details>` block, copy a code block, or open a Mermaid diagram in the browser, which loads mermaid.js from a CDN |
| `/`, `n`, `N` | find, next, previous |
| `[`, `]` | back, forward |
| `o`, or click the menu icon | show or hide the contents, which start hidden |
| `j` `k` `d` `u` `g` `G` Space | scroll |
| `q`, Escape | close |

Rex 1.1.0-preview.2 does not document `rex.block_type` and `rex.tui`. These facts come from tests against it:

- Plugins have no `rex.fs`, `rex.ui`, or `rex.host`. Use `io.open` and `self:input{ title, text }`.
- `rex.tui` has no image call, so pictures show as links and diagrams as text.
- `rex.exec` and `self:input` fail inside `pcall` and in `draw`. While `self:input` waits, calls to the block's methods time out, so the viewer draws its own `rex.tui.field`.
- A function in `keys` gets no event. Use `key(self, ev)` to pass keys to a field.
- `frame:print` resets the background of its cells, so give each span a `bg`.
- A block cannot draw in the pane padding. The app fills it from the block's edge cells while `Workspace.terminalPaddingColor` is `extend`, so keep the page background in the outer cells.
- Cells count from 1, in `frame:print(x, y, ...)` and in mouse events. The mouse `kind` is `press`, `move`, `release`, or `wheel`.
- `frame:cut_left(n)` and the other cuts return both parts in screen order, and leave `frame` as it was.
- `self.state` survives a restart of the plugin and the server. `self.cache` does not.
- Rex logs each unknown field and each Lua error with its file and line in `rex server logs`.

To test a block without touching your sessions, start a second server with `rex server run --listen unix:///tmp/rex-test.sock --state-dir DIR --config FILE`, and pass `-S unix:///tmp/rex-test.sock` to `rex`. A new block draws after its first `resize` call through `block.method`, `rex capture` prints it, and `block.event` sends mouse input, with cells that count from 0.
