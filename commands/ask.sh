#!/usr/bin/env bash
# Ask a quick question (Claude Haiku, short answer)
# args: <question>
# top: yes
#
# Cheap on purpose: Haiku, the /short instruction as the whole system prompt
# (not Claude Code's large default one), no tools, no MCP servers, nothing
# saved. Falls back to opencode when Claude isn't usable (see m --ai-tool).
set -euo pipefail

[[ $# -gt 0 ]] || {
  echo "usage: m ask <question>" >&2
  exit 1
}
question="$*"
short="Answer the question. Be extremely concise and sacrifice grammar for the sake of concision."

tool="$("$MICO_REPO/scripts/m" --ai-tool)" || {
  echo "m ask: no AI tool is usable right now (claude logged out, opencode without a key)" >&2
  exit 1
}

case "$tool" in
claude)
  claude -p --model haiku --system-prompt "$short" --tools "" \
    --strict-mcp-config --no-session-persistence "$question" </dev/null
  ;;
opencode) opencode run "$short Question: $question" </dev/null ;;
*) "$tool" "$short Question: $question" </dev/null ;;
esac
