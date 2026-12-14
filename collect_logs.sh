#!/bin/bash
# collect_logs.sh
# Mengambil Apache access log dan mengubahnya menjadi CSV.
# Exit codes:
# 0 = berhasil
# 1 = argumen tanggal tidak valid
# 2 = Apache log tidak dapat dibaca
# 3 = gagal membuat direktori atau file

set -u
set -o pipefail
umask 002

BASE_DIR="${BASE_DIR:-$HOME/minipro_pipeline}"
APACHE_LOG="/var/log/apache2/access.log"
LOG_FILE="$BASE_DIR/logs/pipeline.log"

log() {
    local level="$1"
    shift
    echo "$(date '+%Y-%m-%d %H:%M:%S') [$level] collect_logs.sh: $*" >> "$LOG_FILE"
}

die() {
    log ERROR "$2"
    echo "ERROR: $2" >&2
    exit "$1"
}

mkdir -p "$BASE_DIR/logs" || exit 3

# Tanggal default adalah hari ini
DAY="${1:-$(date '+%Y-%m-%d')}"

# Validasi format tanggal
if [[ ! "$DAY" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] ||
   ! date -d "$DAY" >/dev/null 2>&1; then
    die 1 "Format tanggal tidak valid. Gunakan YYYY-MM-DD."
fi

# Periksa Apache log
if [[ ! -r "$APACHE_LOG" ]]; then
    die 2 "Tidak dapat membaca $APACHE_LOG"
fi

APACHE_DAY=$(LC_ALL=C date -d "$DAY" '+%d/%b/%Y')

RAW_DIR="$BASE_DIR/data/raw/$DAY"
CLEAN_DIR="$BASE_DIR/data/clean/$DAY"

RAW_FILE="$RAW_DIR/access_$DAY.log"
CSV_FILE="$CLEAN_DIR/access_$DAY.csv"
SUMMARY_FILE="$CLEAN_DIR/access_summary.txt"

mkdir -p "$RAW_DIR" "$CLEAN_DIR" || exit 3

# Ambil log sesuai tanggal
if ! grep -F "[$APACHE_DAY:" "$APACHE_LOG" > "$RAW_FILE"; then
    if [[ -s "$RAW_FILE" ]]; then
        die 3 "Gagal mengambil Apache log."
    fi
fi

# Ubah log Apache menjadi CSV
awk '
BEGIN {
    FS = " "
    OFS = ","
    print "ip,time,method,path,status,bytes"
}
{
    ip = $1
    time = substr($4, 2)
    method = $6
    gsub(/"/, "", method)
    path = $7
    status = $9
    bytes = $10

    if (ip != "" && method != "" && path != "" &&
        status != "" && bytes != "") {
        gsub(/,/, "%2C", path)
        print ip, time, method, path, status, bytes
    }
}
' "$RAW_FILE" > "$CSV_FILE" || die 3 "Gagal membuat CSV."

# Buat ringkasan
{
    echo "Apache Access Log Summary"
    echo "Date: $DAY"
    echo "Total requests: $(wc -l < "$RAW_FILE")"
    echo "HTTP status counts:"
    awk '{print $9}' "$RAW_FILE" | sort | uniq -c
} > "$SUMMARY_FILE" || die 3 "Gagal membuat summary."

if [[ ! -s "$RAW_FILE" ]]; then
    log WARN "Tidak ada aktivitas Apache pada $DAY."
else
    log INFO "Berhasil mengumpulkan log Apache untuk $DAY."
fi

echo "Pengumpulan log selesai."
echo "RAW: $RAW_FILE"
echo "CSV: $CSV_FILE"
echo "SUMMARY: $SUMMARY_FILE"

exit 0
