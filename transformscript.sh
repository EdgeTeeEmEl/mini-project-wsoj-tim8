#!/bin/bash
# turns one raw SunriseSunset.io response (formatted=0, ISO times) into two clean CSV files in data/clean/YYYY-MM-DD/.
# usage: transformscript.sh <raw_json_file> <location_label> <lat> <lng>

set -u
set -o pipefail
umask 002   # group-writable output, so cron user and web (CGI) user can share the folders

BASE_DIR="${BASE_DIR:-$HOME/minipro_pipeline}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"
SCRIPT="transformscript.sh"

log() {   # log LEVEL MESSAGE -> log file + stderr
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
    printf '%s [%s] %s: %s\n' "$(date '+%F %T')" "$1" "$SCRIPT" "$2" >> "$LOG_FILE" 2>/dev/null
    printf '%s: %s\n' "$1" "$2" >&2
}

die() {   # die EXIT_CODE MESSAGE
    log ERROR "$2"
    exit "$1"
}

# 1. arguments
[ $# -eq 4 ] || die 1 "usage: $0 <raw_json_file> <location_label> <lat> <lng>"
RAW="$1"
LABEL="$2"
LAT="$3"
LNG="$4"

num_re='^-?[0-9]+(\.[0-9]+)?$'
label_re='^[A-Za-z0-9 _.-]{1,60}$'

[[ $LAT =~ $num_re ]] || die 1 "lat is not a number: $LAT"
[[ $LNG =~ $num_re ]] || die 1 "lng is not a number: $LNG"
awk -v v="$LAT" 'BEGIN { exit !(v >= -90 && v <= 90) }'   || die 1 "lat out of range (-90..90): $LAT"
awk -v v="$LNG" 'BEGIN { exit !(v >= -180 && v <= 180) }' || die 1 "lng out of range (-180..180): $LNG"
[[ $LABEL =~ $label_re ]] || die 1 "location label may only contain letters, digits, space, _ . - (max 60)"

for tool in jq flock awk; do
    command -v "$tool" > /dev/null 2>&1 || die 1 "required tool not installed: $tool"
done

# 2. input file
[ -f "$RAW" ] && [ -r "$RAW" ] || die 2 "raw file not found or not readable: $RAW"
jq -e . "$RAW" > /dev/null 2>&1 || die 2 "invalid JSON: $RAW"

STATUS=$(jq -r '.status // "MISSING"' "$RAW")
[ "$STATUS" = "OK" ] || die 3 "API status = '$STATUS' (expected OK): $RAW"
jq -e '.results | type == "object"' "$RAW" > /dev/null 2>&1 \
    || die 2 "results is not a single object (range responses are not supported): $RAW"

# 3. folder rule: clean folder mirrors the raw file's dated folder
date_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
RAW_DIR=$(cd "$(dirname "$RAW")" && pwd)
DAY=$(basename "$RAW_DIR")
if ! [[ $DAY =~ $date_re ]]; then
    DAY=$(jq -r '.results.date // ""' "$RAW")
    [[ $DAY =~ $date_re ]] || die 2 "cannot determine a YYYY-MM-DD folder for: $RAW"
fi

OUT_DIR="$BASE_DIR/data/clean/$DAY"
mkdir -p "$OUT_DIR" || die 4 "cannot create output folder: $OUT_DIR"
CORE_CSV="$OUT_DIR/sunrise_core.csv"
FULL_CSV="$OUT_DIR/sunrise_full.csv"
# 4. build rows (values go in with --arg, never into shell code)
CORE_HEADER='"date","location","lat","lng","timezone","utc_offset_min","sunrise","sunset","dawn","dusk","day_length_sec","sun_status","api_status"'

CORE_ROW=$(jq -r --arg loc "$LABEL" --arg lat "$LAT" --arg lng "$LNG" '
    [ .results.date, $loc, ($lat | tonumber), ($lng | tonumber),
      .results.timezone, .results.utc_offset,
      (.results.sunrise // ""), (.results.sunset // ""),
      (.results.dawn // ""), (.results.dusk // ""),
      (.results.day_length // ""), (.results.sun_status // ""), .status ]
    | @csv' "$RAW") || die 2 "could not build core row from: $RAW"

# Full CSV: header and row both come from the response itself, so no field names are hardcoded.
# paths(type != ...) is used (not paths(scalars)) so null and false values are kept.
FULL_HEADER=$(jq -r '
    ["location", "lat", "lng"]
    + [ .results | paths(type != "object" and type != "array") | map(tostring) | join("_") ]
    | @csv' "$RAW") || die 2 "could not build full header from: $RAW"

FULL_ROW=$(jq -r --arg loc "$LABEL" --arg lat "$LAT" --arg lng "$LNG" '
    .results as $r
    | [ $loc, ($lat | tonumber), ($lng | tonumber) ]
      + [ $r | paths(type != "object" and type != "array") as $p
          | ($r | getpath($p)) | if . == null then "" else . end ]
    | @csv' "$RAW") || die 2 "could not build full row from: $RAW"

# 5. write under a lock (cron and CGI may run at the same time)
exec 9> "$OUT_DIR/.transform.lock" || die 4 "cannot open lock file in $OUT_DIR"
flock -w 10 9 || die 4 "could not get the lock within 10 seconds"

# duplicate rule: same date + lat + lng already in the core CSV -> skip
KEY_DATE=$(printf '%s' "$CORE_ROW" | cut -d, -f1)
KEY_LAT=$(printf '%s' "$CORE_ROW" | cut -d, -f3)
KEY_LNG=$(printf '%s' "$CORE_ROW" | cut -d, -f4)

if [ -s "$CORE_CSV" ] && awk -F, -v d="$KEY_DATE" -v la="$KEY_LAT" -v ln="$KEY_LNG" \
        'NR > 1 && $1 == d && $3 == la && $4 == ln { found = 1 } END { exit !found }' "$CORE_CSV"; then
    log INFO "already processed (date $KEY_DATE, lat $KEY_LAT, lng $KEY_LNG), skipped: $RAW"
    printf '%s\n%s\n' "$CORE_CSV" "$FULL_CSV"
    exit 0
fi

# core CSV
[ -s "$CORE_CSV" ] || printf '%s\n' "$CORE_HEADER" > "$CORE_CSV" || die 4 "cannot write $CORE_CSV"
printf '%s\n' "$CORE_ROW" >> "$CORE_CSV" || die 4 "cannot append to $CORE_CSV"

# full CSV (if the response layout changed, do not mix it into the old file)
if [ -s "$FULL_CSV" ] && [ "$(head -n 1 "$FULL_CSV")" != "$FULL_HEADER" ]; then
    log WARN "full CSV header differs from this response; writing to sunrise_full_alt.csv"
    FULL_CSV="$OUT_DIR/sunrise_full_alt.csv"
fi
[ -s "$FULL_CSV" ] || printf '%s\n' "$FULL_HEADER" > "$FULL_CSV" || die 4 "cannot write $FULL_CSV"
printf '%s\n' "$FULL_ROW" >> "$FULL_CSV" || die 4 "cannot append to $FULL_CSV"

log INFO "wrote $LABEL ($KEY_DATE) -> $CORE_CSV, $FULL_CSV"
printf '%s\n%s\n' "$CORE_CSV" "$FULL_CSV"
exit 0
