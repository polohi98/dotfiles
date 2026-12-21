local M = {}

local PREVIEWABLE = { markdown = true, html = true }

---@param msg string
local function warn(msg)
    vim.schedule(function() vim.notify(msg, vim.log.levels.WARN) end)
end

function M.open()
    local pane = vim.env.REX_BLOCK
    if not pane then return warn 'The Markdown viewer needs a Rex pane' end
    local name = vim.api.nvim_buf_get_name(0)
    if name == '' or not PREVIEWABLE[vim.bo.filetype] then return warn 'Not a Markdown or HTML file' end

    local path = vim.fn.fnamemodify(name, ':p')
    vim.system({ 'rex', 'do', 'mdview', '-s', pane, '-b', pane, 'path=' .. path, 'full=true' }, { text = true }, function(result)
        if result.code ~= 0 then warn(vim.trim(result.stderr)) end
    end)
end

return M
