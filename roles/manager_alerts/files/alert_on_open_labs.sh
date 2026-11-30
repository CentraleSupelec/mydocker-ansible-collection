#!/usr/bin/env bash
# Mails when a running lab serves JupyterLab, VS Code or a VNC desktop without
# authentication. An open lab gives anyone who finds its port a shell as the
# student, which is how cryptominers get in.
#
# Runs on the swarm managers from root cron, installed by the
# centralesupelec.mydocker.manager_alerts role; only the leader scans, so a
# swarm with several managers mails once. State is per manager: a new leader
# mails again about labs still open. Every published TCP port of every
# running service is probed through the ingress on SCAN_HOST:
#   JupyterLab  /api/contents/ answers 200 with a directory listing
#   VS Code     / loads the workbench, not a login page (code-server, openvscode)
#   VNC         a websockify endpoint on /websockify offers RFB security type None
# A service:port:kind mails once, and again only after a successful probe found
# it closed. Not covered: labs reachable only through a reverse proxy hostname,
# Jupyter under a base URL, servers speaking TLS, raw VNC ports, websockify on
# another path, and VNC security types other than None (1).
#
# Settings come from $ALERT_ENV (a shell file the role writes) or the
# environment, which wins: ALERT_EMAIL (required), ADMIN_URL (optional, the
# admin pages of the platform, for links in the mail), PUSH_URL (optional,
# fetched after a complete run, for a heartbeat monitor), STATE_DIR.
#
# DRY_RUN=1 prints the mail instead of sending it and writes no state.
# Failures go to stderr, which cron mails to root on the host.
set -uo pipefail

# Low CPU and IO priority: the scan must not slow the labs it probes.
if [ -z "${RENICED:-}" ]; then
    exec nice -n 19 ionice -c3 env RENICED=1 "$0" "$@"
fi

env_email=${ALERT_EMAIL-}; env_admin=${ADMIN_URL-}; env_push=${PUSH_URL-}; env_state=${STATE_DIR-}
ALERT_ENV="${ALERT_ENV:-$(dirname "$0")/alerts.env}"
# shellcheck source=/dev/null
[ -r "$ALERT_ENV" ] && . "$ALERT_ENV"
ALERT_EMAIL=${env_email:-${ALERT_EMAIL:-}}
ADMIN_URL=${env_admin:-${ADMIN_URL:-}}
PUSH_URL=${env_push:-${PUSH_URL:-}}
STATE_DIR=${env_state:-${STATE_DIR:-/var/lib/mydocker-monitor}}
DRY_RUN="${DRY_RUN:-}"
SCAN_HOST="${SCAN_HOST:-127.0.0.1}"
STATE_FILE="$STATE_DIR/open_labs_alerted"
VNC_PROBE="${VNC_PROBE:-$(dirname "$0")/rfb_security_types.py}"
PROBE_TIMEOUT=5          # seconds per HTTP request
CONNECT_TIMEOUT=2        # seconds to connect: a port with no running task must not cost 5 s
MAX_BYTES=2000000        # bytes read per HTTP response: a lab must not fill memory or disk
RUN_BUDGET=1200          # seconds before no new service starts; the rest is kept for next run

# Every external call is bounded; -k kills a child that ignores SIGTERM. The
# lock fd is closed in the child, so a child left behind cannot hold the lock.
bounded() { local limit=$1; shift; timeout -k 5 "$limit" "$@" 9>&-; }
fail() { echo "alert_on_open_labs: $*" >&2; }
http() { bounded 15 curl -s --connect-timeout "$CONNECT_TIMEOUT" -m "$PROBE_TIMEOUT" "$@"; }

if [ -z "$ALERT_EMAIL" ] && [ -z "$DRY_RUN" ]; then
    fail "ALERT_EMAIL is empty (set it in $ALERT_ENV), nothing checked"
    exit 1
fi
if ! leader=$(bounded 15 docker node inspect self --format '{{.ManagerStatus.Leader}}' 2>/dev/null); then
    fail "docker is not reachable or this node is not a swarm manager, nothing checked"
    exit 1
fi
if [ "$leader" != true ]; then
    echo "not the swarm leader, nothing checked"
    exit 0
fi
if [ -z "$DRY_RUN" ]; then
    if ! mkdir -p "$STATE_DIR" || [ ! -w "$STATE_DIR" ]; then
        fail "state dir $STATE_DIR is not writable, nothing checked"
        exit 1
    fi
    exec 9>"$STATE_DIR/open_labs.lock"
    if ! flock -n 9; then
        fail "previous run still holds $STATE_DIR/open_labs.lock, skipped"
        exit 0
    fi
    touch "$STATE_FILE"
fi

page=$(mktemp) && bodyf=$(mktemp) || { fail "mktemp failed"; exit 1; }
trap 'rm -f "$page" "$bodyf"' EXIT

# The probes return 0 open, 1 closed, 2 inconclusive (timeout, cut or broken
# response). Inconclusive keeps a lab's old state, so it neither mails nor
# counts as closed.

# Fetches one URL into $bodyf, NUL bytes dropped, and sets status to the HTTP
# code and location to the redirect URL. Returns 2 unless curl finished within
# MAX_BYTES: a timeout or a body at the cap never counts as an answer.
fetch() {
    local rc
    http "$@" -w '\n%{http_code} %{redirect_url}' | tr -d '\0' | head -c "$MAX_BYTES" >"$page"
    rc="${PIPESTATUS[*]}"
    [ "$rc" = "0 0 0" ] || return 2
    # A body just over the cap can fit in the pipe buffers, so curl ends with 0
    # while head dropped the status line: judge by size too.
    [ "$(wc -c <"$page")" -lt "$MAX_BYTES" ] || return 2
    local last
    last=$(tail -n 1 "$page")
    status=${last%% *}
    location=${last#* }
    sed '$d' "$page" >"$bodyf"
}

# Open when Jupyter returns the home directory model without a token.
# content=0 asks for the model without its listing, so a big home stays small.
jupyter_open() {
    fetch "$1/api/contents/?content=0" || return 2
    [ "$status" = 200 ] && grep -q '"type": *"directory"' "$bodyf" && return 0
    return 1
}

# Open when the VS Code workbench loads without a login page or a token.
# Follows at most 3 redirects, and only to the same host and port: the lab
# picks the target, and root's curl must not fetch anything else for it.
vscode_open() {
    local url="$1/" _
    for _ in 1 2 3 4; do
        fetch "$url" || return 2
        case "$status" in
            301|302|303|307|308) url=$location; [[ "$url" == "$1/"* ]] || return 1 ;;
            200) break ;;
            *) return 1 ;;
        esac
    done
    [ "$status" = 200 ] || return 1
    grep -qiE '<title>code-server login</title>|class="login-form"|pages/login\.css' "$bodyf" && return 1
    grep -qiE 'id="vscode-workbench"|static/out/vs/workbench|out/vs/code/browser/workbench|"productConfiguration"|<title>[^<]*Visual Studio Code' "$bodyf" && return 0
    return 1
}

# Open when the websockify endpoint offers the RFB security type None (1). The
# probe exits 1 for anything that is not a websockify VNC: closed.
vnc_open() {
    local types rc
    types=$(bounded 15 python3 "$VNC_PROBE" "$SCAN_HOST" "$1" 2>/dev/null)
    rc=$?
    [ "$rc" = 1 ] && return 1
    [ "$rc" = 0 ] || return 2
    [[ " $types " == *" 1 "* ]] && return 0
    return 1
}

# A label of the service being checked ($insp), or "?".
label() { jq -r --arg k "$1" '.[0].Spec.Labels[$k] // "?"' <<<"$insp"; }

# Shuffled, so a run cut by the budget does not always leave the same services
# for later.
if ! listed=$(bounded 30 docker service ls --format '{{.ID}} {{.Replicas}}' | shuf); then
    fail "docker service ls failed, nothing checked"
    exit 1
fi
over_budget() { [ $(( $(date +%s) - started )) -ge "$RUN_BUDGET" ]; }

started=$(date +%s)
new_blocks=()
current=()      # keys found open now
unknown=()      # "sid:port:" prefixes not probed to the end: their old keys are kept
checked=0
errors=0
cut_short=0

while read -r sid replicas; do
    [ -z "$sid" ] && continue
    # No running task (pending, restarting): not probed, and not closed either.
    if [[ "$replicas" =~ ^0/ ]]; then
        unknown+=("$sid:")
        continue
    fi
    if over_budget; then
        cut_short=$((cut_short + 1))
        unknown+=("$sid:")
        continue
    fi
    if ! insp=$(bounded 30 docker service inspect "$sid" 2>/dev/null); then
        # Removed since the listing, or docker overloaded: keep what we knew.
        errors=$((errors + 1))
        unknown+=("$sid:")
        continue
    fi
    ports=$(jq -r '(.[0].Endpoint.Ports // [])[] | select((.Protocol // "tcp") == "tcp" and .PublishedPort != null) | .PublishedPort' <<<"$insp")
    for port in $ports; do
        base="http://$SCAN_HOST:$port"
        # A service with many ports must not run past the budget either.
        if over_budget; then
            cut_short=$((cut_short + 1))
            unknown+=("$sid:$port:")
            continue
        fi
        # Not HTTP, or the task is not up yet: nothing to probe this time.
        if ! http -o /dev/null "$base/"; then
            unknown+=("$sid:$port:")
            continue
        fi
        checked=$((checked + 1))
        # Any HTTP port may be websockify: noVNC pages vary, so the handshake is
        # tried too; a server that is not websockify refuses the upgrade at once.
        kind=""
        inconclusive=0
        for probe in "jupyter_open JupyterLab" "vscode_open VS_Code" "vnc_open VNC_desktop"; do
            fn=${probe%% *}
            if [ "$fn" = vnc_open ]; then "$fn" "$port"; else "$fn" "$base"; fi
            case $? in
                0) kind=${probe#* }; kind=${kind//_/ }; break ;;
                2) inconclusive=1 ;;
            esac
        done
        if [ -z "$kind" ]; then
            # Closed only if every probe answered; otherwise keep the old state.
            [ "$inconclusive" = 1 ] && unknown+=("$sid:$port:")
            continue
        fi

        key="$sid:$port:$kind"
        current+=("$key")
        echo "open: $kind on port $port (service $sid)"
        grep -qxF "$key" "$STATE_FILE" 2>/dev/null && continue

        name=$(jq -r '.[0].Spec.Name // "?"' <<<"$insp")
        image=$(jq -r '.[0].Spec.TaskTemplate.ContainerSpec.Image // "?" | sub("@sha256:.*"; "")' <<<"$insp")
        node=$(bounded 15 docker service ps "$sid" --filter desired-state=running --format '{{.Node}}' 2>/dev/null | head -1)
        user_id=$(label userId)
        course_id=$(label courseId)
        block="Environment: $kind without authentication
Service:     $name
Port:        $port (task on node ${node:-?})
Student:     $(label email) (userId $user_id)
Course:      $(label courseTitle) (courseId $course_id)
Image:       $image"
        if [ -n "$ADMIN_URL" ]; then
            block+="
User page:   ${ADMIN_URL%/}/users/$user_id/edit
Course page: ${ADMIN_URL%/}/courses/$course_id/edit"
        fi
        new_blocks+=("$block")
    done
done <<<"$listed"

echo "checked $checked ports, ${#current[@]} open, ${#new_blocks[@]} new, $errors services not inspected, $cut_short not reached"
[ "$errors" -gt 0 ] && fail "$errors services could not be inspected; their state is kept"
[ "$cut_short" -gt 0 ] && fail "run budget of ${RUN_BUDGET}s reached, $cut_short services or ports left for the next run"

if [ ${#new_blocks[@]} -gt 0 ]; then
    subject="ALERT: ${#new_blocks[@]} lab(s) open without authentication on $(hostname)"
    body="These labs answer without any password or token. Anyone who reaches the port gets a shell as the student. Stop the service and fix the image of the course.

$(printf '%s\n\n---\n\n' "${new_blocks[@]}")"
    if [ -n "$DRY_RUN" ]; then
        printf 'To: %s\nSubject: %s\n\n%s\n' "$ALERT_EMAIL" "$subject" "$body"
        exit 0
    fi
    # shellcheck disable=SC2086 # ALERT_EMAIL is a space-separated list
    if ! echo "$body" | bounded 60 mail -s "$subject" $ALERT_EMAIL; then
        fail "mail failed, the alert will be retried next run"
        exit 1
    fi
fi

[ -n "$DRY_RUN" ] && exit 0

# The state is the set open now, plus the old keys of whatever was not probed
# to the end, so a timeout does not count as closed and mail again.
{
    printf '%s\n' "${current[@]}"
    for prefix in "${unknown[@]}"; do
        while IFS= read -r line; do
            [[ "$line" == "$prefix"* ]] && echo "$line"
        done <"$STATE_FILE"
    done
    true
} | sed '/^$/d' | sort -u >"$STATE_FILE.new"
if [ "${PIPESTATUS[*]}" != "0 0 0" ] || ! mv "$STATE_FILE.new" "$STATE_FILE"; then
    rm -f "$STATE_FILE.new"
    fail "could not write $STATE_FILE, kept the previous one; open labs may mail again"
    exit 1
fi

if [ -n "$PUSH_URL" ] && [ "$errors" -eq 0 ] && [ "$cut_short" -eq 0 ]; then
    bounded 15 curl -fsS -m 10 -o /dev/null "$PUSH_URL" || fail "heartbeat push failed"
fi
