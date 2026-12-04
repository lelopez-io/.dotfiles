# history
HISTFILE="$HOME/.zsh_history"
HISTSIZE=50000
SAVEHIST=10000
setopt extended_history
setopt hist_expire_dups_first
setopt hist_ignore_dups
setopt hist_ignore_space
setopt hist_verify
setopt share_history

# ghostty maps cmd+enter to Ctrl-S (hunk note save); ^S must not freeze the shell
setopt no_flow_control

# completions
fpath=(~/.zsh/completions $fpath)
autoload -Uz compinit && compinit

# prompt; where starship is not installed, lose the prompt, not the login
(( $+commands[starship] )) && eval "$(starship init zsh)"

# fzf; same trade: no fzf means no fzf keybinds, not a login-time error
(( $+commands[fzf] )) && source <(fzf --zsh)

# plugins: brew puts them under /opt/homebrew/share, pacman under
# /usr/share/zsh/plugins; source the first prefix that has each one.
for plugin in zsh-autosuggestions zsh-syntax-highlighting; do
    for prefix in /opt/homebrew/share /usr/share/zsh/plugins; do
        [[ -f $prefix/$plugin/$plugin.zsh ]] || continue
        source "$prefix/$plugin/$plugin.zsh"
        break
    done
done
unset plugin prefix

# config-files
source $HOME/.zaliases
source $HOME/.zfunctions
source $HOME/.zoptions

# One CA bundle for every TLS client; guarded so a machine without it keeps
# its system default instead of pointing at a missing file.
ca_bundle=/opt/homebrew/etc/ca-certificates/cert.pem
if [[ -f $ca_bundle ]]; then
    export SSL_CERT_FILE=$ca_bundle
    export NODE_OPTIONS=--use-openssl-ca
    export NODE_EXTRA_CA_CERTS=$ca_bundle   # Claude Code's runtime reads this, not SSL_CERT_FILE
    export AWS_CA_BUNDLE=$ca_bundle
fi
unset ca_bundle

# local overrides (untracked, non-secret — template: .zshrc.local.example)
[[ -f $HOME/.zshrc.local ]] && source $HOME/.zshrc.local
