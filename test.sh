#!/usr/bin/env bash
# Tests relay.sh against a fake claude. No real session is touched.
set -euo pipefail

REPO=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
RELAY=$REPO/skills/park/relay.sh
for tool in ss python3; do
    command -v "$tool" >/dev/null || { echo "test.sh needs $tool, which is not installed" >&2; exit 1; }
done
ROOT=$(mktemp -d)
trap 'rm -rf "$ROOT"' EXIT

cat >"$ROOT/claude" <<'EOF'
#!/usr/bin/env bash
# Fake claude. State is in $FAKE.
set -euo pipefail
# One line per call, each argument quoted, so that a split argument shows.
{ printf '%q ' "$@"; echo; } >>"$FAKE/calls.log"
change() { jq "$@" "$FAKE/rows.json" >"$FAKE/rows.new"; mv "$FAKE/rows.new" "$FAKE/rows.json"; }
case $1 in
    agents)
        # hook.N runs in the N-th listing.
        n=$(grep -c '^agents ' "$FAKE/calls.log")
        # shellcheck disable=SC1090
        if [[ -f $FAKE/hook.$n ]]; then . "$FAKE/hook.$n"; fi
        # Each line of seq is the status for one more listing.
        if [[ -s $FAKE/seq ]]; then
            s=$(head -n 1 "$FAKE/seq"); sed -i 1d "$FAKE/seq"
            change --arg s "$s" 'if $s == "gone" then [] else map(.status = $s) end'
        fi
        cat "$FAKE/rows.json" ;;
    stop)
        [[ ! -e $FAKE/nostop && ! -e $FAKE/nostop.$2 ]] || exit 1
        # Proof that the question was on disk before the stop.
        if [[ -f $RELAY_DIR/questions/$2.json ]]; then echo "questions saved" >>"$FAKE/calls.log"; fi
        pid=$(jq -r --arg id "$2" '.[] | select(.id == $id) | .pid // empty' "$FAKE/rows.json")
        change --arg id "$2" 'map(if .id == $id then del(.pid) | .status = null else . end)'
        # Like the real one: the row loses its pid at once, the process ends later.
        # With lastline, the old process writes one more line as it ends, and the new one writes its own.
        if [[ -n $pid && ! -e $FAKE/stubborn ]]; then
            (
                sleep 0.5
                [[ ! -e $FAKE/lastline ]] || echo '{"text":"bye"}' >>"$CLAUDE_HOME/jobs/$2/timeline.jsonl"
                kill "$pid"
            ) >/dev/null 2>&1 &
        fi ;;
    --resume)
        if [[ -e $FAKE/noresume ]]; then echo "No conversation found" >&2; exit 1; fi
        if [[ -e $FAKE/copy ]] || kill -0 "$(cat "$FAKE/pid")" 2>/dev/null; then
            echo "started a copy as cccc0001"
        else
            echo "in $PWD" >>"$FAKE/calls.log"
            [[ ! -e $FAKE/lastline ]] || echo '{"text":"new"}' >>"$CLAUDE_HOME/jobs/${2%-sid}/timeline.jsonl"
            echo "woke session ${2:0:8}"
        fi ;;
    --bg)
        if [[ -e $FAKE/untrusted ]]; then echo "Workspace not trusted: $PWD" >&2; exit 1; fi
        echo "in $PWD claudecode=${CLAUDECODE-unset}" >>"$FAKE/calls.log"
        echo "backgrounded · ab12cd34 · $3" ;;
esac
EOF
chmod +x "$ROOT/claude"

# --- helpers ----------------------------------------------------------------

relay() { bash "$RELAY" "$@"; }

setup() { # a fresh world for one test
    T=$ROOT/$1
    mkdir -p "$T/fake" "$T/home/projects/p" "$T/work"
    export FAKE=$T/fake RELAY_DIR=$T/relay CLAUDE_HOME=$T/home CLAUDE_BIN=$ROOT/claude RELAY_TICK=0.01
    export CLAUDECODE=1
    export RELAY_SERVER_AGE=0 # a server counts at once, not after 10 minutes
    SESSIONS=0
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 # no personal hooks or signing in test repos
    unset CLAUDE_JOB_DIR CLAUDE_PID
    echo '[]' >"$FAKE/rows.json"
    : >"$FAKE/calls.log"
}

row() { # id status [kind] [pid] [name]
    jq --arg id "$1" --arg s "$2" --arg k "${3:-background}" --argjson pid "${4:-999999}" --arg n "${5:-$1}" \
        --arg cwd "$T/work" \
        '. + [{id: $id, sessionId: ($id + "-sid"), name: $n, kind: $k, status: $s, cwd: $cwd, pid: $pid}]' \
        "$FAKE/rows.json" >"$FAKE/rows.new"
    mv "$FAKE/rows.new" "$FAKE/rows.json"
}

# A process that stands for a session. Not our child, so it leaves no zombie.
process() { (sleep 30 >/dev/null 2>&1 & echo $!); }

line() { # timeline id text
    mkdir -p "$CLAUDE_HOME/jobs/$1"
    jq -cn --arg t "$2" '{at: "x", state: "working", detail: "d", text: $t}' >>"$CLAUDE_HOME/jobs/$1/timeline.jsonl"
}

typed() { # id: the user typed a message while the session was idle
    echo '{"type":"user","origin":{"kind":"human"},"message":{"content":"hi"}}' >>"$CLAUDE_HOME/projects/p/$1-sid.jsonl"
}
queued() { # id: the user typed a message while the model worked
    echo '{"type":"attachment","attachment":{"type":"queued_command","origin":{"kind":"human"},"prompt":"hi"}}' \
        >>"$CLAUDE_HOME/projects/p/$1-sid.jsonl"
}

shell() { echo "$2" >>"$CLAUDE_HOME/projects/p/$1-sid.jsonl"; } # id transcript-line
hook() { # n command: run the command in the n-th listing
    { declare -f typed line; echo "$2"; } >"$FAKE/hook.$1"
}
called() { grep -qxF -- "$(printf '%q ' "$@")" "$FAKE/calls.log"; } # arg...
bash_input() { shell "$1" '{"type":"user","message":{"content":"<bash-input>ls</bash-input>"}}'; }
command_name() { shell "$1" '{"type":"user","message":{"content":"<command-name>/compact</command-name>"}}'; }
command_message() { shell "$1" '{"type":"user","message":{"content":"<command-message>x</command-message>"}}'; }
local_command() { shell "$1" '{"type":"system","subtype":"local_command","content":"<command-name>/model</command-name>"}'; }
state() { # id running-tasks open-questions
    mkdir -p "$CLAUDE_HOME/jobs/$1"
    printf '{"inFlight":{"tasks":%s},"block":{"questions":%s}}' "$2" "$3" >"$CLAUDE_HOME/jobs/$1/state.json"
}
QUESTION='[{"question":"Send the \"real\" $invoice?","options":[{"label":"Yes","description":"می‌روم"},{"label":"No","description":"d"}]}]'
interrupted() {
    shell "$1" '{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}'
}

await() { # command...: poll until it is true
    local i
    # A minute: the tests run at once, and the machine may be busy with other work.
    for ((i = 0; i < 1200; i++)); do
        if "$@"; then return 0; fi
        sleep 0.05
    done
    echo "gave up waiting for: $*"
    return 1
}
logged() { grep -q "$1" "$RELAY_DIR/relay.log" 2>/dev/null; }
calls() { grep -c "^$1" "$FAKE/calls.log" || true; }
listed() { [[ $(calls agents) -ge $1 ]]; }

code() { # command...: sets OUT and RC
    RC=0
    OUT=$("$@" 2>&1) || RC=$?
}

# --- card, start, open ------------------------------------------------------

card_never_overwrites() {
    local a b before
    export CLAUDE_JOB_DIR=$T/jobs/eb1305b4
    a=$(relay card 'A/B "x" $HOME' /srv/app)
    before=$(cat "$a")
    b=$(relay card 'A/B "x" $HOME' /srv/app)
    [[ $a == "$RELAY_DIR/A-B-x-HOME.md" && $b == "$RELAY_DIR/A-B-x-HOME-2.md" ]]
    [[ $(cat "$a") == "$before" ]]
    grep -qxF 'name: A/B "x" $HOME' "$a"
    grep -qxF 'cwd: /srv/app' "$a"
    grep -qxF 'from_id: eb1305b4' "$a"
    grep -qxF 'next_id:' "$a"
    grep -qE '^created: [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$' "$a"
    [[ $(stat -c %a "$RELAY_DIR") == 700 && $(stat -c %a "$a") == 600 ]]
}

card_persian_name() {
    local a
    a=$(LC_ALL=C relay card 'می‌روم' /srv/app)
    [[ $a == "$RELAY_DIR/می-روم.md" ]]
    grep -qxF 'name: می‌روم' "$a"
    [[ $(relay card '///' /srv/app) == "$RELAY_DIR/card.md" ]]
}

card_write_failure_stops() {
    # No file may grow, as on a full disk: the card is made but cannot be written.
    code bash -c 'trap "" XFSZ; ulimit -f 0; timeout 20 bash "$1" card Foo /srv/app' _ "$RELAY"
    [[ $RC == 1 && $OUT == *"cannot write"* ]]
    [[ $(ls -A "$RELAY_DIR") == Foo.md ]]
}

card_strips_next() {
    local a
    a=$(relay card 'NEXT Foo' /srv/app)
    grep -qxF 'name: Foo' "$a"
    grep -qxF 'from_id:' "$a"
}

start_writes_next_id_and_flags() {
    local card name='A/B "x" $HOME می‌روم'
    export CLAUDE_JOB_DIR=$T/home/jobs/eb1305b4
    mkdir -p "$CLAUDE_JOB_DIR"
    echo '{"respawnFlags":["--agent","claude","--name","Foo","--model","haiku","--effort","high","--permission-mode","auto"]}' \
        >"$CLAUDE_JOB_DIR/state.json"
    card=$(relay card "$name" "$T/work")
    printf 'next_id: in the body\n---\n' >>"$card"
    [[ $(relay start "$card") == ab12cd34 ]]
    called --bg --name "NEXT $name" --model haiku --effort high --permission-mode auto "/park open $card"
    grep -qxF "in $T/work claudecode=unset" "$FAKE/calls.log"
    grep -qxF 'next_id: ab12cd34' "$card"
    grep -qxF 'next_id: in the body' "$card"
    [[ $(stat -c %a "$card") == 600 ]]
    [[ $(ls -A "$RELAY_DIR") == "${card##*/}" ]]
}

start_untrusted_keeps_card() {
    local card
    : >"$FAKE/untrusted"
    card=$(relay card Foo "$T/work")
    code relay start "$card"
    [[ $RC == 1 && $OUT == *"not trusted"* ]]
    grep -qxF 'next_id:' "$card"
}

start_fails_when_folder_gone() {
    local card
    card=$(relay card Foo "$T/gone")
    code relay start "$card"
    [[ $RC == 1 && $OUT == *"$T/gone"* ]]
    sed -i 's/^cwd:.*/cwd:/' "$card"
    code relay start "$card"
    [[ $RC == 1 && $OUT == *"names no folder"* ]]
    grep -qxF 'next_id:' "$card"
    [[ $(calls --bg) == 0 ]]
}

open_moves_without_overwriting() {
    local a b
    a=$(relay card Foo "$T/work")
    [[ $(relay open "$a") == "$RELAY_DIR/done/Foo.md" ]]
    b=$(relay card Foo "$T/work")
    echo second >>"$b"
    [[ $(relay open "$b") == "$RELAY_DIR/done/Foo-2.md" ]]
    [[ ! -e $a && $(tail -n 1 "$RELAY_DIR/done/Foo.md") == --- ]]
}

# --- grey -------------------------------------------------------------------

repo() { # worktree...: a real repository in $T/repo, with one linked worktree per name
    local name
    git init -q "$T/repo"
    git -C "$T/repo" -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m start
    for name in "$@"; do git -C "$T/repo" worktree add -q -b "$name" "$T/$name"; done
}
warning() { echo "Do not delete the grey row Foo (abc), it holds the worktree $T/$1."; } # worktree
new_card() { # body: a card of the session abc
    CLAUDE_JOB_DIR=$T/jobs/abc relay card Foo "$T/repo" >"$T/card"
    printf '%s\n' "$1" >>"$(cat "$T/card")"
}

grey_finds_linked_worktree() {
    repo wt1 wt2 wt3 wt4
    mkdir "$T/wt1/sub"
    echo secret.env >"$T/repo/.git/info/exclude"
    : >"$T/wt4/secret.env"
    # Each closing mark, and one worktree twice.
    new_card "- \`$T/wt1/sub\` and $T/wt1.
- \"$T/wt2\", '$T/nowhere'
- (see $T/wt3); worktree=$T/wt3:
- ignored: $T/wt4/secret.env."
    [[ $(relay grey "$(cat "$T/card")") == "$(warning wt1; warning wt2; warning wt3; warning wt4)" ]]
}

grey_ignores_main_checkout() {
    repo
    : >"$T/repo/file"
    new_card "- $T/repo $T/repo/file $T/repo/.git $T/work / /nowhere/x"
    code relay grey "$(cat "$T/card")"
    [[ $RC == 0 && -z $OUT ]]
}

grey_keeps_older_row() {
    local older
    repo wt wt-2
    older="Do not delete the grey row old (id1), it holds the worktree $T/wt-2."
    new_card "## Git
$T/wt-2 $T/wt
## Grey row
$older

## Left running
None"
    [[ $(relay grey "$(cat "$T/card")") == "$older"$'\n'"$(warning wt)" ]]
}

grey_without_from_id() {
    local card older="Do not delete the grey row old (id1), it holds the worktree /gone."
    repo wt
    card=$(relay card Foo "$T/wt")
    [[ -z $(relay grey "$card") ]]
    printf '## Grey row\nNone\n' >>"$card"
    [[ -z $(relay grey "$card") ]]
    printf '%s\n' "$older" >>"$card"
    [[ $(relay grey "$card") == "$older" ]]
}

# --- answer, list, wait -----------------------------------------------------

answer_returns_text() {
    row aa idle
    line aa $'Where: here\nNext: "this"'
    line aa ''
    [[ $(relay answer aa) == $'Where: here\nNext: "this"' ]]
}

answer_waiting_is_2() {
    row aa waiting
    code relay answer aa
    [[ $RC == 2 ]]
}

answer_timeout_is_3() {
    row aa busy
    line aa ''
    code relay answer aa 0 0
    [[ $RC == 3 ]]
}

answer_needs_newer_line() {
    row aa idle
    line aa old
    code relay answer aa 1 0
    [[ $RC == 3 && $OUT != *old* ]]
    line aa ''
    code relay answer aa 1 0
    [[ $RC == 3 ]]
    line aa new
    [[ $(relay answer aa 1 0) == new ]]
}

answer_api_error_is_3() {
    row aa idle
    line aa 'API Error: Request blocked'
    code relay answer aa
    [[ $RC == 3 && $OUT == "API Error: Request blocked" ]]
    [[ -z $(relay answer aa 2>/dev/null || true) ]]
}

answer_survives_failed_listing() {
    row aa idle
    hook 1 'exit 1'
    hook 2 'line aa done'
    [[ $(relay answer aa 0 30) == done ]]
}

list_classes() {
    local card
    export CLAUDE_JOB_DIR=$T/jobs/self0000
    row self0000 busy
    row park0000 busy
    row done0000 idle
    row term0000 idle interactive
    row busy0000 busy
    row wait0000 waiting background 999999 'A "b" $c \d چک'
    row gone0000 idle
    row noid0000 idle interactive
    jq 'map(if .id == "gone0000" then del(.pid) | .status = null elif .id == "noid0000" then del(.id) else . end)' \
        "$FAKE/rows.json" >"$FAKE/rows.new"
    mv "$FAKE/rows.new" "$FAKE/rows.json"
    card=$(relay card one "$T/work")
    sed -i 's/^next_id:.*/next_id: park0000/' "$card"
    card=$(relay card two "$T/work")
    sed -i 's/^next_id:.*/next_id: done0000/' "$card"
    relay open "$card" >/dev/null
    [[ $(relay list) == "$(printf '%s\t%s\t%s\t%s\n' \
        self0000 self self0000 busy \
        park0000 parked park0000 busy \
        done0000 ready done0000 idle \
        term0000 terminal term0000 idle \
        busy0000 busy busy0000 busy \
        wait0000 ready 'A "b" $c \d چک' waiting \
        noid0000-sid terminal noid0000 idle)" ]]
}

list_fails_on_a_bad_listing() {
    local bad
    row aa idle
    for bad in 'exit 0' 'echo "{}"; exit 0' 'echo oops; exit 0'; do
        : >"$FAKE/calls.log"
        hook 1 "$bad"
        code relay list
        [[ $RC == 1 && $OUT == *"cannot list"* ]]
        : >"$FAKE/calls.log"
        code relay resume aa x
        [[ $RC == 1 && $OUT == *"cannot list"* ]]
    done
    [[ $(calls stop) == 0 ]]
}

wait_survives_failed_listing() {
    row aa idle
    hook 1 'exit 1'
    hook 2 'exit 0'
    relay wait aa 30
    [[ $(calls agents) == 3 ]]
}

wait_ignores_unknown_status() {
    row aa starting
    code relay wait aa 0
    [[ $RC == 3 ]]
    jq 'map(.status = null)' "$FAKE/rows.json" >"$FAKE/rows.new"
    mv "$FAKE/rows.new" "$FAKE/rows.json"
    code relay wait aa 0
    [[ $RC == 3 ]]
    echo waiting >"$FAKE/seq"
    relay wait aa 0
}

wait_ends_when_not_busy() {
    row aa busy
    printf 'busy\nbusy\nidle\n' >"$FAKE/seq"
    relay wait aa 30
    [[ $(calls agents) == 3 ]]
    relay wait nobody 30
    row bb busy
    code relay wait bb 0
    [[ $RC == 3 ]]
}

# --- resume -----------------------------------------------------------------

resume_waits_for_process() {
    local pid
    pid=$(process)
    echo "$pid" >"$FAKE/pid"
    row aa idle background "$pid"
    line aa one
    line aa two
    : >"$FAKE/lastline"
    local out
    out=$(relay resume aa 'say "it" $HOME now' 2>"$T/err")
    # Only the number of finished lines: after the old process, before the new one.
    [[ $out == 3 ]]
    grep -q 'woke session aa-sid' "$T/err"
    called --resume aa-sid --bg 'say "it" $HOME now'
    grep -qxF "in $T/work" "$FAKE/calls.log"
    [[ $(calls 'stop cccc0001') == 0 ]]
}

resume_allows_parked() {
    local pid card
    pid=$(process)
    echo "$pid" >"$FAKE/pid"
    row aa waiting background "$pid"
    state aa 0 "$QUESTION"
    typed aa
    card=$(relay card one "$T/work")
    sed -i 's/^next_id:.*/next_id: aa/' "$card"
    relay resume aa again >/dev/null
}

resume_refuses_busy() {
    local card
    row aa busy
    code relay resume aa x
    [[ $RC == 4 ]]
    # Also when a card names it, so that its class is "parked".
    card=$(relay card one "$T/work")
    sed -i 's/^next_id:.*/next_id: aa/' "$card"
    code relay resume aa x
    [[ $RC == 4 && $(calls stop) == 0 ]]
}

resume_refuses_self_terminal_gone() {
    export CLAUDE_JOB_DIR=$T/jobs/me
    row me idle
    row term idle interactive
    local id
    for id in me term nobody; do
        code relay resume "$id" x
        [[ $RC == 1 ]]
    done
    [[ $(calls stop) == 0 ]]
}

resume_copy_fails() {
    local pid
    pid=$(process)
    : >"$FAKE/copy"
    row aa idle background "$pid"
    code relay resume aa x
    [[ $RC == 1 && $OUT == *"started a copy"* ]]
    [[ $OUT == *"aa is stopped"*"claude --resume aa-sid --bg"* ]]
    [[ $(calls 'stop cccc0001') == 1 ]]
}

resume_needs_three_same_polls() {
    local statuses
    row aa idle
    for statuses in 'idle idle busy' 'idle waiting idle' 'idle gone'; do
        printf '%s\n' $statuses >"$FAKE/seq"
        code relay resume aa x
        [[ $RC == 4 && $OUT == *"aa changed"* ]]
        echo '[]' >"$FAKE/rows.json"
        row aa idle
    done
    [[ $(calls stop) == 0 ]]
}

resume_keeps_when_user_typed() {
    row aa idle
    typed aa
    hook 2 'typed aa'
    code relay resume aa x
    [[ $RC == 4 && $OUT == *"the user wrote there"* && $(calls stop) == 0 ]]
}

# A message that makes the session busy is reported as the user's, not as a mere change.
resume_says_user_wrote() {
    row aa idle
    printf 'idle\nidle\nbusy\n' >"$FAKE/seq"
    hook 3 'typed aa'
    code relay resume aa x
    [[ $RC == 4 && $OUT == *"the user wrote there"* && $(calls stop) == 0 ]]
}

resume_saves_open_question() {
    local pid saved
    pid=$(process)
    echo "$pid" >"$FAKE/pid"
    row aa waiting background "$pid"
    state aa 0 "$QUESTION"
    relay resume aa x >/dev/null 2>&1
    saved=$RELAY_DIR/questions/aa.json
    [[ $(jq -cS . "$saved") == "$(jq -cS . <<<"$QUESTION")" ]]
    [[ $(calls 'questions saved') == 1 ]]
    [[ $(stat -c %a "$saved") == 600 && $(stat -c %a "$RELAY_DIR/questions") == 700 ]]
}

# A saved question that is not [] has not reached a card yet.
resume_keeps_uncopied_question() {
    local pid saved=$RELAY_DIR/questions/aa.json
    mkdir -p "$RELAY_DIR/questions"
    echo "$QUESTION" >"$saved"
    : >"$FAKE/copy" # the start fails, which leaves the saved file to look at
    row aa idle
    code relay resume aa x
    [[ $(cat "$saved") == "$QUESTION" ]]
    # Copied ([]) or never written: the file says that nothing is open.
    echo '[]' >"$saved"
    for _ in copied missing; do
        echo '[]' >"$FAKE/rows.json"
        row aa idle
        code relay resume aa x
        [[ $(cat "$saved") == '[]' ]]
        mv "$saved" "$T/old"
    done
    # A question that is open now replaces the saved one.
    echo '["old"]' >"$saved"
    echo '[]' >"$FAKE/rows.json"
    row aa waiting
    state aa 0 "$QUESTION"
    code relay resume aa x
    [[ $(jq -cS . "$saved") == "$(jq -cS . <<<"$QUESTION")" ]]
}

resume_keeps_permission_prompt() {
    local tasks questions
    row aa waiting
    code relay resume aa x # no state file
    [[ $RC == 5 && $OUT == *"aa waits for you"* ]]
    while read -r tasks questions; do
        state aa "$tasks" "$questions"
        code relay resume aa x
        [[ $RC == 5 ]]
    done <<'CASES'
0 null
0 []
0 {"a":1}
1 [{"question":"q","options":[]}]
null [{"question":"q","options":[]}]
CASES
    : >"$CLAUDE_HOME/jobs/aa/state.json"
    code relay resume aa x
    [[ $RC == 5 && $(calls stop) == 0 ]]
}

resume_keeps_running_tasks() {
    row aa idle
    state aa 2 '[]'
    code relay resume aa x
    [[ $RC == 4 && $(calls stop) == 0 ]]
}

resume_keeps_when_question_not_saved() {
    row aa waiting
    state aa 0 "$QUESTION"
    mkdir -p "$RELAY_DIR/questions/aa.json" # cannot be written
    code relay resume aa x
    [[ $RC == 1 && $OUT == *"cannot save"* && $(calls stop) == 0 ]]
}

resume_keeps_when_folder_gone() {
    row aa idle
    jq 'map(.cwd = "/nowhere/at/all")' "$FAKE/rows.json" >"$FAKE/rows.new"
    mv "$FAKE/rows.new" "$FAKE/rows.json"
    code relay resume aa x
    [[ $RC == 1 && $OUT == *"no folder"* && $(calls stop) == 0 ]]
}

resume_copy_stop_fails() {
    local pid
    pid=$(process)
    : >"$FAKE/copy"
    : >"$FAKE/nostop.cccc0001"
    row aa idle background "$pid"
    code relay resume aa x
    [[ $RC == 1 && $OUT == *"The copy still runs"* ]]
}

resume_keeps_other_session() {
    row aa idle
    hook 2 'change "map(.sessionId = \"other\")"'
    code relay resume aa x
    [[ $RC == 4 && $(calls stop) == 0 ]]
}

resume_refuses_unknown_status() {
    row aa starting
    code relay resume aa x
    [[ $RC == 1 && $OUT == *"status 'starting'"* && $(calls stop) == 0 ]]
}

resume_reports_failed_start() {
    local pid
    pid=$(process)
    echo "$pid" >"$FAKE/pid"
    : >"$FAKE/noresume"
    row aa idle background "$pid"
    code relay resume aa x
    [[ $RC == 1 && $OUT == *"aa is stopped and was not resumed"*"No conversation found"* ]]
}

resume_gives_up_when_process_stays() {
    local pid
    pid=$(process)
    echo "$pid" >"$FAKE/pid"
    : >"$FAKE/stubborn"
    row aa idle background "$pid"
    code env RELAY_END_WAIT=1 bash "$RELAY" resume aa x
    [[ $RC == 1 && $OUT == *"did not end in 1 s"* && $(calls --resume) == 0 ]]
    kill "$pid"
}

# --- retire -----------------------------------------------------------------

retire_stops_idle() {
    row aa idle
    typed aa
    relay retire aa
    await logged 'aa stopped'
    [[ $(calls 'stop aa') == 1 && $(wc -l <"$RELAY_DIR/relay.log") == 1 ]]
    # One listing at the call, then 15 idle ones.
    [[ $(calls agents) == 16 ]]
}

retire_keeps_when_user_typed() {
    local how case cases=()
    # Each case waits for 15 polls, so they run at once.
    for how in typed queued bash_input command_name command_message interrupted local_command; do
        (
            setup "retire_$how"
            row aa busy
            typed aa
            relay retire aa
            "$how" aa
            echo idle >"$FAKE/seq"
            await logged 'aa kept: a new message'
            [[ $(calls stop) == 0 ]]
        ) &
        cases+=($!)
    done
    for case in "${cases[@]}"; do wait "$case"; done
}

# Lines the session writes itself: tool results, skill bodies, command output.
retire_ignores_other_lines() {
    row aa busy
    typed aa
    relay retire aa
    shell aa '{"type":"user","message":{"content":[{"type":"tool_result","content":"<command-name>"}]}}'
    shell aa '{"type":"user","isMeta":true,"message":{"content":"<command-name>/park</command-name>"}}'
    shell aa '{"type":"user","message":{"content":"<local-command-stdout>ok</local-command-stdout>"}}'
    shell aa '{"type":"user","origin":{"kind":"task-notification"},"message":{"content":"<command-name>"}}'
    shell aa '{"type":"system","subtype":"local_command","content":"<local-command-stdout>ok</local-command-stdout>"}'
    echo idle >"$FAKE/seq"
    await logged 'aa stopped'
}

retire_keeps_late_message() {
    row aa idle
    typed aa
    hook 3 'typed aa' # after the first idle poll
    relay retire aa
    await logged 'aa kept: a new message'
    [[ $(calls stop) == 0 ]]
}

retire_keeps_other_session() {
    row aa idle
    typed aa
    hook 2 'change "map(.sessionId = \"other\")"'
    relay retire aa
    await logged 'aa kept: not the same session'
    [[ $(calls stop) == 0 ]]
}

retire_keeps_terminal() {
    row aa idle interactive
    typed aa
    relay retire aa
    await logged 'aa kept: not the same session'
    [[ $(calls stop) == 0 ]]
}

retire_logs_failed_stop() {
    row aa idle
    typed aa
    : >"$FAKE/nostop"
    relay retire aa
    await logged 'aa kept: stop failed'
    [[ $(wc -l <"$RELAY_DIR/relay.log") == 1 ]]
}

retire_keeps_while_busy() {
    local out
    row aa busy
    typed aa
    # Returns at once: a child that held stdout would block this substitution.
    out=$(timeout 10 bash "$RELAY" retire aa)
    await listed 6
    [[ -z $out && $(calls stop) == 0 && ! -e $RELAY_DIR/relay.log ]]
    echo gone >"$FAKE/seq"
    await logged 'aa kept: not running'
}

retire_needs_fifteen_idle_in_a_row() {
    local fourteen
    row aa busy
    typed aa
    fourteen=$(printf 'idle\n%.0s' {1..14})
    printf '%s\n' busy "$fourteen" waiting "$fourteen" busy gone >"$FAKE/seq"
    relay retire aa
    await logged 'aa kept: not running'
    [[ $(calls stop) == 0 ]]
}

retire_failed_listing_resets_idle() {
    row aa idle
    typed aa
    hook 12 'exit 1' # after 10 idle polls, then 10 more
    hook 23 'change "[]"'
    relay retire aa
    await logged 'aa kept: not running'
    [[ $(calls stop) == 0 ]]
}

retire_gives_up() {
    row aa busy
    typed aa
    RELAY_RETIRE_POLLS=3 relay retire aa
    await logged 'aa kept: never idle'
    [[ $(calls agents) == 4 && $(calls stop) == 0 ]]
}

retire_logs_failed_listing() {
    row aa idle
    hook 1 'exit 1'
    relay retire aa
    logged 'aa kept: cannot list the sessions'
}

retire_keeps_without_transcript() {
    row aa idle
    relay retire aa
    logged 'aa kept: no transcript'
    [[ $(calls stop) == 0 ]]
}

retire_outlives_the_caller() {
    local caller
    row aa busy
    typed aa
    # A slow setsid, as on a loaded machine: retire must not return before the child is detached.
    mkdir "$T/bin"
    printf '#!/usr/bin/env bash\nsleep 0.5\nexec %q "$@"\n' "$(command -v setsid)" >"$T/bin/setsid"
    chmod +x "$T/bin/setsid"
    setsid bash -c 'PATH=$3:$PATH bash "$1" retire aa; : >"$2"; sleep 30' _ "$RELAY" "$T/called" "$T/bin" \
        >/dev/null 2>&1 &
    caller=$!
    await test -e "$T/called"
    kill -- "-$caller" # the whole process group, as at the end of a turn
    echo idle >"$FAKE/seq"
    await logged 'aa stopped'
}

# --- servers ----------------------------------------------------------------

LISTEN='import socket, sys, time
s = socket.socket()
s.bind(("127.0.0.1", 0))  # any free port
s.listen()
open(sys.argv[1], "w").close()
time.sleep(180)'

# What marks the shell of a background command, as in a real session.
SNAPSHOT=/nowhere/.claude/shell-snapshots/snapshot-bash-x.sh

# A running row whose process is real and has one child per argument. A background command is a shell
# with the session's id in its environment and a snapshot path in its arguments:
#   serve, deep  one with a server below it, directly or one shell further down
#   fork         one whose server runs from a forked copy of the shell
#   double       one with two servers
#   hidden       one with a server whose shell has no snapshot path in its arguments
#   zsh          one with a server, run by zsh
#   orphan       one with a server whose parent is gone, as after a stop and resume
#   job          one without a server
#   other        one of another session, with a server
# Not background commands: mcp, a server that is no shell, and plain, a shell without a snapshot.
# The sessions file says $2, and state.json counts the background commands. The process id is in $PID.
session() { # id status-in-sessions-file child...
    local id=$1 status=$2 i tasks sid
    # Its own session id: processes are found by it, and the tests run at once.
    sid=$id-${ROOT##*/}-${T##*/}-$((++SESSIONS))
    ln -sf "$id-sid.jsonl" "$CLAUDE_HOME/projects/p/$sid.jsonl"
    shift 2
    mkdir -p "$T/up.$id" "$CLAUDE_HOME/sessions" "$T/bin"
    ln -sf "$(command -v bash)" "$T/bin/zsh"
    # Its own process group, so that cleanup ends the whole tree.
    PID=$(LISTEN=$LISTEN SNAPSHOT=$SNAPSHOT ZSH=$T/bin/zsh SID=$sid setsid_tree "$T/up.$id" "$@")
    echo "$PID" >>"$T/groups"
    for ((i = 1; i <= $#; i++)); do await test -e "$T/up.$id/$i"; done
    row "$id" busy background "$PID"
    jq --arg id "$id" --arg s "$sid" 'map(if .id == $id then .sessionId = $s else . end)' \
        "$FAKE/rows.json" >"$FAKE/rows.new"
    mv "$FAKE/rows.new" "$FAKE/rows.json"
    echo "{\"status\":\"$status\",\"jobId\":\"$id\"}" >"$CLAUDE_HOME/sessions/$PID.json"
    tasks=$(printf '%s\n' "$@" | grep -cvxE 'mcp|plain|other' || true)
    inflight "$id" "$tasks" 0 '["local_bash"]'
}
setsid_tree() { # ready-folder child...
    setsid bash -c '
        dir=$1 n=0
        shift
        # The "; :" keeps a shell from replacing itself with its last command.
        serve="python3 -I -c \"\$LISTEN\" \"\$1\"; :"
        background() { CLAUDE_CODE_SESSION_ID=$SID "$1" -c "$2" "$SNAPSHOT" "$3"; }
        for child; do
            n=$((n + 1))
            case $child in
                serve) background bash "$serve" "$dir/$n" & ;;
                zsh) background "$ZSH" "$serve" "$dir/$n" & ;;
                deep) inner=$serve background bash "bash -c \"\$inner\" x \"\$1\"; :" "$dir/$n" & ;;
                fork) background bash "( $serve ); :" "$dir/$n" & ;;
                double) background bash "python3 -I -c \"\$LISTEN\" \"\$1.too\" & until [[ -e \$1.too ]]; do sleep 0.05; done; $serve" "$dir/$n" & ;;
                hidden) SNAPSHOT=__CLAUDE_CC_COMMAND_TEXT background bash "$serve" "$dir/$n" & ;;
                orphan) (background bash "$serve" "$dir/$n" &) ;;
                job) background bash ": >\"\$1\"; sleep 180; :" "$dir/$n" & ;;
                other) SID=$SID-2 background bash "$serve" "$dir/$n" & ;;
                mcp) python3 -I -c "$LISTEN" "$dir/$n" & ;;
                plain) CLAUDE_CODE_SESSION_ID=$SID bash -c "$serve" x "$dir/$n" & ;;
            esac
        done
        # Stays when every child is an orphan.
        sleep 180
        wait' _ "$@" >/dev/null 2>&1 &
    echo $!
}
inflight() { # id tasks queued kinds [drainable-monitors]
    mkdir -p "$CLAUDE_HOME/jobs/$1"
    printf '{"inFlight":{"tasks":%s,"queued":%s,"kinds":%s,"drainableMonitors":%s},"block":{"questions":[]}}' "$2" "$3" "$4" "${5:-0}" \
        >"$CLAUDE_HOME/jobs/$1/state.json"
}
cleanup() { # end every process tree of this test
    local group
    [[ ! -f $T/groups ]] || while read -r group; do kill -- "-$group" 2>/dev/null || true; done <"$T/groups"
}
classes() { relay list | cut -f 1,2,4 | tr '\t\n' ' ,'; } # "id class status,..."
is_busy() { [[ $(classes) == "aa busy busy," ]]; }

list_server_is_ready() {
    local card
    session aa shell serve mcp plain other
    session bb shell deep serve
    session cc shell serve
    card=$(relay card one "$T/work")
    sed -i 's/^next_id:.*/next_id: cc/' "$card"
    row c busy # its id is part of "cc"
    [[ $(classes) == "aa ready server,bb ready server,cc parked server,c busy busy," ]]
}

# After a stop and resume the server is no child of the session. A fork of its shell is no second
# command, and zsh counts like bash.
list_server_outside_the_session_is_ready() {
    local shell
    session aa shell orphan
    shell=$(pgrep -f "$T/up.aa/1" | head -n 1)
    [[ $(ps -o ppid= -p "$shell") -ne $PID ]]
    session bb shell fork
    session cc shell zsh
    session dd shell hidden
    [[ $(classes) == "aa ready server,bb ready server,cc ready server,dd ready server," ]]
}

# A shell whose environment cannot be read might be a command of this session. One that has ended is
# not: it is gone, or a zombie, which also denies the read.
list_unreadable_environment_is_busy() {
    local zombie other
    session aa shell serve
    # The ps lists one more shell, $OTHER. The grep cannot read its environment.
    printf '#!/usr/bin/env bash\n%q "$@"\necho "$OTHER 1 9999 bash bash -c %s"\n' \
        "$(command -v ps)" "$SNAPSHOT" >"$T/bin/ps"
    printf '#!/usr/bin/env bash\n[[ "$*" != */$OTHER/environ ]] || exit 2\nexec %q "$@"\n' \
        "$(command -v grep)" >"$T/bin/grep"
    chmod +x "$T/bin/ps" "$T/bin/grep"
    setsid bash -c 'true & echo $! >"$1"; exec sleep 180' _ "$T/zombie" >/dev/null 2>&1 &
    echo $! >>"$T/groups"
    await test -s "$T/zombie"
    zombie=$(cat "$T/zombie")
    other=$(alive)
    [[ $(PATH=$T/bin:$PATH OTHER=$other classes) == "aa busy busy," ]]
    for other in 999999999 "$zombie"; do
        [[ $(PATH=$T/bin:$PATH OTHER=$other classes) == "aa ready server," ]]
    done
}

list_shell_without_port_is_busy() {
    session aa shell job
    is_busy
    # No command at all: nothing says that a server is what runs.
    inflight aa 0 0 '["local_bash"]'
    echo '[]' >"$FAKE/rows.json"
    session aa shell mcp
    inflight aa 0 0 '["local_bash"]'
    is_busy
}

list_server_plus_job_is_busy() {
    session aa shell serve job
    is_busy
    # The count must match the bash children, in both directions.
    echo '[]' >"$FAKE/rows.json"
    session aa shell serve
    inflight aa 2 0 '["local_bash"]'
    is_busy
    echo '[]' >"$FAKE/rows.json"
    session aa shell serve serve
    inflight aa 1 0 '["local_bash"]'
    is_busy
    # Two servers in one command do not make up for a job.
    echo '[]' >"$FAKE/rows.json"
    session aa shell double job
    is_busy
}

list_server_plus_subagent_is_busy() {
    local tasks queued monitors kinds file
    session aa shell serve
    while read -r tasks queued monitors kinds; do
        inflight aa "$tasks" "$queued" "$kinds" "$monitors"
        is_busy
    done <<'CASES'
2 0 0 ["local_bash","local_agent"]
1 0 0 ["local_agent"]
1 0 0 ["local_bash","local_agent"]
1 0 0 []
1 0 0 null
1 1 0 ["local_bash"]
1 null 0 ["local_bash"]
null 0 0 ["local_bash"]
1 0 1 ["local_bash"]
1 0 null ["local_bash"]
CASES
    # The sessions file of the process must be the one of this job.
    inflight aa 1 0 '["local_bash"]'
    cp "$CLAUDE_HOME/sessions/$PID.json" "$T/saved"
    echo '{"status":"shell","jobId":"zz"}' >"$CLAUDE_HOME/sessions/$PID.json"
    is_busy
    cp "$T/saved" "$CLAUDE_HOME/sessions/$PID.json"
    # Missing or unreadable means busy.
    inflight aa 1 0 '["local_bash"]'
    [[ $(classes) == "aa ready server," ]]
    for file in "$CLAUDE_HOME/jobs/aa/state.json" "$CLAUDE_HOME/sessions/$PID.json"; do
        cp "$file" "$T/saved"
        echo '{' >"$file"
        is_busy
        mv "$file" "$T/gone.${file##*/}"
        is_busy
        cp "$T/saved" "$file"
    done
}

list_model_working_with_server_is_busy() {
    session aa busy serve
    is_busy
}

resume_with_server() {
    session aa shell serve job
    code relay resume aa x
    [[ $RC == 4 && $OUT == *"aa is busy"* && $(calls stop) == 0 ]]
    echo '[]' >"$FAKE/rows.json"
    session aa shell serve
    echo "$PID" >"$FAKE/pid"
    [[ $(relay resume aa x 2>/dev/null) == 0 ]]
    [[ $(calls 'stop aa') == 1 && $(calls --resume) == 1 ]]
}

wait_returns_for_server() {
    session aa shell job
    code relay wait aa 0
    [[ $RC == 3 ]]
    echo '[]' >"$FAKE/rows.json"
    session aa shell serve
    relay wait aa 0
}

# The listening process must be 10 minutes old. A ps that gives the ages says so without the wait.
list_server_needs_ten_minutes() {
    local listener other expect
    unset RELAY_SERVER_AGE
    session aa shell serve mcp # the second child is a server that is no background command
    printf '#!/usr/bin/env bash\n%q "$@" | awk -v l="$LISTENER_AGE" -v o="$OTHER_AGE" -v m="$MCP_AGE" %q\n' \
        "$(command -v ps)" '{ $3 = $4 !~ /^python/ ? o : /up[.]aa\/2$/ ? m : l; print }' >"$T/bin/ps"
    chmod +x "$T/bin/ps"
    while read -r listener other mcp expect; do
        [[ $(PATH=$T/bin:$PATH LISTENER_AGE=$listener OTHER_AGE=$other MCP_AGE=$mcp classes) == "aa $expect," ]]
    done <<'CASES'
599 9999 9999 busy busy
600 1 9999 ready server
9999 9999 1 ready server
CASES
}

young_server_is_busy() {
    unset RELAY_SERVER_AGE
    session aa shell serve
    is_busy
    code relay wait aa 0
    [[ $RC == 3 ]]
    code relay resume aa x
    [[ $RC == 4 && $(calls stop) == 0 ]]
}

# The session that retires has just decided that only servers stay, so their age does not count.
# The server's parent is gone, as after a stop and resume.
retire_with_server() {
    unset RELAY_SERVER_AGE
    session aa shell orphan
    typed aa
    relay retire aa
    await logged 'aa stopped'
    [[ $(calls 'stop aa') == 1 ]]
}

# --- remote control ---------------------------------------------------------

alive() { # a process that stands for a running session, ended by cleanup
    local pid
    pid=$(setsid_tree "$T" </dev/null)
    echo "$pid" >>"$T/groups"
    echo "$pid"
}
bridge() { # pid jobId on|off|empty: a sessions file
    mkdir -p "$CLAUDE_HOME/sessions"
    jq -n --arg j "$2" --arg b "$3" '{jobId: $j, bridgeSessionId: {on: "session_x", off: null, empty: ""}[$b]}' \
        >"$CLAUDE_HOME/sessions/$1.json"
}
starts() { # on|off name card: whether start turns remote control on
    local flags=()
    [[ $1 == off ]] || flags=(--remote-control "NEXT $2")
    : >"$FAKE/calls.log"
    relay start "$3" >/dev/null
    called --bg --name "NEXT $2" "${flags[@]}" "/park open $3"
}

start_decides_own_card_afresh() {
    local card name='A "b"' mine
    export CLAUDE_JOB_DIR=$T/jobs/me000000
    mine=$(alive)
    bridge "$mine" me000000 off
    card=$(relay card "$name" "$T/work")
    [[ $(grep -c remote "$card") == 0 ]] # nothing is kept on the card
    bridge "$mine" me000000 on
    starts on "$name" "$card"
    bridge "$mine" me000000 off
    starts off "$name" "$card"
    bridge "$mine" me000000 empty
    starts off "$name" "$card"
}

# A background session is found by its job id, never by CLAUDE_PID, and only by a file of a live process.
start_finds_own_file_by_job() {
    local card a b c
    export CLAUDE_JOB_DIR=$T/jobs/me000000
    a=$(alive) b=$(alive) c=$(alive)
    export CLAUDE_PID=$b
    card=$(relay card Foo "$T/work")
    bridge "$b" other000 on
    starts off Foo "$card"
    bridge "$a" me000000 on
    bridge "$b" other000 off
    starts on Foo "$card"
    bridge "$a" me000000 off
    bridge "$b" other000 on
    starts off Foo "$card"
    # Two files for one job, one without a bridge: in doubt it is off.
    bridge "$a" me000000 on
    bridge "$c" me000000 off
    starts off Foo "$card"
    # A file that cannot be read does not hide the own one, and the file of a dead process does not count.
    bridge "$c" me000000 on
    bridge 999999999 me000000 off
    echo '{' >"$CLAUDE_HOME/sessions/00.json"
    starts on Foo "$card"
    bridge "$a" me000000 off
    bridge "$c" me000000 off
    bridge 999999999 me000000 on
    starts off Foo "$card"
}

start_never_for_another_card() {
    local card mine
    mine=$(alive)
    export CLAUDE_JOB_DIR=$T/jobs/other000
    card=$(relay card Foo "$T/work")
    export CLAUDE_JOB_DIR=$T/jobs/me000000
    bridge "$mine" me000000 on
    starts off Foo "$card"
    # A terminal card is not a background session's own.
    unset CLAUDE_JOB_DIR
    card=$(relay card Bar "$T/work")
    export CLAUDE_JOB_DIR=$T/jobs/me000000
    starts off Bar "$card"
}

# A terminal session is found by CLAUDE_PID. A plain shell has none: it is unknown.
start_in_a_terminal() {
    local card mine
    mine=$(alive)
    export CLAUDE_PID=$mine
    bridge "$mine" x on
    card=$(relay card Foo "$T/work")
    starts on Foo "$card"
    bridge "$mine" x off
    starts off Foo "$card"
    bridge "$mine" x on
    unset CLAUDE_PID
    starts off Foo "$card"
}

# --- install ----------------------------------------------------------------

install_links_and_refuses() {
    export HOME=$T/user
    local link=$HOME/.claude/skills/park src=$REPO/skills/park
    bash "$REPO/install.sh"
    [[ -L $link && $(readlink "$link") == "$src" ]]
    bash "$REPO/install.sh" # a second run is fine
    [[ $(readlink "$link") == "$src" && ! -e $src/park ]]
    bash "$REPO/install.sh" uninstall
    [[ ! -e $link && ! -L $link && -f $src/relay.sh ]]
    bash "$REPO/install.sh" uninstall # nothing there is fine

    # Another link, also a broken one: both commands leave it.
    ln -s "$T/other" "$link"
    code bash "$REPO/install.sh"
    [[ $RC == 1 && $(readlink "$link") == "$T/other" ]]
    code bash "$REPO/install.sh" uninstall
    [[ $RC == 1 && $(readlink "$link") == "$T/other" ]]

    # A real folder: both commands leave it.
    export HOME=$T/user2
    link=$HOME/.claude/skills/park
    mkdir -p "$link"
    echo mine >"$link/SKILL.md"
    code bash "$REPO/install.sh"
    [[ $RC == 1 && ! -L $link && $(ls -A "$link") == SKILL.md ]]
    code bash "$REPO/install.sh" uninstall
    [[ $RC == 1 && $(cat "$link/SKILL.md") == mine ]]

    export HOME=$T/user3
    code bash "$REPO/install.sh" nonsense
    [[ $RC == 1 && $OUT == *usage* ]]
}

never_deletes() {
    local n
    n=$(cat "$ROOT"/*/fake/calls.log | grep -cE '(^| )rm( |$)' || true)
    [[ $n == 0 ]]
    n=$(grep -cE '\brm\b' "$RELAY" || true)
    [[ $n == 0 ]]
}

# ---------------------------------------------------------------------------

# The slowest first, so that the run does not end on one of them.
tests=(retire_needs_fifteen_idle_in_a_row retire_with_server resume_keeps_permission_prompt
    resume_keeps_uncopied_question card_never_overwrites card_persian_name
    card_write_failure_stops card_strips_next start_writes_next_id_and_flags list_fails_on_a_bad_listing
    wait_survives_failed_listing resume_needs_three_same_polls resume_keeps_when_user_typed
    resume_keeps_other_session resume_refuses_unknown_status resume_reports_failed_start
    resume_gives_up_when_process_stays retire_ignores_other_lines retire_keeps_late_message
    retire_keeps_other_session retire_keeps_terminal retire_logs_failed_stop start_untrusted_keeps_card
    open_moves_without_overwriting answer_returns_text answer_waiting_is_2 answer_timeout_is_3
    answer_needs_newer_line list_classes wait_ends_when_not_busy resume_waits_for_process resume_allows_parked
    resume_refuses_busy resume_refuses_self_terminal_gone resume_copy_fails retire_stops_idle
    retire_keeps_when_user_typed retire_keeps_while_busy retire_keeps_without_transcript
    retire_outlives_the_caller start_fails_when_folder_gone answer_api_error_is_3 answer_survives_failed_listing
    wait_ignores_unknown_status resume_says_user_wrote resume_saves_open_question resume_keeps_running_tasks
    resume_keeps_when_question_not_saved resume_keeps_when_folder_gone resume_copy_stop_fails
    retire_failed_listing_resets_idle retire_gives_up retire_logs_failed_listing grey_finds_linked_worktree
    grey_ignores_main_checkout grey_keeps_older_row grey_without_from_id install_links_and_refuses
    list_server_is_ready list_shell_without_port_is_busy list_server_plus_job_is_busy
    list_server_plus_subagent_is_busy list_model_working_with_server_is_busy resume_with_server
    wait_returns_for_server list_server_needs_ten_minutes young_server_is_busy
    list_server_outside_the_session_is_ready list_unreadable_environment_is_busy start_decides_own_card_afresh
    start_finds_own_file_by_job start_never_for_another_card start_in_a_terminal)

run() { # test
    # Not in an "if": there bash would ignore a failed assertion in the middle of a test.
    set +e
    (set -e; setup "$1"; trap cleanup EXIT; "$1") >"$ROOT/$1.out" 2>&1
    echo $? >"$ROOT/$1.rc"
}

# Each test has its own folder, so they run at once. never_deletes reads all their logs, so it runs last.
for t in "${tests[@]}"; do
    while (($(jobs -rp | wc -l) >= 12)); do wait -n; done
    run "$t" &
done
wait
run never_deletes

failed=0
for t in "${tests[@]}" never_deletes; do
    if [[ $(cat "$ROOT/$t.rc") == 0 ]]; then
        echo "ok $t"
    else
        echo "FAIL $t"
        sed 's/^/    /' "$ROOT/$t.out"
        failed=1
    fi
done
exit "$failed"
