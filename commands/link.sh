#!/usr/bin/env bash
# Add a quicklink: {q} in the URL becomes the rest of the query
# args: <key> <url> [description]
# run: background
set -euo pipefail

[[ $# -ge 2 ]] || {
  echo "usage: m link <key> <url> [description]   e.g. m link yt 'https://youtube.com/results?search_query={q}' YouTube" >&2
  exit 1
}
key="$1" url="$2"
shift 2
dir="$MICO_REPO/commands"
if [[ -e $dir/$key.sh || -e $dir/$key.ps1 ]] || grep -qP "^\Q$key\E\t" "$dir/links.tsv" 2>/dev/null; then
  echo "m link: '$key' is taken - m edit $key" >&2
  exit 1
fi
printf '%s\t%s\t%s\n' "$key" "$url" "$*" >>"$dir/links.tsv"
