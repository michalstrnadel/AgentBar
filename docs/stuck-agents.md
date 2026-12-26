# Agents that go in circles

AgentBar says when an agent goes round in circles: a line under its row on the Mac ("Same test
failed 6 times"), the same words on the iPhone, and a notification if you switched it on and are
away. From there you look, write to it, or stop that session. AgentBar never stops or prompts it
by itself.

It is read from the transcript the agent writes on this Mac (Claude Code and its subagents,
Codex). No model is asked and nothing is sent. Other agents are not covered.

## What counts

Everything is counted inside one turn. A new prompt starts from zero.

| Sign | Speaks at | Ends when |
|---|---|---|
| The same test is red in every run | 5 runs | it is green, or 40 calls went by without it |
| The same command ends with the same error | 4 times | it works, or 12 calls went by without it |
| The same edit fails the same way | 4 times | it works, or 12 calls went by without it |
| The same steps (up to 3 different ones) with the same results | 12 steps within 10 minutes | any other step or result |
| A turn far longer than usual, with nothing done | 45 minutes and 3 times your usual | the first edit or subagent |
| A turn far dearer than usual, with nothing done | $10 and 3 times your usual | the first edit or subagent |

"The same error" leaves out what differs from run to run: numbers, times, ids. A run that names
its red tests counts only as the first sign, not as a failed command too. "Usual" is what
95 of 100 of your turns stay under. It is used only once there is enough history (100 working
stretches, or 20 sessions with a known cost).

## What does not count

- Waiting: `sleep`, `until` and `while` loops, `gh run`, `gh pr checks`, tasks in the background.
- A long build or test run, however long.
- Subagents at work. Each is read by itself, and its line says that it is one.
- A refusal, by you, a rule or a hook.
- The same picture taken again, since AgentBar cannot tell whether it changed.
- A session that waits for you or is done.

## How often it speaks

Measured on one heavily used Mac over 31 to 36 days: 92 Claude Code sessions, about 620
subagents and 27 Codex sessions.

| | Turns | Spoke |
|---|---|---|
| Claude Code | 2,744 | 0 |
| Subagents | 1,269 | 3 |
| Codex | 163 | 0 |

Of the three, one was the same step 568 times, one a test that stayed red five times, and one a
test that stayed red with a fix tried before each run: true, but arguably progress. With lower
thresholds (3 test runs, 2 errors, 6 steps) it spoke about 40 times, which is
too often to be believed, so they are where they are. Missing one is better than a warning nobody believes.

## What it costs

About 9 ms of one core for each megabyte an agent writes. Only what was appended is read, off the main thread, and only while a session works. The first
look at a session reads the last 2 MB.

The code is `StuckTurn.swift` (the signs), `StuckWatch.swift` (the reading) and `StuckNote.swift`
(the line).
