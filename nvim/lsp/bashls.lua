return {
    cmd = { 'bash-language-server', 'start' },
    filetypes = { 'bash', 'sh' },
    root_dir = function(bufnr, on_dir)
        local name = vim.api.nvim_buf_get_name(bufnr)
        on_dir(vim.fs.root(bufnr, '.git') or (name ~= '' and vim.fs.dirname(name) or nil))
    end,
}
