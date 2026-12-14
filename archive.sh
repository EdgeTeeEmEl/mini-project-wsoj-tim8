#!/bin/bash
# archive.sh - compress old dated folders with tar + gzip.
#
# usage  : ./archive.sh [--days N] [--dry-run]
#          --days N    archive folders whose date is older than N days (default ARCHIVE_DAYS, 7)
#          --dry-run   only say what would happen
# makes  : data/archive/raw_<day>.tar.gz and data/archive/clean_<day>.tar.gz
# raw    : after the archive is verified (tar -tzf), the raw folder is removed
# clean  : archived too, but the folder is KEPT (stats.sh and the backup still read it)
# running it again is safe: an existing archive is not rebuilt.
#
# exit codes: 0 ok (also when there is nothing to archive)   1 bad arguments
#             4 at least one archive failed or could not be verified (the others still run)
#             5 another archive run is active

set -u
set -o pipefail
umask 002
export LC_ALL=C
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT="archive.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${BASE_DIR:-$SCRIPT_DIR}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config/pipeline.conf}"
# shellcheck disable=SC1090
[ -f "$CONFIG_FILE" ] && . "$CONFIG_FILE"
DAYS="${ARCHIVE_DAYS:-7}"
DRY=0

log() {   # log LEVEL MESSAGE -> log file + stderr
    mkdir -p "$(dirname "$LOG_FILE")" 2> /dev/null
    printf '%s [%s] %s: %s\n' "$(date '+%F %T')" "$1" "$SCRIPT" "$2" >> "$LOG_FILE" 2> /dev/null
    printf '%s: %s\n' "$1" "$2" >&2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY=1; shift ;;
        --days)    [ $# -ge 2 ] || { log ERROR "--days needs a number"; exit 1; }; DAYS="$2"; shift 2 ;;
        *)         log ERROR "usage: archive.sh [--days N] [--dry-run]"; exit 1 ;;
    esac
done
[[ $DAYS =~ ^[0-9]{1,4}$ ]] || { log ERROR "--days must be a whole number"; exit 1; }

mkdir -p "$BASE_DIR/logs" "$BASE_DIR/data/archive" 2> /dev/null
exec 9> "$BASE_DIR/logs/.archive.lock"
flock -n 9 || { log WARN "another archive run is active"; exit 5; }

CUTOFF=$(date -d "$DAYS days ago" +%F)         # folders with an earlier date are "old"
ARCHIVE_DIR="$BASE_DIR/data/archive"
FAILED=0; MADE=0; REMOVED=0

archive_one() {   # archive_one KIND DAY   (KIND = raw | clean)
    local kind="$1" day="$2" src="$BASE_DIR/data/$1" out tmp
    out="$ARCHIVE_DIR/${kind}_${day}.tar.gz"
    if [ "$DRY" -eq 1 ]; then
        echo "   [dry-run] $kind/$day -> $(basename "$out")$([ "$kind" = raw ] && echo ' (then remove the raw folder)')"
        return 0
    fi
    if [ ! -f "$out" ]; then
        tmp=$(mktemp "$ARCHIVE_DIR/.${kind}_${day}.XXXXXX") || { log ERROR "cannot write into $ARCHIVE_DIR"; FAILED=1; return 1; }
        if tar -czf "$tmp" -C "$src" "$day" 2> /dev/null && tar -tzf "$tmp" > /dev/null 2>&1; then
            chmod 664 "$tmp"; mv -f "$tmp" "$out"; MADE=$((MADE + 1))
            log INFO "archived $kind/$day -> $(basename "$out") ($(du -h "$out" | cut -f1))"
        else
            rm -f "$tmp"; log ERROR "could not create or verify the archive of $kind/$day"; FAILED=1; return 1
        fi
    fi
    # remove the raw folder only when the archive exists AND lists correctly
    if ! tar -tzf "$out" > /dev/null 2>&1; then
        log ERROR "$(basename "$out") exists but is damaged: not trusting it, $kind/$day is kept (delete the archive file to rebuild it)"
        FAILED=1; return 1
    fi
    if [ "$kind" = raw ]; then
        rm -rf -- "${src:?}/${day:?}" && REMOVED=$((REMOVED + 1)) && log INFO "removed raw/$day (kept in $(basename "$out"))"
    fi
}

[ -t 2 ] && echo "I'll enter the edge of the world, where someone could be joining me" >&2      # terminal only
COUNT=0
for kind in raw clean; do
    for d in "$BASE_DIR/data/$kind"/*/; do
        [ -d "$d" ] || continue
        day=$(basename "$d")
        [[ $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
        [[ $day < $CUTOFF ]] || continue
        COUNT=$((COUNT + 1))
        archive_one "$kind" "$day"
    done
done

if [ "$DRY" -eq 1 ]; then echo "dry run: $COUNT folder(s) older than $CUTOFF"; exit 0; fi
log INFO "archive finished:  cutoff=$CUTOFF candidates=$COUNT archives_made=$MADE raw_folders_removed=$REMOVED failed=$FAILED"
[ "$FAILED" -eq 0 ] || exit 4
exit 0
