vim.pack.add { 'https://github.com/mfussenegger/nvim-lint' }

local lint = require 'lint'

local zlint_sev = {
    err = vim.diagnostic.severity.ERROR,
    error = vim.diagnostic.severity.ERROR,
    warn = vim.diagnostic.severity.WARN,
    warning = vim.diagnostic.severity.WARN,
    info = vim.diagnostic.severity.INFO,
}
lint.linters.zlint = {
    cmd = 'zlint',
    stdin = false,
    append_fname = true,
    args = { '--format', 'json' },
    stream = 'stdout',
    ignore_exitcode = true,
    parser = function(output, _)
        local diagnostics = {}
        for line in vim.gsplit(output, '\n', { trimempty = true }) do
            local ok, d = pcall(vim.json.decode, line)
            if ok and d and d.labels and d.labels[1] then
                local s = d.labels[1].start or {}
                local e = d.labels[1]['end'] or {}
                table.insert(diagnostics, {
                    source = 'zlint',
                    code = d.code,
                    message = type(d.help) == 'string' and (d.message .. '\n' .. d.help) or d.message,
                    lnum = (s.line or 1) - 1,
                    col = (s.column or 1) - 1,
                    end_lnum = (e.line or s.line or 1) - 1,
                    end_col = (e.column or s.column or 1) - 1,
                    severity = zlint_sev[d.level] or vim.diagnostic.severity.WARN,
                })
            end
        end
        return diagnostics
    end,
}

local swiftlint_sev = {
    Error = vim.diagnostic.severity.ERROR,
    Warning = vim.diagnostic.severity.WARN,
}
-- Replaces nvim-lint's swiftlint, which caches the first .swiftlint.yml it finds for the whole session.
-- SwiftLint reads the configuration from its working directory when linting stdin.
lint.linters.swiftlint = function()
    local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(0))
    dir = vim.uv.fs_realpath(dir) or dir
    return {
        cmd = 'swiftlint',
        stdin = true,
        args = { 'lint', '--use-stdin', '--quiet', '--reporter', 'json' },
        cwd = vim.fs.root(dir, '.swiftlint.yml') or dir,
        stream = 'stdout',
        ignore_exitcode = true,
        parser = function(output, _)
            local diagnostics = {}
            local ok, decoded = pcall(vim.json.decode, output)
            if not ok or type(decoded) ~= 'table' then return diagnostics end
            for _, v in ipairs(decoded) do
                table.insert(diagnostics, {
                    source = 'swiftlint',
                    code = v.rule_id,
                    message = v.reason,
                    lnum = v.line - 1,
                    col = type(v.character) == 'number' and v.character - 1 or 0,
                    severity = swiftlint_sev[v.severity] or vim.diagnostic.severity.WARN,
                })
            end
            return diagnostics
        end,
    }
end

lint.linters_by_ft = {
    dockerfile = { 'hadolint' },
    go = { 'golangcilint' },
    python = { 'ruff' },
    sql = { 'sqlfluff' },
    swift = { 'swiftlint' },
    terraform = { 'tflint' },
    typescript = { 'oxlint' },
    typescriptreact = { 'oxlint' },
    javascript = { 'oxlint' },
    javascriptreact = { 'oxlint' },
    zig = { 'zlint' },
}

local lint_augroup = vim.api.nvim_create_augroup('lint', { clear = true })
vim.api.nvim_create_autocmd({ 'BufReadPost', 'BufWritePost', 'InsertLeave' }, {
    group = lint_augroup,
    callback = function(args) require('linting').run(args.buf) end,
})
