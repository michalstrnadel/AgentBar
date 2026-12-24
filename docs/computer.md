# One-use computers

A small Linux computer with a screen and a browser, on your own Mac, for one piece of
work. It opens in seconds, an agent or you on the phone use it, and when it closes there
is nothing left of it. No cloud and no account.

## Switching it on

Settings ▸ Sharing & Computers ▸ **One-use computers**. You need OrbStack, Docker Desktop, Colima or
Apple's `container`; AgentBar installs none of them. OrbStack is started in the background
when it sleeps; Docker Desktop you start yourself, because it opens a window.

The first one is built on your Mac from `Scripts/computer/` (Debian, Chromium, fonts, git,
Node, npm, Python): a download of about 320 MB that takes about 1.2 GB on disk. When a new
AgentBar changes the recipe, the image is built again and the old one removed.

**Agents may open one-use computers** is a second switch, off as well.

## For agents

```
agentbar computer open                   # with a copy of the project you are in
agentbar computer go localhost:3000      # the page an agent serves on the Mac
agentbar computer shot                   # {"ok":true,"path":"…/screen-1.png",…}
agentbar computer click 640 380
agentbar computer type 'hello'
agentbar computer run 'npm ci && npm test'
agentbar computer get coverage/index.html
agentbar computer close
```

`agentbar computer help` has all of it and is written for an agent to read. Each command
prints one line of JSON. It is files under `~/.agentbar/computers/` (`docs/protocol.md`),
so it works for every agent that has a shell; one whose shell is sandboxed needs leave to
write there.

`localhost:PORT` means the Mac's page when an agent's session serves that port, and a
program inside the computer when one listens there. A page that calls an API on a second
port needs `agentbar computer port 8080` too.

## On the phone

You see the screen and work it with a finger: a tap is a click, a stroke scrolls, and
holding first drags. A ring marks where you touched until the screen answers. Two fingers
bring it closer; then one finger moves the picture and a tap still clicks. Under it are an
address, back and reload, a line to type or dictate into (Return on the keyboard is Return
in the computer) and Escape, Tab, arrows and Delete. Turned sideways, the screen has the
whole height. The menu saves the picture to Photos or shares it.

The line above the screen says who has it. While an agent works it reads "Codex is
clicking"; touch the screen and it is yours: "You have it". The agent's next click or key
then waits until you have been quiet for five seconds, and for as long as your keyboard is
up and you write. It is not carried out afterwards either. The agent is told that you were
there and has to look at the screen again first. Commands and files go on meanwhile.

Under the screen is what was done, step by step: who, what in plain words, and a small
picture when the screen had changed. Move it to look back; **Live** at its end is now. It
never says what was typed. The Mac keeps the last 60 steps in memory while the computer is
open, and nothing of them afterwards.

Files the agent took out are in the menu, and on the page that is left when the computer has
gone. A tap brings one to the phone, up to 20 MB, to read or share; it leaves the phone when
you leave the page.

## When it ends

Closed by you or the agent, together with the session that opened it, after 20 minutes
without use (it says so two minutes before), after four hours, on Stop all, and when
AgentBar quits or dies. At most two are open at once. Files taken out stay a week in
`~/.agentbar/computers/<id>/`.

## How it is built

```
phone ── sealed link ──┐
                       AgentBar ── stdin and stdout ── computer-desk ── Xvfb, openbox, Chromium
agent ── files ────────┘    └───── docker exec: run, put, get
```

- **`computer-desk`** is the first program inside and the only thing AgentBar talks to,
  over its standard input and output. No port is open. When the pipe ends, it ends, and
  the engine removes the container: that is why a killed AgentBar leaves nothing.
  It earns its place over `docker exec` by the numbers: reading the screen and packing a
  picture takes it about 6 ms, starting any `exec` at all takes 60 to 140.
- **Pictures** are JPEGs, sent only while somebody looks and only when the screen changed.
  One is on its way at a time, ten a second at most. A slow road gets 960 or 640 pixels
  across and one sharp picture as soon as the screen stands still.
- **The fence** (`ComputerFence.swift`, `computer-fence`) is a set of nftables rules loaded
  by a helper container that shares only the network and is gone afterwards. With Apple's
  `container` the computer loads them itself as root and then gives root up, before
  anything else starts.
- **The Mac's pages** come over the same pipe (`ComputerTunnel.swift`): the computer
  listens on its own `localhost:3000`, and AgentBar connects to the Mac's.

`SECURITY.md` ("One-use computers") says what is and is not closed.

## Checking it

`Tests/AgentBarTests/ComputerTests.swift` has a made-up engine. `Scripts/computer-test.sh`
uses the real one, without a window, in a state folder of its own.

| Measured 2026-12-24, OrbStack, M-series, a very busy Mac | |
| --- | --- |
| First opening, with the download and the build | about 3 minutes |
| Opening after that, until the browser is there and the project is in | 1.3 to 5 s, 12 s at worst |
| Closing, until the engine says it is gone | 0.3 to 0.7 s, 3.6 s at worst |
| AgentBar killed, until it is gone | 0.1 s |
| A picture, inside (1280 × 800, packed) | 4 to 9 ms, 40 to 105 kB |
| A page that moves, watched on a fast road | one picture every 110 to 165 ms |
| `agentbar computer shot`, whole command | 0.12 to 0.7 s |
| A small picture for looking back, 640 × 400 | up to 11 kB |
| Memory in use with one page open | 220 to 330 MB of 3 GB |
| Image on disk | 1.15 GB, beside the engine's own build cache |

**Not run yet:** Apple's `container` (written from its 1.8 documentation), Docker Desktop
and Colima. A page in Chinese, Japanese or Korean shows boxes: those fonts are left out.
