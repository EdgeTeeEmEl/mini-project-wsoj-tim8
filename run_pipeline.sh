#!/bin/bash
# run_pipeline.sh - runs the whole pipeline ONCE: fetch -> transform -> optional stages.
# This is the single command that cron calls.
#
# usage: ./run_pipeline.sh                              defaults from config/pipeline.conf
#        ./run_pipeline.sh <label> <lat> <lng> <timezone>
#
# stages : 1 check_fetch_api.sh (network check + fetch)   required
#          2 transformscript.sh                                 required
#          3 every script in OPTIONAL_STAGES (config)     optional: a missing script is
#            skipped, a failing one marks the run DEGRADED
# writes : logs/pipeline.log      one line per stage + one summary line per run
#          logs/last_run.status   key=value file for the dashboard health panel
#          logs/runs.csv          one row per run (execution history)

set -u
set -o pipefail
umask 002   # group-writable files, so cron user and web (CGI) user can share the folders
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"   # cron has a minimal PATH

SCRIPT="run_pipeline.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${BASE_DIR:-$HOME/minipro_pipeline}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config/pipeline.conf}"
export BASE_DIR LOG_FILE    # every stage uses the same project folder and the same log

FETCH_SCRIPT="check_fetch_api.sh"
TRANSFORM_SCRIPT="transformscript.sh"
STATUS_FILE="$BASE_DIR/logs/last_run.status"
RUNS_CSV="$BASE_DIR/logs/runs.csv"
LOCK_FILE="$BASE_DIR/logs/.run_pipeline.lock"

log() {   # log LEVEL MESSAGE -> log file + stderr
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
    printf '%s [%s] %s: %s\n' "$(date '+%F %T')" "$1" "$SCRIPT" "$2" >> "$LOG_FILE" 2>/dev/null
    printf '%s: %s\n' "$1" "$2" >&2
}

die() {   # die EXIT_CODE MESSAGE   (only before the run has started)
    log ERROR "$2"
    exit "$1"
}

# 1. config and arguments
USAGE="usage: $0 | $0 <label> <lat> <lng> <timezone>"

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

label_re='^[A-Za-z0-9 _.-]{1,60}$'
[[ ${LOCATION_NAME:-} =~ $label_re ]] || die 1 "location label is missing or has invalid characters: ${LOCATION_NAME:-<unset>}"
[ -n "${LAT:-}" ] && [ -n "${LNG:-}" ] && [ -n "${TZNAME:-}" ] || die 1 "LAT, LNG and TZNAME must be set (config or arguments)"

OPTIONAL_STAGES="${OPTIONAL_STAGES:-}"
read -ra STAGES <<< "$OPTIONAL_STAGES"

mkdir -p "$BASE_DIR/logs" || die 1 "cannot create $BASE_DIR/logs"

# 2. lock: only one run at a time
command -v flock > /dev/null 2>&1 || die 1 "required tool not installed: flock"
exec 9> "$LOCK_FILE" || die 1 "cannot open lock file: $LOCK_FILE"
if ! flock -n 9; then
    log INFO "another run is still active, exiting (lock: $LOCK_FILE)"
    exit 12
fi

# 3. helpers
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
START_TIME="$(date '+%F %T')"
SECONDS=0
STAGE_OUT=""
STAGE_RC=0
RAW_FILE=""
CORE_CSV=""

resource_log() {   # resource_log LABEL -> teammate's log_resources.sh, if it exists
    if [ -x "$SCRIPT_DIR/log_resources.sh" ]; then
        "$SCRIPT_DIR/log_resources.sh" "$1" > /dev/null 2>&1 < /dev/null \
            || log WARN "run $RUN_ID log_resources.sh $1 exited with $?"
    else
        log WARN "run $RUN_ID log_resources.sh not found, resource usage not logged"
    fi
}

run_stage() {   # run_stage NAME COMMAND [ARGS...] -> sets STAGE_OUT (stdout) and STAGE_RC
    local name="$1" t0=$SECONDS dur
    shift
    STAGE_OUT=$("$@" < /dev/null)
    STAGE_RC=$?
    dur=$((SECONDS - t0))
    if [ "$STAGE_RC" -eq 0 ]; then
        log INFO "run $RUN_ID stage=$name result=OK duration=${dur}s"
    else
        log ERROR "run $RUN_ID stage=$name result=FAIL exit=$STAGE_RC duration=${dur}s"
    fi
}

finish() {   # finish RESULT FAILED_STAGE FAILED_EXIT EXIT_CODE
    local result="$1" failed="$2" failed_rc="$3" code="$4" dur tmp
    resource_log end
    dur=$SECONDS
    log INFO "run $RUN_ID finished result=$result failed_stage=${failed:--} duration=${dur}s"

    # status file for the dashboard: written to a temp file, then renamed (never half-written)
    if tmp=$(mktemp "$BASE_DIR/logs/.last_run.XXXXXX" 2>/dev/null); then
        {
            printf 'time=%s\n' "$(date '+%F %T')"
            printf 'run_id=%s\n' "$RUN_ID"
            printf 'result=%s\n' "$result"
            printf 'failed_stage=%s\n' "$failed"
            printf 'failed_exit=%s\n' "$failed_rc"
            printf 'duration_s=%s\n' "$dur"
            printf 'location=%s\n' "$LOCATION_NAME"
            printf 'raw_file=%s\n' "$RAW_FILE"
            printf 'core_csv=%s\n' "$CORE_CSV"
        } > "$tmp"
        chmod 664 "$tmp" && mv "$tmp" "$STATUS_FILE" || { rm -f "$tmp"; log WARN "could not write $STATUS_FILE"; }
    else
        log WARN "could not create a temporary file for $STATUS_FILE"
    fi

    # execution history (safe to append: the run lock serializes writers)
    [ -s "$RUNS_CSV" ] || printf 'time,run_id,result,failed_stage,duration_s,location\n' >> "$RUNS_CSV" 2>/dev/null
    printf '%s,%s,%s,%s,%s,%s\n' "$START_TIME" "$RUN_ID" "$result" "$failed" "$dur" "$LOCATION_NAME" \
        >> "$RUNS_CSV" 2>/dev/null || log WARN "could not append to $RUNS_CSV"

    exit "$code"
}

# 4. The run.
log INFO "run $RUN_ID started for $LOCATION_NAME lat=$LAT lng=$LNG tz=$TZNAME"
resource_log start

# stage: network check + fetch (required)
run_stage fetch "$SCRIPT_DIR/$FETCH_SCRIPT" "$LOCATION_NAME" "$LAT" "$LNG" "$TZNAME"
[ "$STAGE_RC" -eq 0 ] || finish FAIL fetch "$STAGE_RC" 10
RAW_FILE=$(printf '%s\n' "$STAGE_OUT" | tail -n 1)
if [ ! -f "$RAW_FILE" ]; then
    log ERROR "run $RUN_ID stage=fetch reported success but no raw file was found: '$RAW_FILE'"
    RAW_FILE=""
    finish FAIL fetch 0 10
fi

# stage: transform (required)
run_stage transform "$SCRIPT_DIR/$TRANSFORM_SCRIPT" "$RAW_FILE" "$LOCATION_NAME" "$LAT" "$LNG"
[ "$STAGE_RC" -eq 0 ] || finish FAIL transform "$STAGE_RC" 11
CORE_CSV=$(printf '%s\n' "$STAGE_OUT" | sed -n 1p)

# optional stages (collect_logs.sh, stats.sh, gen_dashboard.sh, ...)
RESULT="OK"
FIRST_FAILED=""
FIRST_FAILED_RC=""
stage_re='^[A-Za-z0-9_.-]+$'
for stage in "${STAGES[@]}"; do
    stage_name="${stage%.sh}"
    if ! [[ $stage =~ $stage_re ]]; then
        log WARN "run $RUN_ID optional stage name ignored (invalid characters): $stage"
        continue
    fi
    if [ -x "$SCRIPT_DIR/$stage" ]; then
        run_stage "$stage_name" "$SCRIPT_DIR/$stage"
        if [ "$STAGE_RC" -ne 0 ]; then
            RESULT="DEGRADED"
            if [ -z "$FIRST_FAILED" ]; then
                FIRST_FAILED="$stage_name"
                FIRST_FAILED_RC="$STAGE_RC"
            fi
        fi
    else
        log INFO "run $RUN_ID stage=$stage_name skipped (script not found or not executable)"
    fi
done

finish "$RESULT" "$FIRST_FAILED" "$FIRST_FAILED_RC" 0
