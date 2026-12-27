#!/usr/bin/env bash
#
# The Windows half of this machine, driven from WSL. Idempotent; re-run after
# editing anything under windows/.
#
#   scripts/windows.sh                 install missing winget packages, sync
#                                      configs, build + restart mediakey
#   scripts/windows.sh install <name>  search winget, pick one, add it to
#                                      windows/packages.txt and install it
#   scripts/windows.sh check           installed vs packages.txt, read-only
#   scripts/windows.sh upgrade         winget upgrade --all
#   scripts/windows.sh --dry-run       print what would happen
#
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WIN="$REPO/windows"
SYS32=/mnt/c/Windows/System32
CMD="$SYS32/cmd.exe"
PS="$SYS32/WindowsPowerShell/v1.0/powershell.exe"
REG="$SYS32/reg.exe"
TASKKILL="$SYS32/taskkill.exe"
TASKLIST="$SYS32/tasklist.exe"

DRY=0
ACTION=sync
QUERY=()
for arg in "$@"; do
  case "$arg" in
  --dry-run | -n) DRY=1 ;;
  -h | --help)
    sed -n '3,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
  *)
    if [[ $ACTION == install ]]; then
      QUERY+=("$arg")
    elif [[ $ACTION == sync && $arg =~ ^(install|check|upgrade)$ ]]; then
      ACTION="$arg"
    else
      printf 'unknown argument: %s\n' "$arg" >&2
      exit 1
    fi
    ;;
  esac
done

step() { printf '\n==> %s\n' "$*"; }
ok() { printf '  + %s\n' "$*"; }
skip() { printf '  - %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}
run() {
  if ((DRY)); then
    # stderr, so callers that discard stdout still show it.
    printf '  ? would run: %s\n' "$*" >&2
  else
    "$@"
  fi
}

[[ -x $CMD ]] || die "no $CMD - this only runs inside WSL"
# A glob, not compgen: nixpkgs' non-interactive bash has no compgen.
interop=(/proc/sys/fs/binfmt_misc/WSLInterop*)
[[ -e ${interop[0]} ]] \
  || die "WSL interop is not registered, .exe files cannot run (see hosts/wsl.nix xdg-open)"

# Windows programs started from a \\wsl$ directory complain ("UNC paths are
# not supported"), so the whole run works from C:; every path here is absolute.
cd /mnt/c

# cmd.exe complains about a \\wsl$ working directory, so run it from C:.
win_env() { (cd /mnt/c && "$CMD" /d /c "echo %$1%" 2>/dev/null | tr -d '\r'); }

USERPROFILE_W="$(win_env USERPROFILE)"
LOCALAPPDATA_W="$(win_env LOCALAPPDATA)"
[[ $USERPROFILE_W == ?:\\* ]] || die "could not read %USERPROFILE% (got '$USERPROFILE_W')"
WIN_HOME="$(wslpath -u "$USERPROFILE_W")"
WIN_LOCAL="$(wslpath -u "$LOCALAPPDATA_W")"
WINGET="$WIN_LOCAL/Microsoft/WindowsApps/winget.exe"
[[ -e $WINGET ]] || die "winget not found at $WINGET - install App Installer from the Store"

winget() { (cd /mnt/c && "$WINGET" "$@" --disable-interactivity); }

PACKAGES="$WIN/packages.txt"
# `~Id` lines are tolerated: never installed, never reported by check.
package_lines() { sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' -e 's/[[:space:]]//g' "$PACKAGES"; }
declared() { package_lines | grep -v '^~' || true; }
tolerated() { package_lines | sed -n 's/^~//p'; }

if [[ $ACTION == install ]]; then
  ((${#QUERY[@]})) || die "usage: mico windows install <name or winget id>"
  query="${QUERY[*]}"

  # An exact ID skips the search.
  if winget show --id "$query" --exact --accept-source-agreements >/dev/null 2>&1; then
    id="$query"
  else
    # Fixed-width table; column starts come from the header line.
    rows="$(winget search "$query" --source winget --accept-source-agreements 2>/dev/null \
      | tr -d '\r' | awk '
        /^Name +Id +Version/ { i = index($0, "Id"); v = index($0, "Version"); m = index($0, "Match"); next }
        /^-+$/ || !i { next }
        {
          name = substr($0, 1, i - 1); id = substr($0, i, v - i)
          ver = m ? substr($0, v, m - v) : substr($0, v)
          gsub(/^ +| +$/, "", name); gsub(/ /, "", id); gsub(/ +/, "", ver)
          if (id != "") printf "%s\t%s\t%s\n", id, name, ver
        }')"
    [[ -n $rows ]] || die "nothing in winget matches '$query'"
    # One row, or one whose name is exactly what was typed: no question asked.
    exact="$(awk -F'\t' -v q="$query" 'tolower($2) == tolower(q)' <<<"$rows")"
    if (($(wc -l <<<"$rows") == 1)); then
      id="$(cut -f1 <<<"$rows")"
    elif [[ -n $exact ]] && (($(wc -l <<<"$exact") == 1)); then
      id="$(cut -f1 <<<"$exact")"
    elif [[ -t 0 ]] && command -v fzf >/dev/null; then
      id="$(fzf --delimiter='\t' --with-nth=2,1,3 --header="winget: $query" \
        --prompt='install> ' <<<"$rows" | cut -f1)" || exit 1
    else
      printf '%s\n' "$rows" | column -t -s $'\t' >&2
      die "several matches; re-run with the exact id"
    fi
  fi

  if declared | grep -qxF -- "$id"; then
    skip "$id already in windows/packages.txt"
  else
    ok "adding $id to windows/packages.txt"
    ((DRY)) || printf '%s\n' "$id" >>"$PACKAGES"
  fi
  if winget list --id "$id" --exact --accept-source-agreements >/dev/null 2>&1; then
    skip "$id already installed"
  else
    ok "installing $id"
    run winget install --id "$id" --exact --silent \
      --accept-package-agreements --accept-source-agreements
  fi
  exit 0
fi

# Package IDs of everything installed that winget knows the source of, from
# one `winget export` (much faster than a `winget list` per package). Fails
# if the export comes back empty.
exported_ids() {
  local w="$LOCALAPPDATA_W\\Temp\\mico-winget-export.json" u
  u="$(wslpath -u "$w")"
  rm -f "$u"
  winget export -o "$w" --accept-source-agreements >/dev/null 2>&1 || true
  [[ -s $u ]] || return 1
  jq -r '.Sources[].Packages[].PackageIdentifier' "$u"
  rm -f "$u"
}

if [[ $ACTION == check ]]; then
  step "Windows packages vs windows/packages.txt"
  ids="$(exported_ids)" || die "winget export produced nothing"
  # Runtimes and frameworks come in as dependencies; never worth declaring.
  mapfile -t installed < <(printf '%s\n' "$ids" \
    | grep -vE '^Microsoft\.(VCRedist|VCLibs|DotNet|WindowsAppRuntime|UI\.Xaml|AppInstaller|XNARedist|ServerSpeech)' \
    | grep -vxF -f <(
      tolerated
      echo '~'
    ) \
    | sort -u)
  mapfile -t wanted_sorted < <(declared | sort -u)

  mapfile -t extra < <(comm -23 <(printf '%s\n' "${installed[@]}") <(printf '%s\n' "${wanted_sorted[@]}"))
  if ((${#extra[@]})); then
    warn "installed but not declared (${#extra[@]}) - keep: mico windows install <id>"
    printf '      %s\n' "${extra[@]}"
  else
    ok "every installed app is declared"
  fi

  # Not every installed app shows in the export, so confirm each gap directly.
  missing=()
  while IFS= read -r id; do
    winget list --id "$id" --exact >/dev/null 2>&1 || missing+=("$id")
  done < <(comm -13 <(printf '%s\n' "${installed[@]}") <(printf '%s\n' "${wanted_sorted[@]}"))
  if ((${#missing[@]})); then
    warn "declared but not installed (${#missing[@]}) - fix: mico windows"
    printf '      %s\n' "${missing[@]}"
  else
    ok "every declared app is installed"
  fi
  exit 0
fi

if [[ $ACTION == upgrade ]]; then
  step "winget upgrade --all"
  run winget upgrade --all --silent --accept-package-agreements --accept-source-agreements
  exit 0
fi

step "winget packages (windows/packages.txt)"

# One `winget export` lists what's installed; only the declared IDs it lacks
# get a `winget list` each (the export misses apps that weren't installed
# from a winget source). One winget launch per package took over a minute.
declare -A exported=()
while IFS= read -r id; do exported[${id,,}]=1; done < <(exported_ids || true)
mapfile -t wanted < <(declared)
n_present=0
for id in "${wanted[@]}"; do
  if [[ -n ${exported[${id,,}]:-} ]]; then
    ((n_present += 1))
    continue
  fi
  if winget list --id "$id" --exact --accept-source-agreements >/dev/null 2>&1; then
    skip "$id"
  else
    ok "installing $id"
    run winget install --id "$id" --exact --silent \
      --accept-package-agreements --accept-source-agreements \
      || warn "$id failed to install"
  fi
done
if ((n_present)); then skip "$n_present declared packages already installed"; fi

# Copy, not symlink: Windows apps don't follow links into \\wsl$, and the
# configs must work while WSL is not running.
# Copies a built exe over the installed one. Running copies lock the file and
# the status bar restarts its helpers within 2 s, so kill and copy at once,
# and retry if one came back in between. Callers start the daemon again.
replace_exe() {
  local name="$1" src="$2" dst="$3"
  for _ in 1 2 3 4 5 6 7 8; do
    (cd /mnt/c && "$TASKKILL" /im "$name" /f /t >/dev/null 2>&1) || true
    install -Dm755 "$src" "$dst" 2>/dev/null && return 0
    sleep 0.3
  done
  warn "could not replace $name (still running?)"
  return 1
}

install_file() {
  local src="$1" dst="$2"
  if [[ -f $dst ]] && cmp -s "$src" "$dst"; then
    skip "${dst#"$WIN_HOME"/} up to date"
  else
    ok "${dst#"$WIN_HOME"/}"
    ((DRY)) || install -Dm644 "$src" "$dst"
  fi
}

# Merge one of our partial JSON files into an app's settings: objects merge
# key by key, arrays of named entries (schemes, themes) are replaced by name,
# other arrays (URL lists) gain our items, everything not mentioned is left as
# the app wrote it.
json_merged() {
  jq --slurpfile m "$2" '
    def upsert($new):
      if all($new[]; type == "object" and has("name"))
      then [(. // [])[] | select(.name as $n | [$new[].name] | index($n) | not)] + $new
      else reduce $new[] as $x (. // []; if index([$x]) then . else . + [$x] end)
      end;
    ($m[0] | del(.["//"])) as $m
    | . * ($m | with_entries(select(.value | type != "array")))
    | reduce ($m | to_entries[] | select(.value | type == "array")) as $e (.; .[$e.key] |= upsert($e.value))
  ' "$1"
}

# Prints which top-level keys would change; empty when up to date.
json_changes() {
  local merged
  merged="$(json_merged "$1" "$2")"
  jq -r --argjson n "$merged" '. as $o | [$n | keys[] | select($o[.] != $n[.])] | join(", ")' "$1"
}

step "komorebi + whkd config"

KOMO_HOME="$WIN_HOME/.config/komorebi"
komo_changed=0
whkd_changed=0
cmp -s "$WIN/komorebi/komorebi.json" "$KOMO_HOME/komorebi.json" 2>/dev/null || komo_changed=1
cmp -s "$WIN/komorebi/whkdrc" "$WIN_HOME/.config/whkdrc" 2>/dev/null || whkd_changed=1
install_file "$WIN/komorebi/komorebi.json" "$KOMO_HOME/komorebi.json"
install_file "$WIN/komorebi/whkdrc" "$WIN_HOME/.config/whkdrc"

# Community rules for apps that misbehave when tiled. Refreshed on every run.
asc_url=https://raw.githubusercontent.com/LGUG2Z/komorebi-application-specific-configuration/master/applications.json
if ((DRY)); then
  skip "would fetch applications.json"
elif curl -fsSL "$asc_url" -o "$KOMO_HOME/applications.json.new"; then
  mv "$KOMO_HOME/applications.json.new" "$KOMO_HOME/applications.json"
  ok ".config/komorebi/applications.json refreshed"
else
  rm -f "$KOMO_HOME/applications.json.new"
  warn "could not fetch applications.json, keeping the old one"
fi

# komorebi.json resolves $Env:KOMOREBI_CONFIG_HOME. setx writes the user
# environment; processes see it after the next sign-in.
komo_home_w="$USERPROFILE_W\\.config\\komorebi"
current="$("$REG" query 'HKCU\Environment' /v KOMOREBI_CONFIG_HOME 2>/dev/null | tr -d '\r' | awk '/KOMOREBI_CONFIG_HOME/ {$1=$2=""; sub(/^ +/, ""); print}')" || true
if [[ $current == "$komo_home_w" ]]; then
  skip "KOMOREBI_CONFIG_HOME already set"
else
  ok "setting KOMOREBI_CONFIG_HOME (takes effect after sign-out)"
  run "$REG" add 'HKCU\Environment' /v KOMOREBI_CONFIG_HOME /t REG_SZ /d "$komo_home_w" /f >/dev/null
fi

KOMOREBIC="/mnt/c/Program Files/komorebi/bin/komorebic.exe"
if [[ ! -x $KOMOREBIC ]]; then
  warn "komorebic not found at $KOMOREBIC - skipping autostart"
elif [[ -f "$(wslpath -u "$(win_env APPDATA)")/Microsoft/Windows/Start Menu/Programs/Startup/komorebi.lnk" ]]; then
  skip "komorebi autostart already enabled"
else
  ok "enabling komorebi + whkd autostart"
  run "$KOMOREBIC" enable-autostart --whkd --config "$komo_home_w\\komorebi.json"
fi

if (cd /mnt/c && "$TASKLIST" /fi "imagename eq komorebi.exe" /nh 2>/dev/null) | grep -qi komorebi.exe; then
  if ((komo_changed)); then
    ok "reloading komorebi's config"
    run "$KOMOREBIC" reload-configuration || warn "reload failed"
  fi
  # whkd only reads its config at startup.
  if ((whkd_changed)); then
    ok "restarting whkd for the new keys"
    run "$TASKKILL" /im whkd.exe /f >/dev/null 2>&1 || true
    run "$PS" -NoProfile -Command "Start-Process 'C:\Program Files\whkd\bin\whkd.exe' -WindowStyle Hidden -WorkingDirectory \$env:USERPROFILE" </dev/null
  fi
else
  skip "komorebi not running (starts at sign-in, or: komorebic start --whkd)"
fi

step "AltSnap (windows/altsnap/AltSnap.ini)"

AS_DIR="$(wslpath -u "$(win_env APPDATA)")/AltSnap"
if [[ ! -f $AS_DIR/AltSnap.exe ]]; then
  warn "AltSnap not installed (AltSnap.AltSnap in packages.txt)"
else
  # AltSnap's ini is UTF-16; start from it, or from its shipped defaults
  # (AltSnap.dni) on first run, and set only the keys windows/altsnap lists.
  as_ini="$AS_DIR/AltSnap.ini"
  as_src="$as_ini"
  [[ -f $as_src ]] || as_src="$AS_DIR/AltSnap.dni"
  as_want="$(iconv -f UTF-16 -t UTF-8 "$as_src" | tr -d '\r' | awk '
    NR == FNR {
      if ($0 ~ /^\[/) sec = $0
      else if ($0 ~ /^[A-Za-z]+=/) { k = substr($0, 1, index($0, "=") - 1); want[sec "|" k] = $0 }
      next
    }
    /^\[/ { sec = $0 }
    /^[A-Za-z]+=/ { k = substr($0, 1, index($0, "=") - 1); if ((sec "|" k) in want) $0 = want[sec "|" k] }
    { print }
  ' "$WIN/altsnap/AltSnap.ini" -)"
  if [[ -f $as_ini ]] && [[ "$(iconv -f UTF-16 -t UTF-8 "$as_ini" | tr -d '\r')" == "$as_want" ]]; then
    skip "AltSnap.ini up to date"
  else
    ok "AltSnap.ini (Caps + drag moves windows)"
    if ((!DRY)); then
      { printf '\xff\xfe'; printf '%s\n' "$as_want" | sed 's/$/\r/' | iconv -f UTF-8 -t UTF-16LE; } >"$as_ini.new"
      mv "$as_ini.new" "$as_ini"
      (cd /mnt/c && "$TASKKILL" /im AltSnap.exe /f >/dev/null 2>&1) || true
    fi
  fi
  as_exe_w="$(win_env APPDATA)\\AltSnap\\AltSnap.exe"
  run_key='HKCU\Software\Microsoft\Windows\CurrentVersion\Run'
  if "$REG" query "$run_key" /v AltSnap >/dev/null 2>&1; then
    skip "AltSnap autostart registered"
  else
    ok "registering AltSnap to start at sign-in"
    run "$REG" add "$run_key" /v AltSnap /t REG_SZ /d "\"$as_exe_w\"" /f >/dev/null
  fi
  if (cd /mnt/c && "$TASKLIST" /fi "imagename eq AltSnap.exe" /nh 2>/dev/null) | grep -qi altsnap; then
    skip "AltSnap running"
  else
    ok "starting AltSnap"
    run "$PS" -NoProfile -Command "Start-Process -FilePath '$as_exe_w'" </dev/null
  fi
fi

step "mpv (windows/mpv)"

MPV_DIR="$(wslpath -u "$(win_env APPDATA)")/mpv"
install_file "$WIN/mpv/mpv.conf" "$MPV_DIR/mpv.conf"
install_file "$WIN/mpv/script-opts/uosc.conf" "$MPV_DIR/script-opts/uosc.conf"
install_file "$WIN/mpv/script-opts/autoload.conf" "$MPV_DIR/script-opts/autoload.conf"
install_file "$WIN/mpv/input.conf" "$MPV_DIR/input.conf"
install_file "$WIN/mpv/scripts/mico-window-size.lua" "$MPV_DIR/scripts/mico-window-size.lua"

# Scripts: uosc (interface) pinned to a release, re-fetched when the pin moves;
# thumbfast and autoload are single files, fetched once.
UOSC_VERSION=5.13.0
if [[ "$(cat "$MPV_DIR/scripts/uosc/.mico-version" 2>/dev/null)" == "$UOSC_VERSION" ]]; then
  skip "uosc $UOSC_VERSION"
else
  ok "uosc $UOSC_VERSION"
  if ((! DRY)); then
    uosc_tmp="$(mktemp -d)"
    curl -fsSL -o "$uosc_tmp/uosc.zip" "https://github.com/tomasklaen/uosc/releases/download/$UOSC_VERSION/uosc.zip"
    rm -rf "$MPV_DIR/scripts/uosc"
    (cd "$MPV_DIR" && unzip -oq "$uosc_tmp/uosc.zip")
    printf '%s\n' "$UOSC_VERSION" >"$MPV_DIR/scripts/uosc/.mico-version"
    rm -rf "$uosc_tmp"
  fi
fi
# mpv-image-viewer: pictures in mpv (zoom, pan, rotate). No releases, so a
# pinned commit; its scripts and their default options, our keys and profile.
MPVI_COMMIT=3761e4e4d84e2047d63d861719dc1d6cbebeac20
# Without its freeze_window.lua: it sets the window size to whatever the
# window is, fullscreen included, so leaving fullscreen kept the screen size.
# mpv's own auto-window-resize=no ([mpvi] in mpv.conf) does that job.
# And animated GIF/WebP count as pictures (it only knows single frames), so
# they loop in image mode instead of playing once and moving on.
MPVI_MARK="$MPVI_COMMIT no-freeze_window gif"
if [[ "$(cat "$MPV_DIR/scripts/mpvi/.mico-version" 2>/dev/null)" == "$MPVI_MARK" ]]; then
  skip "mpv-image-viewer ${MPVI_COMMIT:0:7}"
else
  ok "mpv-image-viewer ${MPVI_COMMIT:0:7}"
  if ((! DRY)); then
    mpvi_tmp="$(mktemp -d)"
    curl -fsSL -o "$mpvi_tmp/mpvi.zip" "https://github.com/eugenesvk/mpv-image-viewer/archive/$MPVI_COMMIT.zip"
    (cd "$mpvi_tmp" && unzip -q mpvi.zip)
    rm -rf "$MPV_DIR/scripts/mpvi" "$MPV_DIR/script-opts/mpvi"
    mkdir -p "$MPV_DIR/scripts" "$MPV_DIR/script-opts"
    cp -r "$mpvi_tmp"/mpv-image-viewer-*/scripts/mpvi "$MPV_DIR/scripts/mpvi"
    cp -r "$mpvi_tmp"/mpv-image-viewer-*/script-opts/mpvi "$MPV_DIR/script-opts/mpvi"
    sed -i "s/^load('freeze_window'/-- &/" "$MPV_DIR/scripts/mpvi/main.lua"
    sed -i 's/(framecount == 0 or framecount == 1)/(framecount == 0 or framecount == 1 or path:lower():match("%.gif$") or path:lower():match("%.webp$"))/' \
      "$MPV_DIR/scripts/mpvi/detect_image.lua"
    grep -q '%.gif\$' "$MPV_DIR/scripts/mpvi/detect_image.lua" || warn "mpv-image-viewer: GIF patch didn't apply"
    printf '%s\n' "$MPVI_MARK" >"$MPV_DIR/scripts/mpvi/.mico-version"
    rm -rf "$mpvi_tmp"
  fi
fi
for script in \
  "thumbfast.lua https://raw.githubusercontent.com/po5/thumbfast/master/thumbfast.lua" \
  "autoload.lua https://raw.githubusercontent.com/mpv-player/mpv/master/TOOLS/lua/autoload.lua"; do
  name="${script%% *}" url="${script#* }"
  if [[ -s $MPV_DIR/scripts/$name ]]; then
    skip "$name"
  else
    ok "$name"
    ((DRY)) || { mkdir -p "$MPV_DIR/scripts" && curl -fsSL -o "$MPV_DIR/scripts/$name" "$url"; }
  fi
done

step "Windows settings (windows/registry.tsv)"

reg_same() {
  local type="$1" current="$2" value="$3"
  case "$type" in
  REG_DWORD) ((current == value)) ;;
  REG_BINARY) [[ ${current^^} == "${value^^}" ]] ;;
  *) [[ $current == "$value" ]] ;;
  esac
}

reg_changed=0
# fd 3: reg.exe reads stdin and would swallow the rest of the file.
while IFS=$'\t' read -r -u 3 key name type value; do
  [[ -z $key || $key == '#'* ]] && continue
  # "(Default)" is the key's unnamed value (reg.exe /ve).
  if [[ $name == '(Default)' ]]; then vflag=(/ve); else vflag=(/v "$name"); fi
  # Line format: "    <name>    <TYPE>    <data>"; names may contain spaces.
  # Printed with a leading "=" so an existing empty value differs from none.
  current="$("$REG" query "$key" "${vflag[@]}" 2>/dev/null | tr -d '\r' \
    | awk -v n="$name" -v t="$type" '{ i = index($0, "    " n "    " t); if (i) { s = substr($0, i + length(n) + length(t) + 8); sub(/^ +/, "", s); print "=" s } }')" || true
  if [[ -n $current ]] && reg_same "$type" "${current#=}" "$value"; then
    continue
  fi
  reg_changed=1
  ok "$name = $value"
  # Machine-wide values and per-user policies (only admins may write those,
  # even your own): one UAC prompt for this value.
  if [[ $key == HKLM* || $key == *\\Policies\\* ]]; then
    ok "  (needs admin: approve the prompt)"
    run "$PS" -NoProfile -Command "Start-Process reg.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList 'add \"$key\" /v \"$name\" /t $type /d $value /f'" </dev/null
  else
    run "$REG" add "$key" "${vflag[@]}" /t "$type" /d "$value" /f >/dev/null
  fi
done 3<"$WIN/registry.tsv"
if ((reg_changed)); then
  ok "sign out (or restart Explorer) to see appearance changes"
else
  skip "registry up to date"
fi

step "Default apps (windows/defaults/defaults.tsv)"

# PowerShell does the registry work; it prints its own +/- lines.
if ((DRY)); then
  skip "would apply windows/defaults/defaults.tsv"
else
  (cd /mnt/c && "$PS" -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$WIN/defaults/apply.ps1")" \
    -Tsv "$(wslpath -w "$WIN/defaults/defaults.tsv")" -Distro "${WSL_DISTRO_NAME:-archlinux}" \
    -Opener "$REPO/scripts/open-in-nvim" </dev/null) | tr -d '\r'
fi

step "Video thumbnails (Icaros)"

# Explorer can't thumbnail flv, mkv, webm and friends itself. Icaros can once
# its thumbnail provider is registered (admin, once); its default types are
# fine. The 32-bit one covers 32-bit programs' file dialogs.
icaros="C:\\Program Files\\Icaros"
if [[ ! -d "/mnt/c/Program Files/Icaros" ]]; then
  warn "Icaros not installed (Xanashi.Icaros in packages.txt)"
elif "$REG" query 'HKCR\.flv\ShellEx\{e357fccd-a995-4576-b01f-234630154e96}' >/dev/null 2>&1; then
  skip "Icaros thumbnails registered"
else
  ok "registering Icaros thumbnails (approve the admin prompt)"
  run "$PS" -NoProfile -Command "Start-Process cmd.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '/d','/c','regsvr32 /s \"$icaros\\64-bit\\IcarosThumbnailProvider.dll\" & %SystemRoot%\\SysWOW64\\regsvr32 /s \"$icaros\\32-bit\\IcarosThumbnailProvider.dll\"'" </dev/null
fi

step "Startup programs (windows/startup/allow.txt)"

signin_dst="$WIN_LOCAL/mico/bin/mico-signin.ps1"
signin_src="$(sed "s|__WSL_DISTRO__|${WSL_DISTRO_NAME:-archlinux}|g" "$WIN/startup/signin.ps1")"
if [[ -f $signin_dst ]] && [[ "$(cat "$signin_dst")" == "$signin_src" ]]; then
  skip "mico-signin.ps1 up to date"
else
  ok "mico-signin.ps1 (re-tile, terminal on u at sign-in)"
  ((DRY)) || { mkdir -p "$(dirname "$signin_dst")"; printf '%s\n' "$signin_src" >"$signin_dst"; }
fi
steam_dst="$WIN_LOCAL/mico/bin/mico-steam-shortcuts.ps1"
if [[ -f $steam_dst ]] && cmp -s "$WIN/startup/steam-shortcuts.ps1" "$steam_dst"; then
  skip "mico-steam-shortcuts.ps1 up to date"
else
  ok "mico-steam-shortcuts.ps1 (Start Menu shortcuts for Steam games)"
  ((DRY)) || cp "$WIN/startup/steam-shortcuts.ps1" "$steam_dst"
fi
if ((DRY)); then
  (cd /mnt/c && "$PS" -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$WIN/startup/steam-shortcuts.ps1")" -DryRun </dev/null) | tr -d '\r'
else
  (cd /mnt/c && "$PS" -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$WIN/startup/steam-shortcuts.ps1")" </dev/null) | tr -d '\r'
fi
dry=(); ((DRY)) && dry=(-DryRun)
(cd /mnt/c && "$PS" -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$WIN/startup/game-tools.ps1")" -List "$(wslpath -w "$WIN/game-tools.tsv")" "${dry[@]}" </dev/null) | tr -d '\r'
# BizHawk settings and PS1 binds (windows/bizhawk/config.jq). It rewrites
# config.ini on exit, so only while it's closed.
bh_cfg=/mnt/d/Games/Emulation/Emulators/BizHawk-2.9.1/config.ini
if [[ ! -f $bh_cfg ]]; then
  skip "BizHawk: no config.ini yet - start it once, then re-run"
elif [[ "$(jq -S . "$bh_cfg")" == "$(jq -S -f "$WIN/bizhawk/config.jq" "$bh_cfg")" ]]; then
  skip "BizHawk settings up to date"
elif (cd /mnt/c && "$TASKLIST" /fi "imagename eq EmuHawk.exe" /nh 2>/dev/null) | grep -qi EmuHawk.exe; then
  warn "BizHawk is running - close it and re-run for its settings"
else
  ok "BizHawk settings and PS1 binds"
  ((DRY)) || { jq -f "$WIN/bizhawk/config.jq" "$bh_cfg" >"$bh_cfg.new" && mv "$bh_cfg.new" "$bh_cfg"; }
fi
# PCSX2 settings (windows/pcsx2/settings.tsv) into its CRLF ini, only while
# it's closed (it saves its settings over ours).
p2_ini=/mnt/d/Documents/PCSX2/inis/PCSX2.ini
if [[ ! -f $p2_ini ]]; then
  skip "PCSX2: no PCSX2.ini yet - start it once, then re-run"
else
  p2_new="$(grep -v '^#' "$WIN/pcsx2/settings.tsv" | awk -F'\t' '
    # Missing keys go at the end of their section (before its blank lines).
    function flush(   k, n) { for (k in want) { split(k, n, SUBSEP); if (n[1] == sec && !(k in seen)) printf "%s = %s\r\n", n[2], want[k] } }
    NR == FNR { if (NF == 3) want[$1 SUBSEP $2] = $3; next }
    { sub(/\r$/, "") }
    /^\[.*\]$/ { flush(); sec = substr($0, 2, length($0) - 2) }
    match($0, /^[^=]+ = /) { k = substr($0, 1, RLENGTH - 3); seen[sec SUBSEP k] = 1; if ((sec SUBSEP k) in want) $0 = k " = " want[sec SUBSEP k] }
    /^$/ && !blank { flush(); for (k in want) { split(k, n, SUBSEP); if (n[1] == sec) seen[k] = 1 } }
    { blank = ($0 == ""); printf "%s\r\n", $0 }
    END { flush() }' - "$p2_ini")"
  if [[ $p2_new == "$(cat "$p2_ini")" ]]; then
    skip "PCSX2 settings up to date"
  elif (cd /mnt/c && "$TASKLIST" /fi "imagename eq pcsx2-qt.exe" /nh 2>/dev/null) | grep -qi pcsx2-qt.exe; then
    warn "PCSX2 is running - close it and re-run for its settings"
  else
    ok "PCSX2 settings (PINE, windowed, 3x, pad)"
    ((DRY)) || printf '%s\n' "$p2_new" >"$p2_ini"
  fi
fi
games_args=(-List "$(wslpath -w "$WIN/games.tsv")" "${dry[@]}")
(cd /mnt/c && "$PS" -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$WIN/startup/game-shortcuts.ps1")" "${games_args[@]}" </dev/null) | tr -d '\r'
signin_cmd="powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File \"$LOCALAPPDATA_W\\mico\\bin\\mico-signin.ps1\""
if [[ "$("$REG" query 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run' /v mico-signin 2>/dev/null | tr -d '\r' | sed -n 's/.*REG_SZ    //p')" == "$signin_cmd" ]]; then
  skip "mico-signin at sign-in"
else
  ok "registering mico-signin at sign-in"
  run "$REG" add 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run' /v mico-signin /t REG_SZ /d "$signin_cmd" /f >/dev/null
fi

if ((DRY)); then
  skip "would apply windows/startup/allow.txt"
else
  (cd /mnt/c && "$PS" -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$WIN/startup/apply.ps1")" \
    -Allow "$(wslpath -w "$WIN/startup/allow.txt")" </dev/null) | tr -d '\r'
fi

step "Windows Terminal (windows/terminal/settings.json)"

WT_SETTINGS="$WIN_LOCAL/Packages/Microsoft.WindowsTerminal_8wekyb3d8bbwe/LocalState/settings.json"
if [[ ! -f $WT_SETTINGS ]]; then
  skip "no Terminal settings yet - open Windows Terminal once, then re-run"
elif ! jq -e . "$WT_SETTINGS" >/dev/null 2>&1; then
  # Hand-edited settings can hold comments, which jq can't round-trip.
  warn "Terminal settings.json isn't plain JSON (comments?) - not touching it"
elif changes="$(json_changes "$WT_SETTINGS" "$WIN/terminal/settings.json")" && [[ -z $changes ]]; then
  skip "Terminal up to date"
else
  ok "Terminal: $changes (applies live)"
  if ((! DRY)); then
    json_merged "$WT_SETTINGS" "$WIN/terminal/settings.json" >"$WT_SETTINGS.new"
    mv "$WT_SETTINGS.new" "$WT_SETTINGS"
  fi
fi

step "Helpers (windows/toast)"

install_file "$WIN/toast/m-toast.ps1" "$WIN_LOCAL/mico/bin/m-toast.ps1"

step "Discord + Vencord (windows/discord)"

DISCORD="$WIN_LOCAL/Discord"
VC_CLI="$WIN_LOCAL/mico/bin/VencordInstallerCli.exe"
VC_SCRIPT="$WIN_LOCAL/mico/bin/vencord-repair.ps1"
VC_SCRIPT_W="$LOCALAPPDATA_W\\mico\\bin\\vencord-repair.ps1"
VC_SETTINGS="$(wslpath -u "$(win_env APPDATA)")/Vencord/settings/settings.json"
if [[ ! -d $DISCORD ]]; then
  skip "Discord not installed"
else
  if [[ -f $VC_CLI ]]; then
    skip "VencordInstallerCli.exe present"
  else
    ok "downloading VencordInstallerCli.exe"
    if ((! DRY)); then
      mkdir -p "$(dirname "$VC_CLI")"
      curl -fsSL -o "$VC_CLI.new" https://github.com/Vencord/Installer/releases/latest/download/VencordInstallerCli.exe
      mv "$VC_CLI.new" "$VC_CLI"
    fi
  fi

  if [[ -f $VC_SCRIPT ]] && cmp -s "$WIN/discord/vencord-repair.ps1" "$VC_SCRIPT"; then
    skip "repair script up to date"
  else
    ok "installing repair script"
    ((DRY)) || install -Dm644 "$WIN/discord/vencord-repair.ps1" "$VC_SCRIPT"
  fi

  # Vencord fills in its defaults around whatever is in the file, so it can be
  # written before Vencord's first start.
  if [[ ! -f $VC_SETTINGS ]]; then
    ok "Vencord settings (theme)"
    ((DRY)) || jq 'del(.["//"])' "$WIN/discord/vencord-settings.json" | install -Dm644 /dev/stdin "$VC_SETTINGS"
  elif changes="$(json_changes "$VC_SETTINGS" "$WIN/discord/vencord-settings.json")" && [[ -z $changes ]]; then
    skip "Vencord settings up to date"
  else
    ok "Vencord settings: $changes (next Discord start)"
    if ((! DRY)); then
      json_merged "$VC_SETTINGS" "$WIN/discord/vencord-settings.json" >"$VC_SETTINGS.new"
      mv "$VC_SETTINGS.new" "$VC_SETTINGS"
    fi
  fi

  if "$SYS32/schtasks.exe" /query /tn '\mico\vencord-repair' >/dev/null 2>&1; then
    skip 'scheduled task mico\vencord-repair present'
  else
    ok 'scheduling mico\vencord-repair (sign-in + every 15 min, only acts after a Discord update)'
    run "$PS" -NoProfile -Command "
      \$a = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"$VC_SCRIPT_W\"'
      \$t = @((New-ScheduledTaskTrigger -AtLogOn -User \$env:USERNAME),
              (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 15)))
      \$s = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
      Register-ScheduledTask -TaskPath '\\mico\\' -TaskName 'vencord-repair' -Action \$a -Trigger \$t -Settings \$s -Force | Out-Null" </dev/null
  fi

  newest="$(find "$DISCORD" -maxdepth 1 -type d -name 'app-*' -printf '%f\n' | sort -V | tail -1)"
  if [[ -f $DISCORD/$newest/resources/_app.asar ]]; then
    skip "Vencord active on $newest"
  else
    ok "patching $newest with Vencord (Discord closes and reopens)"
    run "$PS" -NoProfile -ExecutionPolicy Bypass -File "$VC_SCRIPT_W" -Now </dev/null
  fi
fi

step "Spotify + Spicetify (windows/spotify)"

SPOTIFY="$(wslpath -u "$(win_env APPDATA)")/Spotify"
# winget installs it portable: a Links\ shim when it can, else only the package
# folder (added to PATH, which processes started before it never see).
SPICETIFY=""
for c in "$WIN_LOCAL"/Microsoft/WinGet/Packages/Spicetify.Spicetify_*/spicetify.exe "$WIN_LOCAL/Microsoft/WinGet/Links/spicetify.exe"; do
  [[ -e $c ]] && SPICETIFY="$c" && break
done
SP_THEMES="$(wslpath -u "$(win_env APPDATA)")/spicetify/Themes"
SP_SCRIPT="$WIN_LOCAL/mico/bin/spicetify-repair.ps1"
SP_SCRIPT_W="$LOCALAPPDATA_W\\mico\\bin\\spicetify-repair.ps1"
if [[ ! -d $SPOTIFY ]]; then
  skip "Spotify (desktop version) not installed"
elif [[ -z $SPICETIFY ]]; then
  skip "spicetify not installed yet (winget step) - re-run"
else
  if [[ -f $SP_THEMES/catppuccin/user.css ]]; then
    skip "Catppuccin theme present"
  else
    ok "fetching the Catppuccin theme (catppuccin/spicetify)"
    if ((! DRY)); then
      tmp="$(mktemp -d)"
      curl -fsSL https://codeload.github.com/catppuccin/spicetify/tar.gz/refs/heads/main \
        | tar -xz -C "$tmp" --strip-components=1 spicetify-main/catppuccin
      mkdir -p "$SP_THEMES"
      rm -rf "$SP_THEMES/catppuccin"
      cp -r "$tmp/catppuccin" "$SP_THEMES/catppuccin"
      rm -rf "$tmp"
    fi
  fi

  # Our extensions (windows/spotify/extensions) next to Spicetify's own.
  SP_EXT="$(dirname "$SP_THEMES")/Extensions"
  sp_ext_changed=0
  sp_exts=()
  for f in "$WIN/spotify/extensions"/*.js; do
    sp_exts+=("$(basename "$f")")
    [[ -f $SP_EXT/$(basename "$f") ]] && cmp -s "$f" "$SP_EXT/$(basename "$f")" && continue
    sp_ext_changed=1
    ok "extension: $(basename "$f")"
    ((DRY)) || install -Dm644 "$f" "$SP_EXT/$(basename "$f")"
  done
  # Spicetify's bundled ones (keyboardShortcut.js, shuffle+.js, ...) go here too.
  sp_ext_list="$(
    IFS='|'
    echo "${sp_exts[*]}"
  )"
  sp_ext_current="$(sed -n 's/^extensions *= *//p' "$(dirname "$SP_THEMES")/config-xpui.ini" 2>/dev/null | tr -d '\r')"
  [[ $sp_ext_current == "$sp_ext_list" ]] || sp_ext_changed=1

  # Cheap and idempotent, so always set.
  run "$SPICETIFY" config current_theme catppuccin color_scheme mocha \
    inject_css 1 inject_theme_js 1 replace_colors 1 overwrite_assets 1 \
    extensions "$sp_ext_list" >/dev/null </dev/null

  if [[ -f $SP_SCRIPT ]] && cmp -s "$WIN/spotify/spicetify-repair.ps1" "$SP_SCRIPT"; then
    skip "repair script up to date"
  else
    ok "installing repair script"
    ((DRY)) || install -Dm644 "$WIN/spotify/spicetify-repair.ps1" "$SP_SCRIPT"
  fi

  if "$SYS32/schtasks.exe" /query /tn '\mico\spicetify-repair' >/dev/null 2>&1; then
    skip 'scheduled task mico\spicetify-repair present'
  else
    ok 'scheduling mico\spicetify-repair (sign-in + every 15 min, only acts after a Spotify update)'
    run "$PS" -NoProfile -Command "
      \$a = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"$SP_SCRIPT_W\"'
      \$t = @((New-ScheduledTaskTrigger -AtLogOn -User \$env:USERNAME),
              (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 15)))
      \$s = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
      Register-ScheduledTask -TaskPath '\\mico\\' -TaskName 'spicetify-repair' -Action \$a -Trigger \$t -Settings \$s -Force | Out-Null" </dev/null
  fi

  if [[ -f $SPOTIFY/Apps/xpui.spa ]]; then
    ok "applying Spicetify (Spotify restarts)"
    run "$PS" -NoProfile -ExecutionPolicy Bypass -File "$SP_SCRIPT_W" -Now </dev/null
  elif ((sp_ext_changed)); then
    ok "re-applying Spicetify for the extension changes (Spotify restarts)"
    run "$SPICETIFY" apply >/dev/null </dev/null
  else
    skip "Spicetify applied"
  fi
fi

step "Firefox policies (windows/firefox/policies.json)"

# Firefox reads distribution\policies.json from its install folder at start:
# extensions to install (Tridactyl) and any other enterprise policy. Program
# Files needs admin, so it's staged in our folder and copied by an elevated
# helper.
FF_DIR="/mnt/c/Program Files/Mozilla Firefox"
FF_POLICIES="$FF_DIR/distribution/policies.json"
FF_STAGE="$WIN_LOCAL/mico/firefox"
FF_STAGE_W="$LOCALAPPDATA_W\\mico\\firefox"
if [[ ! -f $FF_DIR/firefox.exe ]]; then
  skip "Firefox not installed"
elif [[ -f $FF_POLICIES ]] && cmp -s "$WIN/firefox/policies.json" "$FF_POLICIES"; then
  skip "policies.json up to date"
else
  ok "installing policies.json (approve the admin prompt; Firefox applies it on its next start)"
  if ((! DRY)); then
    install -Dm644 "$WIN/firefox/policies.json" "$FF_STAGE/policies.json"
    install -Dm644 "$WIN/firefox/install-policies.ps1" "$FF_STAGE/install-policies.ps1"
    "$PS" -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','$FF_STAGE_W\\install-policies.ps1','-Source','$FF_STAGE_W\\policies.json'" </dev/null
    cmp -s "$WIN/firefox/policies.json" "$FF_POLICIES" || warn "policies.json didn't land (admin prompt declined?)"
  fi
fi

step "Syncthing (windows/syncthing.json)"

DRY="$DRY" WIN_LOCAL="$WIN_LOCAL" "$REPO/scripts/windows-syncthing.sh"

step "Build windows/ (mediakey, Flow plugin)"

BUILT="$WIN/target/x86_64-pc-windows-gnu/release"
if ((DRY)); then
  skip "would build the windows/ Cargo workspace"
else
  # mise's rustup toolchain, not a pacman rust that might be first on a
  # non-interactive PATH (it has no Windows target).
  [[ -d $HOME/.cargo/bin ]] && export PATH="$HOME/.cargo/bin:$PATH"
  rustup target list --installed 2>/dev/null | grep -qx x86_64-pc-windows-gnu \
    || rustup target add x86_64-pc-windows-gnu
  (cd "$WIN" && nix develop "$REPO#windows" --command cargo build --release --quiet) \
    || die "windows/ build failed"
  ok "built"
fi

step "mediakey (windows/mediakey)"

MK_BUILT="$BUILT/mediakey.exe"
MK_DIR="$WIN_LOCAL/mico/bin"
MK_EXE="$MK_DIR/mediakey.exe"
MK_EXE_W="$LOCALAPPDATA_W\\mico\\bin\\mediakey.exe"

mk_running() { (cd /mnt/c && "$TASKLIST" /fi "imagename eq mediakey.exe" /nh 2>/dev/null) | grep -qi mediakey.exe; }

if [[ -f $MK_EXE ]] && cmp -s "$MK_BUILT" "$MK_EXE"; then
  skip "mediakey.exe up to date"
else
  ok "installing $MK_EXE_W"
  ((DRY)) || replace_exe mediakey.exe "$MK_BUILT" "$MK_EXE"
fi

run_key='HKCU\Software\Microsoft\Windows\CurrentVersion\Run'
if "$REG" query "$run_key" /v mico-mediakey >/dev/null 2>&1; then
  skip "mediakey autostart already registered"
else
  ok "registering mediakey to start at sign-in"
  run "$REG" add "$run_key" /v mico-mediakey /t REG_SZ /d "\"$MK_EXE_W\"" /f >/dev/null
fi

if mk_running; then
  skip "mediakey running"
else
  ok "starting mediakey"
  run "$PS" -NoProfile -Command "Start-Process -FilePath '$MK_EXE_W'"
fi

step "Status bar: Zebar + mico-stats + LibreHardwareMonitor (windows/zebar)"

ZEBAR_EXE="/mnt/c/Program Files/glzr.io/Zebar/zebar.exe"
ZEBAR_VERSION=3.3.1 # the client library must match the installed app
ZEBAR_DIR="$WIN_HOME/.glzr/zebar"
MICO_BIN_FWD="${LOCALAPPDATA_W//\\//}/mico/bin" # C:/Users/<you>/AppData/Local/mico/bin

# Each bar keeps a `mico-stats --watch` running, which locks the exe: stop
# them first; the bar restarts them 2 s later.
if [[ -f $MK_DIR/mico-stats.exe ]] && cmp -s "$BUILT/mico-stats.exe" "$MK_DIR/mico-stats.exe"; then
  skip "mico-stats.exe up to date"
else
  ok "installing mico-stats.exe"
  ((DRY)) || replace_exe mico-stats.exe "$BUILT/mico-stats.exe" "$MK_DIR/mico-stats.exe"
fi

if [[ ! -f $ZEBAR_EXE ]]; then
  skip "Zebar not installed"
else
  # Zebar's client library (GPL-3.0) is bundled here instead of committed.
  ZB_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/mico/zebar-$ZEBAR_VERSION.js"
  if [[ ! -s $ZB_CACHE ]] && ((! DRY)); then
    ok "bundling the zebar@$ZEBAR_VERSION client library"
    zb_tmp="$(mktemp -d)"
    (cd "$zb_tmp" && nix develop "$REPO#windows" --command sh -c "
      npm init -y >/dev/null && npm install --silent zebar@$ZEBAR_VERSION &&
      printf 'export * from \"zebar\";\n' > entry.js &&
      esbuild entry.js --bundle --format=esm --minify --target=es2022 --log-level=warning --outfile=zebar.js") \
      || die "bundling zebar failed"
    install -Dm644 "$zb_tmp/zebar.js" "$ZB_CACHE"
    rm -rf "$zb_tmp"
  fi

  # Secrets for the helpers (GEOGUESSR_NCFA=...), from the git-ignored
  # windows/.env.local; Windows-side, so they work while WSL is asleep.
  if [[ -f $WIN/.env.local ]]; then
    if cmp -s "$WIN/.env.local" "$WIN_LOCAL/mico/.env"; then
      skip "secrets (.env.local) up to date"
    else
      ok "secrets: windows/.env.local -> %LOCALAPPDATA%\\mico\\.env"
      ((DRY)) || install -Dm600 "$WIN/.env.local" "$WIN_LOCAL/mico/.env"
    fi
  fi

  # Where the desktop weather is for, "lat lon"; kept out of the public repo
  # (git-ignored file) and never shown on screen.
  MOON_COORDS="$(head -1 "$WIN/place.local" 2>/dev/null | tr -cd '0-9. -')"

  zb_changed=0
  for f in "$WIN/zebar/mico"/*; do
    dst="$ZEBAR_DIR/mico/$(basename "$f")"
    rendered="$(sed -e "s|__MICO_BIN__|$MICO_BIN_FWD|g" -e "s|__WSL_DISTRO__|${WSL_DISTRO_NAME:-archlinux}|g" \
      -e "s|__MOON_COORDS__|$MOON_COORDS|g" "$f")"
    if [[ -f $dst ]] && [[ "$(cat "$dst")" == "$rendered" ]]; then
      continue
    fi
    zb_changed=1
    ok "bar: $(basename "$f")"
    ((DRY)) || { mkdir -p "$(dirname "$dst")" && printf '%s\n' "$rendered" >"$dst"; }
  done
  if [[ -s $ZB_CACHE ]] && ! cmp -s "$ZB_CACHE" "$ZEBAR_DIR/mico/zebar.js"; then
    zb_changed=1
    ok "bar: zebar.js"
    ((DRY)) || install -Dm644 "$ZB_CACHE" "$ZEBAR_DIR/mico/zebar.js"
  fi

  # Which widgets Zebar opens at start.
  zb_settings="$ZEBAR_DIR/settings.json"
  zb_want='{"startupConfigs": [{"pack": "mico", "widget": "bar", "preset": "default"}, {"pack": "mico", "widget": "moon-clock", "preset": "default"}]}'
  if [[ -f $zb_settings ]] && [[ -z "$(json_changes "$zb_settings" <(echo "$zb_want"))" ]]; then
    skip "Zebar starts the mico bar"
  else
    zb_changed=1
    ok "Zebar settings: start the mico bar"
    if ((! DRY)); then
      if [[ -f $zb_settings ]]; then
        json_merged "$zb_settings" <(echo "$zb_want") >"$zb_settings.new" && mv "$zb_settings.new" "$zb_settings"
      else
        mkdir -p "$ZEBAR_DIR" && jq . <<<"$zb_want" >"$zb_settings"
      fi
    fi
  fi

  zebar_running() { (cd /mnt/c && "$TASKLIST" /fi "imagename eq zebar.exe" /nh 2>/dev/null) | grep -qi zebar.exe; }
  if zebar_running && ((zb_changed == 0)); then
    skip "Zebar running"
  else
    if zebar_running && ((!DRY)); then
      # /t takes its WebView2 processes too. Starting again while they still
      # hold Zebar's browser profile gives blank widgets: wait them out.
      (cd /mnt/c && "$TASKKILL" /im zebar.exe /f /t >/dev/null 2>&1) || true
      for _ in 1 2 3 4 5 6 7 8 9 10; do zebar_running || break; sleep 0.5; done
      sleep 2
      # Its asset server (127.0.0.1:6124) can outlive it for a moment; a new
      # Zebar that can't bind it serves no widget pages ("refused to connect").
      for _ in $(seq 20); do
        (cd /mnt/c && "$SYS32/netstat.exe" -ano -p tcp 2>/dev/null) | grep -qE ':6124 .*LISTENING' || break
        sleep 0.5
      done
    fi
    ok "starting Zebar"
    run "$PS" -NoProfile -Command "Start-Process -FilePath 'C:\\Program Files\\glzr.io\\Zebar\\zebar.exe'" </dev/null
  fi
fi

# The Windows taskbar: auto-hide, so it reserves no space (mediakey hides it
# outright while Zebar runs). StuckRects3's byte 8: 3 = auto-hide, 2 = not.
tb_state="$("$PS" -NoProfile -Command "(Get-ItemProperty 'HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StuckRects3').Settings[8]" </dev/null 2>/dev/null | tr -d '\r')"
if [[ $tb_state == 3 ]]; then
  skip "taskbar auto-hide on"
else
  ok "taskbar auto-hide on (Explorer restarts)"
  run "$PS" -NoProfile -Command "\$p = 'HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StuckRects3'; \$v = (Get-ItemProperty \$p).Settings; \$v[8] = 3; Set-ItemProperty \$p -Name Settings -Value \$v; Stop-Process -Name explorer -Force" </dev/null
fi

# LibreHardwareMonitor: web server on 127.0.0.1:8085, start hidden in the tray.
LHM_DIR=""
for d in "$WIN_LOCAL"/Microsoft/WinGet/Packages/LibreHardwareMonitor.LibreHardwareMonitor_*; do
  [[ -f $d/LibreHardwareMonitor.exe ]] && LHM_DIR="$d"
done
if [[ -z $LHM_DIR ]]; then
  skip "LibreHardwareMonitor not installed"
else
  LHM_CONFIG="$LHM_DIR/LibreHardwareMonitor.config"
  lhm_set=(runWebServerMenuItem=true listenerIp=127.0.0.1 listenerPort=8085 startMinMenuItem=true minTrayMenuItem=true minCloseMenuItem=true)
  lhm_stale=0
  for kv in "${lhm_set[@]}"; do
    grep -qF "<add key=\"${kv%%=*}\" value=\"${kv#*=}\" />" "$LHM_CONFIG" 2>/dev/null || lhm_stale=1
  done
  lhm_running() { (cd /mnt/c && "$TASKLIST" /fi "imagename eq LibreHardwareMonitor.exe" /nh 2>/dev/null) | grep -qi LibreHardwareMonitor.exe; }
  if ((lhm_stale == 0)); then
    skip "LibreHardwareMonitor configured"
  elif lhm_running; then
    # It runs elevated and rewrites the file on exit; edits now would be lost.
    warn "LibreHardwareMonitor is running; quit it from its tray icon and re-run to configure it"
  else
    ok "configuring LibreHardwareMonitor (web server for the bar, starts in tray)"
    if ((! DRY)); then
      [[ -f $LHM_CONFIG ]] || printf '<?xml version="1.0" encoding="utf-8"?>\n<configuration>\n  <appSettings>\n  </appSettings>\n</configuration>\n' >"$LHM_CONFIG"
      for kv in "${lhm_set[@]}"; do
        k="${kv%%=*}" v="${kv#*=}"
        if grep -q "<add key=\"$k\"" "$LHM_CONFIG"; then
          sed -i "s|<add key=\"$k\" value=\"[^\"]*\" />|<add key=\"$k\" value=\"$v\" />|" "$LHM_CONFIG"
        else
          sed -i "s|</appSettings>|  <add key=\"$k\" value=\"$v\" />\r\n  </appSettings>|" "$LHM_CONFIG"
        fi
      done
    fi
  fi

  if "$SYS32/schtasks.exe" /query /tn '\mico\librehardwaremonitor' >/dev/null 2>&1; then
    skip "LibreHardwareMonitor starts at sign-in (admin)"
  else
    ok "LibreHardwareMonitor at sign-in with admin rights (approve the admin prompt)"
    if ((! DRY)); then
      install -Dm644 "$WIN/lhm/register-task.ps1" "$WIN_LOCAL/mico/lhm-register-task.ps1"
      lhm_exe_w="$(wslpath -w "$LHM_DIR/LibreHardwareMonitor.exe")"
      "$PS" -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','$LOCALAPPDATA_W\\mico\\lhm-register-task.ps1','-Exe','\"$lhm_exe_w\"','-User','$(win_env USERNAME)'" </dev/null
    fi
  fi
fi

step "Flow Launcher (windows/flow, windows/flow-m, commands/)"

APPDATA_U="$(wslpath -u "$(win_env APPDATA)")"
FLOW_DATA="$APPDATA_U/FlowLauncher"
FLOW_SETTINGS="$FLOW_DATA/Settings/Settings.json"
flow_running() { (cd /mnt/c && "$TASKLIST" /fi "imagename eq Flow.Launcher.exe" /nh 2>/dev/null) | grep -qi Flow.Launcher.exe; }

# Installing into Flow's folders before its first start is fine; it loads
# whatever is there.
if [[ ! -d $FLOW_DATA && ! -f $WIN_LOCAL/FlowLauncher/Flow.Launcher.exe ]]; then
  skip "Flow Launcher not installed"
else
  # Flow only loads plugins and themes at startup, and rewrites Settings.json
  # on exit, so every change below ends in one restart.
  restart=0

  # Three plugins, one exe: `m` (plugin/), `spotify` (plugin-spotify/) and the
  # keyword-less quicklinks one (plugin-top/); all take icons from plugin/.
  # The exe tells them apart by folder name.
  for spec in "m-mico:plugin" "spotify-mico:plugin-spotify" "top-mico:plugin-top"; do
    pdir="${spec%%:*}" src="$WIN/flow-m/${spec#*:}"
    for f in "$BUILT/flow-m.exe" "$WIN/flow-m/plugin"/*.png "$src"/plugin.json; do
      dst="$FLOW_DATA/Plugins/$pdir/$(basename "$f")"
      [[ -f $dst ]] && cmp -s "$f" "$dst" && continue
      restart=1
      ok "plugin $pdir: $(basename "$f")"
      ((DRY)) || install -Dm644 "$f" "$dst"
    done
  done

  for f in "$WIN/flow/themes"/*.xaml; do
    dst="$FLOW_DATA/Themes/$(basename "$f")"
    [[ -f $dst ]] && cmp -s "$f" "$dst" && continue
    restart=1
    ok "theme: $(basename "$f" .xaml)"
    ((DRY)) || install -Dm644 "$f" "$dst"
  done

  settings_stale=0
  if [[ ! -f $FLOW_SETTINGS ]]; then
    skip "no Settings.json yet - start Flow once, then re-run"
  elif changes="$(json_changes "$FLOW_SETTINGS" "$WIN/flow/settings.json")" && [[ -z $changes ]]; then
    skip "settings up to date"
  else
    settings_stale=1
    restart=1
    ok "settings: $changes"
  fi

  # Built-in plugins' own settings: windows/flow/plugins/<plugin dir>.jq is a
  # jq filter applied to that plugin's Settings.json.
  plugin_stale=()
  for f in "$WIN/flow/plugins"/*.jq; do
    dst="$FLOW_DATA/Settings/Plugins/$(basename "$f" .jq)/Settings.json"
    [[ -f $dst ]] || continue
    [[ "$(jq -S . "$dst")" == "$(jq -S -f "$f" "$dst")" ]] && continue
    plugin_stale+=("$f")
    restart=1
    ok "$(basename "$f" .jq) settings"
  done

  if ((restart == 0)); then
    skip "plugin, theme and settings up to date"
  else
    was_running=0
    if flow_running; then
      was_running=1
      # /f: a clean exit would save Flow's in-memory settings over ours.
      run "$TASKKILL" /im Flow.Launcher.exe /f >/dev/null
    fi
    if ((settings_stale && ! DRY)); then
      json_merged "$FLOW_SETTINGS" "$WIN/flow/settings.json" >"$FLOW_SETTINGS.new"
      mv "$FLOW_SETTINGS.new" "$FLOW_SETTINGS"
    fi
    if ((!DRY)); then
      for f in "${plugin_stale[@]}"; do
        dst="$FLOW_DATA/Settings/Plugins/$(basename "$f" .jq)/Settings.json"
        jq -f "$f" "$dst" >"$dst.new" && mv "$dst.new" "$dst"
      done
    fi
    if ((was_running)); then
      ok "restarted Flow Launcher"
      run "$PS" -NoProfile -Command "Start-Process -FilePath (Join-Path \$env:LOCALAPPDATA 'FlowLauncher\Flow.Launcher.exe')"
    fi
  fi
fi
if ((DRY)); then
  skip "would write the command index"
else
  MICO_REPO="$REPO" "$REPO/scripts/m" --index
  ok "command index written (Flow reads it on every keystroke)"
fi

step "WSL networking for LAN access (mico subdomain)"

# Phones on the LAN reach WSL's Caddy at the Windows host's IP. Mirrored mode
# puts WSL on the host's own interfaces, so no portproxy rules that go stale
# when the NAT address changes; Hyper-V's firewall still blocks inbound for
# the WSL VM until told otherwise.
NETSH="$SYS32/netsh.exe"
WSL_VM_ID='{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
WSLCONFIG="$WIN_HOME/.wslconfig"

# Sets key=value in [section] of an INI on stdin/files, keeping every other line.
wslconfig_set() {
  awk -v sec="$1" -v key="$2" -v val="$3" '
    function emit() { if (insec && !done) { print key "=" val; done = 1 } }
    /^[[:space:]]*\[/ {
      emit()
      insec = (tolower($0) ~ "^[[:space:]]*\\[" tolower(sec) "\\][[:space:]]*$")
      if (insec) seen = 1
      print; next
    }
    insec && tolower($0) ~ "^[[:space:]]*" tolower(key) "[[:space:]]*=" {
      if (!done) print key "=" val
      done = 1; next
    }
    { print }
    END {
      emit()
      if (!seen) { if (NR) print ""; print "[" sec "]"; print key "=" val }
    }' "${@:4}"
}

# Mirrored networking; hostAddressLoopback lets Windows itself reach WSL servers
# through the LAN IP (*.lan.<domain> resolves to it), not only other devices.
wslconfig_want() {
  wslconfig_set wsl2 networkingMode mirrored "$@" |
    wslconfig_set experimental hostAddressLoopback true
}

wslconfig_changed=0
if [[ -f $WSLCONFIG ]] && tr -d '\r' <"$WSLCONFIG" | wslconfig_want | cmp -s - <(tr -d '\r' <"$WSLCONFIG"); then
  skip ".wslconfig already has mirrored networking + hostAddressLoopback"
else
  wslconfig_changed=1
  ok "setting mirrored networking + hostAddressLoopback in $USERPROFILE_W\\.wslconfig"
  if ((DRY)); then
    printf '  ? would write %s\n' "$WSLCONFIG" >&2
  else
    if [[ -f $WSLCONFIG ]]; then
      cp "$WSLCONFIG" "$WSLCONFIG.bak"
      tr -d '\r' <"$WSLCONFIG.bak" | wslconfig_want >"$WSLCONFIG.new"
    else
      wslconfig_want /dev/null >"$WSLCONFIG.new"
    fi
    mv "$WSLCONFIG.new" "$WSLCONFIG"
  fi
fi

fw_inbound="$( (cd /mnt/c && "$PS" -NoProfile -Command \
  "(Get-NetFirewallHyperVVMSetting -PolicyStore ActiveStore -Name '$WSL_VM_ID').DefaultInboundAction") 2>/dev/null </dev/null | tr -d '\r')" || true
if [[ $fw_inbound == Allow ]]; then
  skip "Hyper-V firewall allows inbound to WSL"
else
  ok "allowing LAN inbound to WSL in the Hyper-V firewall (was ${fw_inbound:-unknown}; approve the admin prompt)"
  run "$PS" -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile','-Command','Set-NetFirewallHyperVVMSetting -Name ''$WSL_VM_ID'' -DefaultInboundAction Allow'" </dev/null
fi

# Rules forwarding to WSL's old NAT address; in mirrored mode they only hold
# ports WSL apps want. Chrome CDP needs none either (PW_CDP_URL, hosts/wsl.nix).
proxies="$( (cd /mnt/c && "$NETSH" interface portproxy show all) 2>/dev/null </dev/null \
  | tr -d '\r' | grep -E '^[0-9*.:]+ +[0-9]+ ' || true)"
if [[ -z $proxies ]]; then
  skip "no netsh portproxy rules"
else
  ok "removing netsh portproxy rules (approve the admin prompt):"
  while IFS= read -r line; do ok "  $line"; done <<<"$proxies"
  run "$PS" -NoProfile -Command "Start-Process netsh.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList 'interface','portproxy','reset'" </dev/null
fi

if ((wslconfig_changed)) || [[ "$(wslinfo --networking-mode 2>/dev/null)" != mirrored ]]; then
  warn ".wslconfig changed or WSL is not in mirrored mode yet: close your work, then run 'wsl --shutdown'"
  warn "from Windows yourself (it ends every WSL session, this one included)"
fi

step "Done"
cat <<EOF

  By-hand steps (mouse, Discord, Flow Launcher): windows/README.md
  mediakey log: $LOCALAPPDATA_W\\mico\\mediakey.log
EOF
