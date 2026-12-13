#!/bin/bash
# stats.sh - build a simple statistical summary of everything the pipeline has collected.
#
# usage  : ./stats.sh            (no arguments)
# reads  : data/clean/*/sunrise_core.csv   every day's core CSV (columns are found by NAME in
#                                          each file's header line, so adding a column later is safe)
#          logs/runs.csv                   one row per pipeline run
# writes : data/clean/stats_latest.txt     key=value lines (atomic write)
#
# output keys (add new ones in the awk blocks below; gen_dashboard.sh shows any status_* key it finds):
#   generated, lookups_total, locations_distinct, days_covered,
#   day_hours_min / _avg / _max, longest_day_location, shortest_day_location,
#   status_<sun_status> (one per value found), latest_lookup_date, latest_lookup_location,
#   runs_total, runs_ok, runs_degraded, runs_fail, runs_avg_duration_s, last_ok_time
#
# no data yet: counts are 0 and other values "n/a" (WARN in the log, still exit 0)

set -u
set -o pipefail
umask 002
export LC_ALL=C
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT="stats.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${BASE_DIR:-$SCRIPT_DIR}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"

CLEAN_DIR="$BASE_DIR/data/clean"
RUNS_CSV="$BASE_DIR/logs/runs.csv"
OUT_FILE="$CLEAN_DIR/stats_latest.txt"

log() {   # log LEVEL MESSAGE -> log file + stderr
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
    printf '%s [%s] %s: %s\n' "$(date '+%F %T')" "$1" "$SCRIPT" "$2" >> "$LOG_FILE" 2>/dev/null
    printf '%s: %s\n' "$1" "$2" >&2
}

mkdir -p "$CLEAN_DIR" 2>/dev/null
TMP=$(mktemp "$CLEAN_DIR/.stats.XXXXXX") || { log ERROR "cannot create a temp file in $CLEAN_DIR"; exit 4; }
trap 'rm -f "$TMP"' EXIT

# sun lookups (all days)
CORE_FILES=()
for f in "$CLEAN_DIR"/*/sunrise_core.csv; do
    [ -f "$f" ] && CORE_FILES+=("$f")
done

{
    printf 'generated=%s\n' "$(date '+%F %T')"

    if [ "${#CORE_FILES[@]}" -eq 0 ]; then
        log WARN "no core CSV files yet, writing empty lookup stats"
        printf 'lookups_total=0\nlocations_distinct=0\ndays_covered=0\n'
        printf 'day_hours_min=n/a\nday_hours_avg=n/a\nday_hours_max=n/a\n'
        printf 'longest_day_location=n/a\nshortest_day_location=n/a\n'
        printf 'latest_lookup_date=n/a\nlatest_lookup_location=n/a\n'
    else
        awk -F, '
            function clean(s) { gsub(/"/, "", s); return s }
            FNR == 1 {                                  # header: find columns by name
                delete col
                for (i = 1; i <= NF; i++) col[clean($i)] = i
                next
            }
            !("date" in col) || !("lat" in col) || !("lng" in col) { next }
            {
                d = clean($col["date"]); loc = clean($col["location"])
                n++
                days[d] = 1
                where[clean($col["lat"]) "," clean($col["lng"])] = 1
                st = ("sun_status" in col) ? clean($col["sun_status"]) : ""
                if (st != "") status[st]++
                len = ("day_length_sec" in col) ? clean($col["day_length_sec"]) : ""
                if (len ~ /^[0-9]+(\.[0-9]+)?$/) {      # polar rows have an empty length: skip them
                    h = len / 3600; k++; sum += h
                    if (k == 1 || h < mn) { mn = h; mnloc = loc }
                    if (k == 1 || h > mx) { mx = h; mxloc = loc }
                }
                if (d >= latest) { latest = d; latestloc = loc }
            }
            END {
                nl = 0; for (x in where) nl++
                nd = 0; for (x in days) nd++
                printf "lookups_total=%d\nlocations_distinct=%d\ndays_covered=%d\n", n, nl, nd
                if (k > 0) {
                    printf "day_hours_min=%.2f\nday_hours_avg=%.2f\nday_hours_max=%.2f\n", mn, sum / k, mx
                    printf "longest_day_location=%s\nshortest_day_location=%s\n", mxloc, mnloc
                } else {
                    print "day_hours_min=n/a\nday_hours_avg=n/a\nday_hours_max=n/a"
                    print "longest_day_location=n/a\nshortest_day_location=n/a"
                }
                for (s in status) printf "status_%s=%d\n", s, status[s]
                printf "latest_lookup_date=%s\nlatest_lookup_location=%s\n", (latest == "" ? "n/a" : latest), (latestloc == "" ? "n/a" : latestloc)
            }' "${CORE_FILES[@]}" | sort
    fi
} > "$TMP"

# pipeline runs
if [ -s "$RUNS_CSV" ]; then
    awk -F, '
        FNR == 1 { next }                                # header: time,run_id,result,...
        NF >= 5 {
            n++
            if ($3 == "OK") { ok++; lastok = $1 }
            else if ($3 == "DEGRADED") deg++
            else if ($3 == "FAIL") fail++
            if ($5 ~ /^[0-9]+$/) { dsum += $5; dn++ }
        }
        END {
            printf "runs_total=%d\nruns_ok=%d\nruns_degraded=%d\nruns_fail=%d\n", n, ok, deg, fail
            printf "runs_avg_duration_s=%s\n", (dn > 0 ? sprintf("%.1f", dsum / dn) : "n/a")
            printf "last_ok_time=%s\n", (lastok == "" ? "n/a" : lastok)
        }' "$RUNS_CSV" >> "$TMP"
else
    log WARN "no runs.csv yet, writing empty run stats"
    printf 'runs_total=0\nruns_ok=0\nruns_degraded=0\nruns_fail=0\nruns_avg_duration_s=n/a\nlast_ok_time=n/a\n' >> "$TMP"
fi

# publish atomically
chmod 664 "$TMP" 2>/dev/null
if ! mv -f "$TMP" "$OUT_FILE"; then
    log ERROR "cannot write $OUT_FILE"
    exit 4
fi
trap - EXIT

log INFO "stats written: $OUT_FILE ($(wc -l < "$OUT_FILE") keys, ${#CORE_FILES[@]} day file(s))"
exit 0
