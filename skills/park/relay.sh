#!/usr/bin/env bash
# The exact steps of /park: card, grey-row warnings, start, read, list, stop and resume background Claude sessions.
# Nothing is ever deleted, and a busy session is never stopped.
set -euo pipefail
umask 077

RELAY_DIR=${RELAY_DIR:-$HOME/.claude/relay}
CLAUDE_BIN=${CLAUDE_BIN:-claude}
CLAUDE_HOME=${CLAUDE_HOME:-$HOME/.claude}
TICK=${RELAY_TICK:-1}
END_WAIT=${RELAY_END_WAIT:-30} # seconds for a stopped session's process to end
RETIRE_POLLS=${RELAY_RETIRE_POLLS:-600} # listings before retire gives up
SERVER_AGE=${RELAY_SERVER_AGE:-600} # seconds a listening process must have run to count as a server
SELF=$(readlink -f "${BASH_SOURCE[0]}")
JOB=${CLAUDE_JOB_DIR:-}
JOB=${JOB%/}
ME=${JOB##*/} # this session's own id, empty in a terminal

die() { echo "$*" >&2; exit 1; }
# With CLAUDECODE set the CLI does not start a session from inside a session.
cli() { env -u CLAUDECODE "$CLAUDE_BIN" "$@"; }

# True when the turn is over and only servers run: every background command of the session has, in
# its process tree, a process that listens on a TCP port and is SERVER_AGE seconds old. Anything
# missing, unreadable or different is false.
# A background command is a bash or zsh with the session's id in its environment and a shell snapshot
# in its arguments, not started by another such shell. It need not be a child of the session: after a
# stop and resume it is not. A command that names pgrep or pkill is kept out of the arguments: they
# show the variable __CLAUDE_CC_COMMAND_TEXT instead.
# ponytail: a job that listens for longer than that (or runs beside an old dev server in one command)
# still counts as a server. So does a job that replaced its shell with exec, when a server that a
# foreground command left behind runs beside it.
servers_only() { # id pid session-id
    local tasks ports procs pid rc shells=' '
    [[ $(jq -r '"\(.status) \(.jobId)"' "$CLAUDE_HOME/sessions/$2.json" 2>/dev/null) == "shell $1" ]] || return 1
    tasks=$(jq -r '.inFlight | select(.tasks > 0 and .queued == 0 and .drainableMonitors == 0
        and (.kinds | length > 0 and all(. == "local_bash"))) | .tasks' \
        "$CLAUDE_HOME/jobs/$1/state.json" 2>/dev/null) || return 1
    [[ -n $tasks ]] || return 1
    ports=$(ss -ltnpH 2>/dev/null | grep -o 'pid=[0-9]*' | cut -d= -f2 | tr '\n' ' ') || return 1
    procs=$(ps -ww -u "$(id -u)" -o pid= -o ppid= -o etimes= -o comm= -o args=) || return 1
    while read -r pid; do
        rc=0
        grep -qzxF "CLAUDE_CODE_SESSION_ID=$3" "/proc/$pid/environ" 2>/dev/null || rc=$?
        ((rc != 0)) || shells+="$pid "
        # 2: unreadable. A process that has ended since the listing is no longer a command. It denies the
        # read too, but has no arguments left.
        ((rc < 2)) || ! grep -q . "/proc/$pid/cmdline" 2>/dev/null || return 1
    done < <(awk '($4 == "bash" || $4 == "zsh") &&
        (index($0, "/.claude/shell-snapshots/") || index($0, "__CLAUDE_CC_COMMAND_TEXT")) { print $1 }' <<<"$procs")
    # Each listening process marks the command above it.
    awk -v shells="$shells" -v want="$tasks" -v ports="$ports" -v min="$SERVER_AGE" '
        { parent[$1] = $2; age[$1] = $3 }
        END {
            split(shells, list)
            for (i in list) shell[list[i]]
            for (p in shell) if (!(parent[p] in shell)) { command[p]; n++ }
            split(ports, port)
            for (i in port) {
                if (age[port[i]] < min) continue
                for (p = port[i]; p in parent && !(p in command); p = parent[p]);
                if (p in command && !(p in seen)) { seen[p]; served++ }
            }
            exit !(n == want && served == n)
        }' <<<"$procs"
}

# True when remote control is on for the session that runs this script. A background session has its
# own job id in its sessions file, a terminal session is found by its process. In doubt it is off.
remote_on() {
    local file pid found= files=("$CLAUDE_HOME/sessions/${CLAUDE_PID:-none}.json")
    [[ -z $ME ]] || files=("$CLAUDE_HOME"/sessions/*.json)
    for file in "${files[@]}"; do
        # Only the file of a live process counts.
        pid=${file##*/}
        kill -0 "${pid%.json}" 2>/dev/null || continue
        found+=$(jq -r --arg me "$ME" 'select($me == "" or .jobId == $me)
            | .bridgeSessionId | type == "string" and . != ""' "$file" 2>/dev/null || true)
    done
    # Every file of this session must say so.
    [[ $found =~ ^(true)+$ ]]
}

# All rows. Fails when the CLI does, also when it answers nothing or something other than a list.
# The CLI calls a session busy while a server runs in it. Such a row is given as idle, with "server".
sessions() {
    local all busy id pid sid free=' '
    all=$(cli agents --json --all) || return 1
    busy=$(jq -rs 'if length == 1 and (.[0] | type == "array") then .[0][]
        | select(.status == "busy" and .kind == "background" and .id != null and .pid != null)
        | "\(.id) \(.pid) \(.sessionId)" else error("no list") end' <<<"$all" 2>/dev/null) || return 1
    while read -r id pid sid; do
        [[ -z $id ]] || ! servers_only "$id" "$pid" "$sid" || free+="$id "
    done <<<"$busy"
    [[ $free == ' ' ]] || all=$(jq -c --arg free "$free" 'map(if (.id as $id | $free | contains(" \($id) "))
        then .status = "idle" | .server = true else . end)' <<<"$all")
    printf '%s\n' "$all"
}

# The row of a running session, nothing when there is none. Fails when the listing does.
row() { # id
    local all
    all=$(sessions) || return 1
    jq -c --arg id "$1" '.[] | select(.id == $id and .pid != null)' <<<"$all"
}
get() { jq -r --arg k "$2" '.[$k] // ""' <<<"$1"; } # row key

# A front matter value of a card, read up to the second --- only.
field() { # card key
    awk -v k="$2:" '$0 == "---" { if (++n == 2) exit; next }
        n == 1 && index($0, k) == 1 { v = substr($0, length(k) + 1); sub(/^ /, "", v); print v; exit }' "$1"
}

cmd_card() { # name cwd
    local name=${1//[$'\n\r']/ } cwd=$2 slug path n=1
    name=${name#NEXT }
    slug=$(jq -rn --arg s "$name" '$s | gsub("[^\\p{L}\\p{M}\\p{N}]+"; "-") | .[0:60] | sub("^-"; "") | sub("-$"; "")')
    slug=${slug:-card}
    mkdir -p "$RELAY_DIR"
    path=$RELAY_DIR/$slug.md
    # noclobber: an existing card is never written over, also when two sessions park at once.
    until (set -C; : >"$path") 2>/dev/null; do
        [[ -e $path ]] || die "cannot write $path"
        path=$RELAY_DIR/$slug-$((++n)).md
    done
    # Written apart from the creation: a failed write (full disk) must not look like a taken name.
    printf -- '---\nname: %s\ncwd: %s\nfrom_id:%s\nnext_id:\ncreated: %s\n---\n' \
        "$name" "$cwd" "${ME:+ $ME}" "$(date '+%F %H:%M')" >"$path" || die "cannot write $path"
    echo "$path"
}

cmd_start() { # card
    local card cwd name from state out id tmp flags=()
    card=$(readlink -f -- "$1")
    [[ -f $card ]] || die "no card: $1"
    cwd=$(field "$card" cwd)
    name=$(field "$card" name)
    from=$(field "$card" from_id)
    state=$CLAUDE_HOME/jobs/$from/state.json
    if [[ -n $from && -f $state ]]; then
        mapfile -t flags < <(jq -r '(.respawnFlags // []) as $f | range($f | length) as $i
            | select($f[$i] == ("--model", "--effort", "--permission-mode")) | $f[$i], $f[$i + 1]' "$state")
    fi
    # Remote control only for the caller's own card, and only when the caller has it now.
    if [[ $from == "$ME" ]] && remote_on; then
        flags+=(--remote-control "NEXT $name")
    fi
    out=$({ cd "${cwd:?the card names no folder}" && cli --bg --name "NEXT $name" "${flags[@]}" "/park open $card"; } 2>&1) || die "$out"
    [[ $out =~ backgrounded\ ·\ ([[:alnum:]]+) ]] || die "$out"
    id=${BASH_REMATCH[1]}
    tmp=$(mktemp "$card.XXXXXX")
    awk -v id="$id" '$0 == "---" { n++ } n == 1 && /^next_id:/ { $0 = "next_id: " id } 1' "$card" >"$tmp"
    mv "$tmp" "$card"
    echo "$id"
}

cmd_answer() { # id [lines-before] [seconds]
    local id=$1 before=${2:-0} limit=${3:-120} file text now
    file=$CLAUDE_HOME/jobs/$id/timeline.jsonl
    SECONDS=0
    while :; do
        text=
        # Progress lines have an empty text, only a finished turn has the answer.
        [[ ! -f $file ]] || text=$(tail -n "+$((before + 1))" "$file" |
            jq -Rrn '[inputs | fromjson? | .text // "" | select(. != "")] | last // ""')
        if [[ $text == "API Error"* ]]; then
            printf '%s\n' "$text" >&2
            return 3
        fi
        if [[ -n $text ]]; then
            printf '%s\n' "$text"
            return 0
        fi
        now=$(row "$id") || now=
        if [[ $(get "$now" status) == waiting ]]; then
            echo "$id waits for an answer or a permission" >&2
            return 2
        fi
        if ((SECONDS >= limit)); then
            echo "no answer from $id in $limit s" >&2
            return 3
        fi
        sleep "$TICK"
    done
}

cmd_list() {
    local all card parked=' '
    for card in "$RELAY_DIR"/*.md; do
        [[ ! -f $card ]] || parked+="$(field "$card" next_id) "
    done
    all=$(sessions) || die "cannot list the sessions"
    jq -r --arg me "$ME" --arg parked "$parked" '.[] | select(.pid != null)
        | (.id // .sessionId // "-") as $id
        | (if $id == $me then "self"
           elif ($parked | contains(" " + $id + " ")) then "parked"
           elif .kind != "background" then "terminal"
           elif .status == "idle" or .status == "waiting" then "ready"
           else "busy" end) as $class
        | (if .server then "server" else .status // "" end) as $status
        | [$id, $class, (.name // "" | gsub("[\t\n\r]"; " ")), $status] | join("\t")' <<<"$all"
}

# A parked session may be resumed: that is how a new session is asked to read its card again.
# Prints the number of timeline lines at the moment of the new start, for answer.
cmd_resume() { # id prompt
    local id=$1 prompt=$2 now status pid sid cwd out count again changed= state saved lines=0
    local timeline=$CLAUDE_HOME/jobs/$1/timeline.jsonl
    [[ $id != "$ME" ]] || die "$id is this session"
    now=$(row "$id") || die "cannot list the sessions"
    [[ -n $now ]] || die "$id is not running"
    [[ $(get "$now" kind) == background ]] || die "$id runs in a terminal"
    status=$(get "$now" status)
    if [[ $status == busy ]]; then
        echo "$id is busy, left running" >&2
        return 4
    fi
    [[ $status == idle || $status == waiting ]] || die "$id has status '$status', left running"
    pid=$(get "$now" pid)
    sid=$(get "$now" sessionId)
    cwd=$(get "$now" cwd)
    [[ -d $cwd ]] || die "no folder: $cwd, $id left running"
    # One idle sample is not enough: the user may be typing between two turns. No transcript, no count.
    count=$(human_count "$sid") || count=
    for again in 2 3; do
        sleep "$TICK"
        now=$(row "$id") || die "cannot list the sessions, $id left running"
        if [[ $(get "$now" status) != "$status" || $(get "$now" sessionId) != "$sid" ]]; then
            changed=1
            break
        fi
    done
    if [[ $(human_count "$sid" || true) != "$count" ]]; then
        echo "$id: the user wrote there, left running" >&2
        return 4
    fi
    if [[ -n $changed ]]; then
        echo "$id changed, left running" >&2
        return 4
    fi
    # An open dialog is only in state.json, and the session no longer knows it after the stop.
    state=$(jq -cs '.[0] | {tasks: .inFlight.tasks,
            questions: (.block.questions | if type == "array" then . else [] end)}' \
        "$CLAUDE_HOME/jobs/$id/state.json" 2>/dev/null) || state='{"tasks":null,"questions":[]}'
    if [[ $status == waiting ]]; then
        # A server plus an open question ends here too (the server is a task), on purpose: only a busy
        # row is ever read as "only servers", so a dialog is never stopped on that ground.
        # Without a saved question this is a permission prompt or unknown: only the user can answer it.
        jq -e '.tasks == 0 and (.questions | length > 0)' <<<"$state" >/dev/null ||
            { echo "$id waits for you, left running" >&2; return 5; }
    elif jq -e '(.tasks // 0) > 0' <<<"$state" >/dev/null && ! servers_only "$id" "$pid" "$sid"; then
        echo "$id has a running task, left running" >&2
        return 4
    fi
    mkdir -p "$RELAY_DIR/questions"
    saved=$RELAY_DIR/questions/$id.json
    # A saved question that never reached a card stays: SKILL.md writes [] once it has copied it.
    if jq -e '.questions | length > 0' <<<"$state" >/dev/null || ! jq -es '.[0] | length > 0' "$saved" >/dev/null 2>&1; then
        jq -c '.questions' <<<"$state" >"$saved" || die "cannot save the open question, $id left running"
    fi
    cli stop "$id" >/dev/null || die "could not stop $id"
    # Resuming while the old process lives starts a copy, so wait for the process, not for the row.
    SECONDS=0
    while kill -0 "$pid" 2>/dev/null; do
        ((SECONDS < END_WAIT)) || die "$id did not end in $END_WAIT s. Resume it later: claude --resume $sid --bg"
        sleep "$TICK"
    done
    [[ ! -f $timeline ]] || lines=$(wc -l <"$timeline")
    local back="$id is stopped and was not resumed. In $cwd: claude --resume $sid --bg"
    out=$({ cd "$cwd" && cli --resume "$sid" --bg "$prompt"; } 2>&1) || true
    if [[ $out =~ started\ a\ copy\ as\ ([[:alnum:]]+) ]]; then
        cli stop "${BASH_REMATCH[1]}" >/dev/null || die "$out. The copy still runs. $back"
        die "$out. $back"
    fi
    [[ $out == *"woke session"* ]] || die "$back. $out"
    echo "$out" >&2
    echo "$lines"
}

cmd_wait() { # id [seconds]
    local id=$1 limit=${2:-7200} now status
    SECONDS=0
    while :; do
        # A failed listing is no proof that the session is gone.
        if now=$(row "$id"); then
            status=$(get "$now" status)
            [[ -n $now && $status != idle && $status != waiting ]] || return 0
        fi
        ((SECONDS < limit)) || return 3
        sleep "$TICK"
    done
}

# Messages and commands the user typed. A message sent while the model works is a queued_command
# attachment. A ! command, a local slash command and an interrupt are user lines without an origin,
# and some local slash commands are system lines.
human_count() { # session id
    local files=("$CLAUDE_HOME"/projects/*/"$1".jsonl)
    [[ -f ${files[0]} ]] || return 1
    cat -- "${files[@]}" | jq -Rn '
        def said: .message.content
            | if type == "string" then . else [.[]? | select(.type == "text") | .text][0] // "" end;
        def typed: said
            | test("^(<bash-input>|<command-name>|<command-message>|\\[Request interrupted)");
        [inputs | fromjson?
        | select((.type == "user" and (.origin.kind? == "human" or (.origin == null and .isMeta != true and typed)))
            or (.type == "attachment" and .attachment.type? == "queued_command"
                and .attachment.origin.kind? == "human")
            or (.type == "system" and .subtype? == "local_command"
                and (.content | type == "string" and startswith("<command-name>"))))] | length'
}

log() { # id text
    mkdir -p "$RELAY_DIR"
    printf '%s %s %s\n' "$(date '+%F %T')" "$1" "$2" >>"$RELAY_DIR/relay.log"
}

cmd_retire() { # id
    local id=$1 now sid count
    now=$(row "$id") || { log "$id" "kept: cannot list the sessions"; return 0; }
    sid=$(get "$now" sessionId)
    [[ -n $sid ]] || { log "$id" "kept: not running"; return 0; }
    count=$(human_count "$sid") || { log "$id" "kept: no transcript"; return 0; }
    # Its own process session and no open streams, so it lives on after this turn and this shell.
    # Wait for its first line: until then it is in this process group, which the turn's end may kill.
    read -r _ < <(setsid bash "$SELF" _retire "$id" "$sid" "$count" </dev/null 2>/dev/null) ||
        log "$id" "kept: the watcher did not start"
}

# The detached half of retire: stop the session once its turn has ended, unless the user wrote again.
watch() { # id session-id count
    local id=$1 sid=$2 count=$3 now idle=0 polls
    for ((polls = 0; polls < RETIRE_POLLS; polls++)); do
        sleep "$TICK"
        now=$(row "$id") || { idle=0; continue; }
        [[ -n $now ]] || { log "$id" "kept: not running any more"; return 0; }
        if [[ $(get "$now" status) != idle ]]; then
            idle=0
            continue
        fi
        # 15 in a row, so that the user can read the last message before the screen closes.
        ((++idle >= 15)) || continue
        if [[ $(get "$now" kind) != background || $(get "$now" sessionId) != "$sid" ]]; then
            log "$id" "kept: not the same session"
        elif [[ $(human_count "$sid") != "$count" ]]; then
            log "$id" "kept: a new message from the user"
        # A message sent between the count and this stop is still lost: the CLI has no "stop if idle".
        elif cli stop "$id" >/dev/null; then
            log "$id" "stopped"
        else
            log "$id" "kept: stop failed"
        fi
        return 0
    done
    log "$id" "kept: never idle"
}

# The absolute paths in a text (stdin), without closing punctuation.
paths() {
    { grep -oE "(^|[[:space:]\`\"'(=:,|<[])/[^[:space:]\`\"')]*" || true; } | sed -e 's|^[^/]*||' -e 's|[.,:;]*$||'
}

# The root of the linked git worktree that holds a folder. Fails anywhere else, also in a main checkout.
linked_root() { # folder
    local own common
    own=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 1
    common=$(cd "$1" && readlink -f -- "$(git rev-parse --git-common-dir)") || return 1
    [[ $(readlink -f -- "$own") != "$common" ]] || return 1
    git -C "$1" rev-parse --show-toplevel 2>/dev/null
}

# The warnings for a card's "## Grey row": its lines, then one for each further worktree the card names.
cmd_grey() { # card
    local card=$1 name from old named path dir root
    [[ -f $card ]] || die "no card: $card"
    name=$(field "$card" name)
    from=$(field "$card" from_id)
    old=$(awk '/^## / { on = /^## Grey row[[:space:]]*$/; next } on && NF && !/^None\.?$/' "$card")
    [[ -z $old ]] || printf '%s\n' "$old"
    [[ -n $from ]] || return 0
    # A worktree that a line already names is held by that row, which is the older one.
    named=$'\n'$(paths <<<"$old")$'\n'
    while IFS= read -r path; do
        [[ -e $path ]] || continue
        dir=$path
        [[ -d $dir ]] || dir=${dir%/*}
        root=$(linked_root "${dir:-/}") || continue
        [[ $named != *$'\n'"$root"$'\n'* ]] || continue
        named+=$root$'\n'
        echo "Do not delete the grey row $name ($from), it holds the worktree $root."
    done < <(paths <"$card")
}

cmd_open() { # card
    local card=$1 stem dest n=1
    [[ -f $card ]] || die "no card: $card"
    stem=${card##*/}
    stem=${stem%.md}
    mkdir -p "$RELAY_DIR/done"
    dest=$RELAY_DIR/done/$stem.md
    while [[ -e $dest ]]; do dest=$RELAY_DIR/done/$stem-$((++n)).md; done
    mv -n -- "$card" "$dest"
    [[ ! -e $card ]] || die "could not move $card"
    echo "$dest"
}

cmd=${1:-}
shift || true
case $cmd in
    card | grey | start | answer | list | resume | wait | retire | open) "cmd_$cmd" "$@" ;;
    _retire)
        SERVER_AGE=0 # the session that retires has just decided that only servers stay
        echo detached
        exec >/dev/null
        watch "$@"
        ;;
    *) die "usage: relay.sh card|grey|start|answer|list|resume|wait|retire|open" ;;
esac
