---@class markdown.Span
---@field text string
---@field bold boolean?
---@field italic boolean?
---@field strike boolean?
---@field underline boolean?
---@field code boolean?
---@field fg string?
---@field bg string?
---@field href string?
---@field copy string? text that a click copies
---@field open string? Mermaid source that a click opens in the browser
---@field toggle { key: integer, open: boolean }? details block that a click opens or closes
---@field source markdown.Span? span that this piece was cut from

---@class markdown.Line: { [integer]: markdown.Span }
---@field first integer? first source line
---@field last integer? last source line
---@field gap boolean?
---@field ids string[]?
---@field anchor table? heading block

local M = {}

local color = {
    bg = '#1f1f28',
    bg_soft = '#2a2a37',
    bg_code = '#363646',
    bg_alt = '#16161d',
    fg = '#dcd7ba',
    fg_dim = '#c8c093',
    muted = '#727169',
    border = '#363646',
    accent = '#7e9cd8',
    green = '#98bb6c',
    link = '#7fb4ca',
    warn = '#dca561',
    error = '#e46876',
    violet = '#957fb8',
}
M.color = color

local alerts = {
    NOTE = { '\239\145\137', 'Note', color.accent },
    TIP = { '\239\144\128', 'Tip', color.green },
    IMPORTANT = { '\239\148\138', 'Important', color.violet },
    WARNING = { '\239\144\161', 'Warning', color.warn },
    CAUTION = { '\239\145\174', 'Caution', color.error },
}

local icons = {
    copy = '\239\146\187',
    browser = '\239\145\165',
    image = '\239\147\165',
}

local entities = {
    amp = '&',
    lt = '<',
    gt = '>',
    quot = '"',
    apos = "'",
    nbsp = ' ',
    copy = '©',
    mdash = '—',
    ndash = '–',
    hellip = '…',
    rarr = '→',
    larr = '←',
}

local function with(attributes, extra)
    local merged = {}
    for key, value in pairs(attributes) do
        merged[key] = value
    end
    for key, value in pairs(extra) do
        merged[key] = value
    end
    return merged
end

local function decode_entity(entity, body)
    local code = body:match '^#(%d+)$'
    local hex = body:match '^#[xX](%x+)$'
    local number = code and tonumber(code) or hex and tonumber(hex, 16)
    if number and number >= 32 and number < 0xD800 then return rex.json.decode(('"\\u%04x"'):format(number)) end
    return entities[body] or entity
end

local function closing_bracket(text, from)
    local depth, i = 1, from
    while i <= #text do
        local char = text:sub(i, i)
        if char == '\\' then
            i = i + 1
        elseif char == '[' then
            depth = depth + 1
        elseif char == ']' then
            depth = depth - 1
            if depth == 0 then return i end
        end
        i = i + 1
    end
end

local function closing_delimiter(text, from, delimiter)
    local char, i = delimiter:sub(1, 1), from
    while i <= #text do
        local here = text:sub(i, i)
        if here == '\\' then
            i = i + 2
        elseif here == '`' then
            local ticks = text:match('^`+', i)
            local _, close = text:find(ticks, i + #ticks, true)
            i = (close or i + #ticks - 1) + 1
        elseif here == char then
            local run = #text:match('^%' .. char .. '+', i)
            local closes = run == #delimiter or run == 3 or run > 3 and #delimiter == 3
            local after = text:sub(i + run, i + run)
            if closes and i > from and not text:sub(i - 1, i - 1):match '%s' and not (char == '_' and after:match '%w') then return i + run - #delimiter end
            i = i + run
        else
            i = i + 1
        end
    end
end

local emphasis = {
    ['***'] = { bold = true, italic = true, fg = color.fg },
    ['___'] = { bold = true, italic = true, fg = color.fg },
    ['**'] = { bold = true, fg = color.fg },
    ['__'] = { bold = true, fg = color.fg },
    ['*'] = { italic = true },
    ['_'] = { italic = true },
    ['~~'] = { strike = true },
    ['~'] = { strike = true },
}

local code_style = { code = true, bg = color.bg_code }

local tag_styles = {
    b = emphasis['**'],
    strong = emphasis['**'],
    i = emphasis['*'],
    em = emphasis['*'],
    s = emphasis['~'],
    del = emphasis['~'],
    ins = { underline = true },
    u = { underline = true },
    code = code_style,
    kbd = code_style,
    mark = { fg = color.bg, bg = color.warn },
}

local block_tags = { p = true, div = true, center = true, details = true, h1 = true, h2 = true, h3 = true, h4 = true, h5 = true, h6 = true }

local function link_style(href) return { href = href, fg = color.link, underline = true } end

local function superscript(number)
    return (
        tostring(number):gsub('%d', {
            ['0'] = '⁰',
            ['1'] = '¹',
            ['2'] = '²',
            ['3'] = '³',
            ['4'] = '⁴',
            ['5'] = '⁵',
            ['6'] = '⁶',
            ['7'] = '⁷',
            ['8'] = '⁸',
            ['9'] = '⁹',
        })
    )
end

local parse_inline

local function image_span(attributes, src, alt)
    return with(attributes, { href = attributes.href or src, fg = color.link, text = icons.image .. '\194\160' .. (alt ~= '' and alt or src) })
end

local function tag_attribute(tag, name) return tag:match('%s' .. name .. '%s*=%s*"([^"]*)"') or tag:match('%s' .. name .. "%s*=%s*'([^']*)'") end

local function parse_link(text, at, attributes, refs, out)
    local image = text:sub(at, at) == '!'
    local open = image and at + 1 or at
    local close = closing_bracket(text, open + 1)
    if not close then return end
    local label = text:sub(open + 1, close - 1)
    local note = not image and refs.notes[label:lower()]
    if note then
        if not note.number then
            refs.order[#refs.order + 1] = note
            note.number = #refs.order
        end
        out[#out + 1] = with(attributes, with(link_style('#fn-' .. note.number), { text = superscript(note.number) }))
        return close + 1
    end
    local href, stop
    local target = text:match('^%b()', close + 1)
    if target then
        href, stop = target:sub(2, -2):match '^%s*<([^>]*)>' or target:sub(2, -2):match '^%s*(%S*)', close + #target
    else
        local reference = text:match('^%b[]', close + 1)
        href = refs.links[(reference and #reference > 2 and reference:sub(2, -2) or label):lower()]
        stop = close + #(reference or '')
    end
    if not href then return end
    if image then
        out[#out + 1] = image_span(attributes, href, label)
    else
        parse_inline(label, with(attributes, link_style(href)), refs, out)
    end
    return stop + 1
end

local function parse_tag(text, at, attributes, refs, out, opened)
    local _, comment_end = text:find('^<!%-%-.-%-%->', at)
    if comment_end then return comment_end + 1, attributes end
    local url = text:match('^<(%a[%w+.-]*:[^%s<>]*)>', at) or text:match('^<([^%s<>@]+@[^%s<>]+)>', at)
    if url then
        out[#out + 1] = with(attributes, with(link_style(url:find(':', 1, true) and url or 'mailto:' .. url), { text = url }))
        return at + #url + 2, attributes
    end
    local tag = text:match('^</?%a[^<>]*>', at)
    if not tag then return end
    local name = tag:match('^</?(%a%w*)'):lower()
    local stop = at + #tag
    if tag:sub(2, 2) == '/' then
        local outer = opened[#opened]
        if outer and outer.name == name then
            attributes = outer.attributes
            opened[#opened] = nil
        end
        return stop, attributes
    end
    local id = tag_attribute(tag, 'id') or name == 'a' and tag_attribute(tag, 'name')
    if id then refs.ids[#refs.ids + 1] = id end
    if name == 'br' then
        out[#out + 1] = { text = '\n' }
    elseif name == 'img' then
        local src = tag_attribute(tag, 'src')
        if src then out[#out + 1] = image_span(attributes, src, tag_attribute(tag, 'alt') or '') end
    elseif name == 'a' or tag_styles[name] then
        opened[#opened + 1] = { name = name, attributes = attributes }
        local href = name == 'a' and tag_attribute(tag, 'href')
        attributes = with(attributes, href and link_style(href) or tag_styles[name] or {})
    end
    return stop, attributes
end

function parse_inline(text, attributes, refs, out)
    out = out or {}
    local pending, opened = {}, {}
    local function flush()
        if #pending == 0 then return end
        out[#out + 1] = with(attributes, { text = (table.concat(pending):gsub('(&(#?%w+);)', decode_entity)) })
        pending = {}
    end
    local i = 1
    while i <= #text do
        local plain = text:match('^[^\\`!%[<*_~\nhw]+', i)
        if plain then
            pending[#pending + 1] = plain
            i = i + #plain
        end
        local char = text:sub(i, i)
        local next_i
        if char == '\\' then
            local escaped = text:sub(i + 1, i + 1)
            if escaped == '\n' then
                flush()
                out[#out + 1] = { text = '\n' }
                next_i = i + 2
            elseif escaped:match '%p' then
                pending[#pending + 1] = escaped == '&' and '&amp;' or escaped
                next_i = i + 2
            end
        elseif char == '`' then
            local ticks = text:match('^`+', i)
            local from = i + #ticks
            local open, close = text:find('%f[`]' .. ticks .. '%f[^`]', from)
            if open then
                flush()
                local code = text:sub(from, open - 1):gsub('\n', ' ')
                out[#out + 1] = with(attributes, with(code_style, { text = code:match '^ (.*%S.*) $' or code }))
                next_i = close + 1
            else
                pending[#pending + 1] = ticks
                next_i = from
            end
        elseif char == '[' or char == '!' and text:sub(i + 1, i + 1) == '[' then
            local before = #out
            flush()
            next_i = parse_link(text, i, attributes, refs, out)
            if not next_i and #out > before then pending[1] = table.remove(out).text:gsub('&', '&amp;') end
        elseif char == '<' then
            flush()
            local changed
            next_i, changed = parse_tag(text, i, attributes, refs, out, opened)
            attributes = changed or attributes
        elseif char == '*' or char == '_' or char == '~' then
            local run = text:match('^%' .. char .. '+', i)
            local delimiter = run:sub(1, char == '~' and 2 or 3)
            local mid_word = char == '_' and text:sub(i - 1, i - 1):match '%w'
            local style = not mid_word and not text:match('^%s', i + #run) and emphasis[delimiter]
            local close = style and i + #run <= #text and closing_delimiter(text, i + #delimiter, delimiter)
            if close then
                flush()
                parse_inline(text:sub(i + #delimiter, close - 1), with(attributes, style), refs, out)
                next_i = close + #delimiter
            else
                pending[#pending + 1] = run
                next_i = i + #run
            end
        elseif char == '\n' then
            local before = table.concat(pending)
            if before:match '  $' then
                pending = { (before:gsub(' +$', '')) }
                flush()
                out[#out + 1] = { text = '\n' }
            else
                pending = { (before:gsub(' +$', '')), ' ' }
            end
            next_i = i + 1
        elseif (char == 'h' or char == 'w') and not attributes.href and not text:sub(i - 1, i - 1):match '%w' then
            local url = text:match('^https?://[^%s<>`]+', i) or text:match('^www%.[^%s<>`]+', i)
            if url then
                url = url:gsub('[%.,;:!%?%*_~\'"]+$', '')
                if url:sub(-1) == ')' and not url:find('(', 1, true) then url = url:sub(1, -2) end
                flush()
                out[#out + 1] = with(attributes, with(link_style(url:match '^www' and 'https://' .. url or url), { text = url }))
                next_i = i + #url
            end
        end
        if not next_i then
            pending[#pending + 1] = char
            next_i = i + 1
        end
        i = next_i
    end
    flush()
    return out
end

function M.plain(spans)
    local parts = {}
    for i, span in ipairs(spans) do
        parts[i] = span.text
    end
    return table.concat(parts)
end

local function is_rule(text)
    local compact = text:gsub('%s', '')
    return #compact >= 3 and not text:match '^    ' and (compact:match '^%-+$' or compact:match '^%*+$' or compact:match '^_+$')
end

local function list_marker(text)
    local indent, marker, rest = text:match '^( ? ? ?)([-+*])(.*)$'
    if not marker then
        indent, marker, rest = text:match '^( ? ? ?)(%d+[.)])(.*)$'
    end
    if not marker or rest ~= '' and not rest:match '^ ' or is_rule(text) then return end
    local spaces = #rest:match '^ *'
    if spaces == 0 or spaces > 4 or spaces == #rest then spaces = 1 end
    return {
        width = #indent + #marker + spaces,
        marker = marker,
        kind = marker:sub(-1),
        number = tonumber(marker:match '%d+'),
    }
end

local function html_tag(text)
    local name = (text:match '^ ? ? ?</?(%a%w*)%f[^%w-]' or ''):lower()
    return block_tags[name] and name
end

local function starts_block(text)
    return html_tag(text)
        or text:match '^ ? ? ?#+ '
        or text:match '^ ? ? ?>'
        or text:match '^ ? ? ?```'
        or text:match '^ ? ? ?~~~'
        or text:match '^ ? ? ?<!%-%-'
        or is_rule(text)
end

local function interrupts_paragraph(text)
    local marker = list_marker(text)
    return starts_block(text) or marker and text:match '^ *%S+ +%S' and (not marker.number or marker.number == 1)
end

local function table_cells(text)
    local row = text:gsub('^%s*|?', ''):gsub('\\|', '\1')
    if row:match '|%s*$' then row = row:gsub('|%s*$', '') end
    local cells = {}
    for cell in (row .. '|'):gmatch '([^|]*)|' do
        cells[#cells + 1] = cell:gsub('\1', '|'):match '^%s*(.-)%s*$'
    end
    return cells
end

local function table_alignments(header, delimiter)
    if not header:find('|', 1, true) or not delimiter:match '^[%s|:-]+$' or not delimiter:find('-', 1, true) then return end
    local alignments = {}
    for column, cell in ipairs(table_cells(delimiter)) do
        local left, right = cell:match '^(:?)%-+(:?)$'
        if not left then return end
        alignments[column] = right == '' and (left == ':' and 'left' or '') or left == ':' and 'center' or 'right'
    end
    return #alignments == #table_cells(header) and alignments
end

local function find_close(text, name, from)
    local depth = 1
    while true do
        local first, last, slash, tag = text:find('<(/?)(%a%w*)[^<>]*>', from)
        if not first then return end
        if tag:lower() == name then depth = depth + (slash == '/' and -1 or 1) end
        if depth == 0 then return first, last end
        from = last + 1
    end
end

local function newlines(text) return select(2, text:gsub('\n', '')) end

local function trim(text) return text:match '^%s*(.-)%s*$' end

local function indent_of(text) return #text:match '^ *' end

local function parse_blocks(lines, refs)
    local blocks, i = {}, 1
    local function add(block, first, last)
        block.first, block.last = lines[first].n, lines[last].n
        if #refs.ids > 0 then
            block.ids, refs.ids = refs.ids, {}
        end
        blocks[#blocks + 1] = block
    end

    local function fenced_code()
        local indent, fence, info = lines[i].text:match '^( ? ? ?)(```+)([^`]*)$'
        if not fence then
            indent, fence, info = lines[i].text:match '^( ? ? ?)(~~~+)(.*)$'
        end
        if not fence then return end
        local start, code = i, {}
        i = i + 1
        while lines[i] do
            local close = lines[i].text:match '^ ? ? ?([`~]+) *$'
            if close and #close >= #fence and close:sub(1, 1) == fence:sub(1, 1) then break end
            code[#code + 1] = lines[i].text:sub(math.min(#indent, indent_of(lines[i].text)) + 1)
            i = i + 1
        end
        add({ kind = 'code', language = info:match '^%s*([%w_+#.-]+)', text = table.concat(code, '\n') }, start, math.min(i, #lines))
        i = i + 1
        return true
    end

    local function indented_code()
        if indent_of(lines[i].text) < 4 then return end
        local start, last, code = i, i, {}
        while lines[i] and (indent_of(lines[i].text) >= 4 or lines[i].text:match '^%s*$') do
            code[#code + 1] = lines[i].text:sub(5)
            if lines[i].text:match '%S' then last = i end
            i = i + 1
        end
        add({ kind = 'code', text = table.concat(code, '\n', 1, last - start + 1) }, start, last)
        return true
    end

    local function comment()
        if not lines[i].text:match '^ ? ? ?<!%-%-' then return end
        while lines[i] and not lines[i].text:find('-->', 1, true) do
            i = i + 1
        end
        i = i + 1
        return true
    end

    local function html()
        local name = html_tag(lines[i].text)
        if not name then return end
        local start, parts = i, {}
        for index = start, #lines do
            parts[#parts + 1] = lines[index].text
        end
        local source = table.concat(parts, '\n')
        local _, open_end, slash = source:find '^%s*<(/?)[^<>]*>'
        if not open_end then return end
        local tag = source:sub(1, open_end)

        local function resume_after(position)
            i = start + newlines(source:sub(1, position))
            lines[i] = { text = source:match('^[^\n]*', position + 1), n = lines[i].n }
        end
        if slash == '/' then
            resume_after(open_end)
            return true
        end

        local close_start, close_end = find_close(source, name, open_end + 1)
        if not close_start then
            close_start = source:find('\n%s*\n', open_end + 1) or #source + 1
            close_end = close_start - 1
        end

        -- HTML indents its nested tags, and four spaces would make markdown read them as code.
        local function children(from)
            local inner, blank = {}, false
            local index = start + newlines(source:sub(1, from - 1))
            for offset, text in ipairs(M.lines(source:sub(from, close_start - 1))) do
                if not blank or text:match '^%s*<' then text = text:match '^%s*(.*)$' end
                blank = blank or not text:match '%S'
                inner[offset] = { text = text, n = lines[index + offset - 1].n }
            end
            return parse_blocks(inner, refs)
        end

        local body = source:sub(open_end + 1, close_start - 1)
        local last = start + newlines(source:sub(1, close_end))
        local align = name == 'center' and name or tag_attribute(tag, 'align')
        refs.ids[#refs.ids + 1] = tag_attribute(tag, 'id')
        if name == 'details' then
            local summary, after = body:match '^%s*<summary[^<>]*>(.-)</summary>()'
            refs.details = refs.details + 1
            local block = { kind = 'details', key = refs.details, open = tag:match '%sopen' ~= nil, spans = parse_inline(trim(summary or 'Details'), {}, refs) }
            block.children = children(open_end + (after or 1))
            add(block, start, last)
        elseif name:match '^h' then
            add({ kind = 'heading', level = tonumber(name:sub(2)), spans = parse_inline(trim(body), {}, refs), align = align }, start, last)
        else
            local inner = children(open_end + 1)
            if #inner > 0 then add({ kind = 'group', align = align, children = inner }, start, last) end
        end
        resume_after(close_end)
        return true
    end

    local function heading()
        local marks, text = lines[i].text:match '^ ? ? ?(#+)%s+(.-)%s*$'
        if not marks then
            marks, text = lines[i].text:match '^ ? ? ?(#+)$', ''
        end
        if not marks or #marks > 6 then return end
        add({ kind = 'heading', level = #marks, spans = parse_inline(text:gsub('%s+#+$', ''), {}, refs) }, i, i)
        i = i + 1
        return true
    end

    local function rule()
        if not is_rule(lines[i].text) then return end
        add({ kind = 'rule' }, i, i)
        i = i + 1
        return true
    end

    local function quote()
        if not lines[i].text:match '^ ? ? ?>' then return end
        local start, inner = i, {}
        while lines[i] do
            local text = lines[i].text:match '^ ? ? ?> ?(.*)$'
            local lazy = not text and inner[#inner].text:match '%S' and lines[i].text:match '%S' and not interrupts_paragraph(lines[i].text)
            if not text and not lazy then break end
            inner[#inner + 1] = { text = text or lines[i].text, n = lines[i].n }
            i = i + 1
        end
        local kind = inner[1].text:match '^%s*%[!(%a+)%]%s*$'
        local alert = kind and alerts[kind:upper()]
        if alert then table.remove(inner, 1) end
        add({ kind = 'quote', alert = alert, children = parse_blocks(inner, refs) }, start, i - 1)
        return true
    end

    local function list()
        local marker = list_marker(lines[i].text)
        if not marker then return end
        local start, items, loose = i, {}, false
        local kind, ordered, number = marker.kind, marker.number ~= nil, marker.number
        while marker and marker.kind == kind do
            local item_start = i
            local inner = { { text = lines[i].text:sub(marker.width + 1), n = lines[i].n } }
            local gap = false
            i = i + 1
            while lines[i] do
                local text = lines[i].text
                local blank = not text:match '%S'
                if not blank and indent_of(text) < marker.width and (gap or interrupts_paragraph(text) or list_marker(text)) then break end
                if gap and not blank then loose = true end
                gap = blank
                inner[#inner + 1] = { text = text:sub(math.min(marker.width, indent_of(text)) + 1), n = lines[i].n }
                i = i + 1
            end
            while #inner > 1 and not inner[#inner].text:match '%S' do
                inner[#inner] = nil
            end
            local check = inner[1].text:match '^%[([ xX])%] '
            if check then inner[1].text = inner[1].text:sub(5) end
            items[#items + 1] = {
                check = check,
                children = parse_blocks(inner, refs),
                first = lines[item_start].n,
                last = inner[#inner].n,
            }
            marker = lines[i] and list_marker(lines[i].text)
            if gap and marker and marker.kind == kind then loose = true end
        end
        add({ kind = 'list', ordered = ordered, number = number, loose = loose, items = items }, start, i - 1)
        blocks[#blocks].last = items[#items].last
        return true
    end

    local function tabular()
        local alignments = lines[i + 1] and table_alignments(lines[i].text, lines[i + 1].text)
        if not alignments then return end
        local start, rows, columns = i, {}, #alignments
        while lines[i] and lines[i].text:match '%S' and (i == start or not starts_block(lines[i].text)) do
            if i ~= start + 1 then
                local cells = table_cells(lines[i].text)
                local row = { n = lines[i].n }
                for column = 1, columns do
                    row[column] = parse_inline(cells[column] or '', i == start and { bold = true } or {}, refs)
                end
                rows[#rows + 1] = row
            end
            i = i + 1
        end
        add({ kind = 'table', columns = columns, alignments = alignments, rows = rows }, start, i - 1)
        return true
    end

    local function paragraph()
        local start, texts, level = i, {}, nil
        while lines[i] and lines[i].text:match '%S' do
            local text = lines[i].text
            if i > start then
                level = text:match '^ ? ? ?=+%s*$' and 1 or text:match '^ ? ? ?%-+%s*$' and 2
                if level then break end
                if interrupts_paragraph(text) then break end
            end
            texts[#texts + 1] = text:match '^%s*(.*)$'
            i = i + 1
        end
        local spans = parse_inline(table.concat(texts, '\n'):gsub('%s+$', ''), {}, refs)
        if level then i = i + 1 end
        if M.plain(spans):match '%S' then add({ kind = level and 'heading' or 'paragraph', level = level, spans = spans }, start, i - 1) end
        return true
    end

    while lines[i] do
        if not lines[i].text:match '%S' then
            i = i + 1
        else
            local _ = fenced_code() or indented_code() or comment() or html() or heading() or rule() or quote() or list() or tabular() or paragraph()
        end
    end
    return blocks
end

function M.lines(text)
    local lines = {}
    for line in (text:gsub('\r\n', '\n') .. '\n'):gmatch '([^\n]*)\n' do
        lines[#lines + 1] = line
    end
    if lines[#lines] == '' then lines[#lines] = nil end
    return lines
end

function M.parse(text)
    local source, refs, start = {}, { links = {}, notes = {}, order = {}, ids = {}, details = 0 }, 1
    local raw, blocks = M.lines(text), {}
    if raw[1] == '---' then
        for n = 2, #raw do
            if raw[n] == '---' or raw[n] == '...' then
                blocks[1] = { kind = 'code', language = 'yaml', text = table.concat(raw, '\n', 2, n - 1), first = 1, last = n }
                start = n + 1
                break
            end
        end
    end
    local fence, note
    for n = start, #raw do
        local line = raw[n]:gsub('\t', '    ')
        local mark = line:match '^%s*(```+)' or line:match '^%s*(~~~+)'
        if mark and not fence then
            fence = mark
        elseif mark and mark:sub(1, #fence) == fence then
            fence = nil
        end
        local label, href = line:match '^ ? ? ?%[([^%]^][^%]]*)%]:%s*<?([^%s>]+)'
        if label and not fence then
            refs.links[label:lower()] = href
            line = ''
        end
        local id, body = line:match '^ ? ? ?%[(%^[^%]]+)%]:%s*(.*)$'
        if id and not fence then
            note = { { text = body, n = n } }
            refs.notes[id:lower()] = note
            line = ''
        elseif note and line:match '^    %s*%S' then
            note[#note + 1] = { text = line:sub(5), n = n }
            line = ''
        elseif line:match '%S' then
            note = nil
        end
        source[#source + 1] = { text = line, n = n }
    end
    for _, block in ipairs(parse_blocks(source, refs)) do
        blocks[#blocks + 1] = block
    end
    local notes = {}
    while refs.order[#notes + 1] do
        local lines = refs.order[#notes + 1]
        notes[#notes + 1] = { children = parse_blocks(lines, refs), first = lines[1].n, last = lines[#lines].n }
    end
    if #notes > 0 then blocks[#blocks + 1] = { kind = 'notes', items = notes, first = notes[1].first, last = notes[1].last } end
    return blocks
end

local utf8_char = '[%z\1-\127\194-\244][\128-\191]*'

local function text_width(text) return text:find '[\128-\255]' and rex.text.width(text) or #text end

local function line_width(line)
    local width = 0
    for _, span in ipairs(line) do
        width = width + text_width(span.text)
    end
    return width
end

local function append(line, span, text)
    local last = line[#line]
    if last and last.source == span then
        last.text = last.text .. text
    else
        line[#line + 1] = with(span, { text = text, source = span })
    end
end

local function chop(spans, width)
    local lines, line, used = {}, {}, 0
    for _, span in ipairs(spans) do
        for char in span.text:gmatch(utf8_char) do
            local cells = text_width(char)
            if used + cells > width and used > 0 then
                lines[#lines + 1], line, used = line, {}, 0
            end
            append(line, span, char)
            used = used + cells
        end
    end
    lines[#lines + 1] = line
    return lines
end

local function words_of(spans)
    local words, word = {}, { width = 0 }
    local function finish()
        if #word > 0 then words[#words + 1] = word end
        word = { width = 0 }
    end
    for _, span in ipairs(spans) do
        if span.text == '\n' then
            finish()
            words[#words + 1] = 'break'
        else
            for spaces, solid in span.text:gmatch '(%s*)(%S*)' do
                if spaces ~= '' then
                    finish()
                    word.space = span
                end
                local wide = text_width(solid) > 1 and solid:find '[\227-\239]'
                for piece in solid:gmatch(wide and utf8_char or '.+') do
                    local width = text_width(piece)
                    if wide and width == 2 then
                        local space = #word == 0 and word.space
                        finish()
                        word.space = space
                    end
                    word[#word + 1] = with(span, { text = piece, source = span })
                    word.width = word.width + width
                    if wide and width == 2 then finish() end
                end
            end
        end
    end
    finish()
    return words
end

local function padded(spans)
    local result = {}
    for i, span in ipairs(spans) do
        result[i] = span.code and with(span, { text = '\194\160' .. span.text .. '\194\160' }) or span
    end
    return result
end

local function wrap(spans, width)
    local lines, line, used = {}, {}, 0
    local function finish()
        lines[#lines + 1], line, used = line, {}, 0
    end
    for _, word in ipairs(words_of(padded(spans))) do
        if word == 'break' then
            finish()
        else
            local space = word.space and used > 0 and 1 or 0
            if used > 0 and used + space + word.width > width then
                finish()
                space = 0
            end
            if space == 1 then append(line, word.space, ' ') end
            local pieces = word.width > width and chop(word, width) or { word }
            for i, piece in ipairs(pieces) do
                if i > 1 then finish() end
                for _, span in ipairs(piece) do
                    append(line, span.source or span, span.text)
                end
                used = used + space + line_width(piece)
            end
        end
    end
    if #line > 0 or #lines == 0 then finish() end
    return lines
end

local function prefixed(line, prefix)
    local result = { first = line.first, last = line.last, anchor = line.anchor, ids = line.ids, gap = line.gap }
    for _, span in ipairs(prefix) do
        result[#result + 1] = span
    end
    for _, span in ipairs(line) do
        result[#result + 1] = span
    end
    return result
end

local function pad(line, width)
    line[#line + 1] = { text = (' '):rep(math.max(width - line_width(line), 0)) }
    return line
end

local function inherit(line, colors)
    for i, span in ipairs(line) do
        line[i] = with(span, { fg = span.fg or colors.fg, bg = span.bg or colors.bg })
    end
    return line
end

local function border(text) return { text = text, fg = color.border } end

local function column_widths(block, width)
    local widths, total = {}, 3 * block.columns + 1
    for column = 1, block.columns do
        widths[column] = 1
        for _, row in ipairs(block.rows) do
            widths[column] = math.max(widths[column], line_width(padded(row[column])))
        end
        total = total + widths[column]
    end
    while total > width do
        local widest = 1
        for column = 2, block.columns do
            if widths[column] > widths[widest] then widest = column end
        end
        if widths[widest] <= 4 then break end
        widths[widest] = widths[widest] - 1
        total = total - 1
    end
    return widths
end

local layout_blocks
local layout = {}

function layout.paragraph(block, width) return wrap(block.spans, width) end

function layout.rule(_, width) return { { border(('━'):rep(width)) } } end

function layout.heading(block, width)
    local spans = {}
    for i, span in ipairs(block.spans) do
        spans[i] = with(span, { bold = true, fg = span.fg or block.level > 3 and color.fg_dim or nil })
    end
    local lines = wrap(spans, width)
    lines[1].anchor = block
    if block.level <= 2 then lines[#lines + 1] = { border(('─'):rep(width)) } end
    return lines
end

local function button(icon, action) return with(action, { text = ' ' .. icon .. '  ', fg = color.muted }) end

local function code_buttons(block)
    local buttons = { button(icons.copy, { copy = block.text }) }
    if block.language == 'mermaid' then table.insert(buttons, 1, button(icons.browser, { open = block.text })) end
    return buttons
end

local function see_in_browser(problem) return { { text = problem .. ' Click ' .. icons.browser .. '  to see it in the browser.', fg = color.warn } } end

local function layout_diagram(block, diagram, width)
    local buttons, widest = code_buttons(block), 0
    for _, row in ipairs(diagram.rows) do
        widest = math.max(widest, line_width(row))
    end
    local lines = { prefixed(buttons, { { text = (' '):rep(width - line_width(buttons)) } }) }
    for _, row in ipairs(diagram.rows) do
        lines[#lines + 1] = prefixed(row, { { text = (' '):rep(math.floor((width - widest) / 2)) } })
    end
    local dropped = #diagram.dropped
    if dropped > 0 then
        for _, line in ipairs(wrap(see_in_browser(dropped .. (dropped == 1 and ' line' or ' lines') .. ' of this diagram not drawn.'), width)) do
            lines[#lines + 1] = line
        end
    end
    return lines
end

function layout.code(block, width, context)
    local diagram = block.language == 'mermaid' and context.diagram(block, width) or {}
    if diagram.rows then return layout_diagram(block, diagram, width) end
    local function edge(left, right)
        return {
            { text = left, fg = color.bg_soft },
            { text = (' '):rep(width - 2), bg = color.bg_soft },
            { text = right, fg = color.bg_soft },
        }
    end
    local buttons = code_buttons(block)
    local text_width = math.max(width - 2 - line_width(buttons), 1)
    local lines = { edge('🭁', '🭌') }
    local function add(spans)
        for _, line in ipairs(chop(spans, text_width)) do
            line = prefixed(pad(line, text_width), { { text = '  ' } })
            for _, span in ipairs(#lines == 1 and buttons or { { text = (' '):rep(line_width(buttons)) } }) do
                line[#line + 1] = span
            end
            lines[#lines + 1] = inherit(line, { bg = color.bg_soft })
        end
    end
    for _, spans in ipairs(context.highlight(block)) do
        add(spans)
    end
    if diagram.problem then
        add {}
        add(see_in_browser(diagram.problem))
    end
    lines[#lines + 1] = edge('🭒', '🭝')
    return lines
end

function layout.group(block, width, context) return layout_blocks(block.children, width, with(context, { align = block.align or context.align })) end

function layout.details(block, width, context)
    local open = context.expanded[block.key]
    if open == nil then open = block.open end
    local lines = wrap(block.spans, width - 2)
    for i, line in ipairs(lines) do
        lines[i] = prefixed(line, { { text = i > 1 and '  ' or open and '▾ ' or '▸ ' } })
        for _, span in ipairs(lines[i]) do
            span.toggle = { key = block.key, open = not open }
        end
    end
    if not open or #block.children == 0 then return lines end
    lines[#lines + 1] = { gap = true }
    for _, line in ipairs(layout_blocks(block.children, width, context)) do
        lines[#lines + 1] = line
    end
    return lines
end

function layout.quote(block, width, context)
    local lines = layout_blocks(block.children, width - 2, context)
    if block.alert then
        local icon, title, accent = unpack(block.alert)
        table.insert(lines, 1, { { text = icon .. '  ' .. title, bold = true, fg = accent } })
        table.insert(lines, 2, { gap = true })
        for i, line in ipairs(lines) do
            lines[i] = prefixed(line, { { text = '▎ ', fg = accent } })
        end
        return lines
    end
    for i, line in ipairs(lines) do
        lines[i] = inherit(prefixed(line, { border '▎ ' }), { fg = color.fg_dim })
    end
    return lines
end

local function layout_items(lines, item, prefix, width, context, tight)
    local indent = { { text = (' '):rep(line_width(prefix)) } }
    local children = layout_blocks(item.children, width - line_width(prefix), context, tight)
    if #children == 0 then children = { { first = item.first, last = item.last } } end
    for i, line in ipairs(children) do
        lines[#lines + 1] = prefixed(line, i == 1 and prefix or indent)
    end
end

local bullets = { '  • ', '  ◦ ', '  ▪ ' }

function layout.list(block, width, context)
    local lines = {}
    local nested = with(context, { align = 'left', depth = (context.depth or 0) + 1 })
    local number_width = block.ordered and math.max(#tostring(block.number + #block.items - 1), 2)
    for index, item in ipairs(block.items) do
        if block.loose and index > 1 then lines[#lines + 1] = { first = item.first, last = item.first, gap = true } end
        local marker = {
            text = block.ordered and ('%' .. number_width .. 'd. '):format(block.number + index - 1) or bullets[math.min(nested.depth, 3)],
        }
        if item.check then marker = item.check == ' ' and { text = '  ☐ ', fg = color.muted } or { text = '  ☑ ', fg = color.accent } end
        layout_items(lines, item, { marker }, width, nested, not block.loose)
    end
    return lines
end

function layout.notes(block, width, context)
    local lines = { { border(('─'):rep(width)) } }
    for index, item in ipairs(block.items) do
        local start = #lines + 1
        layout_items(lines, item, { { text = ('%2d. '):format(index) } }, width, context)
        lines[start].ids = { 'fn-' .. index }
        for i = start, #lines do
            inherit(lines[i], { fg = color.fg_dim })
        end
    end
    return lines
end

local function aligned(line, width, align)
    local space = width - line_width(line)
    local before = align == 'right' and space or align == 'center' and math.floor(space / 2) or 0
    return pad(prefixed(line, { { text = (' '):rep(before) } }), width)
end

function layout.table(block, width)
    local widths, lines = column_widths(block, width), {}
    local function rule(left, cross, right, row)
        local cells = {}
        for column, cell_width in ipairs(widths) do
            cells[column] = ('─'):rep(cell_width + 2)
        end
        lines[#lines + 1] = { border(left .. table.concat(cells, cross) .. right), first = row.n, last = row.n }
    end
    for index, row in ipairs(block.rows) do
        if index == 1 then
            rule('┌', '┬', '┐', row)
        else
            rule('├', '┼', '┤', row)
        end
        local cells, height = {}, 1
        for column = 1, block.columns do
            cells[column] = wrap(row[column], widths[column])
            height = math.max(height, #cells[column])
        end
        for i = 1, height do
            local line = { first = row.n, last = row.n }
            for column = 1, block.columns do
                local align = block.alignments[column] or ''
                line[#line + 1] = border '│ '
                for _, span in ipairs(aligned(cells[column][i] or {}, widths[column], align == '' and index == 1 and 'center' or align)) do
                    line[#line + 1] = span
                end
                line[#line + 1] = { text = ' ' }
            end
            line[#line + 1] = border '│'
            lines[#lines + 1] = line
        end
    end
    rule('└', '┴', '┘', block.rows[#block.rows])
    return lines
end

local tight_kinds = { paragraph = true, list = true }

local function align_lines(lines, width, align, each)
    local widest = 0
    for _, line in ipairs(lines) do
        widest = math.max(widest, line_width(line))
    end
    for i, line in ipairs(lines) do
        local space = width - (each and line_width(line) or widest)
        local before = align == 'right' and space or align == 'center' and math.floor(space / 2) or 0
        if before > 0 then lines[i] = prefixed(line, { { text = (' '):rep(before) } }) end
    end
    return lines
end

function layout_blocks(blocks, width, context, tight)
    local lines = {}
    width = math.max(width, 10)
    for index, block in ipairs(blocks) do
        local joined = tight and index > 1 and tight_kinds[block.kind] and tight_kinds[blocks[index - 1].kind]
        local gaps = (index == 1 or joined) and 0 or block.kind == 'heading' and block.level == 2 and 2 or 1
        for _ = 1, gaps do
            lines[#lines + 1] = { first = block.first, last = block.first, gap = true }
        end
        local flowing = block.kind == 'paragraph' or block.kind == 'heading'
        local align = block.align or context.align
        local block_lines = layout[block.kind](block, width, context)
        if block.kind ~= 'group' then block_lines = align_lines(block_lines, width, align, flowing) end
        if block.ids and block_lines[1] then
            block_lines[1].ids = block_lines[1].ids or {}
            for _, id in ipairs(block.ids) do
                table.insert(block_lines[1].ids, id)
            end
        end
        for _, line in ipairs(block_lines) do
            line.first, line.last = line.first or block.first, line.last or block.last
            lines[#lines + 1] = line
        end
    end
    return lines
end

---@class markdown.Context
---@field highlight fun(block: table): markdown.Span[][] one span list per code line
---@field diagram fun(block: table, width: integer): { rows: markdown.Span[][]?, dropped: string[]?, problem: string? }?
---@field expanded table<integer, boolean> details blocks that a click opened or closed

---@param blocks table[]
---@param width integer
---@param context markdown.Context
---@return markdown.Line[]
function M.layout(blocks, width, context) return layout_blocks(blocks, width, context) end

function M.headings(blocks)
    local headings, seen = {}, {}
    local function visit(list)
        for _, block in ipairs(list) do
            if block.kind == 'heading' then
                local title = M.plain(block.spans)
                local slug = title:gsub('\240[\128-\191]+', ''):gsub('\239\184\143', ''):lower():gsub('[^%w%s_\128-\255-]', ''):gsub('%s', '-')
                local count = seen[slug]
                seen[slug] = (count or 0) + 1
                headings[#headings + 1] = { block = block, title = title, level = block.level, id = count and slug .. '-' .. count or slug }
            end
            visit(block.children or {})
            for _, item in ipairs(block.items or {}) do
                visit(item.children)
            end
        end
    end
    visit(blocks)
    return headings
end

return M
