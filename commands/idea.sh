#!/usr/bin/env bash
# Capture a thought for later (no args: open the list)
# args: <text>
# run: background
set -euo pipefail

file="$MICO_REPO/commands/IDEAS.md"
[[ $# -gt 0 ]] || exec "${EDITOR:-nvim}" "$file"
[[ -f $file ]] || printf '# Ideas\n\nTurn one into a command: m new <name> <idea>\n\n' >"$file"
printf -- '- [ ] %s %s\n' "$(date +%F)" "$*" >>"$file"
