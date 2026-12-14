# >>>> BEGIN MANAGED DEVIN BLOCK >>>>
# Add ~/.local/bin to PATH for devin
if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi
# ponytail: only inside Devin's own terminal. In plain terminals this emits VS Code
# 633 OSC sequences + zle/precmd hooks that break line editing. Drop guard if fixed upstream.
if [ -x "/Users/tolsee/.local/bin/devin" ] && [ -n "$DEVIN_SESSION_ID" ]; then
  eval "$("/Users/tolsee/.local/bin/devin" shell init zsh --stage pre)"
fi
# <<<< END MANAGED DEVIN BLOCK <<<<

alias pip=pip3
alias vim=nvim
alias cat=bat
alias clauded="claude --dangerously-skip-permissions"
alias claudea="claude --enable-auto-mode"
alias claudet="CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 claude --enable-auto-mode"
# Gemini via LiteLLM rejects Claude Code's explicit cache_control; disable prompt caching for this session only
alias claude-gemini='DISABLE_PROMPT_CACHING=1 claude --model gemini/gemini-neon'

export RUBY_CONFIGURE_OPTS="--with-openssl-dir=$(brew --prefix openssl@3)"
export PATH="$HOME/.rbenv/shims:$PATH"
export PATH="$HOME/.mix/escripts:$PATH"
# rbenv shims are already on PATH; defer the 0.2s init until rbenv itself is used.
rbenv() { unset -f rbenv; eval "$(command rbenv init -)"; rbenv "$@"; }

# Python 
export PATH="$HOME/Library/Python/3.9/bin:$PATH"

# PKL lang
export PATH="$HOME/.pkl/bin:$PATH"

# ZVM (Zig Version Manager)
export ZVM_INSTALL="$HOME/.zvm/self"
export PATH="$PATH:$HOME/.zvm/bin"
export PATH="$PATH:$ZVM_INSTALL/"

# ----------
# UTF-8 support
# ----------
export LC_ALL=en_US.UTF-8
export LANG=en_US.UTF-8

# ----------
# Herdr panes
# ----------
# Herdr sets TERM_PROGRAM=herdr, which Claude Code does not recognise as hyperlink-capable,
# so it prints links and file paths as plain text. Force OSC 8 links inside Herdr only; Herdr
# opens them on Ctrl-click (file:// via the dotfiles.task plugin).
[[ -n "$HERDR_ENV" ]] && export FORCE_HYPERLINK=1

# fzf defaults with vim modes (fzf/fzfrc, linked by ./setup); herdr popups load it themselves.
[[ -f "$HOME/.config/fzf/fzfrc" ]] && export FZF_DEFAULT_OPTS_FILE="$HOME/.config/fzf/fzfrc"

# ----------
# spaceship-prompt configurations
# ----------
SPACESHIP_DIR_TRUNC=0
SPACESHIP_DIR_TRUNC_REPO=false
SPACESHIP_AWS_SHOW=true
SPACESHIP_DOCKER_SHOW=false
SPACESHIP_DOCKER_COMPOSE_SHOW=false
SPACESHIP_KUBECTL_SHOW=true
# Context only: the version check calls the cluster on every prompt.
SPACESHIP_KUBECTL_VERSION_SHOW=false
SPACESHIP_KUBECTL_CONTEXT_SHOW_NAMESPACE=true
# Production red, QA yellow, the local lab green.
SPACESHIP_KUBECTL_CONTEXT_COLOR_GROUPS=(
  red 'production'
  yellow 'qa'
  green 'kind-'
)
SPACESHIP_CHAR_SYMBOL="❯ "
SPACESHIP_PACKAGE_SHOW=true
SPACESHIP_NODE_SHOW=true
SPACESHIP_GCLOUD_SHOW=false

# Add zplug
export ZPLUG_HOME=/opt/homebrew/opt/zplug
source $ZPLUG_HOME/init.zsh

zplug "zsh-users/zsh-syntax-highlighting"
zplug "zsh-users/zsh-completions"
zplug "Aloxaf/fzf-tab"
zplug "spaceship-prompt/spaceship-prompt", use:spaceship.zsh, from:github

SPACESHIP_PROMPT_ASYNC=false
# Only these sections render. The default order probes every language on each prompt,
# which costs seconds in large repos (zig, node via lazy nvm, deno, php, ruby).
SPACESHIP_PROMPT_ORDER=(dir git aws kubectl exec_time line_sep jobs exit_code char)

zplug load

# Make colors available
autoload -U colors
colors

# Enable colored output
export CLICOLOR=1

# Add my tools
alias be='bundle exec'
alias autorubo='be rubocop -a'

# Golang
export GOPATH=$HOME/go
export PATH=$PATH:$GOPATH/bin

# Moon repo cli
export PATH=$PATH:$HOME/.moon/bin

# ----------
# Google cloud
# ----------
# The next line updates PATH for the Google Cloud SDK.
if [ -f '/Users/tolsee/google-cloud-sdk/path.zsh.inc' ]; then . '/Users/tolsee/google-cloud-sdk/path.zsh.inc'; fi
# The next line enables shell command completion for gcloud.
if [ -f '/Users/tolsee/google-cloud-sdk/completion.zsh.inc' ]; then . '/Users/tolsee/google-cloud-sdk/completion.zsh.inc'; fi
export USE_GKE_GCLOUD_AUTH_PLUGIN=True

# --------
# Zsh functions
# --------
for f in ~/.config/zsh-functions/*.sh; do source "$f"; done

# --------
# NPM
# --------
export NPM_TOKEN="$(grep -E '^//registry\.npmjs\.org/:_authToken=' ~/.npmrc | tail -n1 | cut -d= -f2-)"

# --------
# Secrets
# --------
source ~/.secrets.zshrc

# --------
# Autocompletion
# --------
# Generating completions costs ~0.5s per shell; cache them until the binary changes.
_cached_completion() {
  local file="$HOME/.cache/zsh/completions/$1.zsh"
  shift
  if [[ ! -s "$file" || "$file" -ot "$(command -v "$1")" ]]; then
    mkdir -p "${file:h}" && "$@" > "$file" 2>/dev/null
  fi
  source "$file"
}
_cached_completion kubectl kubectl completion zsh
autoload -U +X bashcompinit && bashcompinit
complete -o nospace -C /opt/homebrew/bin/terraform terraform
complete -o nospace -C /opt/homebrew/bin/helmfile helmfile
_cached_completion helmfile helmfile completion zsh
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"


# --------
# Zoxide
# --------
eval "$(zoxide init --cmd cd zsh)"

complete -o nospace -C /opt/homebrew/bin/vault vault

# -----
# NVM
# -----
export NVM_DIR="$HOME/.nvm"
# Manual lazy-load: instant shell startup. First call to any of these commands
# sources nvm once, replaces the stubs, and re-runs the real command.
# (Replaces lukechilds/zsh-nvm, whose lazy setup enumerated global bins across
#  all 9 node versions — ~1s on every shell. nvim LSPs come from Mason, not nvm.)
_nvm_lazy() {
  unset -f nvm node npm npx pnpm pnpx yarn yarnpkg corepack 2>/dev/null
  [ -s "$NVM_DIR/nvm.sh" ] && source "$NVM_DIR/nvm.sh"
}
for _c in nvm node npm npx pnpm pnpx yarn yarnpkg corepack; do
  eval "${_c}() { _nvm_lazy; ${_c} \"\$@\"; }"
done
unset _c

# proto
export PROTO_HOME="$HOME/.proto"
export PATH="$PROTO_HOME/shims:$PROTO_HOME/bin:$PATH"

LTD_AC_ZSH_SETUP_PATH=/Users/tolsee/Library/Caches/ltd/autocomplete/zsh_setup && test -f $LTD_AC_ZSH_SETUP_PATH && source $LTD_AC_ZSH_SETUP_PATH; # ltd autocomplete setup

# amp
export PATH="$HOME/.local/bin:$PATH"
export PATH="/opt/homebrew/opt/mysql-client/bin:$PATH"

alias claude-mem='bun "/Users/tolsee/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs"'

# >>>> BEGIN MANAGED DEVIN BLOCK >>>>
if [ -x "/Users/tolsee/.local/bin/devin" ] && [ -n "$DEVIN_SESSION_ID" ]; then
  eval "$("/Users/tolsee/.local/bin/devin" shell init zsh --stage post)"
fi
# <<<< END MANAGED DEVIN BLOCK <<<<

# Added by Antigravity CLI installer
export PATH="$HOME/.local/bin:$PATH"

# rex-claude-resume: a pane Rex restored after an update or crash reopens the Claude
# conversation it held (recorded by ai/claude/hooks/rex-claude-resume.sh). Quitting Claude on
# purpose forgets it; REX_CLAUDE_RESUME=0 turns this off.
if [[ -o interactive && -n "${REX_BLOCK:-}" && -z "${CLAUDECODE:-}" && "${REX_CLAUDE_RESUME:-1}" != 0 ]]; then
  _rcr_file="${REX_CLAUDE_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/rex-claude}/${REX_BLOCK#block:}"
  if [[ -r "$_rcr_file" ]] && IFS=$'\t' read -r _rcr_id _rcr_dir < "$_rcr_file" && [[ -n "$_rcr_id" ]]; then
    if [[ -d "$_rcr_dir" ]] && (( $+commands[claude] )); then
      cd "$_rcr_dir" && print -P "%F{8}rex: resuming Claude conversation $_rcr_id%f" && claude --resume "$_rcr_id"
    fi
  fi
  unset _rcr_file _rcr_id _rcr_dir
fi
