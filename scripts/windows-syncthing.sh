#!/usr/bin/env bash
#
# Make Windows Syncthing match config/syncthing/devices.json and
# windows/syncthing.json. Called by scripts/windows.sh; DRY=1 changes nothing.
#
# Additive: declared devices/folders are created or corrected, anything else
# is reported and left alone (stopping a phone-photo sync by accident is worse
# than a stray folder).
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEVICES_JSON="$REPO/config/syncthing/devices.json"
FOLDERS_JSON="$REPO/windows/syncthing.json"
DRY="${DRY:-0}"
WIN_LOCAL="${WIN_LOCAL:?set by scripts/windows.sh}"

# Windows' own curl: Syncthing's GUI is on Windows' loopback, which NAT-mode
# WSL can't reach.
CURL=/mnt/c/Windows/System32/curl.exe
CONFIG="$WIN_LOCAL/Syncthing/config.xml"
BASE=http://127.0.0.1:8384/rest

ok() { printf '  + %s\n' "$*"; }
skip() { printf '  - %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }

if [[ ! -f $CONFIG ]]; then
  warn "no $CONFIG - start Syncthing once (it creates it), then re-run"
  exit 0
fi

apikey="$(sed -n 's:.*<apikey>\(.*\)</apikey>.*:\1:p' "$CONFIG" | head -1)"
[[ -n $apikey ]] || {
  warn "no API key in config.xml"
  exit 0
}

api() {
  local method="$1" path="$2"
  shift 2
  (cd /mnt/c && "$CURL" -sS --fail-with-body -X "$method" \
    -H "X-API-Key: $apikey" -H 'Content-Type: application/json' \
    "$BASE$path" "$@") | tr -d '\r'
}

# Writes go through stdin so the JSON never meets Windows argument quoting.
send() {
  local method="$1" path="$2" body="$3"
  if ((DRY)); then
    printf '  ? would %s %s %s\n' "$method" "$path" "$body" >&2
  else
    printf '%s' "$body" | api "$method" "$path" --data-binary @- >/dev/null
  fi
}

if ! my_id="$(api GET /system/status 2>/dev/null | jq -r .myID)" || [[ -z $my_id ]]; then
  warn "Syncthing is not running (or the GUI moved off 127.0.0.1:8384) - skipped"
  exit 0
fi

# A reinstalled Windows gets a new key, so a new device ID. Record it; the
# laptop and phone must then be told.
declared_self="$(jq -r .desktop "$DEVICES_JSON")"
if [[ $my_id != "$declared_self" ]]; then
  warn "this machine's device ID changed: $my_id"
  if ((! DRY)); then
    jq --arg id "$my_id" '.desktop = $id' "$DEVICES_JSON" >"$DEVICES_JSON.new"
    mv "$DEVICES_JSON.new" "$DEVICES_JSON"
    warn "wrote it to config/syncthing/devices.json - commit it, 'mico switch' on"
    warn "the laptop, and add the new ID on the phone"
  fi
fi

current_devices="$(api GET /config/devices)"
while IFS=$'\t' read -r name id; do
  [[ $name == desktop ]] && continue
  have="$(jq -r --arg id "$id" '.[] | select(.deviceID == $id) | .name' <<<"$current_devices")"
  if [[ -z $have ]]; then
    ok "adding device $name"
    send PUT "/config/devices/$id" "$(jq -nc --arg id "$id" --arg n "$name" '{deviceID: $id, name: $n}')"
  elif [[ $have != "$name" ]]; then
    ok "renaming device $have -> $name"
    send PATCH "/config/devices/$id" "$(jq -nc --arg n "$name" '{name: $n}')"
  else
    skip "device $name"
  fi
done < <(jq -r 'to_entries[] | [.key, .value] | @tsv' "$DEVICES_JSON")

current_folders="$(api GET /config/folders)"
while IFS= read -r fid; do
  want="$(jq -c --arg f "$fid" --arg me "$my_id" --slurpfile d "$DEVICES_JSON" '
    .folders[$f] as $x
    | {
        id: $f,
        label: $x.label,
        path: $x.path,
        devices: ([$me] + [$x.devices[] | $d[0][.]] | unique | map({deviceID: .}))
      }' "$FOLDERS_JSON")"
  have="$(jq -c --arg f "$fid" '
    .[] | select(.id == $f)
    | {id, label, path, devices: (.devices | map(.deviceID) | unique | map({deviceID: .}))}
    ' <<<"$current_folders")"
  label="$(jq -r .label <<<"$want")"
  if [[ -z $have ]]; then
    ok "adding folder $label"
    send PUT "/config/folders/$fid" "$(jq -c '. + {type: "sendreceive"}' <<<"$want")"
  elif [[ $have != "$want" ]]; then
    ok "updating folder $label"
    send PATCH "/config/folders/$fid" "$want"
  else
    skip "folder $label"
  fi
  # Ignore patterns (.stignore), when declared. A parent folder ignores a
  # nested one ("/Switch") so the nested one can go to fewer devices.
  want_ign="$(jq -c --arg f "$fid" '.folders[$f].ignore // empty' "$FOLDERS_JSON")"
  if [[ -n $want_ign ]]; then
    have_ign="$([[ -z $have ]] || api GET "/db/ignores?folder=$fid" | jq -c '.ignore // []')"
    if [[ $have_ign != "$want_ign" ]]; then
      ok "ignore patterns for $label"
      send POST "/db/ignores?folder=$fid" "$(jq -c '{ignore: .}' <<<"$want_ign")"
    fi
  fi
done < <(jq -r '.folders | keys[]' "$FOLDERS_JSON")

# Report, never remove.
while IFS=$'\t' read -r fid label; do
  warn "folder '$label' ($fid) is not in windows/syncthing.json"
done < <(jq -r --slurpfile w "$FOLDERS_JSON" \
  '.[] | select(.id as $i | $w[0].folders | has($i) | not) | [.id, .label] | @tsv' <<<"$current_folders")

while IFS=$'\t' read -r id name; do
  warn "device '$name' ($id) is not in config/syncthing/devices.json"
done < <(jq -r --slurpfile d "$DEVICES_JSON" --arg me "$my_id" \
  '.[] | select(.deviceID != $me and (.deviceID as $i | $d[0] | to_entries | map(.value) | index($i) | not))
   | [.deviceID, .name] | @tsv' <<<"$current_devices")
