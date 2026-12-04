#!/bin/bash
set -e

echo "=== Setting up Rex ==="

# Rex keeps themes and tab layout in app defaults, which init.lua can't set.
if [[ "$OSTYPE" != "darwin"* ]]; then
    echo "Rex app settings are macOS only, skipping"
    return 0 2>/dev/null || exit 0
fi

REX_DOMAIN=com.superlogical.rex
REX_THEMES="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/.config/rex/themes.json"

# A running app may save its own copy over these when it quits.
if pgrep -xq Rex; then
    echo "Rex is running: quit and reopen it to load these settings"
fi

# Merge by id so themes imported only on this machine survive.
current=$(defaults export "$REX_DOMAIN" - 2>/dev/null \
    | plutil -extract 'Workspace\.customThemes' raw -o - - 2>/dev/null \
    | base64 -d 2>/dev/null || true)
merged=$(jq -c --slurpfile repo "$REX_THEMES" \
    '[.[] | select(.id as $id | $repo[0] | map(.id) | index($id) | not)] + $repo[0]' \
    <<<"${current:-[]}")
defaults write "$REX_DOMAIN" Workspace.customThemes \
    -data "$(printf '%s' "$merged" | xxd -p | tr -d '\n')"

relaxed=$(jq -r '.[] | select(.name == "Relaxed") | .id' "$REX_THEMES")
defaults write "$REX_DOMAIN" Workspace.appearance -string dark
defaults write "$REX_DOMAIN" Workspace.darkThemeID -string "$relaxed"
defaults write "$REX_DOMAIN" Workspace.lightThemeID -string silver-point-light
defaults write "$REX_DOMAIN" Workspace.interfaceStyle -string blendTheme
defaults write "$REX_DOMAIN" Workspace.sidebarCollapsed -int 0
defaults write "$REX_DOMAIN" Workspace.sidebarPosition -string left
defaults write "$REX_DOMAIN" Workspace.tabBarEdge -string bottom
defaults write "$REX_DOMAIN" Workspace.tabStyle -string vertical
defaults write "$REX_DOMAIN" Workspace.terminalFontName -string "AnonymicePro Nerd Font Mono"
defaults write "$REX_DOMAIN" Workspace.terminalFontPointSize -int 14

echo "Rex theme set to Relaxed"
