-- Markdown preview mode: render-markdown.nvim + mermaid diagrams via image.nvim
--
-- Mermaid Image Lifecycle:
--   1. Images render inline below ```mermaid blocks using image.nvim + Kitty protocol
--   2. Cached in /tmp as mermaid_{hash}.png (re-renders only when content changes)
--   3. External clear (tmux session browser, etc):
--      - tmux calls `mermaid-clear` (~/.local/bin) before showing overlays
--      - mermaid_clear() clears images and sets render_blocked=true
--   4. Redraw triggers: FocusGained, WinScrolled, CursorMoved, BufEnter
--   5. VimResized (tmux splits): clears images, re-renders on next scroll/interaction
--   6. Harpoon navigation: triggers BufWinEnter for render-markdown.nvim refresh
--
-- External API (for tmux/scripts via nvim --remote-expr):
--   mermaid_clear()  - Clear images and block re-rendering
--   mermaid_redraw() - Unblock and redraw images
--   mermaid_debug()  - Print state for debugging

-- Auto-detection can't see kitty support here: herdr panes hide the host
-- TERM (HERDR_IMAGE_PROTOCOL advertises the relay), and TERM_PROGRAM doesn't
-- cross SSH (OUTER_TERMINAL declares Ghostty on hosts we reach from it).
-- Rex answers kitty graphics queries itself.
if
    vim.env.HERDR_IMAGE_PROTOCOL == "kitty"
    or vim.env.TERM_PROGRAM == "ghostty"
    or vim.env.TERM_PROGRAM == "rex"
    or vim.env.OUTER_TERMINAL == "ghostty"
then
    require("image").setup({ backend = "kitty" })
end

local DEBOUNCE_MS = 300
local CACHE_DIR = "/tmp"
-- mermaid-png (.local/bin) renders with pele and rsvg-convert, no browser.
-- Rendering stays off where it or rsvg-convert is missing.
local RENDERER = vim.fn.exepath("mermaid-png")
local RENDER_ENABLED = RENDERER ~= "" and vim.fn.executable("rsvg-convert") == 1
-- The widest a diagram is drawn, in columns.
local MAX_COLUMNS = 90

local preview_enabled = false
local preview_focused = true
local file_watcher = nil
local mermaid_images = {}
local debounce_timer = nil
local pending_renders = {}
local needs_redraw = false
local last_tmux_session = nil
local render_blocked = false

local function get_tmux_session()
    if not vim.env.TMUX then return nil end
    local handle = io.popen("tmux display-message -p '#{session_id}'")
    if not handle then return nil end
    local session = handle:read("*l")
    handle:close()
    return session
end

-- Heading icons have numbers that blur when bold
local function remove_heading_bold()
    for i = 1, 6 do
        local hl = vim.api.nvim_get_hl(0, { name = "RenderMarkdownH" .. i, link = false })
        if hl.fg then
            hl.bold = false
            vim.api.nvim_set_hl(0, "RenderMarkdownH" .. i, hl)
        end
    end
end

-- Rio templates wrap example diagrams in {{description, e.g., ... }} blocks
-- and inline {{name, e.g., value}} placeholders. Sanitize so templates
-- preview with their example values. Careful: mermaid hexagons are also
-- {{...}} — only rewrite when the placeholder carries ", e.g.,".
local function sanitize_template(content)
    local out = {}
    local in_wrapper = false
    for line in (content .. "\n"):gmatch("([^\n]*)\n") do
        if not in_wrapper and line:match("^{{.+, e%.g%.,?$") and not line:match("}}") then
            in_wrapper = true            -- wrapper opener: "{{description, e.g.," — drop
        elseif in_wrapper and line:match("^}}%s*$") then
            in_wrapper = false           -- wrapper closer: "}}" — drop
        else
            line = line:gsub("{{([^}]+)}}", function(inner)
                local example = inner:match(",%s*e%.g%.,%s*(.+)$")
                return example or ("{{" .. inner .. "}}")
            end)
            table.insert(out, line)
        end
    end
    return table.concat(out, "\n")
end

-- Normalize mermaid: \n -> <br/>, quote labels with / to avoid shape parsing
local function normalize_mermaid(content)
    content = sanitize_template(content)
    content = content:gsub("%[([^%]\"]+)%]", function(label)
        local needs_quotes = false
        local new_label = label

        -- Convert \n to <br/>
        if label:find("\\n") then
            new_label = new_label:gsub("\\n", "<br/>")
            needs_quotes = true
        end

        -- Quote if contains / (path-like) to avoid shape interpretation
        if label:find("/") then
            needs_quotes = true
        end

        if needs_quotes then
            return '["' .. new_label .. '"]'
        end
        return "[" .. new_label .. "]"
    end)
    return content
end

local function hash_content(content)
    return vim.fn.sha256(normalize_mermaid(content)):sub(1, 16)
end

local function find_mermaid_blocks()
    local bufnr = vim.api.nvim_get_current_buf()
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local blocks = {}
    local in_mermaid = false
    local start_line = nil
    local content_lines = {}

    for i, line in ipairs(lines) do
        if line:match("^```mermaid") then
            in_mermaid = true
            start_line = i
            content_lines = {}
        elseif line:match("^```") and in_mermaid then
            in_mermaid = false
            local content = table.concat(content_lines, "\n")
            local hash = hash_content(content)
            table.insert(blocks, {
                start_line = start_line,
                end_line = i,
                content = content,
                hash = hash,
            })
        elseif in_mermaid then
            table.insert(content_lines, line)
        end
    end

    return blocks
end

local function is_cached(hash)
    local png_path = string.format("%s/mermaid_%s.png", CACHE_DIR, hash)
    return vim.fn.filereadable(png_path) == 1
end

local function render_mermaid_async(content, hash, callback)
    local png_path = string.format("%s/mermaid_%s.png", CACHE_DIR, hash)

    if is_cached(hash) then
        callback(png_path)
        return
    end

    if pending_renders[hash] then
        return
    end

    if not RENDER_ENABLED then
        callback(nil)
        return
    end

    local mmd_path = string.format("%s/mermaid_%s.mmd", CACHE_DIR, hash)
    local f = io.open(mmd_path, "w")
    if not f then
        vim.notify("Failed to write mmd file", vim.log.levels.ERROR)
        callback(nil)
        return
    end
    f:write(normalize_mermaid(content))
    f:close()

    pending_renders[hash] = true

    local log_path = string.format("%s/mermaid_%s.log", CACHE_DIR, hash)

    vim.fn.jobstart({
        RENDERER, mmd_path, png_path
    }, {
        stdout_buffered = true,
        stderr_buffered = true,
        on_stdout = function(_, data)
            if data and #data > 0 then
                local f = io.open(log_path, "a")
                if f then f:write(table.concat(data, "\n")); f:close() end
            end
        end,
        on_stderr = function(_, data)
            if data and #data > 0 then
                local f = io.open(log_path, "a")
                if f then f:write(table.concat(data, "\n")); f:close() end
            end
        end,
        on_exit = function(_, exit_code)
            pending_renders[hash] = nil

            if exit_code == 0 and vim.fn.filereadable(png_path) == 1 then
                os.remove(mmd_path)
                os.remove(log_path)
                vim.schedule(function()
                    callback(png_path)
                end)
            else
                vim.schedule(function()
                    vim.notify("Mermaid render failed for " .. hash .. " (see " .. log_path .. ")", vim.log.levels.WARN)
                    callback(nil)
                end)
            end
        end,
    })
end

-- Send Kitty graphics delete command to terminal
local function clear_kitty_graphics()
    local kitty_delete = "\x1b_Ga=d,d=A\x1b\\"
    if vim.env.TMUX then
        kitty_delete = "\x1bPtmux;" .. kitty_delete:gsub("\x1b", "\x1b\x1b") .. "\x1b\\"
    end
    io.stdout:write(kitty_delete)
    io.stdout:flush()
end

-- Full clear: remove from image.nvim tracking and clear Kitty graphics
local function clear_mermaid_images()
    local ok, image_api = pcall(require, "image")
    if not ok then return end

    for _, img in ipairs(mermaid_images) do
        pcall(function() img:clear(true) end)
    end
    mermaid_images = {}

    pcall(function() image_api.clear() end)
    clear_kitty_graphics()
end

-- Global functions for tmux to call via nvim --remote-expr
_G.mermaid_clear = function()
    render_blocked = true
    -- Defer so the RPC reply ships before clear_mermaid_images writes Kitty
    -- escapes via io.stdout. A blocking write would freeze the main loop and
    -- pile up --remote-expr callers as zombie processes.
    vim.schedule(clear_mermaid_images)
end

_G.mermaid_redraw = function()
    render_blocked = false
    if preview_enabled then
        display_mermaid_images()
    end
end

_G.mermaid_debug = function()
    vim.notify(string.format("preview_enabled=%s render_blocked=%s images=%d",
        tostring(preview_enabled), tostring(render_blocked), #mermaid_images), vim.log.levels.INFO)
end

local function display_single_image(png_path, end_line, bufnr, winid)
    local ok, image_api = pcall(require, "image")
    if not ok then return end

    local ok_img, img = pcall(image_api.from_file, png_path, {
        buffer = bufnr,
        window = winid,
        with_virtual_padding = true,
        inline = true,
        x = 0,
        y = end_line,
    })

    if ok_img and img then
        -- Width sets the size: the PNG's own width in cells, at most
        -- MAX_COLUMNS and the window's text area, with the height following.
        -- image.nvim crops at the window's top and bottom but not its right
        -- edge, so the gutter comes off the width here.
        --
        -- Height is capped at the pane, which shrinks a tall diagram. The
        -- image sits in virtual lines below the code block, and nvim keeps
        -- the cursor on a visible real line, so a virtual block taller than
        -- the window cannot be scrolled through: Ctrl-E and j both jump past
        -- the part that does not fit. Kept within the window less scrolloff,
        -- every diagram scrolls one row at a time. A flow too tall to read
        -- at that size should be split into several diagrams.
        local term = require("image.utils.term").get_size()
        local info = vim.fn.getwininfo(winid)[1]
        if term and term.cell_width > 0 and term.cell_height > 0 and info then
            local columns = math.floor(img.image_width / term.cell_width)
            local text_width = info.width - info.textoff
            local width = math.max(1, math.min(columns, MAX_COLUMNS, text_width))
            local scrolloff = vim.api.nvim_get_option_value("scrolloff", { win = winid })
            if scrolloff < 0 then scrolloff = vim.o.scrolloff end
            local max_rows = math.max(1, info.height - 1 - scrolloff)
            local aspect = img.image_height / img.image_width
            local rows = math.ceil(width * term.cell_width * aspect / term.cell_height)
            if rows > max_rows then
                rows = max_rows
                width = math.max(1, math.floor(rows * term.cell_height / aspect / term.cell_width))
            end
            img.geometry.width = width
            img.geometry.height = rows
            img.ignore_global_max_size = true
        end
        pcall(function() img:render() end)
        table.insert(mermaid_images, img)
    end
end

local function display_mermaid_images()
    if not preview_enabled or render_blocked then return end

    local ok, _ = pcall(require, "image")
    if not ok then return end

    clear_mermaid_images()

    local blocks = find_mermaid_blocks()
    if #blocks == 0 then return end

    local bufnr = vim.api.nvim_get_current_buf()
    local winid = vim.api.nvim_get_current_win()

    for _, block in ipairs(blocks) do
        local end_line = block.end_line - 1  -- Convert to 0-indexed for image.nvim
        render_mermaid_async(block.content, block.hash, function(png_path)
            if png_path and preview_enabled then
                display_single_image(png_path, end_line, bufnr, winid)
            end
        end)
    end
end

local function display_mermaid_debounced()
    if debounce_timer then
        debounce_timer:stop()
    end
    debounce_timer = vim.defer_fn(function()
        debounce_timer = nil
        display_mermaid_images()
    end, DEBOUNCE_MS)
end

local function start_file_watcher()
    if file_watcher then return end

    local filepath = vim.api.nvim_buf_get_name(0)
    if filepath == "" then return end

    file_watcher = vim.uv.new_fs_event()
    file_watcher:start(filepath, {}, vim.schedule_wrap(function(err, _, events)
        if err then return end
        if events.change and preview_enabled then
            vim.cmd("checktime")
            if preview_focused then
                display_mermaid_debounced()
            else
                needs_redraw = true
            end
        end
    end))
end

local function stop_file_watcher()
    if file_watcher then
        file_watcher:stop()
        file_watcher = nil
    end
end

local preview_augroup = vim.api.nvim_create_augroup("MarkdownPreview", { clear = true })

local function enable_preview()
    preview_enabled = true
    last_tmux_session = get_tmux_session()
    vim.cmd("RenderMarkdown enable")
    vim.defer_fn(remove_heading_bold, 200)
    start_file_watcher()
    display_mermaid_debounced()

    vim.api.nvim_create_autocmd("BufWritePost", {
        group = preview_augroup,
        pattern = "*.md",
        callback = function()
            if preview_enabled and preview_focused then
                display_mermaid_debounced()
            else
                needs_redraw = true
            end
        end,
    })

    vim.api.nvim_create_autocmd({ "FocusLost", "WinLeave", "BufLeave" }, {
        group = preview_augroup,
        pattern = "*.md",
        callback = function()
            preview_focused = false
        end,
    })

    vim.api.nvim_create_autocmd("FocusGained", {
        group = preview_augroup,
        pattern = "*.md",
        callback = function()
            preview_focused = true
            if not preview_enabled then return end

            -- Handle return from tmux session browser (render_blocked)
            if render_blocked then
                render_blocked = false
                display_mermaid_images()
                return
            end

            -- Handle session switch (different tmux session)
            local current_session = get_tmux_session()
            if current_session and last_tmux_session and current_session ~= last_tmux_session then
                last_tmux_session = current_session
                clear_mermaid_images()
                display_mermaid_debounced()
            elseif needs_redraw then
                needs_redraw = false
                display_mermaid_debounced()
            end
        end,
    })

    vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
        group = preview_augroup,
        pattern = "*.md",
        callback = function()
            preview_focused = true
            if preview_enabled and needs_redraw then
                needs_redraw = false
                display_mermaid_debounced()
            end
        end,
    })

    -- Backup redraw triggers if FocusGained doesn't fire
    vim.api.nvim_create_autocmd({ "WinScrolled", "CursorMoved", "CursorMovedI", "InsertEnter" }, {
        group = preview_augroup,
        pattern = "*.md",
        callback = function()
            if preview_enabled and (render_blocked or needs_redraw) then
                render_blocked = false
                needs_redraw = false
                display_mermaid_images()
            end
        end,
    })

    -- Clear images on terminal resize (tmux splits) - re-render on scroll
    vim.api.nvim_create_autocmd("VimResized", {
        group = preview_augroup,
        callback = function()
            if preview_enabled then
                clear_mermaid_images()
                needs_redraw = true
            end
        end,
    })

    -- Clear inline images on exit so they don't persist in the terminal buffer
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = preview_augroup,
        callback = function()
            if preview_enabled then
                clear_mermaid_images()
            end
        end,
    })

    vim.notify("Markdown preview ON", vim.log.levels.INFO)
end

local function disable_preview()
    preview_enabled = false
    vim.cmd("RenderMarkdown disable")
    clear_mermaid_images()
    stop_file_watcher()

    if debounce_timer then
        debounce_timer:stop()
        debounce_timer = nil
    end

    vim.api.nvim_clear_autocmds({ group = preview_augroup })
    vim.notify("Markdown preview OFF", vim.log.levels.INFO)
end

local function toggle_preview()
    if preview_enabled then
        disable_preview()
    else
        enable_preview()
    end
end

return {
    "MeanderingProgrammer/render-markdown.nvim",
    dependencies = {
        "nvim-treesitter/nvim-treesitter",
        "nvim-tree/nvim-web-devicons",
        -- Fork with the atomic kitty-write fix (SSH base64 leak); dogfooding
        -- before upstreaming. Back to "3rd/image.nvim" when it lands.
        { "lelopez-io/image.nvim", branch = "fix/kitty-direct-atomic-write" },
    },
    ft = { "markdown" },
    keys = {
        { "<leader>mp", toggle_preview, desc = "Toggle markdown preview" },
    },
    config = function()
        -- Wrapped table rows have no border between them and run together, so
        -- each one but the last gets a blank line below it.
        -- shortcut: wraps a private render-markdown method; recheck on update.
        local Table = require("render-markdown.render.markdown.table")
        local wrapped_row = Table.wrapped_row
        Table.wrapped_row = function(self, row)
            local lines = wrapped_row(self, row)
            local rows = self.data.rows
            if row.node.type == "pipe_table_header" or row == rows[#rows] then return lines end
            -- Empty cells render as one bordered blank line.
            local blank = vim.tbl_map(function() return { units = {} } end, row.cells)
            return vim.list_extend(lines, wrapped_row(self, { node = row.node, cells = blank }))
        end

        require("render-markdown").setup({
            enabled = true,
            render_modes = { "n", "c", "t", "i" },
            anti_conceal = {
                enabled = true,
                above = 0,
                below = 0,
                ignore = {
                    code_background = true,
                },
            },
            heading = {
                enabled = true,
                sign = true,
                icons = { "󰎤 ", "󰎧 ", "󰎪 ", "󰎭 ", "󰎱 ", "󰎳 " },
                position = "inline",
                left_margin = { 0, 0, 0, 0, 0, 0 },
                left_pad = { 0, 0, 0, 0, 0, 0 },
                right_pad = { 0, 0, 0, 0, 0, 0 },
                min_width = { 0, 0, 0, 0, 0, 0 },
                border = false,
            },
            indent = { enabled = false },
            code = {
                enabled = true,
                sign = false,
                style = "full",
                border = "thin",
            },
            bullet = {
                enabled = true,
                icons = { "●", "○", "◆", "◇" },
            },
            checkbox = {
                enabled = true,
                unchecked = { icon = "󰄱 " },
                checked = { icon = "󰄵 " },
            },
            quote = { enabled = true, repeat_linebreak = true },
            win_options = {
                showbreak = { default = vim.o.showbreak, rendered = "  " },
                breakindent = { default = vim.o.breakindent, rendered = true },
                breakindentopt = { default = vim.o.breakindentopt, rendered = "" },
                -- cc=80 segments on wrapped prose: col 80 only exists on each
                -- line's first display row, so the guide shatters into dashes.
                colorcolumn = { default = vim.o.colorcolumn, rendered = "" },
            },
            pipe_table = { enabled = true },
            callout = {
                note = { raw = "[!NOTE]", rendered = "󰋽 Note", highlight = "RenderMarkdownInfo" },
                tip = { raw = "[!TIP]", rendered = "󰌶 Tip", highlight = "RenderMarkdownSuccess" },
                important = { raw = "[!IMPORTANT]", rendered = "󰅾 Important", highlight = "RenderMarkdownHint" },
                warning = { raw = "[!WARNING]", rendered = "󰀪 Warning", highlight = "RenderMarkdownWarn" },
                caution = { raw = "[!CAUTION]", rendered = "󰳦 Caution", highlight = "RenderMarkdownError" },
                abstract = { raw = "[!ABSTRACT]", rendered = "󰭛 Abstract", highlight = "RenderMarkdownInfo" },
                info = { raw = "[!INFO]", rendered = "󰋼 Info", highlight = "RenderMarkdownInfo" },
                todo = { raw = "[!TODO]", rendered = "󰗡 Todo", highlight = "RenderMarkdownInfo" },
                hint = { raw = "[!HINT]", rendered = "󰌶 Hint", highlight = "RenderMarkdownSuccess" },
                success = { raw = "[!SUCCESS]", rendered = "󰄬 Success", highlight = "RenderMarkdownSuccess" },
                question = { raw = "[!QUESTION]", rendered = "󰘥 Question", highlight = "RenderMarkdownHint" },
                failure = { raw = "[!FAILURE]", rendered = "󰅖 Failure", highlight = "RenderMarkdownError" },
                danger = { raw = "[!DANGER]", rendered = "󱐋 Danger", highlight = "RenderMarkdownError" },
                bug = { raw = "[!BUG]", rendered = "󰨰 Bug", highlight = "RenderMarkdownError" },
                example = { raw = "[!EXAMPLE]", rendered = "󰉹 Example", highlight = "RenderMarkdownHint" },
                quote = { raw = "[!QUOTE]", rendered = "󱆨 Quote", highlight = "RenderMarkdownInfo" },
            },
        })

        vim.api.nvim_create_user_command("MarkdownPreview", toggle_preview, {
            desc = "Toggle markdown preview mode",
        })

        -- Auto-enable preview for markdown files
        vim.api.nvim_create_autocmd("FileType", {
            pattern = "markdown",
            callback = function()
                if not preview_enabled then
                    enable_preview()
                end
            end,
        })

        -- Handle buffer switches (e.g., harpoon navigation)
        vim.api.nvim_create_autocmd("BufEnter", {
            pattern = "*.md",
            callback = function()
                if vim.bo.filetype == "markdown" then
                    if not preview_enabled then
                        enable_preview()
                    else
                        display_mermaid_debounced()
                    end
                    -- Trigger BufWinEnter for render-markdown (harpoon uses nvim_set_current_buf which may not fire it)
                    vim.schedule(function()
                        vim.cmd("doautocmd BufWinEnter")
                    end)
                end
            end,
        })

        -- Enable immediately if current buffer is already markdown (lazy load case)
        if vim.bo.filetype == "markdown" then
            enable_preview()
        end
    end,
}
