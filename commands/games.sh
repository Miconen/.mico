#!/usr/bin/env bash
# Games in the launcher besides Steam (windows/games.tsv); --edit to edit, then synced
# args: [platform | --edit | --sync]
#
#   m games          list them, with anything missing (emulator, ROM, BIOS)
#   m games ps1      only that platform's (in Flow, just search "ps1")
#   m games --edit   edit the list, then sync
#   m games --sync   install missing emulators (game-tools.tsv), update the
#                    Start menu shortcuts (both also done by `mico windows`)
set -euo pipefail
file="$MICO_REPO/windows/games.tsv"
ps=/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe

run() { # script list [flags]
  (cd /mnt/c && "$ps" -NoProfile -ExecutionPolicy Bypass \
    -File "$(wslpath -w "$MICO_REPO/windows/startup/$1")" \
    -List "$(wslpath -w "$MICO_REPO/windows/$2")" "${@:3}" </dev/null) | tr -d '\r'
}
sync() {
  run game-tools.ps1 game-tools.tsv
  run game-shortcuts.ps1 games.tsv
}

case ${1:-} in
  --edit) "${EDITOR:-nvim}" "$file"; sync; exit 0 ;;
  --sync) sync; exit 0 ;;
esac
run game-shortcuts.ps1 games.tsv -Check | grep -i -- "${1:-}" | LC_ALL=C.UTF-8 column -t -s $'\t'
