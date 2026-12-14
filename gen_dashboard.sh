#!/bin/bash
# gen_dashboard.sh - builds the static HTML dashboard (good ol' fashioned HTML+CSS with no JS).
#
# usage  : ./gen_dashboard.sh            (no arguments; run_pipeline.sh calls it as an optional stage)
# reads  : logs/last_run.status          health of the latest pipeline run
#          logs/runs.csv                 run history
#          data/clean/stats_latest.txt   summary made by stats.sh
#          data/clean/<day>/sunrise_*.csv  the newest lookup + files offered for download
# writes : $WEB_ROOT/dashboard.html      (atomic write)
#          $WEB_ROOT/downloads/          copies of CLEAN csv files only. Raw JSON, logs and config
#                                        are never copied or linked.
#
# WEB_ROOT is set in config/pipeline.conf (default: web_out/ inside the project, for testing;
# on the demo VM point it at a folder under Apache's document root).
# bismillah

set -u
set -o pipefail
umask 022                       # the page and downloads must be readable by Apache
export LC_ALL=C
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT="gen_dashboard.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${BASE_DIR:-$SCRIPT_DIR}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config/pipeline.conf}"
# shellcheck disable=SC1090
[ -f "$CONFIG_FILE" ] && . "$CONFIG_FILE"

# Below this comment are permitted to be editable for future-proof
WEB_ROOT="${WEB_ROOT:-$BASE_DIR/web_out}"     # where dashboard.html is written
STALE_MIN="${STALE_MIN:-90}"                  # last run older than this many minutes = STALE
TITLE="Sunrise/Sunset Data Pipeline"
MAP_URL="index.html"                          # the map page, relative to dashboard.html
DL_DAYS=7                                     # offer the CSV files of this many latest days
RUNS_SHOWN=10                                 # rows in the run history table

# summary cards: "label|key in stats_latest.txt|unit"
CARDS=(
    "Total lookups|lookups_total|"
    "Distinct locations|locations_distinct|"
    "Days covered|days_covered|"
    "Average day length|day_hours_avg|h"
    "Longest day|day_hours_max|h"
    "Shortest day|day_hours_min|h"
)

# fields of the newest lookup (column names of sunrise_core.csv, shown in this order)
LATEST_FIELDS=(location lat lng timezone utc_offset_min date sunrise sunset dawn dusk day_length_sec sun_status)
# Above this comment are permitted to be editable for future-proof

STATUS_FILE="$BASE_DIR/logs/last_run.status"
RUNS_CSV="$BASE_DIR/logs/runs.csv"
CLEAN_DIR="$BASE_DIR/data/clean"
STATS_FILE="$CLEAN_DIR/stats_latest.txt"
OUT_FILE="$WEB_ROOT/dashboard.html"
DL_DIR="$WEB_ROOT/downloads"

log() {   # log LEVEL MESSAGE -> log file + stderr
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
    printf '%s [%s] %s: %s\n' "$(date '+%F %T')" "$1" "$SCRIPT" "$2" >> "$LOG_FILE" 2>/dev/null
    printf '%s: %s\n' "$1" "$2" >&2
}

esc() {   # esc TEXT -> HTML-safe text (every value from a file goes through this)
    printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' \
        -e 's/"/\&quot;/g' -e "s/'/\&#39;/g"
}

kv() {   # kv FILE KEY -> value of KEY= in a key=value file (empty if missing)
    [ -f "$1" ] || return 0
    grep -m1 "^$2=" "$1" 2> /dev/null | cut -d= -f2-
}

fmt() {   # fmt FIELD VALUE -> value prepared for display
    local v="$2"
    [ -n "$v" ] || { printf -- '-'; return; }
    case "$1" in
        sunrise|sunset|dawn|dusk)   # 2026-12-13T05:05:10+07:00 -> 05:05:10 +07:00
            if [[ $v =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}.*$ ]]; then
                printf '%s %s' "${v:11:8}" "${v:19}"; return
            fi ;;
        day_length_sec)
            if [[ $v =~ ^[0-9]+$ ]]; then
                printf '%dh %02dm' $((v / 3600)) $((v % 3600 / 60)); return
            fi ;;
    esac
    printf '%s' "$v"
}

css() {
    cat <<'CSS'
body { font-family: sans-serif; margin: 0 auto; padding: 1rem; max-width: 56rem; color: #222; background: #fff; line-height: 1.4; }
h1 { font-size: 1.4rem; margin: 0 0 .5rem; }
h2 { font-size: 1.05rem; margin: 1.5rem 0 .4rem; border-bottom: 1px solid #ccc; }
a { color: #0645ad; }
.banner { padding: .6rem .8rem; border-radius: 4px; color: #fff; font-weight: bold; }
.ok { background: #2e7d32; } .degraded { background: #b26a00; } .fail { background: #c62828; }
.stale, .unknown { background: #616161; }
.cards { display: flex; flex-wrap: wrap; gap: .5rem; }
.card { border: 1px solid #ccc; border-radius: 4px; padding: .4rem .7rem; min-width: 9rem; }
.card b { display: block; font-size: 1.3rem; }
.card span { font-size: .85rem; color: #555; }
table { border-collapse: collapse; width: 100%; }
th, td { border: 1px solid #ccc; padding: .25rem .5rem; text-align: left; }
th { background: #f2f2f2; }
.small { font-size: .85rem; color: #555; }
CSS
}

# gather: run health
R_TIME=$(kv "$STATUS_FILE" time)
R_RESULT=$(kv "$STATUS_FILE" result)
R_STAGE=$(kv "$STATUS_FILE" failed_stage)
R_DUR=$(kv "$STATUS_FILE" duration_s)
R_LOC=$(kv "$STATUS_FILE" location)

BANNER_CLASS="unknown"; BANNER_TEXT="NO RUN YET - the pipeline has not run on this machine"
if [ -n "$R_RESULT" ]; then
    case "$R_RESULT" in
        OK) BANNER_CLASS="ok" ;; DEGRADED) BANNER_CLASS="degraded" ;; FAIL) BANNER_CLASS="fail" ;;
        *)  BANNER_CLASS="unknown" ;;
    esac
    BANNER_TEXT="$R_RESULT"
    [ -n "$R_STAGE" ] && [ "$R_STAGE" != "-" ] && BANNER_TEXT="$BANNER_TEXT (stage: $R_STAGE)"
    NOW=$(date +%s)
    THEN=$(date -d "$R_TIME" +%s 2> /dev/null || echo "")
    if [ -n "$THEN" ] && [ $(((NOW - THEN) / 60)) -gt "$STALE_MIN" ]; then
        BANNER_CLASS="stale"
        BANNER_TEXT="STALE - last run was $(((NOW - THEN) / 60)) minutes ago ($BANNER_TEXT)"
    fi
fi

# gather: newest lookup (last row of the newest day's core CSV)
DAYS=()
for d in "$CLEAN_DIR"/*/; do
    n=$(basename "$d")
    [[ $n =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && [ -f "$d/sunrise_core.csv" ] && DAYS+=("$n")
done
LATEST_ROWS=""
if [ "${#DAYS[@]}" -gt 0 ]; then
    NEWEST="${DAYS[${#DAYS[@]}-1]}"
    LATEST_ROWS=$(awk -F, -v want="${LATEST_FIELDS[*]}" '
        function clean(s) { gsub(/"/, "", s); return s }
        NR == 1 { for (i = 1; i <= NF; i++) col[clean($i)] = i; next }
        { last = $0 }
        END {
            n = split(last, f, ",")
            m = split(want, w, " ")
            for (i = 1; i <= m; i++) print w[i] "\t" ((w[i] in col) ? clean(f[col[w[i]]]) : "")
        }' "$CLEAN_DIR/$NEWEST/sunrise_core.csv")
fi

# publish downloads (clean CSV files only)
mkdir -p "$DL_DIR" 2> /dev/null || { log ERROR "cannot create $DL_DIR"; exit 4; }
find "$DL_DIR" -maxdepth 1 -type f \( -name '*_sunrise_core.csv' -o -name '*_sunrise_full.csv' -o -name 'stats_latest.txt' \) -delete 2> /dev/null
DL_LINKS=()
START=$(( ${#DAYS[@]} > DL_DAYS ? ${#DAYS[@]} - DL_DAYS : 0 ))
for ((i = ${#DAYS[@]} - 1; i >= START; i--)); do
    day="${DAYS[$i]}"
    for kind in core full; do
        src="$CLEAN_DIR/$day/sunrise_$kind.csv"
        [ -f "$src" ] || continue
        cp "$src" "$DL_DIR/${day}_sunrise_$kind.csv" 2> /dev/null && DL_LINKS+=("${day}_sunrise_$kind.csv")
    done
done
if [ -f "$STATS_FILE" ] && cp "$STATS_FILE" "$DL_DIR/stats_latest.txt" 2> /dev/null; then
    DL_LINKS+=("stats_latest.txt")
fi
chmod 644 "$DL_DIR"/* 2> /dev/null

# builds the page
TMP=$(mktemp "$WEB_ROOT/.dashboard.XXXXXX") || { log ERROR "cannot write into $WEB_ROOT"; exit 4; }
trap 'rm -f "$TMP"' EXIT

{
    printf '<!DOCTYPE html>\n<html lang="en">\n<head>\n<meta charset="utf-8">\n'
    printf '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
    printf '<meta http-equiv="refresh" content="60">\n'
    printf '<title>%s</title>\n<style>\n' "$(esc "$TITLE")"
    css
    printf '</style>\n</head>\n<body>\n'
    printf '<h1>%s</h1>\n' "$(esc "$TITLE")"
    printf '<p class="small"><a href="%s">Open le interactive map</a> &middot; page generated %s</p>\n' "$(esc "$MAP_URL")" "$(esc "$(date '+%F %T')")"

    # pipeline health
    printf '<h2>Pipeline health</h2>\n'
    printf '<div class="banner %s">%s</div>\n' "$BANNER_CLASS" "$(esc "$BANNER_TEXT")"
    if [ -n "$R_RESULT" ]; then
        printf '<p class="small">Last run: %s &middot; duration %s s &middot; location %s</p>\n' \
            "$(esc "$R_TIME")" "$(esc "$R_DUR")" "$(esc "$R_LOC")"
    fi

    # summary cards
    printf '<h2>Summary</h2>\n<div class="cards">\n'
    for c in "${CARDS[@]}"; do
        IFS='|' read -r label key unit <<< "$c"
        val=$(kv "$STATS_FILE" "$key"); [ -n "$val" ] || val="n/a"
        [ "$val" = "n/a" ] && unit=""
        printf '<div class="card"><b>%s%s</b><span>%s</span></div>\n' "$(esc "$val")" "$(esc "${unit:+ $unit}")" "$(esc "$label")"
    done
    printf '</div>\n'
    if [ -f "$STATS_FILE" ]; then
        printf '<p class="small">Longest day: %s &middot; shortest day: %s</p>\n' \
            "$(esc "$(kv "$STATS_FILE" longest_day_location)")" "$(esc "$(kv "$STATS_FILE" shortest_day_location)")"
        printf '<p class="small">Sun status counts:'
        grep '^status_' "$STATS_FILE" 2> /dev/null | while IFS='=' read -r k v; do
            printf ' %s = %s;' "$(esc "${k#status_}")" "$(esc "$v")"
        done
        printf '</p>\n'
    else
        printf '<p class="small">No statistics yet (stats.sh has not run).</p>\n'
    fi

    # newest lookup
    printf '<h2>Newest lookup</h2>\n'
    if [ -n "$LATEST_ROWS" ]; then
        printf '<table>\n'
        while IFS=$'\t' read -r name value; do
            printf '<tr><th>%s</th><td>%s</td></tr>\n' "$(esc "$name")" "$(esc "$(fmt "$name" "$value")")"
        done <<< "$LATEST_ROWS"
        printf '</table>\n'
    else
        printf '<p class="small">No lookups saved yet.</p>\n'
    fi

    # run history
    printf '<h2>Recent pipeline runs</h2>\n'
    if [ -s "$RUNS_CSV" ] && [ "$(wc -l < "$RUNS_CSV")" -gt 1 ]; then
        printf '<table>\n<tr><th>Time</th><th>Result</th><th>Failed stage</th><th>Duration (s)</th><th>Location</th></tr>\n'
        tail -n +2 "$RUNS_CSV" | tail -n "$RUNS_SHOWN" | tac | while IFS=, read -r t _id res stage dur loc; do
            printf '<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>\n' \
                "$(esc "$t")" "$(esc "$res")" "$(esc "${stage:--}")" "$(esc "$dur")" "$(esc "$loc")"
        done
        printf '</table>\n'
    else
        printf '<p class="small">No runs recorded yet.</p>\n'
    fi

    # downloads (CSV)
    printf '<h2>Download data (CSV)</h2>\n'
    if [ "${#DL_LINKS[@]}" -gt 0 ]; then
        printf '<ul>\n'
        for f in "${DL_LINKS[@]}"; do
            printf '<li><a href="downloads/%s">%s</a></li>\n' "$(esc "$f")" "$(esc "$f")"
        done
        printf '</ul>\n'
        printf '<p class="small">*_sunrise_core.csv = main fields; *_sunrise_full.csv = every API field.</p>\n'
    else
        printf '<p class="small">No files yet.</p>\n'
    fi

    printf '<hr>\n<p class="small">"The last of me just for you. All along front line." Data: <a href="https://sunrisesunset.io">Powered by SunriseSunset.io</a></p>\n'
    printf '</body>\n</html>\n'
} > "$TMP"

chmod 644 "$TMP" 2> /dev/null
if ! mv -f "$TMP" "$OUT_FILE"; then
    log ERROR "cannot write $OUT_FILE"
    exit 4
fi
trap - EXIT

log INFO "dashboard written: $OUT_FILE (state=$BANNER_CLASS, ${#DL_LINKS[@]} download file(s))"
exit 0
