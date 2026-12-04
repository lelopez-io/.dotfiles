-- Migrated from tmux, Herdr and Ghostty. Prefix is ctrl+a.

-- tmux
rex.bind("ctrl+a>ctrl+a", "pane.send_key", { key = "ctrl+a" })
rex.bind("ctrl+a>r", "client.config.reload")
rex.bind("ctrl+a>h", "pane.focus", { direction = "left" })
rex.bind("ctrl+a>j", "pane.focus", { direction = "down" })
rex.bind("ctrl+a>k", "pane.focus", { direction = "up" })
rex.bind("ctrl+a>l", "pane.focus", { direction = "right" })

-- Herdr, which also wins the keys tmux binds too
rex.bind("ctrl+a>n", "session.new")
rex.bind("ctrl+a>shift+n", "session.new")
rex.bind("ctrl+a>c", "client.tab.new")
rex.bind("ctrl+a>v", "pane.split", { direction = "right" })
rex.bind("ctrl+a>shift+\\", "pane.split", { direction = "right" })
rex.bind("ctrl+a>-", "pane.split", { direction = "down" })
rex.bind("ctrl+a>shift+-", "pane.split", { direction = "down" })
rex.bind("ctrl+a>f", "session.switch")

-- Ghostty: cmd+enter types ctrl+s, hunk's note-save key; shift+enter types a newline
rex.bind("cmd+enter", "pane.send_key", { key = "ctrl+s" })
rex.bind("shift+enter", "pane.send_key", { key = "ctrl+j" })

-- Herdr stock keys the config relied on
rex.bind("ctrl+a>shift+r", "client.config.reload")
rex.bind("ctrl+a>shift+h", "pane.move.left")
rex.bind("ctrl+a>shift+j", "pane.move.down")
rex.bind("ctrl+a>shift+k", "pane.move.up")
rex.bind("ctrl+a>shift+l", "pane.move.right")
rex.bind("ctrl+a>[", "pane.copy_mode.enter")
rex.bind("ctrl+a>shift+t", "client.tab.rename")
rex.bind("ctrl+a>b", "client.sidebar.toggle")
for i = 1, 9 do
  rex.bind("ctrl+a>" .. i, "client.tab.goto", { index = i })
end

-- Resize mode: arrows resize until Escape. Exclusive so stray keys don't type.
rex.mode("resize", { exclusive = true })
rex.bind("ctrl+a>z", "client.mode.enter", { name = "resize" })
for _, dir in ipairs({ "left", "right", "up", "down" }) do
  rex.bind("resize/" .. dir, "pane.resize", { direction = dir })
  rex.bind("resize/shift+" .. dir, "pane.resize", { direction = dir, amount = 15 })
end
rex.bind("resize/=", "pane.balance")
rex.bind("resize/enter", "client.mode.exit")

-- App settings. init.lua loads with no client attached, so ctrl+a , applies
-- them through the app's own setting actions, which the app then saves.
local settings = {
  ["interface.appearance.scheme"] = "dark",
  ["themes.light.palette"] = "silver-point-light",
  ["terminal.selection.copy_on_select"] = true,
  ["interface.toolbar.layout"] = "left",
  -- Same family as Ghostty; Brewfile.development installs it.
  ["terminal.typography.font"] = "AnonymicePro Nerd Font Mono",
  ["terminal.typography.size"] = 14,
}
local dark_theme = "/Applications/Ghostty.app/Contents/Resources/ghostty/themes/Relaxed"

rex.action{
  name  = "apply_settings",
  title = "Apply Settings from init.lua",
  run   = function()
    -- Import selects the theme for the current appearance, which is dark.
    rex.client.queue("client.theme.import", { path = dark_theme })
    for key, value in pairs(settings) do
      rex.client.queue("client.setting." .. key, { value = value })
    end
  end,
}
rex.bind("ctrl+a>,", "apply_settings")

-- Neovim reports `nvim -S` on :mksession; -S runs the file, so trust one dir.
rex.set("resume.trust.nvim", {
  command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/sessions") },
})

-- Herdr popups as floating layers, closed when the program exits. zsh -i so
-- ~/.zshrc.local loads; the server's own env lacks the login PATH.
local terminal = "com.superlogical.terminal"

rex.action{
  name  = "popup",
  title = "Open Popup",
  args  = { command = "string", w = "number?", h = "number?" },
  run   = function(ctx, args)
    local w, h = args.w or 0.95, args.h or 0.95
    local p = rex.block.call(terminal, "process", { block_id = ctx.block_id })
    local cwd = p and p.foreground and p.foreground.cwd or os.getenv("HOME")
    local _, err = rex.session.new_layer{
      bounds = { (1 - w) / 2, (1 - h) / 2, w, h },
      focus  = true,
      layout = rex.layout.block{
        flavor  = terminal .. ".shell",
        options = { command = { "zsh", "-ilc", args.command }, shell = "none", cwd = cwd },
      },
    }
    if err ~= nil then error(err, 0) end
  end,
}

rex.bind("ctrl+a>g", "popup", { command = "lazygit" })
rex.bind("ctrl+a>shift+g", "popup", { command = "serie", w = 0.8, h = 0.85 })
rex.bind("ctrl+a>o", "popup", { command = "nvim .", w = 0.75 })
rex.bind("ctrl+a>shift+o", "popup", {
  command = 'cd "${OBSIDIAN_VAULT:?set in ~/.zshrc.local}" && nvim .', w = 0.75,
})

-- Most recently active sessions first. A script, because Lua's rex.call
-- reaches only the session it runs in; the popup closes when it finishes.
rex.bind("ctrl+a>s", "popup", { command = "rex-sort", w = 0.4, h = 0.2 })
