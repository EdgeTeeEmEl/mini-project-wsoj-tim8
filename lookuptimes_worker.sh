#!/bin/bash
# lookuptimes_worker.sh - look up sun/moon times for ONE map pin and print the result as JSON.
# It runs as the dedicated "pipeline" user (lookup.cgi calls it through one sudo rule;
# you can also run it by hand for testing).
#
# usage  : ./lookuptimes_worker.sh <lat> <lng>
# stdout : one line of JSON:  {"ok":true,...}  or  {"ok":false,"error":"..."}
# steps  : validate + round to 4 decimals -> reuse today's saved response for this pin if there
#          is one, otherwise check_fetch_api.sh (network check + fetch, timezone "auto")
#          -> transformscript.sh (CSV rows) -> JSON reply

set -u
set -o pipefail
umask 002
export LC_ALL=C
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT="lookuptimes_worker.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${BASE_DIR:-$SCRIPT_DIR}"       # sudo clears the environment, so default to this folder
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"
export BASE_DIR LOG_FILE

FETCH_SCRIPT="check_fetch_api.sh"
TRANSFORM_SCRIPT="transformscript.sh"
SECONDS=0
POS="lat=? lng=?"        # becomes the validated coordinates, so logs never contain raw input

log() {   # log LEVEL MESSAGE -> log file only (stdout is reserved for the JSON reply)
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
    printf '%s [%s] %s: %s\n' "$(date '+%F %T')" "$1" "$SCRIPT" "$2" >> "$LOG_FILE" 2>/dev/null
}

fail() {   # fail EXIT_CODE MESSAGE -> JSON error on stdout, log line, exit
    log ERROR "lookup $POS failed (exit $1): $2 duration=${SECONDS}s"
    if command -v jq > /dev/null 2>&1; then
        jq -nc --arg e "$2" '{ok: false, error: $e}'
    else
        printf '{"ok":false,"error":"internal error"}\n'
    fi
    exit "$1"
}

for tool in jq awk flock; do
    command -v "$tool" > /dev/null 2>&1 || fail 23 "required tool not installed: $tool"
done

# 1. validate and round the coordinates
[ $# -eq 2 ] || fail 20 "usage: lookup_worker.sh <lat> <lng>"
LAT="$1"
LNG="$2"

num_re='^-?[0-9]{1,3}(\.[0-9]{1,10})?$'
[[ $LAT =~ $num_re ]] || fail 20 "latitude must be a number between -90 and 90"
[[ $LNG =~ $num_re ]] || fail 20 "longitude must be a number between -180 and 180"
awk -v v="$LAT" 'BEGIN { exit !(v >= -90 && v <= 90) }'   || fail 20 "latitude must be between -90 and 90"
awk -v v="$LNG" 'BEGIN { exit !(v >= -180 && v <= 180) }' || fail 20 "longitude must be between -180 and 180"

LAT=$(printf '%.4f' "$LAT")      # 4 decimals is about 11 m (doesnt impact times much): stable file names, sane duplicate check
LNG=$(printf '%.4f' "$LNG")
[[ $LAT =~ ^-0\.0+$ ]] && LAT="0.0000"
[[ $LNG =~ ^-0\.0+$ ]] && LNG="0.0000"
POS="lat=$LAT lng=$LNG"

LABEL="Pin_${LAT}_${LNG}"
DAY="$(date +%F)"
RAW_DIR="$BASE_DIR/data/raw/$DAY"
SAFE_LABEL=$(printf '%s' "$LABEL" | tr '[:upper:] ' '[:lower:]_')   # same rule as check_fetch_api.sh

# 2. reuse today's saved response for this pin, if any
RAW_FILE=""
CACHED=false
CACHE_FILE=$(ls -t "$RAW_DIR"/sunrise_"$SAFE_LABEL"_"$DAY"_*.json 2>/dev/null | head -n 1)
if [ -n "$CACHE_FILE" ] && jq -e '.status == "OK" and (.results | type == "object")' "$CACHE_FILE" > /dev/null 2>&1; then
    RAW_FILE="$CACHE_FILE"
    CACHED=true
fi

# 3. otherwise fetch (the network check runs inside check_fetch_api.sh)
if [ "$CACHED" = false ]; then
    OUT=$("$SCRIPT_DIR/$FETCH_SCRIPT" "$LABEL" "$LAT" "$LNG" auto 2> /dev/null < /dev/null)
    RC=$?
    case "$RC" in
        0)   ;;
        2)   fail 21 "the server cannot reach the sun/moon API right now (network check failed)" ;;
        3|4|5) fail 22 "the sun/moon API request failed or returned an error" ;;
        *)   fail 23 "internal error while fetching (code $RC)" ;;
    esac
    RAW_FILE=$(printf '%s\n' "$OUT" | tail -n 1)
    [ -f "$RAW_FILE" ] || fail 23 "the fetch reported success but no file was saved"
fi

# 4. save the CSV rows (a failure here is logged but does not block the reply)
SAVED=true
if ! "$SCRIPT_DIR/$TRANSFORM_SCRIPT" "$RAW_FILE" "$LABEL" "$LAT" "$LNG" > /dev/null 2>&1 < /dev/null; then
    SAVED=false
    log WARN "lookup $POS: transform step failed, the reply is sent without saved CSV rows"
fi

# 5. build the reply from the saved response
REPLY=$(jq -c --argjson cached "$CACHED" --argjson saved "$SAVED" \
    --arg label "$LABEL" --argjson lat "$LAT" --argjson lng "$LNG" '
    { ok: true, cached: $cached, saved: $saved,
      summary: {
        location: $label, lat: $lat, lng: $lng,
        timezone: .results.timezone, utc_offset_min: .results.utc_offset,
        date: .results.date,
        sunrise: .results.sunrise, sunset: .results.sunset,
        dawn: .results.dawn, dusk: .results.dusk,
        day_length_sec: .results.day_length, sun_status: .results.sun_status },
      full: .results }' "$RAW_FILE") || fail 23 "could not read the saved response"

log INFO "lookup $POS result=OK cached=$CACHED saved=$SAVED duration=${SECONDS}s"
printf '%s\n' "$REPLY"
exit 0
