local workspace_diagnostics = {
    settings = {
        ty = { diagnosticMode = 'workspace' },
    },
    handlers = {
        -- Neovim pulls workspace diagnostics only on request, and ty registers them after LspAttach.
        ['client/registerCapability'] = function(err, params, ctx)
            local response = vim.lsp.handlers['client/registerCapability'](err, params, ctx)
            for _, registration in ipairs(params.registrations) do
                if registration.method == 'textDocument/diagnostic' then vim.lsp.buf.workspace_diagnostics { client_id = ctx.client_id } end
            end
            return response
        end,
    },
}

return vim.tbl_extend('error', {
    cmd = { 'ty', 'server' },
    filetypes = { 'python' },
    root_markers = {
        'ty.toml',
        'uv.lock',
        'pyproject.toml',
        'setup.py',
        'setup.cfg',
        'requirements.txt',
        '.git',
    },
}, vim.g.pi_agent and {} or workspace_diagnostics)
