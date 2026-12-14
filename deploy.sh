#!/bin/bash
# deploy.sh - copy the web page (web/) to Apache's dashboard folder.
#
# usage  : ./deploy.sh
# copies : web/  ->  DEPLOY_DIR  (config/local.conf; default /var/www/webhtml/dashboard)
#          index.html and vendor/ (Leaflet). dashboard.html and downloads/ in that folder belong to
#          gen_dashboard.sh and are never touched. Nothing is deleted.
# checks : warns (does not fail) if /usr/lib/cgi-bin/lookuptimes.cgi differs from the repo copy:
#          only root can install it:  su -c 'install -m 755 lookuptimes.cgi /usr/lib/cgi-bin/'
#
# exit codes: 0 ok   1 web/ folder missing   4 copy failed (folder missing or not writable)
# bismillah

set -u
set -o pipefail
umask 022                       # Apache must be able to read what we copy
export LC_ALL=C
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT="deploy.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${BASE_DIR:-$SCRIPT_DIR}"
LOG_FILE="${LOG_FILE:-$BASE_DIR/logs/pipeline.log}"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config/pipeline.conf}"
# shellcheck disable=SC1090
[ -f "$CONFIG_FILE" ] && . "$CONFIG_FILE"
DEPLOY_DIR="${DEPLOY_DIR:-${WEB_ROOT:-/var/www/webhtml/dashboard}}"
CGI_INSTALLED="${CGI_INSTALLED:-/usr/lib/cgi-bin/lookuptimes.cgi}"

log() {   # log LEVEL MESSAGE -> log file + stderr
    mkdir -p "$(dirname "$LOG_FILE")" 2> /dev/null
    printf '%s [%s] %s: %s\n' "$(date '+%F %T')" "$1" "$SCRIPT" "$2" >> "$LOG_FILE" 2> /dev/null
    printf '%s: %s\n' "$1" "$2" >&2
}

[ -d "$BASE_DIR/web" ] || { log ERROR "$BASE_DIR/web does not exist"; exit 1; }
[ -d "$DEPLOY_DIR" ] && [ -w "$DEPLOY_DIR" ] || { log ERROR "$DEPLOY_DIR is missing or not writable for $(id -un) (setup_pipeline.sh creates it)"; exit 4; }

if rsync -rlt --chmod=D755,F644 "$BASE_DIR/web/" "$DEPLOY_DIR/" 2> /dev/null; then
    log INFO "deployed web/ to $DEPLOY_DIR ($(find "$BASE_DIR/web" -type f | wc -l) files)"
else
    log ERROR "copying web/ to $DEPLOY_DIR failed"
    exit 4
fi

if [ -f "$BASE_DIR/lookuptimes.cgi" ] && [ -f "$CGI_INSTALLED" ] && ! cmp -s "$BASE_DIR/lookuptimes.cgi" "$CGI_INSTALLED"; then
    log WARN "$CGI_INSTALLED differs from the repo copy: ask root to run:  install -m 755 $BASE_DIR/lookuptimes.cgi $CGI_INSTALLED"
fi
echo "I am surrounded by a thousand guns and warrior’s crying, 'They’re here!'"
echo "Now brace yourself!"
exit 0
