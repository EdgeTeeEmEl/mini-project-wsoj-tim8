#!/usr/bin/env bash
#
# backup.sh
# Backup data/clean/ to the configured remote target using rsync.
#
# Exit codes:
# 0 = success
# 1 = invalid configuration
# 2 = rsync/SSH transfer failed
# 3 = backup target not reachable or not writable
#
set -u
set -o pipefail
umask 002

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${BASE_DIR:-$SCRIPT_DIR}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"

if [[ ! -f "$BASE_DIR/config/pipeline.conf" ]]; then
    printf 'ERROR: config/pipeline.conf tidak ditemukan\n' >&2
    exit 1
fi

. "$BASE_DIR/config/pipeline.conf"

BACKUP_TARGET="${BACKUP_TARGET:-backupuser@localhost:/home/backupuser/minipro/}"
BACKUP_KEY="${BACKUP_KEY:-/home/pipeline/.ssh/id_ed25519_backup}"

SOURCE_DIR="$BASE_DIR/data/clean/"

log() {
    local level="$1"
    shift
    printf '%s [%s] backup.sh: %s\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$*" |
        tee -a "$LOG_FILE" >&2
}

# Validate configuration
if [[ ! -d "$SOURCE_DIR" || ! -r "$SOURCE_DIR" ]]; then
    log ERROR "Source directory tidak tersedia: $SOURCE_DIR"
    exit 1
fi

if [[ ! -r "$BACKUP_KEY" ]]; then
    log ERROR "Backup key tidak tersedia atau tidak dapat dibaca"
    exit 1
fi

if [[ "$BACKUP_TARGET" != *:* ]]; then
    log ERROR "Format BACKUP_TARGET tidak valid"
    exit 1
fi

REMOTE_HOST="${BACKUP_TARGET%%:*}"
REMOTE_PATH="${BACKUP_TARGET#*:}"

if [[ -z "$REMOTE_HOST" || -z "$REMOTE_PATH" ]]; then
    log ERROR "Konfigurasi target tidak lengkap"
    exit 1
fi

for cmd in rsync ssh flock find wc date; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        log ERROR "Perintah tidak tersedia: $cmd"
        exit 1
    fi
done

if [[ ! -d "$BASE_DIR/logs" ]]; then
    log ERROR "Direktori logs tidak tersedia"
    exit 1
fi

# Prevent simultaneous backup runs
exec 9>"$BASE_DIR/logs/backup.lock"
flock -x 9

START_TIME=$(date +%s)
FILE_COUNT=$(find "$SOURCE_DIR" -type f | wc -l)

log INFO "Backup dimulai"
log INFO "Jumlah file sumber: $FILE_COUNT"

# Check remote destination
if ! ssh -i "$BACKUP_KEY" \
    -o BatchMode=yes \
    -o ConnectTimeout=10 \
    "$REMOTE_HOST" \
    "test -d '$REMOTE_PATH' && test -w '$REMOTE_PATH'"; then

    log ERROR "Target backup tidak dapat dijangkau atau tidak dapat ditulisi"
    exit 3
fi

# Transfer files
if rsync -az --partial \
    -e "ssh -i $BACKUP_KEY -o BatchMode=yes -o ConnectTimeout=10" \
    "$SOURCE_DIR" "$BACKUP_TARGET"; then

    END_TIME=$(date +%s)
    DURATION=$((END_TIME - START_TIME))

    log INFO "Backup selesai"
    log INFO "Jumlah file: $FILE_COUNT"
    log INFO "Durasi: ${DURATION} detik"

    exit 0
else
    log ERROR "Rsync gagal melakukan transfer"
    exit 2
fi
