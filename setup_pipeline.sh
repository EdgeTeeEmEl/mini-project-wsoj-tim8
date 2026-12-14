#!/bin/bash
# setup_pipeline.sh - one-time machine setup for demo VM. Run it as ROOT.
#
# usage  : su -c './setup_pipeline.sh --dry-run'    show what would change, change nothing
#          su -c './setup_pipeline.sh'              do it (safe to run again: every step checks first)
#
# setup steps (this is the "only the pipeline user may run scripts and write data" rule):
#   1. users: "pipeline" (runs everything) and "minibackup" (receives the backup; Debian already
#      has a system user called "backup", so that name is not reused); pipeline joins group
#      "adm" so it can READ Apache's access log
#   2. project: pipeline's own clone of the Git repo in /home/pipeline/minipro_pipeline,
#      mode 750 (nobody else can read, run or write), data/ and logs/ owned by pipeline
#   3. web folder: the dashboard folder under Apache's document root, owned by pipeline
#   4. config/local.conf: this machine's paths (WEB_ROOT, backup target ...), kept out of Git
#   5. sudoers: ONE rule, so Apache's user (www-data) may run ONLY the lookup worker as pipeline
#   6. CGI: installs lookuptimes.cgi into /usr/lib/cgi-bin (only root can do this)
#   7. backup key: SSH key for pipeline -> minibackup@localhost (for rsync in backup.sh)
#   8. checks: proves the permission rules work and prints OK / FAIL for each
#
# it never touches /home/noordin (your own clone); it makes a separate clone for pipeline.

set -u
set -o pipefail
export LC_ALL=C
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# ======================= editable field for future-proof =======================
PIPE_USER="${PIPE_USER:-pipeline}"
BACKUP_USER="${BACKUP_USER:-minibackup}"
REPO_URL="${REPO_URL:-https://github.com/EdgeTeeEmEl/mini-project-wsoj-tim8.git}"
BRANCH="${BRANCH:-dev}"                                  # branch pipeline clones (main after the freeze)
PROJECT_DIR="${PROJECT_DIR:-/home/$PIPE_USER/minipro_pipeline}"
WEB_DIR="${WEB_DIR:-/var/www/webhtml/dashboard}"         # under Apache's real DocumentRoot
CGI_DIR="${CGI_DIR:-/usr/lib/cgi-bin}"
CGI_NAME="lookuptimes.cgi"
WORKER_NAME="lookuptimes_worker.sh"
SUDOERS_FILE="${SUDOERS_FILE:-/etc/sudoers.d/minipro}"
ACCESS_LOG="${ACCESS_LOG:-/var/log/apache2/access.log}"
# ====================================================================

DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1
FAILS=0
NEED_RELOAD=0

step() { printf '\n== %s\n' "$*"; }
ok()   { printf '   OK    %s\n' "$*"; }
warn() { printf '   WARN  %s\n' "$*"; }
bad()  { printf '   FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }
run()  {   # run COMMAND... -> executes it (or only prints it with --dry-run); failure counts as FAIL
    if [ "$DRY" -eq 1 ]; then printf '   [dry-run] %s\n' "$*"; return 0; fi
    "$@" || { bad "command failed: $*"; return 1; }
}
as_pipe() { runuser -u "$PIPE_USER" -- "$@"; }

[ "$DRY" -eq 1 ] && echo "DRY RUN: nothing will be changed."

# 0. start it up matey
[ "$(id -u)" -eq 0 ] || { echo "Run this as root:  su -c './setup_pipeline.sh'"; exit 2; }
MISSING=""
for t in git rsync ssh ssh-keygen visudo runuser install adduser usermod a2enmod apache2ctl curl jq; do
    command -v "$t" > /dev/null 2>&1 || MISSING="$MISSING $t"
done
[ -x /usr/sbin/sshd ] || MISSING="$MISSING sshd"
if [ -n "$MISSING" ]; then
    echo "Missing tools:$MISSING"
    echo "Install them first:  apt install git rsync openssh-client openssh-server sudo apache2 curl jq adduser"
    exit 2
fi

# 1. users
step "1. users and groups"
for u in "$PIPE_USER" "$BACKUP_USER"; do
    if id "$u" > /dev/null 2>&1; then ok "user $u exists"
    else run adduser --disabled-password --gecos "" "$u" && ok "created user $u"; fi
done
if id -nG "$PIPE_USER" 2> /dev/null | tr ' ' '\n' | grep -qx adm; then ok "$PIPE_USER is in group adm (can read Apache logs)"
else run usermod -aG adm "$PIPE_USER" && ok "added $PIPE_USER to group adm"; fi
PIPE_HOME=$(getent passwd "$PIPE_USER" | cut -d: -f6); PIPE_HOME="${PIPE_HOME:-/home/$PIPE_USER}"
BACKUP_HOME=$(getent passwd "$BACKUP_USER" | cut -d: -f6); BACKUP_HOME="${BACKUP_HOME:-/home/$BACKUP_USER}"

# 2. project clone + strict permissions
step "2. project folder $PROJECT_DIR"
if [ -d "$PROJECT_DIR/.git" ]; then
    run as_pipe git -C "$PROJECT_DIR" pull --ff-only && ok "clone exists, updated ($(as_pipe git -C "$PROJECT_DIR" branch --show-current 2> /dev/null))"
else
    run as_pipe git clone --branch "$BRANCH" "$REPO_URL" "$PROJECT_DIR" && ok "cloned branch $BRANCH"
fi
if [ -d "$PROJECT_DIR" ]; then
    for d in data/raw data/clean data/archive logs; do
        run install -d -m 750 "$PROJECT_DIR/$d"
    done
    run chown -R "$PIPE_USER:$PIPE_USER" "$PROJECT_DIR"      # after install -d: its parent (data/) is created as root
    run chmod -R o-rwx "$PROJECT_DIR"
    run chmod 750 "$PROJECT_DIR"
    for f in "$PROJECT_DIR"/*.sh "$PROJECT_DIR"/hooks/*; do
        [ -f "$f" ] && run chmod u+x "$f"
    done
    ok "owner $PIPE_USER, mode 750, scripts executable by the owner only"
else
    [ "$DRY" -eq 1 ] && warn "project folder does not exist yet (dry run)" || bad "project folder $PROJECT_DIR does not exist"
fi

# 3. web folder
step "3. dashboard folder $WEB_DIR"
if [ -d "$(dirname "$WEB_DIR")" ]; then
    run install -d -o "$PIPE_USER" -g "$PIPE_USER" -m 755 "$WEB_DIR"
    [ -d "$WEB_DIR" ] && [ "$DRY" -eq 0 ] && {
        chown -R "$PIPE_USER:$PIPE_USER" "$WEB_DIR"
        find "$WEB_DIR" -type d -exec chmod 755 {} +
        find "$WEB_DIR" -type f -exec chmod 644 {} +
    }
    ok "owned by $PIPE_USER, readable by Apache (755/644)"
else
    bad "$(dirname "$WEB_DIR") does not exist: is that really Apache's DocumentRoot?"
fi

# 4. machine-specific config
step "4. config/local.conf (this machine only, not in Git)"
LOCAL_CONF="$PROJECT_DIR/config/local.conf"
if [ -f "$PROJECT_DIR/config/pipeline.conf" ] && ! grep -q 'local\.conf' "$PROJECT_DIR/config/pipeline.conf"; then
    bad "config/pipeline.conf in the clone does not load local.conf yet: merge feature/setup into $BRANCH, push, then run again"
fi
if [ -f "$LOCAL_CONF" ]; then
    ok "local.conf exists, left unchanged"
elif [ -d "$PROJECT_DIR/config" ]; then
    if [ "$DRY" -eq 1 ]; then echo "   [dry-run] write $LOCAL_CONF"
    else
        cat > "$LOCAL_CONF" <<EOF
# config/local.conf - settings for THIS machine. Not in Git (see .gitignore).
WEB_ROOT="$WEB_DIR"
DEPLOY_DIR="$WEB_DIR"
BACKUP_TARGET="$BACKUP_USER@localhost:$BACKUP_HOME/minipro/"
BACKUP_KEY="$PIPE_HOME/.ssh/id_ed25519_backup"
ACCESS_LOG="$ACCESS_LOG"
EOF
        chown "$PIPE_USER:$PIPE_USER" "$LOCAL_CONF"; chmod 640 "$LOCAL_CONF"
        ok "wrote $LOCAL_CONF"
    fi
elif [ "$DRY" -eq 0 ]; then
    bad "$PROJECT_DIR/config not found: the clone is missing or incomplete"
fi

# 5. sudoers
step "5. sudoers rule for the lookup worker"
RULE="www-data ALL=($PIPE_USER) NOPASSWD: $PROJECT_DIR/$WORKER_NAME"
TMP_SUDO=$(mktemp)
printf '# www-data (Apache CGI) may run ONLY the lookup worker, and only as %s\n%s\n' "$PIPE_USER" "$RULE" > "$TMP_SUDO"
if ! visudo -cf "$TMP_SUDO" > /dev/null 2>&1; then
    bad "generated sudoers rule is invalid, not installed"
elif cmp -s "$TMP_SUDO" "$SUDOERS_FILE" 2> /dev/null; then
    ok "rule already installed in $SUDOERS_FILE"
else
    run install -m 440 -o root -g root "$TMP_SUDO" "$SUDOERS_FILE" && ok "installed $SUDOERS_FILE"
fi
rm -f "$TMP_SUDO"

# 6. CGI
step "6. Apache CGI"
if apache2ctl -M 2> /dev/null | grep -qE 'cgid?_module'; then ok "a CGI module is loaded"
else run a2enmod cgid > /dev/null && NEED_RELOAD=1 && ok "enabled mod cgid"; fi
if [ -e /etc/apache2/conf-enabled/serve-cgi-bin.conf ]; then ok "serve-cgi-bin is enabled"
else run a2enconf serve-cgi-bin > /dev/null && NEED_RELOAD=1 && ok "enabled serve-cgi-bin"; fi
SRC_CGI="$PROJECT_DIR/$CGI_NAME"
if [ ! -f "$SRC_CGI" ]; then
    [ "$DRY" -eq 1 ] && warn "$CGI_NAME not in the clone yet (dry run)" || bad "$SRC_CGI not found: merge feature/lookup into $BRANCH?"
elif ! grep -qxF "WORKER=\"$PROJECT_DIR/$WORKER_NAME\"" "$SRC_CGI"; then
    bad "the WORKER= line in $CGI_NAME must be exactly: WORKER=\"$PROJECT_DIR/$WORKER_NAME\" (edit it in your repo, commit, pull, run again)"
elif cmp -s "$SRC_CGI" "$CGI_DIR/$CGI_NAME" 2> /dev/null; then
    ok "$CGI_DIR/$CGI_NAME is up to date"
else
    run install -m 755 -o root -g root "$SRC_CGI" "$CGI_DIR/$CGI_NAME" && ok "installed $CGI_DIR/$CGI_NAME"
fi
if [ "$NEED_RELOAD" -eq 1 ] && [ "$DRY" -eq 0 ]; then
    systemctl reload apache2 2> /dev/null || apache2ctl graceful 2> /dev/null || warn "could not reload Apache: reload it by hand"
fi

# 7. backup key
step "7. SSH key for the backup (pipeline -> $BACKUP_USER@localhost)"
if ! { systemctl is-active --quiet ssh 2> /dev/null || pgrep -x sshd > /dev/null 2>&1; }; then
    warn "the SSH server is not running (systemctl enable --now ssh): backup key setup skipped, run this script again afterwards"
else
    KEY="$PIPE_HOME/.ssh/id_ed25519_backup"
    run install -d -o "$PIPE_USER" -g "$PIPE_USER" -m 700 "$PIPE_HOME/.ssh"
    [ -f "$KEY" ] || run as_pipe ssh-keygen -q -t ed25519 -N "" -C "pipeline backup key" -f "$KEY"
    run install -d -o "$BACKUP_USER" -g "$BACKUP_USER" -m 700 "$BACKUP_HOME/.ssh"
    run install -d -o "$BACKUP_USER" -g "$BACKUP_USER" -m 755 "$BACKUP_HOME/minipro"
    if [ -f "$KEY.pub" ]; then
        AUTH="$BACKUP_HOME/.ssh/authorized_keys"
        PUB=$(cut -d' ' -f1,2 "$KEY.pub")
        if grep -qF "$PUB" "$AUTH" 2> /dev/null; then ok "public key already authorized"
        elif [ "$DRY" -eq 0 ]; then
            printf 'from="127.0.0.1,::1",restrict %s\n' "$(cat "$KEY.pub")" >> "$AUTH"
            chown "$BACKUP_USER:$BACKUP_USER" "$AUTH"; chmod 600 "$AUTH"
            ok "authorized the key (only from localhost, no shell extras)"
        fi
        if as_pipe ssh-keygen -F localhost -f "$PIPE_HOME/.ssh/known_hosts" > /dev/null 2>&1; then ok "localhost already in known_hosts"
        elif [ "$DRY" -eq 0 ]; then
            as_pipe sh -c "ssh-keyscan -H localhost >> '$PIPE_HOME/.ssh/known_hosts' 2>/dev/null" && ok "recorded the host key of localhost"
        fi
    fi
fi

# 8. proof
if [ "$DRY" -eq 1 ]; then
    echo; echo "Dry run finished. Problems already visible: $FAILS"
    [ "$FAILS" -eq 0 ] && exit 0 || exit 1
fi

step "8. checks"
W="$PROJECT_DIR"
if runuser -u www-data -- test -r "$W/data" 2> /dev/null; then bad "www-data CAN read the project data (should be blocked)"
else ok "www-data cannot read the project data"; fi
if runuser -u www-data -- test -w "$W/data" 2> /dev/null; then bad "www-data CAN write to data/ (should be blocked)"
else ok "www-data cannot write to data/"; fi
if runuser -u "$BACKUP_USER" -- test -x "$W/run_pipeline.sh" 2> /dev/null; then bad "user $BACKUP_USER CAN run pipeline scripts (should be blocked)"
else ok "other users cannot run the pipeline scripts"; fi
if as_pipe touch "$W/data/.write_test" 2> /dev/null && as_pipe rm -f "$W/data/.write_test"; then ok "$PIPE_USER can write to data/"
else bad "$PIPE_USER cannot write to data/"; fi
if as_pipe test -x "$W/run_pipeline.sh" 2> /dev/null; then ok "$PIPE_USER can run the scripts"
else bad "$PIPE_USER cannot run run_pipeline.sh"; fi

OUT=$(runuser -u www-data -- sudo -n -u "$PIPE_USER" "$W/$WORKER_NAME" 2> /dev/null); RC=$?
if [ "$RC" -eq 20 ] && printf '%s' "$OUT" | jq -e '.ok == false' > /dev/null 2>&1; then
    ok "sudo rule works: www-data reaches the worker as $PIPE_USER (it answered 'usage', exit 20)"
else bad "sudo rule does not work (exit $RC); check $SUDOERS_FILE and the worker path"; fi
if runuser -u www-data -- sudo -n -u "$PIPE_USER" /bin/true > /dev/null 2>&1; then
    bad "www-data may run OTHER commands as $PIPE_USER (the rule is too wide)"
else ok "www-data may run nothing else as $PIPE_USER"; fi

if [ -x "$CGI_DIR/$CGI_NAME" ]; then
    CGI_OUT=$(env REQUEST_METHOD=GET QUERY_STRING='lat=-7.2575&lng=112.7521' runuser -u www-data -- "$CGI_DIR/$CGI_NAME" 2> /dev/null)
    CODE=$(printf '%s' "$CGI_OUT" | head -n 1 | tr -d '\r' | cut -d' ' -f2)
    case "$CODE" in
        200)         ok "CGI test: HTTP 200 with sun times" ;;
        502|503|504) warn "CGI chain works but the API is not reachable right now (HTTP $CODE): check the internet" ;;
        *)           bad "CGI test returned HTTP ${CODE:-none}: $(printf '%s' "$CGI_OUT" | tail -n 1 | cut -c1-120)" ;;
    esac
fi
if curl -s -o /dev/null -w '%{http_code}' "http://localhost/cgi-bin/$CGI_NAME?lat=1&lng=abc" 2> /dev/null | grep -qx 400; then
    ok "Apache serves /cgi-bin/$CGI_NAME (bad input answered 400)"
else warn "Apache did not answer /cgi-bin/$CGI_NAME with 400: check that Apache is running and CGI is enabled"; fi

if [ -f "$PIPE_HOME/.ssh/id_ed25519_backup" ]; then
    if as_pipe ssh -i "$PIPE_HOME/.ssh/id_ed25519_backup" -o BatchMode=yes -o ConnectTimeout=10 "$BACKUP_USER@localhost" true 2> /dev/null; then
        ok "key login works: $PIPE_USER -> $BACKUP_USER@localhost"
    else bad "key login $PIPE_USER -> $BACKUP_USER@localhost failed"; fi
fi

echo
if [ "$FAILS" -eq 0 ]; then echo "Setup finished: all checks passed."; exit 0
else echo "Setup finished with $FAILS problem(s): read the FAIL lines above."; exit 1; fi
