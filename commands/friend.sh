#!/usr/bin/env bash
# Add a friend to the bar clock's hover list (no args: edit the list)
# args: <name> <city or Area/Zone>
#
#   m friend Aki Tokyo
#   m friend Sam America/Toronto
#
# Kept in commands/friends.local (name, city, timezone, latitude, longitude):
# *.local is git-ignored, because this repo is public and the list is about
# other people. `m` copies it to Windows for the bar's clock and map.
#
#   m friend --coords <city> <zone>   just print "lat lon" (used by m friends --refresh)
set -euo pipefail

file="$MICO_REPO/commands/friends.local"

# Open-Meteo's free geocoder: "timezone<TAB>lat<TAB>lon<TAB>place" for a city.
# Only the city name is sent.
geocode() {
  curl -fsS --get --data-urlencode "name=$1" -d count=1 -d language=en \
    https://geocoding-api.open-meteo.com/v1/search 2>/dev/null \
    | jq -r '.results[0] // empty | [.timezone, .latitude, .longitude, ([.name, .admin1, .country] | map(select(.)) | join(", "))] | @tsv'
}

# The timezone's reference city from the tz database, as decimal "lat lon".
zone_coords() {
  awk -v z="$1" -F'\t' '$3 == z {
    c = $2; s = match(c, /[+-][0-9]+$/); lat = substr(c, 1, s - 1); lon = substr(c, s)
    print dms(lat), dms(lon); exit
  }
  function dms(v,   sign, d, n) {
    sign = substr(v, 1, 1) == "-" ? -1 : 1; v = substr(v, 2); n = length(v)
    d = (n == 4 || n == 6) ? 2 : 3
    return sign * (substr(v, 1, d) + substr(v, d + 1, 2) / 60 + (n > d + 2 ? substr(v, d + 3, 2) / 3600 : 0))
  }' /usr/share/zoneinfo/zone1970.tab
}

if [[ ${1:-} == --coords ]]; then
  hit="$(geocode "$2")"
  if [[ -n $hit ]]; then cut -f2,3 --output-delimiter=' ' <<<"$hit"; else zone_coords "$3"; fi
  exit 0
fi
[[ -f $file ]] || printf '# name<TAB>city<TAB>timezone (IANA)<TAB>lat<TAB>lon. Edit freely; m friend adds.\n' >"$file"
[[ $# -gt 0 ]] || exec "${EDITOR:-nvim}" "$file"
[[ $# -ge 2 ]] || {
  echo "usage: m friend <name> <city or Area/Zone>" >&2
  exit 1
}

name="$1"
shift
place="$*"
key="$(tr '[:upper:] ' '[:lower:]_' <<<"$place")"

# Every zone and alias name in the tz database, e.g. Asia/Tokyo, Europe/Kiev.
zones="$(awk '$1 == "Z" { print $2 } $1 == "L" { print $3 }' /usr/share/zoneinfo/tzdata.zi)"
zone="$(awk -v k="$key" '{ z = tolower($0); n = split(z, p, "/"); if (z == k || p[n] == k) { print; exit } }' <<<"$zones")"

# Coordinates for the map, and the timezone when the name isn't a zone (only
# one city per zone is).
hit="$(geocode "$place")"
if [[ -z $zone && -n $hit ]]; then
  zone="${hit%%$'\t'*}"
  echo "found $place: ${hit##*$'\t'}"
fi

if [[ -z $zone ]]; then
  echo "m friend: couldn't find a timezone for '$place'." >&2
  echo "  try a nearby big city, or the zone itself (e.g. Europe/Helsinki)" >&2
  exit 1
fi

# One line per name: re-adding someone moves them.
grep -v -P "^\Q$name\E\t" "$file" >"$file.new" || true
if [[ -n $hit ]]; then
  coords="$(cut -f2,3 <<<"$hit")"
else
  coords="$(zone_coords "$zone" | tr ' ' '\t')"
fi
printf '%s\t%s\t%s\t%s\n' "$name" "$place" "$zone" "$coords" >>"$file.new"
mv "$file.new" "$file"
echo "added $name: $place ($zone), now $(TZ="$zone" date +%H:%M)"
