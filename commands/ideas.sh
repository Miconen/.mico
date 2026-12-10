#!/usr/bin/env bash
# Open the ideas list (add one with: m idea <text>)
set -euo pipefail
file="$MICO_REPO/commands/IDEAS.md"
[[ -f $file ]] || printf '# Ideas\n\nTurn one into a command: m new <name> <idea>\n\n' >"$file"
exec "${EDITOR:-nvim}" "$file"
