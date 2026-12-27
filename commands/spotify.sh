#!/usr/bin/env bash
# Spotify via its Web API: login, sync playlists for Flow, play, volume
# args: login | sync | play <uri> | search <text> | play-track <uri> | queue <uri> | like | liked [--json] | playlists [--json] | playlist <name|uri> [--json] | add <playlist-uri> | volume <n>
#
#   m spotify login        once: approve in the browser
#   m spotify sync         cache playlists for `m music` in Flow
#   m spotify play <uri>   play a playlist/album (starts Spotify if needed)
#   m spotify volume +10   Spotify's own volume (not the Windows mixer)
#   m spotify search <text>        top 10 songs, for `spotify song` in Flow
#   m spotify play-track <uri>     play one song (autoplay continues after)
#   m spotify queue <uri>          add a song to the queue
#   m spotify like                 like the playing song (again: un-like)
#   m spotify liked [--json]       all Liked Songs, newest first (JSON for scripts/agents)
#   m spotify playlists [--json]   your playlists (from the last sync)
#   m spotify playlist <name|uri> [--json]  a playlist's songs; name: any unique part
#   m spotify add <playlist-uri>   add the playing song to a playlist you own
#
#   For scripts and agents: --json songs are {name, artists, album, uri,
#   added_at}; playlists are {name, uri, owner, tracks, editable}. The login
#   refreshes itself; only `login` needs a person (once, in the browser).
#
# Setup (developer.spotify.com/dashboard, once): an app with redirect URI
# http://127.0.0.1:8888/callback and the Web API. Login is PKCE, which needs
# only the client ID; it is public by design, so it lives here. The token
# stays in WSL at ~/.local/state/mico/spotify.json, never in the repo.
set -euo pipefail

CLIENT_ID=ba7c2c266a944f3a8119a07be265fcfd
REDIRECT=http://127.0.0.1:8888/callback
SCOPES="playlist-read-private playlist-read-collaborative playlist-modify-public playlist-modify-private user-library-read user-library-modify user-read-playback-state user-modify-playback-state"
STATE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/mico/spotify.json"

die() {
  echo "m spotify: $*" >&2
  exit 1
}

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

save_token() {
  local resp="$1" old_refresh="${2:-}"
  jq -e .access_token >/dev/null <<<"$resp" || die "token request failed: $resp"
  mkdir -p "$(dirname "$STATE_FILE")"
  # Spotify may or may not hand out a new refresh token; keep the old one if not.
  jq --arg old "$old_refresh" --argjson now "$(date +%s)" \
    '{access_token, refresh_token: (.refresh_token // $old), expires_at: ($now + .expires_in - 60)}' \
    <<<"$resp" >"$STATE_FILE"
  chmod 600 "$STATE_FILE"
}

token() {
  [[ -f $STATE_FILE ]] || die "not logged in: m spotify login"
  if (($(jq -r .expires_at "$STATE_FILE") > $(date +%s))); then
    jq -r .access_token "$STATE_FILE"
    return
  fi
  local refresh
  refresh="$(jq -r .refresh_token "$STATE_FILE")"
  save_token "$(curl -fsS https://accounts.spotify.com/api/token \
    -d grant_type=refresh_token --data-urlencode "refresh_token=$refresh" -d client_id="$CLIENT_ID")" "$refresh"
  jq -r .access_token "$STATE_FILE"
}

# api METHOD /path [json body]; prints the response body (may be empty).
api() {
  local method="$1" path="$2" body="${3:-}"
  local args=(-sS -X "$method" -H "Authorization: Bearer $(token)" -w '\n%{http_code}')
  [[ -n $body ]] && args+=(-H 'Content-Type: application/json' --data "$body")
  [[ $method == PUT && -z $body ]] && args+=(-H 'Content-Length: 0')
  local out code
  out="$(curl "${args[@]}" "https://api.spotify.com/v1$path")"
  code="${out##*$'\n'}"
  out="${out%$'\n'*}"
  if ((code >= 400)); then
    echo "m spotify: $method $path -> $code $(jq -r '.error.message? // empty' <<<"$out" 2>/dev/null)" >&2
    return 1
  fi
  printf '%s' "$out"
}

login() {
  local verifier challenge state url
  verifier="$(openssl rand -base64 96 | tr -dc 'A-Za-z0-9' | head -c 64)"
  challenge="$(printf '%s' "$verifier" | openssl dgst -sha256 -binary | b64url)"
  state="$(openssl rand -hex 12)"
  url="https://accounts.spotify.com/authorize?response_type=code&client_id=$CLIENT_ID"
  url+="&scope=$(jq -rn --arg s "$SCOPES" '$s | @uri')&redirect_uri=$(jq -rn --arg s "$REDIRECT" '$s | @uri')"
  url+="&code_challenge_method=S256&code_challenge=$challenge&state=$state"

  echo "Approve in the browser that opens (waiting on $REDIRECT)..."
  xdg-open "$url" >/dev/null 2>&1 || echo "open this: $url"
  # One request on 127.0.0.1:8888 (Windows reaches it through WSL's localhost
  # forwarding); prints the query string of /callback.
  local query
  query="$(python3 -I -c '
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if not self.path.startswith("/callback"):
            self.send_response(404); self.end_headers(); return
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.end_headers()
        self.wfile.write(b"<p style=\"font:16px sans-serif\">Spotify connected to mico. You can close this tab.</p>")
        print(self.path.split("?", 1)[-1]); sys.stdout.flush()
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 8888), H)
s.timeout = 300
s.handle_request()
')"
  [[ -n $query ]] || die "no answer from the browser within 5 minutes"
  local code got_state
  code="$(sed -n 's/.*code=\([^&]*\).*/\1/p' <<<"$query")"
  got_state="$(sed -n 's/.*state=\([^&]*\).*/\1/p' <<<"$query")"
  [[ $got_state == "$state" ]] || die "login answer didn't match this request; try again"
  [[ -n $code ]] || die "not approved: $query"
  save_token "$(curl -fsS https://accounts.spotify.com/api/token \
    -d grant_type=authorization_code -d code="$code" --data-urlencode "redirect_uri=$REDIRECT" \
    -d client_id="$CLIENT_ID" -d code_verifier="$verifier")"
  echo "logged in as $(api GET /me | jq -r '.display_name // .id')"
  sync
}

# Playlists (plus Liked Songs) for the Flow plugin's `m music`, written next
# to the command index on Windows.
sync() {
  local me items next="/me/playlists?limit=50" page
  me="$(api GET /me | jq -r .id)"
  items="$(jq -n --arg me "$me" '[{name: "Liked Songs", uri: "spotify:user:\($me):collection", owner: "you", tracks: null}]')"
  while [[ -n $next && $next != null ]]; do
    page="$(api GET "$next")"
    items="$(jq --argjson p "$page" --arg me "$me" '. + [$p.items[] | select(. != null) | {name, uri, owner: .owner.display_name, tracks: (.tracks.total // .items.total // null), editable: (.owner.id == $me or .collaborative)}]' <<<"$items")"
    next="$(jq -r '.next // empty | sub("^https://api.spotify.com/v1"; "")' <<<"$page")"
  done
  printf '%s\n' "$items" >"$(win_mico)/playlists.json"
  echo "synced $(jq length <<<"$items") playlists"
}

# Songs from a paged endpoint whose entries hold the song under `$field`, in
# the endpoint's order: "date  artists – name" lines, or with --json an array of
# {name, artists, album, uri, added_at}.
songs() {
  local next="$1" field="$2" json="${3:-}" page items=""
  while [[ -n $next ]]; do
    page="$(api GET "$next")"
    items+="$(jq -c --arg f "$field" '.items[] | .[$f] as $t | select($t != null and $t.type == "track") | {name: $t.name, artists: [$t.artists[].name], album: $t.album.name, uri: $t.uri, added_at}' <<<"$page")"$'\n'
    next="$(jq -r '.next // empty | sub("^https://api.spotify.com/v1"; "")' <<<"$page")"
  done
  items="$(jq -s . <<<"$items")"
  if [[ $json == --json ]]; then
    printf '%s\n' "$items"
  else
    jq -r '.[] | "\(.added_at[:10])  \(.artists | join(", ")) – \(.name)"' <<<"$items"
  fi
}

liked() { songs "/me/tracks?limit=50" track "${1:-}"; }

# Playlists cached by `m spotify sync` (synced first if there is no cache).
playlists() {
  local file
  file="$(win_mico)/playlists.json"
  [[ -f $file ]] || sync >/dev/null
  if [[ ${1:-} == --json ]]; then
    cat "$file"
  else
    jq -r '.[] | "\(.name)  (\(.owner)\(if .tracks then ", \(.tracks) songs" else "" end))"' "$file"
  fi
}

# A playlist's songs (in playlist order). It is found by URI, link or ID, or
# by name: exact (any case) first, else a unique part of it.
playlist() {
  local want="${1:-}" json="${2:-}" file hits id
  [[ -n $want ]] || die "usage: m spotify playlist <name|uri> [--json]"
  [[ $want == --json ]] && die "usage: m spotify playlist <name|uri> [--json]"
  if [[ $want =~ ^(spotify:playlist:|https://open\.spotify\.com/playlist/)?([A-Za-z0-9]{22}) ]]; then
    id="${BASH_REMATCH[2]}"
  else
    file="$(win_mico)/playlists.json"
    [[ -f $file ]] || sync >/dev/null
    hits="$(jq -c --arg w "$want" '($w | ascii_downcase) as $w
      | [.[] | select(.name | ascii_downcase == $w)] as $exact
      | if ($exact | length) > 0 then $exact else [.[] | select(.name | ascii_downcase | contains($w))] end' "$file")"
    case "$(jq length <<<"$hits")" in
    0) die "no playlist matches \"$want\" (m spotify playlists; m spotify sync if it's new)" ;;
    1) ;;
    *) die "\"$want\" matches several: $(jq -r 'map(.name) | join(", ")' <<<"$hits")" ;;
    esac
    [[ $(jq -r '.[0].uri' <<<"$hits") == *:collection ]] && {
      liked "$json"
      return
    }
    id="$(jq -r '.[0].uri | split(":") | last' <<<"$hits")"
  fi
  songs "/playlists/$id/items?limit=50" item "$json"
}

# The desktop app as a Connect device; starts Spotify when it isn't running.
device() {
  local id i
  for i in $(seq 1 20); do
    id="$(api GET /me/player/devices | jq -r '([.devices[] | select(.is_active)] + [.devices[] | select(.type == "Computer")])[0].id // empty')"
    [[ -n $id ]] && {
      echo "$id"
      return
    }
    ((i == 1)) && { xdg-open spotify: >/dev/null 2>&1 || true; }
    sleep 1
  done
  die "no Spotify device showed up (is Spotify signed in?)"
}

play() {
  local uri="${1:?usage: m spotify play <spotify:uri>}" dev
  dev="$(device)"
  api PUT "/me/player/play?device_id=$dev" "$(jq -nc --arg u "$uri" '{context_uri: $u}')" >/dev/null
  # Refresh the Flow list in the background now and then.
  (sync >/dev/null 2>&1 &)
}

# Where the Flow plugin reads from (the Windows side of %LOCALAPPDATA%\mico).
win_mico() {
  local local_w
  local_w="$(cat "${XDG_CACHE_HOME:-$HOME/.cache}/mico/localappdata" 2>/dev/null)" \
    || local_w="$(cd /mnt/c && /mnt/c/Windows/System32/cmd.exe /d /c 'echo %LOCALAPPDATA%' | tr -d '\r')"
  echo "$(wslpath -u "$local_w")/mico"
}

search() {
  local text="${*:?usage: m spotify search <text>}"
  api GET "/search?type=track&limit=10&q=$(jq -rn --arg q "$text" '$q | @uri')" \
    | jq --arg q "$text" '{query: $q, tracks: [.tracks.items[] | {name, artists: ([.artists[].name] | join(", ")), album: .album.name, uri}]}' \
      >"$(win_mico)/search.json"
}

play_track() {
  local uri="${1:?usage: m spotify play-track <spotify:track:...>}" dev
  dev="$(device)"
  api PUT "/me/player/play?device_id=$dev" "$(jq -nc --arg u "$uri" '{uris: [$u]}')" >/dev/null
}

queue() {
  local uri="${1:?usage: m spotify queue <spotify:track:...>}"
  api POST "/me/player/queue?uri=$(jq -rn --arg u "$uri" '$u | @uri')" >/dev/null
}

# The playing song as "uri<TAB>id<TAB>Song — Artist", or nothing.
current_track() {
  api GET /me/player/currently-playing \
    | jq -r '.item // empty | select(.type == "track") | [.uri, .id, "\(.name) \u2014 \([.artists[].name] | join(", "))"] | @tsv'
}

no_scope() {
  echo "m spotify: Spotify needs a new permission for this: run m spotify login once more" >&2
  exit 1
}

like() {
  local t uri id label saved
  t="$(current_track)" || true
  [[ -n $t ]] || die "nothing is playing on Spotify"
  IFS=$'\t' read -r uri id label <<<"$t"
  saved="$(api GET "/me/tracks/contains?ids=$id" | jq -r '.[0]')" || no_scope
  if [[ $saved == true ]]; then
    api DELETE "/me/tracks?ids=$id" >/dev/null || no_scope
    echo "Removed from Liked Songs: $label"
  else
    api PUT "/me/tracks?ids=$id" >/dev/null || no_scope
    echo "Liked: $label"
  fi
}

add() {
  local playlist="${1:?usage: m spotify add <spotify:playlist:...>}" t uri id label name
  t="$(current_track)" || true
  [[ -n $t ]] || die "nothing is playing on Spotify"
  IFS=$'\t' read -r uri id label <<<"$t"
  name="$(jq -r --arg u "$playlist" '.[] | select(.uri == $u) | .name' "$(win_mico)/playlists.json" 2>/dev/null)"
  api POST "/playlists/${playlist##*:}/tracks" "$(jq -nc --arg u "$uri" '{uris: [$u]}')" >/dev/null || no_scope
  echo "Added to ${name:-the playlist}: $label"
}

volume() {
  local arg="${1:-}" cur new
  cur="$(api GET /me/player | jq -r '.device.volume_percent // empty')"
  # No argument: just print it (the bar polls this).
  if [[ -z $arg ]]; then
    echo "${cur:-}"
    return
  fi
  cur="${cur:-0}"
  case "$arg" in
  +* | -*) new=$((cur + arg)) ;;
  *) new="$arg" ;;
  esac
  ((new < 0)) && new=0
  ((new > 100)) && new=100
  api PUT "/me/player/volume?volume_percent=$new" >/dev/null
  echo "$new"
}

case "${1:-}" in
login) login ;;
sync) sync ;;
play) play "${2:-}" ;;
volume) volume "${2:-}" ;;
search)
  shift
  search "$@"
  ;;
play-track) play_track "${2:-}" ;;
queue) queue "${2:-}" ;;
like) like ;;
liked) liked "${2:-}" ;;
playlists) playlists "${2:-}" ;;
playlist) playlist "${2:-}" "${3:-}" ;;
add) add "${2:-}" ;;
help | -h | --help) sed -n '5,20p' "$0" | sed 's/^# \{0,1\}//' ;;
*)
  sed -n '5,20p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 1
  ;;
esac
