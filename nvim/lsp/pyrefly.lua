return {
    cmd = { 'pyrefly', 'lsp' },
    filetypes = { 'python' },
    root_markers = {
        'pyrefly.toml',
        'pyproject.toml',
        'setup.py',
        'setup.cfg',
        'requirements.txt',
        'Pipfile',
        '.git',
    },
    init_options = {
        pyrefly = {
            diagnosticMode = vim.g.pi_agent and 'openFilesOnly' or 'workspace',
        },
    },
}
