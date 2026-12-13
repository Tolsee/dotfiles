# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: Linear tickets: parsing links and ids, and the ticket saved on a branch.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# Which repository a ticket's team (the ABC in ABC-123) was last started in.
team_repo_file="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task/team-repos"
team_repo() {
    [[ -f "$team_repo_file" ]] || return 0
    awk -F'\t' -v team="$1" '$1 == team { print $2 }' "$team_repo_file" | tail -n1
}
# Best effort: a lost race between two starts must never abort a task.
remember_team_repo() {
    local tmp
    mkdir -p "$(dirname "$team_repo_file")" || return 0
    tmp=$(mktemp "$team_repo_file.XXXXXX") || return 0
    if { [[ -f "$team_repo_file" ]] && awk -F'\t' -v team="$1" '$1 != team' "$team_repo_file"; printf '%s\t%s\n' "$1" "$2"; } > "$tmp" 2>/dev/null; then
        mv -f "$tmp" "$team_repo_file" 2>/dev/null || rm -f "$tmp"
    else
        rm -f "$tmp"
    fi
    return 0
}

# The Linear workspace (acme in linear.app/acme/issue/...) seen last, so a ticket id found in
# a branch name still gets a link.
linear_org_file="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task/linear-org"
remember_linear_org() {
    [[ "${1:-}" =~ ^https?://[^/]*linear\.app/([^/]+)/issue/ ]] || return 0
    mkdir -p "$(dirname "$linear_org_file")" 2>/dev/null || return 0
    printf '%s\n' "${BASH_REMATCH[1]}" > "$linear_org_file" 2>/dev/null || true
}

# ticket_link <ID>: the ticket's link in the Linear workspace seen last; nothing before one was.
ticket_link() {
    local org
    org=$(cat "$linear_org_file" 2>/dev/null || true)
    [[ -z "$org" ]] || printf 'https://linear.app/%s/issue/%s\n' "$org" "$1"
}

# Herdr keeps no metadata tokens across a server restart, so the ticket also lives on its
# branch (git config branch.<b>.linear-*), where retag finds it again. It outlives Herdr and
# goes away with the branch. save_ticket <dir> <branch> <id> <url> <title>
save_ticket() {
    local dir=$1 b=$2 id=$3 url=$4 title=$5
    [[ -n "$b" && -n "$id" ]] || return 0
    git -C "$dir" config "branch.$b.linear-id" "$id" 2>/dev/null || return 0
    if [[ -n "$url" ]]; then git -C "$dir" config "branch.$b.linear-url" "$url" 2>/dev/null || true; fi
    if [[ -n "$title" ]]; then git -C "$dir" config "branch.$b.linear-title" "$title" 2>/dev/null || true; fi
    return 0
}

# branch_ticket <dir> <branch>: sets ticket_id, ticket_url and ticket_title for a task branch:
# what start or tag saved on it, else the id in its name (abc-12-fix, me/abc-12-fix) when a
# task of that team was started before (so utf-8 is nobody's ticket), linked through the
# Linear workspace seen last (ticket_guessed=true then). All empty for any other branch.
branch_ticket() {
    local dir=$1 b=$2 team number
    ticket_guessed=false
    ticket_id=$(git -C "$dir" config --get "branch.$b.linear-id" 2>/dev/null || true)
    ticket_url=$(git -C "$dir" config --get "branch.$b.linear-url" 2>/dev/null || true)
    ticket_title=$(git -C "$dir" config --get "branch.$b.linear-title" 2>/dev/null || true)
    [[ -z "$ticket_id" ]] || return 0
    ticket_url="" ticket_title=""
    [[ "${b##*/}" =~ ^([A-Za-z][A-Za-z0-9]*)-([0-9]+)(-|$) ]] || return 0
    number=${BASH_REMATCH[2]}
    team=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')
    # pr-<n> is a fork PR's checkout (the app's prefix+m), never a ticket, even where an older
    # prepare recorded PR as a team.
    [[ "$team" != PR ]] || return 0
    [[ -n "$(team_repo "$team")" ]] || return 0
    ticket_id="$team-$number"
    ticket_guessed=true
    ticket_url=$(ticket_link "$ticket_id")
    return 0
}

# ticket_token_args <id> <url> <title>: the sidebar tokens for a ticket, into token_args.
ticket_token_args() {
    token_args=(--token "linear=${linear_glyph}  $1" --token "linear_id=$1"
                --token "linear_url=$2" --token "linear_title=$3")
}

# cut_text <n> <text>: its first n characters, never half of one. Popups can run in the C
# locale, where ${text:0:n} counts bytes and may end inside a multibyte character (user's),
# which Herdr rejects as invalid UTF-8; perl counts characters whatever the locale.
cut_text() {
    perl -CSA -e 'print substr($ARGV[1], 0, $ARGV[0])' "$1" "$2" 2>/dev/null || printf '%s' "${2:0:$1}"
}

# Sets ticket_id, ticket_url, ticket_slug, branch and ref_kind (ticket, branch, task or pr) from
# a link, an id, a branch name or free text. A GitHub PR link sets pr_slug, pr_number and pr_url
# with pr-<n> as a stand-in branch: pr_resolve asks gh for the real one.
parse_ticket() {
    local ref=$1
    ticket_id="" ticket_url="" ticket_slug="" pr_slug="" pr_number="" pr_url=""
    if [[ "$ref" =~ ^https?://(www\.)?github\.com/([^/]+/[^/]+)/pull/([0-9]+) ]]; then
        pr_slug=${BASH_REMATCH[2]} pr_number=${BASH_REMATCH[3]}
        pr_url="https://github.com/$pr_slug/pull/$pr_number"
        branch="pr-$pr_number" ref_kind=pr
        return
    fi
    if [[ "$ref" =~ ^https?://[^/]*linear\.app/[^/]+/issue/([A-Za-z][A-Za-z0-9]*-[0-9]+)(/([^/?#]*))? ]]; then
        ticket_id=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')
        ticket_slug=${BASH_REMATCH[3]:-}
        ticket_url=${ref%%[?#]*}
    elif [[ "$ref" =~ ^([A-Za-z][A-Za-z0-9]*-[0-9]+)$ ]]; then
        ticket_id=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')
    fi
    if [[ -n "$ticket_id" ]]; then
        branch=$(slugify "$ticket_id")
        [[ -n "$ticket_slug" ]] && branch="$branch-$(slugify "$ticket_slug")"
        branch=${branch:0:60}
    elif git check-ref-format --branch "$ref" >/dev/null 2>&1; then
        branch=$ref
    else
        branch=$(slugify "$ref")
    fi
    [[ -n "$branch" ]] || die "could not derive a branch name from '$ref'"
    # Free text ("fix flaky login test") is a task, not a ref: the callers keep it as the title
    # and first prompt, with its slug as the branch.
    if [[ -n "$ticket_id" ]]; then ref_kind=ticket; elif [[ "$branch" == "$ref" ]]; then ref_kind=branch; else ref_kind=task; fi
}
