# Showing something to the person

An agent that has made something to look at can put it before the person: a picture on
disk, or a picture of a page it is serving. It lands on the paired iPhone and on the
session's row on the Mac.

```bash
agentbar show result.png --title "New checkout" --note "Mobile width, dark"
agentbar show 3000                                  # http://localhost:3000/
agentbar show http://localhost:3000/cart --size phone --full
```

The command is `Scripts/cli/agentbar` in this repository (link it onto your `PATH`; see
the README). It needs the macOS app running: on Linux it says so and exits 3.

## For agents

Paste this into your own instructions file if you want your agents to use it. AgentBar
never writes there.

> To show me something visual, run `agentbar show <file.png>`, or `agentbar show <port>`
> for a page you are serving. Give it a short `--title`. Exit code 0 means it was shown;
> otherwise the message says what to fix. Use it for results worth seeing, not for every step.

An agent connected to `agentbar mcp` is told the same by the server. The MCP server
itself still only reads.

| Option | |
| --- | --- |
| `--title` | Up to 80 characters. A page's own title, or the file's name, when left out |
| `--note` | Up to 280 characters |
| `--size` | For pages: `desktop` (1280 x 800, the default), `phone` (390 x 844) or `WxH`, each side 200 to 2000 |
| `--full` | For pages: the whole height, up to 6000 points |
| `--json` | `{"ok", "text", "id", "width", "height"}` on standard output |

| Exit code | |
| --- | --- |
| 0 | Shown |
| 1 | Refused, and the message says why |
| 2 | Wrong arguments |
| 3 | AgentBar is not running, or is too old |

## What is accepted

- **Pictures:** PNG, JPEG, HEIC and WebP, up to 30 MB and 100 megapixels, from a regular
  file you own (not a link). AgentBar draws the picture again and keeps only the pixels:
  no location, camera, comments or anything else that was in the file.
- **Pages:** only `http` on this Mac's loopback, and only a port that a session here is
  serving (`agentbar ports` lists them). The page is drawn in a browser nobody sees, with
  no cookies or sign-ins, after fonts, pictures and animations have settled. A page that
  answers with an error, or redirects anywhere but the same port, is refused. Like in any
  browser, the page may load its own fonts, scripts and pictures from the internet.
- One at a time, 20 a minute at most.

The title and the note are shown as plain text. They are never a command or a link.

## Back to the agent

On the phone, **Mark it up** draws on the picture and adds a few words. Both go to the
session that showed it, as a prompt: signed with Face ID, and only where a prompt could go
(**Prompts and tasks from the iPhone** is on, and the agent takes them). AgentBar draws the
marked picture again, keeps it in `~/.agentbar/marks/`, readable by you only, and names
that file at the end of the prompt. The newest 40 stay, for a week at most. If the session
does not take the prompt, the picture is deleted at once.

**Compare** puts an earlier picture under this one, with a slider between them. It is there
when the same project showed the same title before, at about the same width: use the same
`--title` for the same page.

## Where it is kept

In `~/.agentbar/shows/`, readable by you only: the newest 40, for a week at most. On the
Mac, right-click the session's row on the island, or look under it in the menu bar's
menu: **Open Last Picture**. Nothing opens by itself.

Whose picture it is comes from the process tree: the nearest agent above the command.
Failing that, from the session id in its environment, then from the folder it ran in.
