#!/bin/bash
# checks network, fetch ONE day of sun/moon data from
# SunriseSunset.io, saves the validated raw JSON in data/raw/YYYY-MM-DD/.
#
# usage: ./check_fetch_api.sh                              use the defaults in config/pipeline.conf
#        ./check_fetch_api.sh <label> <lat> <lng> <timezone>
#        ./check_fetch_api.sh --check-only                 only run the network check
#
# stdout : the path of the saved JSON file (or the check result with --check-only)
# stderr : progress and error messages (also appended to logs/pipeline.log)

set -u
set -o pipefail
umask 002   # group-writable files, so the cron user and the web (CGI) user can share the folders

SCRIPT="check_fetch_api.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${BASE_DIR:-$HOME/minipro_pipeline}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config/pipeline.conf}"

log() {   # log LEVEL MESSAGE -> log file + stderr
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
    printf '%s [%s] %s: %s\n' "$(date '+%F %T')" "$1" "$SCRIPT" "$2" >> "$LOG_FILE" 2>/dev/null
    printf '%s: %s\n' "$1" "$2" >&2
}

die() {   # die EXIT_CODE MESSAGE
    log ERROR "$2"
    exit "$1"
}

TMP=""
ERR=""
trap 'rm -f "${TMP:-}" "${ERR:-}"' EXIT

# 1. options, config and arguments
CHECK_ONLY=0
if [ "${1:-}" = "--check-only" ]; then
    CHECK_ONLY=1
    shift
fi

USAGE="usage: $0 [--check-only] | $0 <label> <lat> <lng> <timezone>"
[ "$CHECK_ONLY" -eq 0 ] || [ $# -eq 0 ] || die 1 "$USAGE"

[ -r "$CONFIG_FILE" ] || die 1 "config file not found or not readable: $CONFIG_FILE"
# shellcheck source=/dev/null
. "$CONFIG_FILE" || die 1 "could not load config file: $CONFIG_FILE"

if [ $# -eq 4 ]; then
    LOCATION_NAME="$1"
    LAT="$2"
    LNG="$3"
    TZNAME="$4"
elif [ $# -ne 0 ]; then
    die 1 "$USAGE"
fi

num_re='^-?[0-9]+(\.[0-9]+)?$'
label_re='^[A-Za-z0-9 _.-]{1,60}$'
tz_re='^[A-Za-z0-9_+/-]{1,64}$'
host_re='^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$'
base_re='^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$'

[[ ${API_HOST:-} =~ $host_re ]] || die 1 "API_HOST is missing or invalid: ${API_HOST:-<unset>}"
[[ ${API_BASE:-} =~ $base_re ]] || die 1 "API_BASE is missing or invalid: ${API_BASE:-<unset>}"

if [ "$CHECK_ONLY" -eq 0 ]; then
    [[ ${LAT:-} =~ $num_re ]] || die 1 "lat is not a number: ${LAT:-<unset>}"
    [[ ${LNG:-} =~ $num_re ]] || die 1 "lng is not a number: ${LNG:-<unset>}"
    awk -v v="$LAT" 'BEGIN { exit !(v >= -90 && v <= 90) }'   || die 1 "lat out of range (-90..90): $LAT"
    awk -v v="$LNG" 'BEGIN { exit !(v >= -180 && v <= 180) }' || die 1 "lng out of range (-180..180): $LNG"
    [[ ${LOCATION_NAME:-} =~ $label_re ]] || die 1 "location label may only contain letters, digits, space, _ . - (max 60)"
    [[ ${TZNAME:-} =~ $tz_re ]] || die 1 "timezone name is missing or has invalid characters: ${TZNAME:-<unset>}"
fi

for tool in curl jq getent awk mktemp; do
    command -v "$tool" > /dev/null 2>&1 || die 1 "required tool not installed: $tool"
done

# 2. network check (DNS, then ping, then TCP port 443)
NET_METHOD=""
NET_DETAIL=""

tcp_check() {   # tcp_check HOST PORT -> 0 if a TCP connection can be opened
    if command -v nc > /dev/null 2>&1; then
        nc -z -w 5 "$1" "$2" > /dev/null 2>&1
    else
        timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" > /dev/null 2>&1
    fi
}

network_check() {   # network_check HOST -> 0 reachable, 1 not reachable
    local host="$1" out avg

    if ! getent hosts "$host" > /dev/null 2>&1; then
        log ERROR "network check failed: DNS cannot resolve $host"
        return 1
    fi

    if command -v ping > /dev/null 2>&1; then
        if out=$(ping -c 2 -W 3 -q "$host" 2>&1); then
            avg=$(printf '%s\n' "$out" | awk -F'/' '/^(rtt|round-trip)/ { print $5 }')
            NET_METHOD="ping"
            NET_DETAIL="avg ${avg:-?} ms"
            log INFO "network check OK: $host reachable via ping ($NET_DETAIL)"
            return 0
        fi
        log WARN "ping to $host failed (ICMP may be blocked), trying TCP port 443"
    else
        log WARN "ping is not installed, trying TCP port 443"
    fi

    if tcp_check "$host" 443; then
        NET_METHOD="tcp443"
        NET_DETAIL="port 443 open"
        log INFO "network check OK: $host reachable via TCP port 443"
        return 0
    fi

    log ERROR "network check failed: $host resolves but ping and TCP port 443 both failed"
    return 1
}

if ! network_check "$API_HOST"; then
    [ "$CHECK_ONLY" -eq 1 ] && echo "FAILED: $API_HOST is not reachable (see $LOG_FILE)"
    exit 2
fi

if [ "$CHECK_ONLY" -eq 1 ]; then
    echo "OK: $API_HOST reachable via $NET_METHOD ($NET_DETAIL)"
    exit 0
fi

# 3. download to a temporary file
read -r DAY HMS < <(date '+%F %H%M%S')
RAW_DIR="$BASE_DIR/data/raw/$DAY"
mkdir -p "$RAW_DIR" || die 6 "cannot create folder: $RAW_DIR"
TMP=$(mktemp "$RAW_DIR/.fetch.XXXXXX") || die 6 "cannot create a temporary file in $RAW_DIR"
ERR=$(mktemp) || die 6 "cannot create a temporary file for curl messages"

TZ_ARGS=()
[ "$TZNAME" = "auto" ] || TZ_ARGS=(--data-urlencode "timezone=$TZNAME")

# -G + --data-urlencode builds and encodes the query string for us
HTTP_INFO=$(curl -sS --max-time 15 --retry 2 --retry-delay 1 \
    -G \
    --data-urlencode "lat=$LAT" \
    --data-urlencode "lng=$LNG" \
    "${TZ_ARGS[@]}" \
    --data-urlencode "date=today" \
    --data-urlencode "formatted=0" \
    -o "$TMP" -w '%{http_code} %{time_total}' \
    "$API_BASE" 2> "$ERR")
CURL_RC=$?

if [ "$CURL_RC" -ne 0 ]; then
    die 3 "curl failed (exit $CURL_RC): $(tr '\n' ' ' < "$ERR")"
fi

HTTP_CODE="${HTTP_INFO%% *}"
HTTP_TIME="${HTTP_INFO##* }"
[ "$HTTP_CODE" = "200" ] || die 3 "HTTP $HTTP_CODE from $API_BASE (expected 200)"

# 4. validate before keeping the file
[ -s "$TMP" ] || die 4 "the API returned empty response"
jq -e . "$TMP" > /dev/null 2>&1 || die 4 "API response is not valid JSON"

# HTTP 200 does not mean success: a bad timezone still returns 200 with status INVALID_TZID
API_STATUS=$(jq -r 'if type == "object" then (.status // "MISSING") else "NOT_AN_OBJECT" end' "$TMP")
[ "$API_STATUS" = "OK" ] || die 5 "API status = '$API_STATUS' (expected OK) for lat=$LAT lng=$LNG tz=$TZNAME"
jq -e '.results | type == "object"' "$TMP" > /dev/null 2>&1 || die 5 "results is missing or not a single object"

# 5. save into the dated raw folder
SAFE_LABEL=$(printf '%s' "$LOCATION_NAME" | tr '[:upper:] ' '[:lower:]_')
FINAL="$RAW_DIR/sunrise_${SAFE_LABEL}_${DAY}_${HMS}_$$.json"

chmod 664 "$TMP" && mv "$TMP" "$FINAL" || die 6 "could not save $FINAL"
TMP=""   # moved: nothing left for the exit trap to delete

SIZE=$(wc -c < "$FINAL" | tr -d ' ')
log INFO "saved $FINAL (HTTP $HTTP_CODE, ${HTTP_TIME}s, $SIZE bytes) for $LOCATION_NAME lat=$LAT lng=$LNG tz=$TZNAME"
printf '%s\n' "$FINAL"
exit 0
