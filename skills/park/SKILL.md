---
name: park
description: Use when the user types /park, /park all, /park <name> or /park open <card>, or asks to park this session or all sessions, to prepare for the next session, to make sure nothing is left behind, or to get the folder and the prompt for continuing tomorrow.
argument-hint: "[name | all | open <card>]"
---

# /park

Parking hands a session over to a new background session, `NEXT <name>`. The new one reads a **card**, answers in 3 lines and waits for `go`. Then the old one is stopped. Everything stays: never run `claude rm`, never delete a card or a worktree. The stopped session's row stays too, grey, under "Completed" in `claude agents`: the **grey row**.

Run the script as `"${CLAUDE_SKILL_DIR}/relay.sh" <command>`, written `relay <command>` below. Cards are in `~/.claude/relay/`.

## Which form

Arguments: `$ARGUMENTS`

- Empty, or a request in words to park this session: **Park this session**.
- `open <card>`: **Open a card**.
- `all`, a request to park all sessions, or anything else (a session name): **Park another session or all**.

## Park this session

A session that still waits for `go` on a card it opened is parked already: say "Already parked" and do nothing.

Ask nothing while parking. A question for the user goes on the card as the first question. `<own id>` is `basename "$CLAUDE_JOB_DIR"`; a terminal session has none.

1. **Save.** Follow the project's rules for ending a session, if it has any (CLAUDE.md, a roadmap, a ledger). Then let short jobs end, stop subagents, commit what the rules allow and write down what is unfinished. Push only where the project rules already say so. Done when no subagent runs and every background command has ended, except servers this session started that listen on a TCP port: those may stay. A detached server or container may stay too.
   A session that was stopped and woken may not see its earlier commands in the task list, so check with `ps` and `ss -ltnp` every command you remember starting. A job (not a server) that still runs is never stopped for parking: say what runs and end here. This session stays.
2. **Anything left?** Read `~/.claude/relay/questions/<own id>.json` if it exists: a question in it is still open, though you no longer remember it. If there is no next step and no open question, say "Nothing left to park" and name what would go if the user deletes the row: uncommitted changes, ignored files in its worktree, files in its scratch folder. End here, with no card and no new session.
3. **Card.** A session has one card. `grep -l "^from_id: <own id>$" ~/.claude/relay/*.md` finds one that still waits; a terminal session knows it from its own conversation. If there is one, keep its front matter and rewrite the body below it (a first question still open and the `## Grey row` lines stay). Otherwise make one:
   - Name: on the `self` row of `relay list`. A terminal session has no `self` row: take the row whose id is `${CLAUDE_SESSION_ID}` or its first 8 characters. No name: make a short one from the work.
   - Folder: where this session was started, which in a worktree is not the worktree. `jq -r '.originCwd // .cwd' "$CLAUDE_JOB_DIR/state.json"`; in a terminal, your primary working directory.
   - `relay card '<name>' '<folder>'` prints the card path. Single quotes keep the name unchanged; write a `'` inside it as `'\''`.
   - Append the body (see **Card body**) with `cat >>'<card>' <<'EOF'`, below the front matter.

   In both cases:
   - Copy scratch files that the next session needs to `~/.claude/relay/files/<card file name without .md>-<date and time>/` and put the new paths on the card.
   - A question file that holds more than `[]`: copy each question with all its options word for word under `## First question`, then write `[]` to the file.
   - Last, when every path is on the card: `relay grey <card>`. Put its output word for word under `## Grey row` at the end of the card, in place of what that section held; `None` when it prints nothing.
4. **Start.** A new card, or a kept one without a `next_id`: `relay start <card>` prints the new session's id. A card that has a `next_id`: `relay resume <next id> "/park open <card>"` prints `<count>`; only when it says that session is not running, use `relay start <card>`. On another failure this session stays and the card is kept: tell the user the message in one line and end here. For "not trusted": open Claude in that folder once, then `/park` again.
5. **Check.** `relay answer <next id> <count>` (no count after `start`), with a Bash timeout of 180000.
   - Exit 2: say "the new session waits for your permission". Exit 3: say it did not answer, or repeat the API error it printed. In both cases both sessions stay; end here.
   - Compare the 3 lines with what you know, and each repo's `git status --porcelain` and `HEAD` with the card's `Git` section.
   - A repo changed: the new session did more than read. Show the difference and end here; both stay.
   - A gap in the answer: correct the card or the notes, run `relay resume <next id> "/park open <card>"`, then `relay answer <next id> <count>` with the number it printed. At most twice. If it is still wrong or `resume` fails, both stay; tell the user what is wrong and end here.
6. **Leave.**
   - If the user wrote anything new while you were parking, answer that first and do not call `retire`. Say that this session stays and `NEXT <name>` is ready.
   - Background session: your last tool call is `relay retire <own id>`. It stops this session some seconds after the turn ends, unless the user writes first. A terminal session skips `retire`.
   - Then send one final message, complete on its own, made of these lines:

         Parked as NEXT <name>.
         <every line under `## Grey row`>

     Copy the `## Grey row` lines word for word; there are none when it says `None`. Only in a terminal session (`$CLAUDE_JOB_DIR` is not set) add: "Close this session with /exit."

## Card body

Use these headings. Write absolute paths, since the new session may start elsewhere. No passwords or tokens.

- `## Done`: what is finished.
- `## Next step`: one concrete action.
- `## First question`: what to ask the user first, including any question still unanswered. `None` if there is none.
- `## Limits`: what must still hold tomorrow, such as "do not deploy", and what is not yet approved.
- `## Notes to read`: roadmap, ledger, specs.
- `## Git`: for each repo and each git worktree you worked in, its path, branch, `HEAD` and `git status --porcelain`, taken now, before `start`.
- `## Left running`: processes left on purpose and how to check them. For each server: its port, pid, command and how to check it. It runs on after parking until the laptop is shut down, and the new session starts it again when it no longer runs and the work needs it: write that here, on the card only.
- `## Grey row`: filled from `relay grey`, which finds the worktrees by the paths on the card. When this session opened a card, copy that card's `## Grey row` lines here before running it, since the older row still holds those worktrees.

## Open a card

This overrides every other start-of-session rule, including "continue from the current step", until the user types `go`.

1. Read the card and the notes it names. Change nothing and run only reading commands.
2. Answer with only these lines, in plain text, without a question dialog (the old session would read an open dialog as a permission problem):

       Where: <where the work stands>
       Next: <the next step>
       First question: <the question, or None>
       needs input: type go to start

   One line each. If a folder or branch on the card is gone, say so in these lines.
3. Until the user's message is `go`, or clearly means it, answer messages as questions and start no work. An answer to the first question is not `go`: note it and say that `go` starts the work. The same `/park open` again means the card or notes were corrected: read and answer again.

On `go`:

1. Check what changed since the card's `created` date: git status and log, branch, open and merged PRs, leftover processes.
2. Say in one line what changed, if anything did. Stop only when the next step no longer makes sense.
3. `relay open <card>` moves the card to `done/`.
4. Continue with the next step under the project's usual rules. `go` approves nothing that was not approved before. A first question with options was an open dialog: ask it now with the question tool, unless the user has answered it. Ask any other unanswered first question before a step that needs it.

## Park another session or all

Typing the command is the consent: show the list and begin.

1. `relay list` prints `id`, `class`, `name`, `status` for each open session. Status `server` means that only servers run there: it counts as `idle`. For a name, match the name with or without `NEXT `. No match or several: show the rows and ask which one.
2. Act on the class of each row you are parking:

   | class | do |
   |---|---|
   | `ready` | park it (step 3) |
   | `busy` | run `relay wait <id>` as a background Bash command. Exit 0: park it (step 3). Exit 3, after 2 hours: "type /park there" |
   | `terminal` | only name it: "type /park there" |
   | `parked` | leave it, it is a `NEXT` session that already waits |
   | `self` | this session: **Park this session**, after all the others |

   From a terminal, your own session is the `terminal` row with id `${CLAUDE_SESSION_ID}` (or its first 8 characters). Treat it as `self`.
3. **Park one row at a time**, since two sessions in one repo would see each other's commits: the `ready` rows first, then the `busy` ones as they end. The next `resume` comes after this row is judged.
   - Note `<logged>`: `cat ~/.claude/relay/relay.log 2>/dev/null | grep -c ' <id> '`.
   - `relay resume <id> "/park"` stops the session and wakes it with `/park`, so that it parks itself. This is the only way to reach it: a message sent to it does not count as the user's. It prints `<count>`.
     - Exit 4, "the user wrote there": report "you wrote there, type /park there".
     - Exit 4, anything else (busy, changed, a running task): `relay wait <id>` in the background, then `resume` once more. A second exit 4: "type /park there".
     - Exit 5: it waits for the user. Report "answer it, then /park there".
     - Another failure: report its message.
   - As a background Bash command: `relay wait <id> && relay answer <id> <count> 1800`. It prints that session's last message when the turn is over; follow it this way, never with a `sleep` loop. Exit 2: it waits for the user. Exit 3: it has not finished, or it printed an API error.
   - **Did it park?** First wait for its new log line, at most 60 s: `timeout 60 bash -c 'until (($(cat ~/.claude/relay/relay.log 2>/dev/null | grep -c " <id> ") > <logged>)); do sleep 2; done'`. Then judge. Parked needs all three: the new log line says `stopped`, a card has the id as `from_id` with a `next_id` (`grep -l "^from_id: <id>$" ~/.claude/relay/*.md`), and `relay list` shows no row for it. A row whose `resume` failed is never parked. Card and row both there: it stayed, and the log line or its last message says why. No card: its last message says why, often that nothing was left to park.
4. **Summary.** For a name, report that session. For `all`, list: parked, nothing to park, still working, waits for you, type /park there, failed. Repeat every warning that a parked session gave: the `## Grey row` lines of each new card, word for word, and files that a deletion would take. End with `Safe to shut down: yes` only when every session is parked, waits as `NEXT` or had nothing to park, and a fresh `relay list` shows `idle` or `server` for every `parked` row and a row, `idle` or `server`, for the `next_id` of every waiting card of this run. A `NEXT` session that is busy, waits for a permission or has no row means `no`, with the reason. Then **Park this session** and put the summary in its final message, counting this session too: if it could not be parked, the answer is `no`.
