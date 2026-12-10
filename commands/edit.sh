#!/usr/bin/env bash
# Open a command (or quicklink) in your editor
# args: [name]
set -euo pipefail

dir="$MICO_REPO/commands"
[[ $# -gt 0 ]] || exec "${EDITOR:-nvim}" "$dir"

for f in "$dir/$1.sh" "$dir/$1.ps1"; do
  [[ -f $f ]] && exec "${EDITOR:-nvim}" "$f"
done
line="$(grep -nP "^\Q$1\E\t" "$dir/links.tsv" 2>/dev/null | cut -d: -f1 | head -1)"
[[ -n $line ]] && exec "${EDITOR:-nvim}" "+$line" "$dir/links.tsv"
echo "m edit: no command '$1'" >&2
exit 1
