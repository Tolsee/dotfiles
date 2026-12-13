# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: Shared setup: glyphs, settings, detach, messages, the dependency check, project picking.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# Nerd Font glyphs as raw UTF-8 bytes: \u escapes come out as literal text in a C locale,
# which is what herdr popups run in. U+F41B nf-oct-issue_opened (Nerd Fonts ships no Linear
# logo), U+EC82 nf-cod-claude, U+EC81 nf-cod-openai, U+EC20 nf-cod-robot.
linear_glyph=$(printf '\356\206\260')  # U+E1B0, Linear logo from herdr/fonts/HerdrTaskIcons

# Sidebar label per agent kind.
agent_label() {
    case "$1" in
        claude) printf '\356\262\202 claude' ;;
        codex) printf '\356\262\201 codex' ;;
        *) printf '\356\260\240 %s' "$1" ;;
    esac
}
metadata_source="herdr-task"
# Popups start zsh without .zshrc, so pick up the shared vim-mode fzf defaults here.
if [[ -z "${FZF_DEFAULT_OPTS_FILE:-}" && -f "$HOME/.config/fzf/fzfrc" ]]; then
    export FZF_DEFAULT_OPTS_FILE="$HOME/.config/fzf/fzfrc"
fi
project_roots="${HERDR_TASK_PROJECT_ROOTS:-}"
default_agent="${HERDR_TASK_AGENT:-claude}"
# Where prepare puts worktrees: the TUI's [worktrees] directory and the app's worktree mod.
worktrees_dir="${HERDR_TASK_WORKTREES:-$HOME/.herdr/worktrees}"

# detach <cmd...>: run a command in its own session so it survives the popup pane
# closing. A closing pane kills its process group, which nohup alone does not escape;
# macOS has no setsid binary, so use Python's.
detach() {
    local log="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task/detach.log"
    mkdir -p "${log%/*}"
    printf '%s detach: %s\n' "$(date '+%F %T')" "$*" >> "$log"
    if command -v python3 >/dev/null 2>&1; then
        # Daemonize: double fork so the starter is never a child of the popup, a new session
        # so it has no controlling terminal, and every inherited descriptor closed so it does
        # not keep the popup's pty open (Herdr reaps what still holds a closed pane's pty).
        python3 - "$log" "$@" <<'PY'
import os, sys
log, argv = sys.argv[1], sys.argv[2:]
if os.fork():
    sys.exit(0)
os.setsid()
if os.fork():
    os._exit(0)
os.chdir(os.environ.get("HOME", "/"))
fd_in = os.open(os.devnull, os.O_RDONLY)
fd_out = os.open(log, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
os.dup2(fd_in, 0); os.dup2(fd_out, 1); os.dup2(fd_out, 2)
os.closerange(3, 4096)
os.execvp(argv[0], argv)
PY
    else
        nohup "$@" </dev/null >>"$log" 2>&1 &
        disown 2>/dev/null || true
    fi
}

die() { printf 'herdr-task: %s\n' "$*" >&2; exit 1; }
note() { printf 'herdr-task: %s\n' "$*" >&2; }
# say: a note, plus a notification when run as a plugin action, where nobody sees stderr.
say() {
    note "$*"
    [[ -n "${HERDR_PLUGIN_ACTION_ID:-}" ]] || return 0
    "$herdr_bin" notification show "herdr-task" --body "$*" >/dev/null 2>&1 || true
}
fail() { say "$*"; exit 1; }

for dependency in jq git; do
    command -v "$dependency" >/dev/null 2>&1 || die "$dependency is required"
done
herdr_bin="${HERDR_BIN_PATH:-$(command -v herdr || true)}"
herdr_app_bin="${HERDR_APP_BIN:-herdr-app}"
# The Herdr app's task mods and the Claude status line call projects, parse, prepare, clone, links and
# pr (and the sidebar's stream, streams), which need no herdr TUI; nor does start in the app.
case "${1:-}" in
    projects | parse | prepare | clone | links | pr | stream | streams | doing | related | children | end-child | report | result | child | self | turn) ;;
    start) [[ -n "$herdr_bin" || ( -n "${HC_TERMINAL_ID:-}" && -z "${HERDR_ENV:-}" ) ]] || die "herdr is required" ;;
    # Rex's prefix+y, u and alt+t (task/bin/rex-task) drive Rex instead (task/lib/mux.sh).
    review | ship | prune) [[ -n "$herdr_bin" || "${TASK_MUX:-}" == rex ]] || die "herdr is required" ;;
    *) [[ -n "$herdr_bin" ]] || die "herdr is required" ;;
esac

server_running() {
    "$herdr_bin" status server --json | jq -e '.running == true' >/dev/null
}

slugify() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-60
}

current_repo() {
    git rev-parse --show-toplevel 2>/dev/null || die "not inside a repository; pass --project"
}

# root_repos: the repositories under the project roots, and each root that is one itself
# (such as ~/dev/dotfiles).
root_repos() {
    local -a roots=()
    local r
    [[ -n "$project_roots" ]] || return 0
    IFS=: read -r -a roots <<<"$project_roots"
    for r in "${roots[@]}"; do
        if [[ -e "$r/.git" ]]; then printf '%s\n' "$r"
        else { find "$r" -mindepth 2 -maxdepth 2 -name .git 2>/dev/null || true; } | sed 's#/\.git$##' | sort; fi
    done
    return 0
}

# pick_project [preferred...]: fzf over the repositories under the project roots, with the
# preferred repositories listed first (the top entry is fzf's default).
pick_project() {
    local selected preferred
    preferred=$(printf '%s\n' "$@" | grep -v '^$' | awk '!seen[$0]++')
    if [[ -z "$project_roots" ]]; then
        # No picker without roots: take the best guess, else the current repository.
        if [[ -n "$preferred" ]]; then head -n1 <<<"$preferred"; else current_repo; fi
        return
    fi
    command -v fzf >/dev/null 2>&1 || die "fzf is required for the project picker"
    selected=$( { printf '%s\n' "$preferred"; root_repos; } \
        | grep -v '^$' | awk '!seen[$0]++' | fzf --prompt='Project > ') || return 1
    printf '%s\n' "$selected"
}
