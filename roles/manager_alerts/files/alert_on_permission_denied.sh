#!/bin/bash
# Mails when a student container logs a permission error, naming the student
# and the course from the labels the back sets on every student service.
#
# Runs on the swarm managers from root cron, every 5 minutes, installed by the
# centralesupelec.mydocker.manager_alerts role; only the leader reads. The
# recipients come from ALERT_EMAIL, read from $ALERT_ENV (alerts.env next to
# the script, written from manager_alerts_mail_to) unless set in the
# environment, which wins. STATE_DIR is read the same way.
# Reading every node's logs from the manager covers autoscaled workers too. It
# needs a log driver docker can read back (json-file, local, journald). A
# service removed before the next run is never scanned. A read over the byte
# cap resumes next run from its last line's time; with several tasks, whose
# lines arrive out of order, a few lines of another task can be skipped then.
#
# DRY_RUN=1 prints the mail instead of sending it, writes no state and takes no
# lock, so a first run on a live manager shows the baseline without mailing.
# SINCE=<unix time> overrides the start of the scanned window.
#
# Known benign output is excluded in $STATE_DIR/exclusions, one rule per line:
#   image <substring of the image reference> [extended regex]
#   course <courseId> [extended regex]
# With a regex, only the lines matching it are ignored for that image or
# course, so a new kind of error still alerts. The regex is case-insensitive
# and each line starts with a docker timestamp, so do not anchor it with ^.
# Without a regex, the whole service is skipped. Excluded services are counted
# on stdout, never mailed.
#
# The mail quotes up to SAMPLE_LINES matching log lines per service, so log
# content leaves the host: keep the recipients to platform admins.
#
# Failures go to stderr, which cron mails to root on the host.

env_email=${ALERT_EMAIL-}; env_state=${STATE_DIR-}
ALERT_ENV="${ALERT_ENV:-$(dirname "$0")/alerts.env}"
# shellcheck source=/dev/null
[ -r "$ALERT_ENV" ] && . "$ALERT_ENV"
# The environment wins over the file, so a hand run can mail someone else.
ALERT_EMAIL=${env_email:-${ALERT_EMAIL:-}}
PATTERN='Permission denied|PermissionError|EACCES|Errno 13'
STATE_DIR=${env_state:-${STATE_DIR:-/var/lib/mydocker-monitor}}
LAST_RUN_FILE="$STATE_DIR/permission_denied_last_run"
# One line per service mailed today or yesterday: "<service name> <YYYY-MM-DD>".
# A service mails at most once a day, however many lines it logs.
SENT_FILE="$STATE_DIR/permission_denied_sent"
# Services not read in full by the last run: "<service id> <window start>".
# The next run reads them again from that start.
RETRY_FILE="$STATE_DIR/permission_denied_retry"
EXCLUDE_FILE="$STATE_DIR/exclusions"
FIRST_RUN_WINDOW=600     # seconds scanned when no valid previous run is recorded
MAX_WINDOW=3600          # oldest start a window may have; older is reported as lost
LOGS_TIMEOUT=20          # seconds per service: a Down node must not hang the run
MAX_LOG_BYTES=${MAX_LOG_BYTES:-20000000}  # bytes read per service per run, so a flood cannot fill the disk
RUN_BUDGET=180           # seconds before the last service starts; worst case ends near 290 s
SAMPLE_LINES=3           # matching lines quoted per service in the mail

# Every external call is bounded; -k kills a child that ignores SIGTERM. The
# lock fd is closed in the child, so a child left behind cannot hold the lock.
bounded() { local limit=$1; shift; timeout -k 5 "$limit" "$@" 9>&-; }
fail() { echo "alert_on_permission_denied: $*" >&2; }
over_budget() { [ $(( $(date +%s) - started )) -ge "$RUN_BUDGET" ]; }

if [ -z "$ALERT_EMAIL" ] && [ -z "$DRY_RUN" ]; then
    fail "ALERT_EMAIL is empty (set it in $ALERT_ENV), nothing checked"
    exit 1
fi

if ! bounded 15 docker info >/dev/null 2>&1; then
    fail "docker is not reachable, nothing checked"
    exit 1
fi
# Installed on every manager; only the leader reads, so the swarm mails once.
# Outside a swarm it reads, as before. In a swarm whose leader cannot be told
# (quorum lost), every manager would read and mail: skip instead.
leader=$(bounded 15 docker node inspect self --format '{{.ManagerStatus.Leader}}' 2>/dev/null)
[ "$leader" = false ] && exit 0
if [ "$leader" != true ] \
    && [ "$(bounded 15 docker info --format '{{.Swarm.LocalNodeState}}' 2>/dev/null)" = active ]; then
    fail "swarm active but its leader is unknown (quorum lost?), skipped"
    exit 0
fi

if [ -z "$DRY_RUN" ]; then
    if ! mkdir -p "$STATE_DIR" || [ ! -w "$STATE_DIR" ]; then
        fail "state dir $STATE_DIR is not writable, nothing checked"
        exit 1
    fi
    # One run at a time: a run that outlives the cron period makes the next exit.
    exec 9>"$STATE_DIR/lock"
    if ! flock -n 9; then
        fail "previous run still holds $STATE_DIR/lock, skipped"
        exit 0
    fi
fi

today=$(date +%F)
yesterday=$(date -d yesterday +%F)
today_start=$(date -d "$today" +%s)
now=$(date +%s)
started=$now
oldest=$((now - MAX_WINDOW))

since=""
[ -f "$LAST_RUN_FILE" ] && since=$(cat "$LAST_RUN_FILE")
[ -n "$SINCE" ] && since="$SINCE"
[[ "$since" =~ ^[0-9]+$ ]] || since=$((now - FIRST_RUN_WINDOW))

declare -A retry=()
if [ -f "$RETRY_FILE" ]; then
    while read -r id start; do
        [[ "$start" =~ ^[0-9]+$ ]] && retry[$id]=$start
    done < "$RETRY_FILE"
fi

# A .bak left behind means a run died between recording services and sending
# the mail. Its windows were never advanced, so putting the old sent file back
# makes this run mail them: a possible duplicate, never a lost alert.
if [ -z "$DRY_RUN" ] && [ -f "$SENT_FILE.bak" ]; then
    mv "$SENT_FILE.bak" "$SENT_FILE" && fail "previous run stopped before its mail, its services are checked again"
fi

if [ -z "$DRY_RUN" ] && [ -f "$SENT_FILE" ]; then
    # Keep today and yesterday: yesterday's entries stop a service mailed
    # before midnight from mailing again for the same lines. grep exits 1 when
    # nothing is kept, 2 on a real error.
    grep -E " ($today|$yesterday)\$" "$SENT_FILE" > "$SENT_FILE.tmp"
    if [ $? -gt 1 ] || ! mv "$SENT_FILE.tmp" "$SENT_FILE"; then
        fail "cannot rewrite $SENT_FILE, nothing checked"
        exit 1
    fi
fi

# Prints the regex of the lines to ignore for this image and course, "" if
# none, or "*" when the whole service is excluded.
exclusion_for() { # image course
    [ -f "$EXCLUDE_FILE" ] || return 0
    local kind value regex out=""
    while read -r kind value regex; do
        case "$kind" in
            image) [ -n "$value" ] && [[ "$1" == *"$value"* ]] || continue ;;
            course) [ "$value" = "$2" ] || continue ;;
            *) continue ;;
        esac
        [ -z "$regex" ] && { echo "*"; return 0; }
        out="${out:+$out|}$regex"
    done < "$EXCLUDE_FILE"
    echo "$out"
}

# Student services only: the back labels each one with userId. The order is
# shuffled so a run cut by the budget does not always reach the same services
# first; the ones it does not reach go to the retry file.
if ! listed=$(bounded 30 docker service ls -q --filter label=userId); then
    fail "docker service ls failed, nothing checked"
    exit 1
fi
mapfile -t ids < <(printf '%s\n' "$listed" | grep -v '^$' | shuf)

# One inspect for all services. Fields are split on the unit separator 0x1f,
# not a tab: read merges consecutive tabs, so an empty User would shift every
# later field. courseTitle comes last: it is free text, read takes the rest.
FORMAT='{{.ID}}{{"\x1f"}}{{.Spec.Name}}{{"\x1f"}}{{index .Spec.Labels "userId"}}{{"\x1f"}}{{index .Spec.Labels "email"}}{{"\x1f"}}{{index .Spec.Labels "courseId"}}{{"\x1f"}}{{.Spec.TaskTemplate.ContainerSpec.User}}{{"\x1f"}}{{.Spec.TaskTemplate.ContainerSpec.Image}}{{"\x1f"}}{{index .Spec.Labels "courseTitle"}}'
infos=""
if [ "${#ids[@]}" -gt 0 ] && ! infos=$(bounded 60 docker service inspect --format "$FORMAT" "${ids[@]}" 2>/dev/null); then
    # A service removed since the ls fails the whole call: fall back to one each.
    infos=""
    gone=0
    for svc in "${ids[@]}"; do
        if over_budget; then
            infos+="$svc"$'\x1f'"?"$'\n'  # not inspected: goes to the retry file
            continue
        fi
        if line=$(bounded 15 docker service inspect --format "$FORMAT" "$svc" 2>/dev/null); then
            infos+="$line"$'\n'
        else
            # Retried next run; a removed service drops out with the next listing.
            infos+="$svc"$'\x1f'"?"$'\n'
            gone=$((gone + 1))
        fi
    done
    [ "$gone" -gt 0 ] && fail "$gone services could not be inspected (removed since the listing, or a timeout), retried next run"
fi

body=""
sent_names=""
new_retry=""
scan_errors=0
excluded=0
unreached=0
lost=0
logs=$(mktemp) || { fail "mktemp failed"; exit 1; }
trap 'rm -f "$logs" "$logs.f"' EXIT

while IFS=$'\x1f' read -r svc name user_id email course_id run_as image course_title; do
    [ -z "$svc" ] && continue

    # Window of this service: the last full run, or older if a read failed.
    svc_since=$since
    if [ -n "${retry[$svc]}" ] && [ "${retry[$svc]}" -lt "$svc_since" ]; then
        svc_since=${retry[$svc]}
    fi
    if [ -z "$SINCE" ] && [ "$svc_since" -lt "$oldest" ]; then
        lost=$((lost + 1))
        svc_since=$oldest
    fi

    if [ "$name" = "?" ] || over_budget; then
        unreached=$((unreached + 1))
        new_retry+="$svc $svc_since"$'\n'
        continue
    fi

    if grep -Fqx "$name $today" "$SENT_FILE" 2>/dev/null; then
        continue
    fi
    # Mailed yesterday: only lines after midnight are new.
    if grep -Fqx "$name $yesterday" "$SENT_FILE" 2>/dev/null && [ "$svc_since" -lt "$today_start" ]; then
        svc_since=$today_start
    fi

    ignore=$(exclusion_for "$image" "$course_id")
    if [ "$ignore" = "*" ]; then
        excluded=$((excluded + 1))
        continue
    fi

    # Container stderr reaches the CLI's stderr, hence 2>&1. The output is
    # capped in bytes; a read that fails is never counted against a student,
    # because the CLI's own errors can say "permission denied" too.
    # --timestamps gives each line its time, so a capped read can resume later.
    bounded "$LOGS_TIMEOUT" docker service logs --raw --timestamps --since "$svc_since" "$svc" 2>&1 \
        | head -c "$MAX_LOG_BYTES" > "$logs"
    rc=${PIPESTATUS[0]}
    truncated=0
    [ "$(wc -c < "$logs")" -ge "$MAX_LOG_BYTES" ] && truncated=1
    if [ "$truncated" -eq 0 ] && [ "$rc" -ne 0 ]; then
        scan_errors=$((scan_errors + 1))
        new_retry+="$svc $svc_since"$'\n'
        fail "$name: docker service logs exit $rc$( [ "$rc" -eq 124 ] && echo ' (timeout)'), retried next run"
        continue
    fi
    if [ "$truncated" -eq 1 ]; then
        # Drop the cut last line, then resume next run from the time of the
        # last full line. One second is read twice at worst.
        awk 'NR > 1 { print prev } { prev = $0 }' "$logs" > "$logs.f" && mv "$logs.f" "$logs"
        last_ts=$(tail -n 1 "$logs" | cut -d' ' -f1)
        # date -d "" prints midnight, so check the shape before parsing.
        cursor=""
        [[ "$last_ts" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]] && cursor=$(date -d "$last_ts" +%s 2>/dev/null)
        if [ -z "$cursor" ]; then
            fail "$name: one log line over $MAX_LOG_BYTES bytes or no timestamp, the rest was not scanned"
        elif [[ "$cursor" =~ ^[0-9]+$ ]] && [ "$cursor" -gt "$svc_since" ]; then
            new_retry+="$svc $cursor"$'\n'
            fail "$name: log output over $MAX_LOG_BYTES bytes, read up to $last_ts, the rest next run"
        else
            fail "$name: log output over $MAX_LOG_BYTES bytes within one second at $svc_since, the rest was not scanned"
        fi
    fi

    count_all=$(grep -Eci -- "$PATTERN" "$logs")
    if [ -n "$ignore" ]; then
        grep -Evi -- "$ignore" "$logs" > "$logs.f"
        if [ $? -gt 1 ]; then
            fail "$name: exclusion regex '$ignore' is invalid, ignored"
        else
            mv "$logs.f" "$logs"
        fi
    fi
    count=$(grep -Eci -- "$PATTERN" "$logs")
    if [ -z "$count" ] || [ "$count" -eq 0 ]; then
        [ -n "$ignore" ] && [ "${count_all:-0}" -gt 0 ] && excluded=$((excluded + 1))
        continue
    fi
    # The first lines go in the mail: the service and its logs are often gone
    # by the time someone reads it. -a: a NUL anywhere makes grep treat the
    # log as binary and print no line; under a UTF-8 locale a non-UTF-8 byte
    # hides its line. Escape sequences and control bytes stripped, the common
    # credential shapes masked (best effort), each line cut.
    samples=$(LC_ALL=C grep -a -m "$SAMPLE_LINES" -Ei -- "$PATTERN" "$logs" \
        | LC_ALL=C sed -e 's#\x1b\[[0-9;?]*[ -/]*[@-~]##g' -e 's#\t# #g' -e 's#[[:cntrl:]]##g' \
        | LC_ALL=C sed -E -e 's#(://[^/:@ ]+:)[^@ ]+@#\1***@#g' \
            -e 's#((token|password|passwd|secret|key)=)[^&[:space:]]+#\1***#Ig' \
        | cut -c1-330 | sed 's/^/  /')

    # Latest task, whatever its state: a crash-looping service is the likely victim.
    node=$(bounded 15 docker service ps --no-trunc --format '{{.Node}}' "$svc" 2>/dev/null | head -n 1)

    body+="Student: ${email:-?} (userId ${user_id:-?})
Course: ${course_title:-?} (courseId ${course_id:-?})
Service: $name
Node: ${node:-?}
Image: ${image%%@*}
Runs as: ${run_as:-image default}
Matching lines since $(date -d "@$svc_since" '+%F %T' 2>/dev/null || echo "$svc_since"): $count$( [ "$truncated" -eq 1 ] && echo " (log truncated)")
First lines (container output, untrusted):
$samples

"
    sent_names+="$name $today"$'\n'
done <<< "$infos"

[ "$excluded" -gt 0 ] && echo "excluded services: $excluded"
[ "$unreached" -gt 0 ] && fail "$unreached services not reached within ${RUN_BUDGET}s, retried next run"
[ "$lost" -gt 0 ] && fail "$lost services had windows older than ${MAX_WINDOW}s; the older part was not scanned"

if [ -n "$body" ]; then
    subject="ALERT: permission errors in student containers on $(hostname)"
    body="Pattern: $PATTERN
Each service below mails at most once a day.

$body"
    if [ -n "$DRY_RUN" ]; then
        echo "Subject: $subject"
        echo "$body"
        exit 0
    fi
    # Record the services before sending: a mail is never sent without its
    # dedupe entry. On a mail failure the previous sent file is put back.
    touch "$SENT_FILE" 2>/dev/null
    if ! cp "$SENT_FILE" "$SENT_FILE.bak"; then
        fail "cannot back up $SENT_FILE, no mail sent, the windows are kept"
        exit 1
    fi
    if ! printf '%s' "$sent_names" >> "$SENT_FILE"; then
        mv "$SENT_FILE.bak" "$SENT_FILE"
        fail "cannot record the services in $SENT_FILE, no mail sent, the windows are kept"
        exit 1
    fi
    if ! echo "$body" | bounded 60 mail -s "$subject" $ALERT_EMAIL; then
        mv "$SENT_FILE.bak" "$SENT_FILE"
        fail "mail failed, the windows are kept for the next run"
        exit 1
    fi
    rm -f "$SENT_FILE.bak"
fi

[ -n "$DRY_RUN" ] && exit 0

# The run is done: the global window moves on, and only the services not read
# in full keep their old start, in the retry file.
printf '%s' "$new_retry" > "$RETRY_FILE.tmp" && mv "$RETRY_FILE.tmp" "$RETRY_FILE" \
    || { fail "cannot write $RETRY_FILE, the window is kept"; exit 1; }
printf '%s\n' "$now" > "$LAST_RUN_FILE.tmp" && mv "$LAST_RUN_FILE.tmp" "$LAST_RUN_FILE" \
    || fail "cannot write $LAST_RUN_FILE"
