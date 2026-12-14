#!/bin/bash
# lookuptimes.cgi - thin CGI wrapper. It runs as www-data under Apache and does only three things:
#   1. checks the request: GET /cgi-bin/lookup.cgi?lat=<number>&lng=<number>
#   2. asks the dedicated "pipeline" user to do the work, through ONE sudo rule
#   3. returns the worker's JSON with a matching HTTP status
# www-data never reads the project's scripts or writes to its data folders.
#
# install (as root):   cp lookup.cgi /usr/lib/cgi-bin/lookup.cgi && chmod 755 /usr/lib/cgi-bin/lookuptimes.cgi
# sudoers (as root, with: visudo -f /etc/sudoers.d/minipro):
#   www-data ALL=(pipeline) NOPASSWD: /home/pipeline/minipro_pipeline/lookuptimes_worker.sh
# Keep WORKER below identical to the path in that sudoers line.

set -u
export PATH="/usr/local/bin:/usr/bin:/bin"

WORKER="/home/pipeline/minipro_pipeline/lookuptimes_worker.sh"

respond() {   # respond "STATUS LINE" "JSON BODY"
    printf 'Status: %s\r\n' "$1"
    printf 'Content-Type: application/json\r\n'
    printf 'Cache-Control: no-store\r\n'
    printf '\r\n'
    printf '%s\n' "$2"
}

bad() {   # bad "message" -> HTTP 400 with a fixed message (never echoes user input)
    respond "400 Bad Request" "{\"ok\":false,\"error\":\"$1\"}"
    exit 0
}

# 1. check the request
if [ "${REQUEST_METHOD:-GET}" != "GET" ]; then
    respond "405 Method Not Allowed" '{"ok":false,"error":"only GET is allowed"}'
    exit 0
fi

QS="${QUERY_STRING:-}"
[ "${#QS}" -le 80 ] || bad "query string too long"

LAT=""
LNG=""
IFS='&' read -ra PAIRS <<< "$QS"
for pair in "${PAIRS[@]}"; do
    case "$pair" in
        lat=*) [ -z "$LAT" ] || bad "lat given more than once"; LAT="${pair#lat=}" ;;
        lng=*) [ -z "$LNG" ] || bad "lng given more than once"; LNG="${pair#lng=}" ;;
        *)     bad "unexpected parameter, use ?lat=..&lng=.." ;;
    esac
done

num_re='^-?[0-9]{1,3}(\.[0-9]{1,10})?$'
[[ $LAT =~ $num_re ]] || bad "lat must be a number between -90 and 90"
[[ $LNG =~ $num_re ]] || bad "lng must be a number between -180 and 180"
awk -v v="$LAT" 'BEGIN { exit !(v >= -90 && v <= 90) }'   || bad "lat must be between -90 and 90"
awk -v v="$LNG" 'BEGIN { exit !(v >= -180 && v <= 180) }' || bad "lng must be between -180 and 180"

# 2. hand over to the pipeline user
OUT=$(timeout 75 sudo -n -u pipeline "$WORKER" "$LAT" "$LNG" 2> /dev/null)
RC=$?

# 3. answer
if [ "$RC" -eq 124 ]; then
    respond "504 Gateway Timeout" '{"ok":false,"error":"the lookup took too long"}'
    exit 0
fi

# the worker always prints a JSON object; anything else means it did not run (for example sudo refused)
if ! printf '%s' "$OUT" | jq -e 'type == "object" and has("ok")' > /dev/null 2>&1; then
    respond "500 Internal Server Error" '{"ok":false,"error":"the lookup service is not available"}'
    exit 0
fi

case "$RC" in
    0)  respond "200 OK" "$OUT" ;;
    20) respond "400 Bad Request" "$OUT" ;;
    21) respond "503 Service Unavailable" "$OUT" ;;
    22) respond "502 Bad Gateway" "$OUT" ;;
    *)  respond "500 Internal Server Error" "$OUT" ;;
esac
exit 0
