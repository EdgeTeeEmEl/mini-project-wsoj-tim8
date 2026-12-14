#!/bin/bash
# install_hooks.sh - activate the tracked hooks (hooks/*) in THIS clone.
# Git only runs hooks from .git/hooks, which is not part of the repository, so every clone has to
# run this once:   ./install_hooks.sh          (run it as the user that owns the clone: pipeline)
# It makes relative symlinks, so a later "git pull" that updates hooks/ updates the active hook too.
# exit codes: 0 ok   1 not inside a git clone / no hooks folder

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR" || exit 1
[ -d .git ] || { echo "ERROR: $SCRIPT_DIR is not a git clone (no .git folder)" >&2; exit 1; }
[ -d hooks ] || { echo "ERROR: no hooks/ folder" >&2; exit 1; }
mkdir -p .git/hooks
N=0
for f in hooks/*; do
    name=$(basename "$f")
    [ -f "$f" ] || continue
    case "$name" in .gitkeep|README*|*.md) continue ;; esac
    chmod u+x "$f"
    ln -sf "../../hooks/$name" ".git/hooks/$name" && echo "installed hook: $name" && N=$((N + 1))
done
echo "$N hook(s) installed in $SCRIPT_DIR/.git/hooks"
echo "We've been fighting so hard and"
echo "So long for"
echo "This ultimate destiny"
exit 0
