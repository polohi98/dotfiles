local M = {}

--- Reopen the files that this Rex panel had when the server stopped, and save them again when it stops next.
---@param folder string
function M.restore(folder)
    local dir = vim.fs.joinpath(vim.fn.stdpath 'state', 'rex-panels')
    local session = vim.fs.joinpath(dir, vim.env.REX_BLOCK:match '[^:]+$' .. '.vim')
    -- Rex resumes a program in $HOME when its folder is gone.
    if not vim.uv.fs_stat(folder) then
        vim.fs.rm(session, { force = true })
        return vim.cmd.quitall { bang = true }
    end
    vim.o.sessionoptions = 'buffers,curdir,tabpages,winsize'
    if vim.uv.fs_stat(session) then vim.cmd.source { vim.fn.fnameescape(session), mods = { emsg_silent = true } } end

    vim.api.nvim_create_autocmd('VimLeavePre', {
        callback = function()
            -- Neovim exits with 0 when the user quits, and with 1 when Rex closes the terminal.
            if vim.v.exiting == 0 then return vim.fs.rm(session, { force = true }) end
            vim.fn.mkdir(dir, 'p')
            vim.cmd.mksession { vim.fn.fnameescape(session), bang = true }
        end,
    })
end

return M
