local markdown = require 'markdown'

local color = markdown.color
-- A mise shim call costs about 30 ms, so this runs the installed program: https://mise.jdx.dev/dev-tools/shims.html
local run_bat = 'COLORTERM=truecolor exec "$HOME"/.local/share/mise/installs/bat/latest/bat-*/bat "$@"'
local run_mermaid = 'exec "$HOME"/.local/share/mise/installs/node/latest/bin/node "${XDG_CONFIG_HOME:-$HOME/.config}"/rex/mermaid.ts'
local terminal = 'com.superlogical.terminal'

local column_width = 100
local outline_max_width = 16
local outline_min_width = 40
local margin = 4
local outline_gap = 2
local contents_icon = '\239\145\142'
local contents_title = contents_icon .. '  Contents'

local styles = {}
local function styled(span)
    local key = table.concat({
        tostring(span.fg),
        tostring(span.bg),
        tostring(span.bold),
        tostring(span.italic),
        tostring(span.strike),
        tostring(span.underline),
    }, ' ')
    styles[key] = styles[key]
        or rex.tui.style {
            fg = span.fg or color.fg,
            bg = span.bg or color.bg,
            bold = span.bold,
            italic = span.italic,
            strikethrough = span.strike,
            underline = span.underline,
        }
    return styles[key](span.text)
end

local page_style = rex.tui.style { fg = color.fg, bg = color.bg }
local selected_style = rex.tui.style { bg = '#2d4f67' }
local match_style = rex.tui.style { fg = color.bg, bg = color.warn }

local function clamp(value, low, high) return math.max(low, math.min(value, high)) end

local function shorten(text, width)
    if rex.text.width(text) <= width then return text end
    return rex.text.truncate(text, width - 1) .. '…'
end

local function read_file(path)
    local file = io.open(path, 'rb')
    if not file then return end
    local text = file:read '*a'
    file:close()
    return text
end

local function notify(self, message)
    self.cache.message = message
    self:after(2.5, function()
        if self.cache.message == message then self.cache.message = nil end
    end)
end

local function remember_position(self)
    local cache, state = self.cache, self.state
    local line = cache.lines and cache.lines[cache.offset]
    if not line then return end
    local first = cache.offset
    while first > 1 and cache.lines[first - 1].first == line.first do
        first = first - 1
    end
    state.top, state.skip = line.first, cache.offset - first
end

local function scroll_to(self, offset)
    local cache = self.cache
    if not cache.lines then return end
    cache.offset = clamp(offset, 1, math.max(#cache.lines - cache.height + 1, 1))
    remember_position(self)
end

local function scroll(self, delta) scroll_to(self, (self.cache.offset or 1) + delta) end

local function line_of_heading(self, heading)
    for i, line in ipairs(self.cache.lines) do
        if line.anchor == heading.block then return i end
    end
end

local function line_of_id(self, id)
    for _, heading in ipairs(self.cache.headings) do
        if heading.id == id then return line_of_heading(self, heading) end
    end
    for i, line in ipairs(self.cache.lines) do
        for _, line_id in ipairs(line.ids or {}) do
            if line_id == id then return i end
        end
    end
end

-- bat has no Kanagawa theme. Its Catppuccin Mocha gives each kind of token its own color, so each one maps to the Kanagawa Wave color of that kind.
local kanagawa = {
    ['203;166;247'] = '#957fb8',
    ['137;180;250'] = '#7e9cd8',
    ['249;226;175'] = '#7aa89f',
    ['166;227;161'] = '#98bb6c',
    ['250;179;135'] = '#ffa066',
    ['148;226;213'] = '#e6c384',
    ['137;220;235'] = '#9cabca',
    ['147;153;178'] = '#9cabca',
    ['245;194;231'] = '#7fb4ca',
    ['243;139;168'] = '#ff5d62',
}

local function token_color(rgb, italic, text)
    if rgb == '147;153;178' and italic then return '#727169' end
    if rgb == '250;179;135' and text:match '^%d' then return '#d27e99' end
    return kanagawa[rgb]
end

local function ansi_lines(text)
    local lines, rgb, italic = {}, nil, false
    for line in (text .. '\n'):gmatch '([^\n]*)\n' do
        local spans = {}
        for plain, codes in (line .. '\27[m'):gmatch '([^\27]*)\27%[([%d;]*)m' do
            if plain ~= '' then spans[#spans + 1] = { text = plain, fg = token_color(rgb, italic, plain) } end
            local set = codes:match '38;2;(%d+;%d+;%d+)'
            if set then
                rgb = set
            elseif codes == '' or codes == '0' then
                rgb, italic = nil, false
            end
            if (';' .. codes:gsub('38;2;%d+;%d+;%d+', '') .. ';'):find(';3;', 1, true) then italic = true end
        end
        lines[#lines + 1] = spans
    end
    return lines
end

-- bat has no syntax with these names.
local bat_languages = { jsonc = 'json', shell = 'sh' }

local function code_key(block) return block.language .. '\0' .. block.text end

local function diagram_key(block, width) return width .. '\0' .. block.text end

local function code_lines(self, block)
    local highlighted = block.language and self.cache.highlighted[code_key(block)]
    if highlighted then return highlighted end
    local lines = {}
    for line in (block.text .. '\n'):gmatch '([^\n]*)\n' do
        lines[#lines + 1] = { { text = line } }
    end
    return lines
end

local function each_code_block(blocks, visit)
    for _, block in ipairs(blocks) do
        if block.kind == 'code' and block.language and block.language ~= 'mermaid' then visit(block) end
        each_code_block(block.children or {}, visit)
        for _, item in ipairs(block.items or {}) do
            each_code_block(item.children, visit)
        end
    end
end

local function highlight(self)
    local cache = self.cache
    local blocks, pending = cache.blocks, {}
    each_code_block(blocks, function(block)
        if not cache.highlighted[code_key(block)] then pending[#pending + 1] = block end
    end)
    for _, block in ipairs(pending) do
        local result = rex.exec({
            '/bin/sh',
            '-c',
            run_bat,
            'sh',
            '--color=always',
            '--style=plain',
            '--paging=never',
            '--theme=Catppuccin Mocha',
            '--italic-text=always',
            '--language=' .. (bat_languages[block.language] or block.language),
        }, { stdin = block.text, timeout = 5 })
        if cache.blocks ~= blocks then return end
        if result and result.ok then
            cache.highlighted[code_key(block)] = ansi_lines(result.stdout)
            cache.lines = nil
        end
    end
    self:redraw()
end

local diagram_colors = { border = color.muted, edge = color.accent, edgeLabel = color.fg_dim }

local function draw_diagrams(self)
    local cache = self.cache
    local wanted, width = cache.wanted_diagrams, cache.width
    cache.wanted_diagrams = {}
    if #wanted == 0 then return end
    local sources = {}
    for i, block in ipairs(wanted) do
        sources[i] = block.text
    end
    local result, err = rex.exec({ '/bin/sh', '-c', run_mermaid }, { stdin = rex.json.encode { sources = sources, width = width }, timeout = 10 })
    local drawn = result and result.ok and rex.json.decode(result.stdout) or {}
    if #drawn == 0 then rex.log('Mermaid failed: ' .. (err or result.stderr)) end
    for i, block in ipairs(wanted) do
        local diagram = drawn[i] or { problem = 'Mermaid failed. See `rex server logs`.' }
        for _, row in ipairs(diagram.rows or {}) do
            for _, span in ipairs(row) do
                span.fg = span.fg or diagram_colors[span.role]
            end
        end
        cache.diagrams[diagram_key(block, block.diagram_width)] = diagram
    end
    cache.lines = nil
    self:redraw()
end

local function diagram_of(self, block, width)
    local cache = self.cache
    local diagram = cache.diagrams[diagram_key(block, width)]
    if not diagram then
        block.diagram_width = width
        cache.wanted_diagrams[#cache.wanted_diagrams + 1] = block
    end
    return diagram
end

local browser_page = [[
<!doctype html>
<meta charset="utf-8">
<title>Mermaid</title>
<style>
  body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #0d1117; }
  svg { min-width: 60vw; max-height: 96vh; }
</style>
<pre class="mermaid">%s</pre>
<script type="module">
  import mermaid from 'https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.esm.min.mjs';
  mermaid.initialize({ startOnLoad: true, theme: 'dark' });
</script>
]]

local function open_in_browser(source)
    local path = (os.getenv 'TMPDIR' or '/tmp'):gsub('/$', '') .. '/mdview-mermaid.html'
    local file = assert(io.open(path, 'w'))
    file:write(browser_page:format((source:gsub('[&<>]', { ['&'] = '&amp;', ['<'] = '&lt;', ['>'] = '&gt;' }))))
    file:close()
    rex.exec { '/usr/bin/open', path }
end

local function load_text(self, text)
    local cache = self.cache
    cache.text, cache.lines = text, nil
    if not cache.comment then cache.selection = nil end
    cache.blocks = text and markdown.parse(text) or { { kind = 'paragraph', first = 1, last = 1, spans = { { text = 'Cannot read ' .. self.state.path } } } }
    cache.headings = markdown.headings(cache.blocks)
    cache.contents = {}
    local top = 3
    for _, heading in ipairs(cache.headings) do
        if heading.level <= 3 then
            cache.contents[#cache.contents + 1] = heading
            top = math.min(top, heading.level)
        end
    end
    cache.outline_width = rex.text.width(contents_title)
    for _, heading in ipairs(cache.contents) do
        heading.depth = heading.level - top
        cache.outline_width = clamp(rex.text.width(heading.title) + heading.depth + 1, cache.outline_width, outline_max_width)
    end
    self:after(0, highlight)
end

local function update_matches(self)
    local cache = self.cache
    cache.matches = {}
    if not cache.query then return end
    for i, line in ipairs(cache.lines) do
        if markdown.plain(line):lower():find(cache.query, 1, true) then cache.matches[#cache.matches + 1] = i end
    end
end

local function build_lines(self)
    local cache, state = self.cache, self.state
    cache.wanted_diagrams = {}
    cache.lines = markdown.layout(cache.blocks, cache.width, {
        highlight = function(block) return code_lines(self, block) end,
        diagram = function(block, width) return diagram_of(self, block, width) end,
        expanded = state.expanded,
    })
    table.insert(cache.lines, 1, { first = 1, last = 1, gap = true })
    for _ = 1, 2 do
        cache.lines[#cache.lines + 1] = { first = cache.lines[#cache.lines].last, last = cache.lines[#cache.lines].last, gap = true }
    end
    local offset = #cache.lines
    for i, line in ipairs(cache.lines) do
        if line.first >= state.top then
            offset = i + state.skip
            break
        end
    end
    scroll_to(self, offset)
    update_matches(self)
    if #cache.wanted_diagrams > 0 then self:after(0, draw_diagrams) end
end

local function set_expanded(blocks, expanded)
    for _, block in ipairs(blocks) do
        if block.kind == 'details' then expanded[block.key] = true end
        set_expanded(block.children or {}, expanded)
        for _, item in ipairs(block.items or {}) do
            set_expanded(item.children, expanded)
        end
    end
end

local function expand_all(self)
    set_expanded(self.cache.blocks, self.state.expanded)
    build_lines(self)
end

local function jump_to_heading(self, heading)
    if not line_of_heading(self, heading) then expand_all(self) end
    scroll_to(self, line_of_heading(self, heading) - 1)
end

local function jump_to_id(self, id)
    if not line_of_id(self, id) then expand_all(self) end
    local line = line_of_id(self, id)
    if not line then return notify(self, 'No heading #' .. id) end
    scroll_to(self, line - 1)
end

local function lay_out(self, width)
    local cache = self.cache
    if cache.lines and cache.width == width then return end
    cache.width = width
    build_lines(self)
    if cache.anchor then
        local id = cache.anchor
        cache.anchor = nil
        jump_to_id(self, id)
    end
end

local function open_file(self, position)
    local state = self.state
    if state.path ~= position.path then state.expanded = {} end
    state.path, state.top, state.skip = position.path, position.top or 1, position.skip or 0
    self.cache.anchor = position.anchor
    self:set_title(position.path:match '[^/]+$')
    load_text(self, read_file(position.path))
end

local function reload_if_changed(self)
    local text = read_file(self.state.path)
    if text and text ~= self.cache.text then load_text(self, text) end
end

local function current_position(self) return { path = self.state.path, top = self.state.top, skip = self.state.skip } end

local function visit(self, position)
    local state = self.state
    state.back[#state.back + 1] = current_position(self)
    state.forward = {}
    open_file(self, position)
end

local function travel(self, from, to)
    local position = table.remove(self.state[from])
    if not position then return end
    table.insert(self.state[to], current_position(self))
    open_file(self, position)
end

local function follow(self, href)
    if href:match '^https?:' or href:match '^mailto:' then return rex.exec { '/usr/bin/open', href } end
    if href:match '^%a[%w+.-]+:' then return notify(self, 'Not opened: ' .. href) end
    local decoded = href:gsub('%%(%x%x)', function(hex) return string.char(tonumber(hex, 16)) end)
    local path, id = decoded:match '^([^#]*)#?(.*)$'
    if path == '' then
        table.insert(self.state.back, current_position(self))
        self.state.forward = {}
        return jump_to_id(self, id)
    end
    if path:sub(1, 1) ~= '/' then path = self.state.path:match '^(.*/)' .. path end
    if path:lower():match '%.md$' or path:lower():match '%.markdown$' or path:lower():match '%.mdx$' then
        return visit(self, { path = path, anchor = id ~= '' and id or nil })
    end
    local opened = rex.exec { '/usr/bin/open', path }
    if not opened.ok then notify(self, 'Cannot open ' .. path) end
end

local function next_match(self, step)
    local cache = self.cache
    local matches = cache.matches or {}
    if #matches == 0 then return end
    cache.match = (cache.match + step - 1) % #matches + 1
    scroll_to(self, matches[cache.match] - math.floor(cache.height / 3))
    notify(self, ('%d of %d'):format(cache.match, #matches))
end

local function find(self, query)
    local cache = self.cache
    cache.query = query:lower()
    expand_all(self)
    if #cache.matches == 0 then return notify(self, 'No match for ' .. query) end
    cache.match = 0
    for i, index in ipairs(cache.matches) do
        if index >= cache.offset then
            cache.match = i - 1
            break
        end
    end
    next_match(self, 1)
end

local function find_key(self, ev)
    local finding = self.cache.finding
    if ev.key == 'esc' then
        self.cache.finding = nil
    elseif ev.key == 'enter' then
        self.cache.finding = nil
        if finding.text ~= '' then find(self, finding.text) end
    else
        finding:key(ev)
    end
end

local function selected_source(self)
    local selection, first, last = self.cache.selection, nil, nil
    if not selection then return end
    for i = math.min(selection.from, selection.to), math.max(selection.from, selection.to) do
        local line = self.cache.lines[i]
        if line and not line.gap then
            first, last = math.min(first or line.first, line.first), math.max(last or line.last, line.last)
        end
    end
    return first, last
end

local function pi_listeners()
    local view = rex.session.view {}
    local listeners, check = {}, { '/bin/sh', '-c', 'for s; do [ -S "$s" ] && echo "$s"; done; true', 'sh' }
    local by_socket = {}
    for index, window in ipairs(view.windows) do
        for _, layer in ipairs(window.layers) do
            for _, block in ipairs(layer.blocks) do
                local socket = ('%s/pi-%s.sock'):format((os.getenv 'TMPDIR' or '/tmp'):gsub('/$', ''), block.block_id:match '[^:]+$')
                by_socket[socket] = { socket = socket, tab = index, block_id = block.block_id, label = window.label }
                check[#check + 1] = socket
            end
        end
    end
    for socket in rex.exec(check).stdout:gmatch '[^\n]+' do
        listeners[#listeners + 1] = by_socket[socket]
    end
    return listeners
end

local function deliver(listener, payloads)
    local reply
    for _, payload in ipairs(payloads) do
        local sent = rex.exec({ '/usr/bin/nc', '-U', listener.socket }, { stdin = rex.json.encode(payload) .. '\n', timeout = 5 })
        if not sent or not sent.ok or sent.stdout == '' then return nil, 'cannot reach pi' end
        reply = rex.json.decode(sent.stdout)
        if not reply.ok then return nil, reply.error end
    end
    return reply.delivered
end

local function open_comment(self)
    local first, last = selected_source(self)
    if not first then return end
    local cache = self.cache
    local source = markdown.lines(cache.text)
    last = math.min(last, #source)
    cache.draft = cache.draft or rex.tui.field {}
    cache.comment = {
        title = first == last and 'Line ' .. first or ('Lines %d-%d'):format(first, last),
        file = {
            path = self.state.path,
            sline = first,
            eline = last,
            ft = 'markdown',
            content = table.concat(source, '\n', first, last),
            total = #source,
        },
    }
end

local function send_comment(self, listener)
    local cache = self.cache
    local box = cache.comment
    box.listeners, box.status = nil, 'Sending to pi…'
    self:redraw()
    local delivered, failure = deliver(listener, { { file = box.file, mode = 'steer' }, { text = cache.draft.text } })
    if not delivered then
        box.status, box.busy = 'Not sent: ' .. failure, false
        return
    end
    cache.target, cache.draft, cache.comment, cache.selection = listener.socket, nil, nil, nil
    notify(self, 'pi: ' .. delivered)
end

local function submit_comment(self)
    local box = self.cache.comment
    if not self.cache.draft.text:match '%S' then return end
    box.busy = true
    local listeners = pi_listeners()
    for _, listener in ipairs(listeners) do
        if #listeners == 1 or listener.socket == self.cache.target then return send_comment(self, listener) end
    end
    box.busy = false
    if #listeners == 0 then
        box.status = 'Not sent: no pi in this Rex session'
        return
    end
    for _, listener in ipairs(listeners) do
        local answer = rex.block.call(terminal, 'title', { block_id = listener.block_id })
        if answer and answer.title ~= '' then listener.label = answer.title end
    end
    box.status, box.listeners = 'Send to which pi? Press its Rex tab number or click it, or Esc to go back.', listeners
end

local function choose_listener(self, listener)
    self.cache.comment.busy = true
    send_comment(self, listener)
end

local function comment_key(self, ev)
    local box = self.cache.comment
    if box.busy then return end
    if box.listeners then
        local matches = {}
        for _, listener in ipairs(box.listeners) do
            if tostring(listener.tab) == ev.text then matches[#matches + 1] = listener end
        end
        if ev.key == 'esc' then
            box.listeners, box.status = nil, nil
        elseif #matches == 1 then
            choose_listener(self, matches[1])
        end
    elseif ev.key == 'esc' then
        self.cache.comment = nil
    elseif ev.key == 'enter' then
        submit_comment(self)
    else
        self.cache.draft:key(ev)
    end
end

local function space(self)
    local cache = self.cache
    if not cache.selection then return scroll(self, cache.height - 2) end
    local now = rex.time.monotonic()
    if cache.space and now - cache.space < 1 then
        cache.space = nil
        return open_comment(self)
    end
    cache.space = now
end

local function span_at(self, x, y)
    local cache = self.cache
    local line = cache.lines[cache.offset + y - 1]
    local column = cache.left
    for _, span in ipairs(line or {}) do
        local width = rex.text.width(span.text)
        if x >= column and x < column + width then return span end
        column = column + width
    end
end

local function click(self, x, y)
    local cache = self.cache
    if x <= cache.outline then
        if y == cache.outline_toggle then
            self.state.contents_open = not self.state.contents_open
            return
        end
        local heading = self.state.contents_open and cache.contents[cache.outline_top + y - cache.outline_toggle - 2]
        return heading and jump_to_heading(self, heading)
    end
    local span = span_at(self, x, y)
    if span and span.copy then
        self:copy(span.copy)
        cache.copied = span.copy
        self:after(1.5, function() cache.copied = nil end)
    elseif span and span.open then
        open_in_browser(span.open)
    elseif span and span.href then
        follow(self, span.href)
    elseif span and span.toggle then
        self.state.expanded[span.toggle.key] = span.toggle.open
        cache.lines = nil
    end
end

local function mouse(self, ev)
    local cache = self.cache
    if not cache.lines then return end
    if ev.kind == 'wheel' then
        scroll(self, ev.dy * 3)
    elseif cache.comment then
        local box = cache.comment
        local listener = box.listeners and ev.kind == 'press' and box.listeners[ev.y - box.listeners_top + 1]
        if listener then choose_listener(self, listener) end
    elseif ev.kind == 'press' and ev.button == 'left' then
        cache.selection = nil
        cache.press = { x = ev.x, y = ev.y, line = cache.offset + ev.y - 1 }
    elseif ev.kind == 'move' and cache.press and cache.press.x > cache.outline then
        cache.selection = { from = cache.press.line, to = cache.offset + clamp(ev.y, 1, cache.height) - 1 }
    elseif ev.kind == 'release' and cache.press then
        local press = cache.press
        cache.press = nil
        if not cache.selection then return click(self, press.x, press.y) end
    end
end

local function draw_outline(self, frame)
    local cache = self.cache
    local open = self.state.contents_open
    cache.outline_toggle = 2
    frame:print(1, 2, styled { text = open and contents_title or ' ' .. contents_icon .. ' ', fg = color.muted, bold = true })
    if not open or frame.height < 4 then return end
    local current = #cache.contents
    if cache.offset < #cache.lines - cache.height + 1 then
        current = 0
        for i, heading in ipairs(cache.contents) do
            local at = line_of_heading(self, heading)
            if at and at <= cache.offset + 2 then current = i end
        end
    end
    local _, list = frame:cut_top(3)
    cache.outline_top = clamp(current - math.floor(list.height / 2), 1, math.max(#cache.contents - list.height + 1, 1))
    for y = 1, list.height do
        local index = cache.outline_top + y - 1
        local heading = cache.contents[index]
        if not heading then break end
        local active = index == current
        local text = shorten((' '):rep(heading.depth) .. heading.title, cache.outline_width - 1)
        list:print(
            1,
            y,
            styled { text = active and '▎' or ' ', fg = color.green },
            styled { text = text, fg = active and color.green or color.muted, bold = active }
        )
    end
end

local function draw_matches(self, frame, line, y)
    local plain, from = markdown.plain(line), 1
    while true do
        local first, last = plain:lower():find(self.cache.query, from, true)
        if not first then return end
        frame:print(self.cache.left + rex.text.width(plain:sub(1, first - 1)), y, match_style(plain:sub(first, last)))
        from = last + 1
    end
end

local function draw_panel(frame, x, y, width, height)
    local function line(row, text) frame:print(x, y + row, styled { text = text, fg = color.border, bg = color.bg_soft }) end
    line(0, '╭' .. ('─'):rep(width - 2) .. '╮')
    for row = 1, height - 2 do
        line(row, '│' .. (' '):rep(width - 2) .. '│')
    end
    line(height - 1, '╰' .. ('─'):rep(width - 2) .. '╯')
    local _, inside = frame:cut_top(y)
    inside = inside:cut_top(height - 2)
    _, inside = inside:cut_left(x + 1)
    return (inside:cut_left(width - 4))
end

local function draw_field(frame, y, field)
    local row = frame:row(y)
    row:fill(rex.tui.style { fg = color.fg, bg = color.bg_alt })
    row:field(field)
end

local function draw_comment(self, frame, left, below, width)
    local cache = self.cache
    local box = cache.comment
    local rows = box.listeners or {}
    local height = 4 + (box.status and 1 or 0) + #rows
    local y = clamp(below, 1, math.max(frame.height - height + 1, 1))
    local panel = draw_panel(frame, left, y, width, height)
    local function print_row(row, text, foreground) panel:print(1, row, styled { text = shorten(text, panel.width), fg = foreground, bg = color.bg_soft }) end
    print_row(1, box.title .. '  Comment for pi. Enter sends, Esc closes.', color.muted)
    draw_field(panel, 2, cache.draft)
    if box.status then print_row(3, box.status, color.muted) end
    box.listeners_top = y + 4
    for i, listener in ipairs(rows) do
        print_row(3 + i, listener.tab .. ' ' .. listener.label, color.fg)
    end
end

local function draw_toast(frame, message)
    local text = shorten(message, math.max(frame.width - 6, 1))
    local width = rex.text.width(text) + 4
    draw_panel(frame, frame.width - width, math.max(frame.height - 3, 1), width, 3):print(1, 1, styled { text = text, bg = color.bg_soft })
end

local function draw_find(self, frame)
    local width = math.min(40, frame.width - 2)
    local panel = draw_panel(frame, frame.width - width, 2, width, 3)
    draw_field(panel, 1, self.cache.finding)
end

local function draw(self, frame)
    local cache = self.cache
    frame:fill(page_style)
    local whole = frame
    local outlined = frame.width >= outline_min_width and #cache.contents > 1
    local outline = outlined and self.state.contents_open and cache.outline_width or 0
    local left = (outline > 0 and outline + outline_gap or margin) + 1
    local width = math.min(frame.width - left - 1, column_width)
    cache.height, cache.left, cache.outline = frame.height, left, outlined and math.max(outline, margin) or 0
    lay_out(self, width)
    if outlined then draw_outline(self, (frame:cut_left(cache.outline))) end
    local first, last = selected_source(self)
    local below = 1
    for y = 1, frame.height do
        local line = cache.lines[cache.offset + y - 1]
        if not line then break end
        local x = left
        for _, span in ipairs(line) do
            local copied = span.copy and span.copy == cache.copied
            x = frame:print(x, y, copied and styled { text = ' \239\144\174  ', fg = color.green, bg = span.bg } or styled(span))
        end
        if first and not line.gap and line.first >= first and line.last <= last then
            local _, row = frame:row(y):cut_left(left - 1)
            row:cut_left(width):apply(selected_style)
            below = y + 1
        end
        if cache.query then draw_matches(self, frame, line, y) end
    end
    if cache.comment and cache.selection then draw_comment(self, whole, left, below, width) end
    if cache.finding then draw_find(self, whole) end
    if cache.message then draw_toast(whole, cache.message) end
end

local function escape(self)
    local cache = self.cache
    if cache.selection then
        cache.selection = nil
    elseif cache.query then
        cache.query, cache.matches = nil, nil
    else
        self:close()
    end
end

local function by(lines)
    return function(self) scroll(self, lines) end
end

local function by_page(share)
    return function(self) scroll(self, math.floor(self.cache.height * share)) end
end

local commands = {
    q = function(self) self:close() end,
    esc = escape,
    j = by(1),
    down = by(1),
    k = by(-1),
    up = by(-1),
    d = by_page(0.5),
    u = by_page(-0.5),
    pagedown = by_page(1),
    pageup = by_page(-1),
    space = space,
    g = function(self) scroll_to(self, 1) end,
    home = function(self) scroll_to(self, 1) end,
    G = function(self) scroll_to(self, math.huge) end,
    ['end'] = function(self) scroll_to(self, math.huge) end,
    ['['] = function(self) travel(self, 'back', 'forward') end,
    [']'] = function(self) travel(self, 'forward', 'back') end,
    o = function(self) self.state.contents_open = not self.state.contents_open end,
    ['/'] = function(self) self.cache.finding = rex.tui.field {} end,
    n = function(self) next_match(self, 1) end,
    N = function(self) next_match(self, -1) end,
}

-- Rex gives a key in the block type's `keys` table no event, and a text field needs the event, so all keys arrive here.
local function key(self, ev)
    local cache = self.cache
    if cache.comment then return comment_key(self, ev) end
    if cache.finding then return find_key(self, ev) end
    local command = commands[ev.text] or commands[ev.key]
    if command then command(self) end
end

local function paste(self, ev)
    local field = self.cache.comment and not self.cache.comment.busy and self.cache.draft or self.cache.finding
    if field then field:insert(ev.text) end
end

rex.block_type {
    name = 'local.mdview.viewer',
    title = 'Markdown Viewer',
    description = 'Shows a markdown file, and redraws it when the file changes.',
    options = { path = 'string' },
    create = function(self)
        local state = self.state
        self.cache.highlighted, self.cache.diagrams = {}, {}
        state.back, state.forward, state.expanded = state.back or {}, state.forward or {}, state.expanded or {}
        open_file(self, { path = state.path or self.options.path, top = state.top, skip = state.skip })
        self:every(0.5, reload_if_changed)
    end,
    draw = draw,
    on = { mouse = mouse, paste = paste },
    methods = {
        directory = function(self) return { path = self.state.path:match '^(.*)/' } end,
    },
    key = key,
}
