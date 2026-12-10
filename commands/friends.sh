#!/usr/bin/env bash
# Friends and their local time now (add: m friend <name> <city>; --edit to edit)
# args: [--edit | --refresh]
set -euo pipefail
file="$MICO_REPO/commands/friends.local"
if [[ ${1:-} == --edit ]]; then
  exec "${EDITOR:-nvim}" "$file"
fi
# Fill in missing coordinates (older entries) for the bar's map.
if [[ ${1:-} == --refresh ]]; then
  tmp="$file.new"
  while IFS= read -r line; do
    IFS=$'\t' read -r name city zone lat _ <<<"$line"
    if [[ $line == '#'* || -z $name || -n $lat ]]; then
      printf '%s\n' "$line"
      continue
    fi
    read -r la lo < <(bash "$MICO_REPO/commands/friend.sh" --coords "$city" "$zone")
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$city" "$zone" "${la:-}" "${lo:-}"
  done <"$file" >"$tmp"
  mv "$tmp" "$file"
  echo "coordinates filled in: $(grep -v '^#' "$file" | awk -F'\t' '$4 != "" { n++ } END { print n + 0 }') of $(grep -cv '^#' "$file")"
  exit 0
fi
if [[ ! -s $file ]] || ! grep -qv '^#' "$file"; then
  echo "no friends yet: m friend <name> <city>"
  exit 0
fi
here="$(date +%z)"
mins() {
  local z="$1"
  echo $(((${z:0:1}1) * (10#${z:1:2} * 60 + 10#${z:3:2})))
}
grep -v '^#' "$file" | while IFS=$'\t' read -r name city zone _; do
  [[ -n $name ]] || continue
  off="$(TZ="$zone" date +%z)"
  diff=$(($(mins "$off") - $(mins "$here")))
  if ((diff == 0)); then rel="same time"; else rel="$(awk -v d="$diff" 'BEGIN { printf "%+gh", d / 60 }')"; fi
  printf '%s\t%s\t%s\t%s\n' "$name" "$(TZ="$zone" date '+%H:%M %a')" "$rel" "$city"
done | column -t -s $'\t'
