#!/bin/bash

set -u
set -o pipefail
umask 002

SCRIPT="log_resources.sh"
BASE_DIR="${BASE_DIR:-$HOME/minipro_pipeline}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"
RESOURCE_LOG="$BASE_DIR/logs/resources.log"

mkdir -p "$BASE_DIR/logs"

log() {
    local level="$1"
    local message="$2"
    local timestamp

    timestamp=$(date '+%Y-%m-%d %H:%M:%S')

    printf '%s [%s] log_resources.sh: %s\n' \
        "$timestamp" "$level" "$message" >> "$LOG_FILE"

    printf '%s [%s] log_resources.sh: %s\n' \
        "$timestamp" "$level" "$message" >&2
}

label="${1:-manual}"

if [[ ! "$label" =~ ^[A-Za-z0-9_.-]{1,40}$ ]]; then
    log WARN "Invalid label"
    exit 0
fi

timestamp=$(date '+%Y-%m-%d %H:%M:%S')
load=$(awk '{print $1}' /proc/loadavg)
memory=$(free -m | awk '/^Mem:/ {print $3 "/" $2}')
disk=$(df -P "$BASE_DIR" | awk 'NR==2 {print $5}')
processes=$(ps -e --no-headers | wc -l)
top=$(top -b -n 1 2> /dev/null | head -n 12)

printf '%s,%s,%s,%s,%s,%s,%s\n' \
    "$timestamp" "$label" "$load" "$memory" "$disk" "$processes" "$top" \
    >> "$RESOURCE_LOG" || log WARN "Cannot write resource log"

exit 0
