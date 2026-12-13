# shellcheck shell=bash
# Shared by every folder's install: link a file or directory from this repository into $HOME.
#
#   link SRC DEST     DEST becomes a symlink to SRC. A symlink already there is replaced; a real
#                     file or directory is moved to DEST.backup once (refuses if that exists).
#   unlink_ours DEST  remove DEST if it is a symlink into this repository (for --uninstall).

dotfiles_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

link() {
    local src=$1 dest=$2
    mkdir -p "$(dirname "$dest")"
    if [[ -L "$dest" ]]; then
        rm "$dest"
    elif [[ -e "$dest" ]]; then
        if [[ -e "$dest.backup" ]]; then
            printf 'Refusing to overwrite existing backup: %s.backup\n' "$dest" >&2
            return 1
        fi
        mv "$dest" "$dest.backup"
        printf 'backed up %s to %s.backup\n' "$dest" "$dest"
    fi
    ln -s "$src" "$dest"
}

unlink_ours() {
    local dest=$1
    [[ -L "$dest" && "$(readlink "$dest")" == "$dotfiles_root"/* ]] || return 0
    rm "$dest"
    printf 'removed %s\n' "$dest"
}
