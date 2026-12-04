local lsp_group = vim.api.nvim_create_augroup("lsp", {})
local yank_group = vim.api.nvim_create_augroup("yank", {})

vim.api.nvim_create_autocmd("TextYankPost", {
    group = yank_group,
    pattern = "*",
    callback = function()
        vim.highlight.on_yank({
            higroup = "IncSearch",
            timeout = 40,
        })
    end,
})

-- Mirror yanks into the tmux paste buffer so `prefix ]` pastes them in other
-- panes. Application OSC 52 reaches the client clipboard but is not buffered
-- by tmux, so bridge explicitly. Works locally and over SSH.
vim.api.nvim_create_autocmd("TextYankPost", {
    group = yank_group,
    pattern = "*",
    callback = function()
        if vim.env.TMUX and vim.v.event.operator == "y" then
            local text = table.concat(vim.v.event.regcontents, "\n")
            vim.fn.system({ "tmux", "load-buffer", "-" }, text)
        end
    end,
})

-- Rex resumes `nvim -S <file>` after a server restart, but only for sessions
-- under this dir (init.lua's resume.trust.nvim). :Session saves one there.
local session_dir = vim.fn.stdpath("state") .. "/sessions"
local rex_token = vim.env.OSC7577_TOKEN
vim.env.OSC7577_TOKEN = nil

vim.api.nvim_create_user_command("Session", function(o)
    local name = o.args ~= "" and o.args or vim.fn.fnamemodify(vim.fn.getcwd(), ":t")
    vim.fn.mkdir(session_dir, "p")
    vim.cmd.mksession({ vim.fn.fnameescape(session_dir .. "/" .. name .. ".vim"), bang = true })
end, { nargs = "?" })

vim.api.nvim_create_autocmd("SessionWritePost", {
    callback = function()
        if not rex_token then
            return
        end
        local argv = { "nvim", "-S", vim.v.this_session }
        for i, arg in ipairs(argv) do
            argv[i] = vim.base64.encode(arg)
        end
        -- This process is Neovim's server. The terminal runs its parent, the TUI.
        local body = ("pid=%d:time=%d:argv=%s"):format(vim.uv.os_getppid(), os.time(), table.concat(argv, ","))
        local mac = vim.fn.sha256(body .. ":" .. rex_token)
        io.stderr:write("\27]7577;", body, ":mac=", mac, "\27\\")
    end,
})

vim.api.nvim_create_autocmd({ "BufWritePre" }, {
    group = lsp_group,
    pattern = "*",
    command = [[%s/\s\+$//e]],
})

vim.api.nvim_create_autocmd("LspAttach", {
    group = lsp_group,
    callback = function(e)
        local opts = { buffer = e.buf }
        vim.keymap.set("n", "gd", function()
            vim.lsp.buf.definition()
        end, opts)
        vim.keymap.set("n", "K", function()
            vim.lsp.buf.hover()
        end, opts)
        vim.keymap.set("n", "<leader>vws", function()
            vim.lsp.buf.workspace_symbol()
        end, opts)
        vim.keymap.set("n", "<leader>vd", function()
            vim.diagnostic.open_float()
        end, opts)
        vim.keymap.set("n", "<leader>vca", function()
            vim.lsp.buf.code_action()
        end, opts)
        vim.keymap.set("n", "<leader>vrr", function()
            vim.lsp.buf.references()
        end, opts)
        vim.keymap.set("n", "<leader>vrn", function()
            vim.lsp.buf.rename()
        end, opts)
        vim.keymap.set("i", "<C-h>", function()
            vim.lsp.buf.signature_help()
        end, opts)
        vim.keymap.set("n", "[d", function()
            vim.diagnostic.goto_next()
        end, opts)
        vim.keymap.set("n", "]d", function()
            vim.diagnostic.goto_prev()
        end, opts)
    end,
})
