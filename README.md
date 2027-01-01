# /park for Claude Code

Stop tonight. Go on tomorrow.

`/park` is a skill that saves a Claude Code session today, so that you can continue it tomorrow.

[![The /park film: a car turns into its parking bay at night](media/loop.webp)](https://raminmz66.github.io/session-relay/media/park.mp4)

[Watch the film](https://raminmz66.github.io/session-relay/media/park.mp4) (54 seconds, works without sound)

You have three Claude Code sessions open and it is time to stop. Tomorrow you would have to find each folder again and explain where you were.

Type `/park` instead. Claude saves the work, writes a short card, and starts tomorrow's session right away. That new session reads the card and waits. In the morning you type `go`.

## How it works

1. **You type `/park`.** Claude wraps up: it commits what your project's rules allow and writes down what is unfinished.
2. **It writes a card.** What is done, the next step, the first question for you, and what must not happen.
3. **Tomorrow's session starts now.** It is called `NEXT <name>`. It reads the card and says in a few short lines what it understood. The old session checks the answer and corrects the card if something is missing.
4. **The old session stops**, unless you write in it again. Nothing is deleted.
5. **In the morning** you open `claude agents`, pick the `NEXT` session and type `go`. It first checks what changed overnight, such as a merged pull request.

The new session's answer looks like this:

```
Where: cause found, the discount is applied twice; no fix yet
Next: fix applyDiscount() and run the cart tests
First question: keep the old coupon codes valid?
needs input: type go to start
```

## Install

You need Linux, Claude Code with background sessions (`claude agents`), `git`, `jq` and `ss` (it lists open network ports).

```bash
git clone https://github.com/raminmz66/session-relay.git
cd session-relay
./install.sh
```

This links the skill to `~/.claude/skills/park`, so keep the folder. Update with `git pull`. Remove the link with `./install.sh uninstall`.

Tested on Ubuntu 22.04 with Claude Code 2.1.358. macOS does not work yet, because the script uses `ss` and `/proc`.

## Commands

| Command | What it does |
|---|---|
| `/park` | Parks the session you type it in |
| `/park <name>` | Parks another session |
| `/park all` | Parks the open background sessions one after another, lists those it could not park, and says if it is safe to shut down |

If a session has remote control on, its `NEXT` session has it on too, so you can type `go` on your phone.

In a normal terminal, type `/park` in the session itself and close it with `/exit`.

## Limits it keeps

- Nothing is deleted: no session, no card, no worktree, no file.
- No work starts before you type `go`, and `go` approves nothing new.
- A working session is not stopped. `/park all` waits up to 2 hours for it.
- An open question is saved word for word and asked again after `go`.
- A session that waits for a permission is left alone. Answer it first, then park it.
- Cards are text files on your computer, in `~/.claude/relay/`. Claude reads them like any other file.

## If a NEXT session is lost

Everything is still in the card:

```bash
claude --bg "/park open $HOME/.claude/relay/<card>.md"
```

After `go`, a card moves to `~/.claude/relay/done/`.

## Good to know

- Old sessions stay in the `claude agents` list, as grey rows under "Completed". If `/park` tells you not to delete one, keep it. Deleting a row can also delete its worktree (a second working folder of a git repo) with your uncommitted changes.
- Park before you shut down. After a power cut, a session that was not parked has no card.
- The folder must be trusted. Open Claude there once before you park.
- Each `NEXT` session costs tokens to start. In our tests it was about 55,000, mostly Claude Code's own start.
- A parked session closes a few seconds after its last message. If you write in it before then, it stays open.
- A session in which only servers run can be parked, and the servers run on. A server here is a background command that listens on a TCP port. When you park from another session, it must also be at least 10 minutes old. A job that listens on a port for that long is taken for a server.
- `/park` reads some Claude Code files that are not documented. A Claude Code update can break it. In doubt it leaves a session alone.

## Tests

```bash
bash test.sh
```

They use a fake `claude` and touch no real session. They also need `python3`.

## License

MIT. This is a personal project, not made or endorsed by Anthropic. The film is made from code, sound included. Its typeface is [Overpass](https://github.com/RedHatOfficial/Overpass), under the SIL Open Font License.
