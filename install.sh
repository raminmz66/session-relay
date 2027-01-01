#!/usr/bin/env bash
# Link the /park skill into ~/.claude/skills. `install.sh uninstall` removes that link.
set -euo pipefail

SRC=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/skills/park
LINK=$HOME/.claude/skills/park

die() { echo "$*" >&2; exit 1; }

# Only our own link is ever replaced or removed.
if [[ -L $LINK || -e $LINK ]]; then
    [[ -L $LINK && $(readlink "$LINK") == "$SRC" ]] || die "$LINK exists and is not this skill's link, left as it is"
fi

case ${1:-} in
    '')
        mkdir -p "${LINK%/*}"
        ln -sfn "$SRC" "$LINK"
        echo "installed: $LINK -> $SRC" ;;
    uninstall)
        if [[ -L $LINK ]]; then unlink "$LINK"; fi
        echo "uninstalled: $LINK" ;;
    *) die "usage: install.sh [uninstall]" ;;
esac
