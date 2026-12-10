#!/usr/bin/env bash
# Make a new command (template, then your editor)
# args: <name> [what it should do]
#
#   m new pomodoro                       template + editor
#   m new pomodoro 25 min timer, toast   same, with the description filled in
#   m new --ai pomodoro 25 min timer     let $MICO_AI (claude, opencode) write it
set -euo pipefail

ai=0
if [[ ${1:-} == --ai ]]; then
  ai=1
  shift
fi
[[ $# -gt 0 ]] || {
  echo "usage: m new [--ai] <name> [what it should do]" >&2
  exit 1
}

name="$(tr '[:upper:] _' '[:lower:]--' <<<"$1")"
shift
[[ $name =~ ^[a-z0-9][a-z0-9-]*$ ]] || {
  echo "m new: '$name' - letters, digits and dashes only" >&2
  exit 1
}
what="${*:-TODO: what this does}"
dir="$MICO_REPO/commands"
file="$dir/$name.sh"

if [[ -e $file || -e $dir/$name.ps1 ]] || grep -qP "^\Q$name\E\t" "$dir/links.tsv" 2>/dev/null; then
  echo "m new: '$name' exists - m edit $name" >&2
  exit 1
fi

cat >"$file" <<TEMPLATE
#!/usr/bin/env bash
# $what
set -euo pipefail

TEMPLATE

if ((ai)); then
  if tool="$("$MICO_REPO/scripts/m" --ai-tool)"; then
    template="$(<"$file")"
    prompt="Write commands/$name.sh in this repo. It is one command of the \`m\` system: read scripts/m's header for the conventions (description line, optional 'args:' and 'run: background' lines) and look at the other files in commands/ for examples. The file exists with a header already. It should: $what. Keep it a small bash script. On WSL, Windows programs are under /mnt/c and run directly; on the Arch laptop they don't exist. Test it if that is safe."
    (
      cd "$MICO_REPO"
      case "$tool" in
      claude) claude "$prompt" ;;
      opencode) opencode --prompt "$prompt" "$MICO_REPO" ;;
      *) "$tool" "$prompt" ;;
      esac
    ) || true
    # Whatever happened (logged out, quota, quit early): an untouched file
    # means the thought still needs writing, so hand it to the editor.
    [[ "$(<"$file")" != "$template" ]] && exit 0
    echo "m new: $tool didn't write it; opening the editor" >&2
  else
    echo "m new: no AI tool is usable right now (MICO_AI); opening the editor" >&2
  fi
fi

exec "${EDITOR:-nvim}" + "$file"
