#!/usr/bin/env bash
#
# mico subdomain - on-demand dev sites at https://<name>.$MICO_SITES_DOMAIN,
# reachable from the LAN. Visiting a stopped site starts it (tools/mico-waker).
#
#   mico subdomain add <name> [--port N] [--dir D] -- <cmd...>
#   mico subdomain add <name> --fixed P [--dir D] -- <cmd...>
#   mico subdomain add <name> --proxy P   just route to :P; you run it yourself
#   mico subdomain run <name> [--port N] [--dir D] [-- <cmd...>]
#   mico subdomain ls | stop <name> | logs <name> | rm <name>
#
# The command gets PORT=<assigned port>, and {port} in it is replaced, e.g.
#   mico subdomain add blog -- pnpm dev --port {port} --host 127.0.0.1
# Apps that hardcode their port: --port N runs them in their own network
# namespace (pasta), so two apps can both want :8080.
#   mico subdomain add api --port 8080 -- go run .
# --fixed P keeps the app on its own :P in the host network (when it also
# needs fixed loopback ports); if :P already answers, that is used instead.
#
# run = add (or update) + start now + follow the log; Ctrl-C stops it.
# --proxy sites are never started or stopped by mico (no run/stop/logs).
set -euo pipefail

usage() {
  sed -n '3,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

command -v mico-waker >/dev/null || {
  printf 'mico-waker not on PATH - run mico switch\n' >&2
  exit 1
}

case "${1:-}" in
"" | -h | --help | help)
  usage
  ;;
logs)
  [[ -n ${2:-} ]] || {
    printf 'usage: mico subdomain logs <name>\n' >&2
    exit 1
  }
  log="$(mico-waker logpath "$2")"
  [[ -f $log ]] || {
    printf 'no log yet for %s (%s)\n' "$2" "$log" >&2
    exit 1
  }
  exec tail -n 100 -F "$log"
  ;;
run)
  shift
  name="${1:-}"
  [[ -n $name && $name != -* ]] || {
    printf 'usage: mico subdomain run <name> [--port N] [--dir D] [-- <cmd...>]\n' >&2
    exit 1
  }
  # Re-register only when given something to change; else use the entry.
  if (($# > 1)) || ! mico-waker ls 2>/dev/null | grep -q "^$name "; then
    mico-waker add "$@"
  fi
  mico-waker start "$name"
  trap 'mico-waker stop "$name"' EXIT
  trap 'exit 130' INT TERM
  log="$(mico-waker logpath "$name")"
  touch "$log"
  tail -n 0 -F "$log"
  ;;
*)
  exec mico-waker "$@"
  ;;
esac
