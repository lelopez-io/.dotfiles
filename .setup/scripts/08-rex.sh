#!/bin/bash
set -e

echo "=== Setting up Rex ==="

# Rex keeps tab layout in app defaults, which init.lua can't set. The
# Relaxed theme comes from ctrl+a , in the app (apply_settings in init.lua).
if [[ "$OSTYPE" != "darwin"* ]]; then
    echo "Rex app settings are macOS only, skipping"
    return 0 2>/dev/null || exit 0
fi

REX_DOMAIN=com.superlogical.rex

# A running app may save its own copy over these when it quits.
if pgrep -xq Rex; then
    echo "Rex is running: quit and reopen it to load these settings"
fi

defaults write "$REX_DOMAIN" Workspace.appearance -string dark
defaults write "$REX_DOMAIN" Workspace.interfaceStyle -string blendTheme
defaults write "$REX_DOMAIN" Workspace.sidebarCollapsed -int 0
defaults write "$REX_DOMAIN" Workspace.sidebarPosition -string left
defaults write "$REX_DOMAIN" Workspace.tabBarEdge -string bottom
defaults write "$REX_DOMAIN" Workspace.tabStyle -string vertical
defaults write "$REX_DOMAIN" Workspace.terminalFontName -string "AnonymicePro Nerd Font Mono"
defaults write "$REX_DOMAIN" Workspace.terminalFontPointSize -int 14

echo "Rex layout set; press ctrl+a , in the app for the Relaxed theme"
