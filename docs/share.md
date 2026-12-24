# Sharing a local page

Somebody else can open a page one of your agents is serving, for a while, through a
public link. Everything stays on your Mac; the link leads to it.

It is off until you switch on **Sharing local pages** in Settings ▸ Sharing & Computers, and only
you can open a link:

- on the iPhone, with Face ID;
- on the Mac, right-click the session's row on the island, or look under it in the menu
  bar's menu: **Share localhost:3000…**. It asks for how long and for whom first, and
  copies the link.

No agent, `agentbar` command, `agentbar://` link or rule can.

## What it needs

[`cloudflared`](https://developers.cloudflare.com/tunnel/get-started/quick-tunnels/),
which you install yourself: `brew install cloudflared`. No account. AgentBar never
installs or updates it.

**To limit a page to e-mail addresses it must be 2026.9.3 or later.** Then a visitor
enters an address, and gets a one-time code if it is on your list. Up to ten whole
addresses. An older one can still open a link for anyone, and the phone says so before you
type an address; asked for a limit all the same, AgentBar
refuses instead of leaving it open. The same goes if `cloudflared` does not confirm the limit.

## What to know before you share

- Without a list, **anyone who has the link can open the page.**
- They reach the dev server itself, not a copy. A dev server often serves your source
  code too, and whatever your page can do, they can do.
- Cloudflare carries the traffic and can read it. Its
  [terms](https://www.cloudflare.com/website-terms/) apply, and it promises no uptime.
- Server-sent events do not work through these links. WebSockets do.
- A page that calls `http://localhost:…` by full address in the browser will not find it
  from somebody else's computer.

## While it is open

The phone shows the link as a code to scan, whether it is for anyone or how many addresses,
when it ends, and how often the page was opened and when last. That is a count: a browser
asking for a page and getting it. Reloads count again, and who it was is not kept. It is
gone when the share ends.

The link is shown once Cloudflare's own name servers know it, a few seconds after
`cloudflared` says it is connected. Somebody who opened it sooner would be told that there
is no such page, and their network would go on saying so for a minute.

## When it ends

After the time you picked, 5 minutes to 4 hours. Before that: when you stop it (on the
phone, or **Stop Sharing localhost:3000** in either menu on the Mac), when the server has
been gone for 20 seconds, when its session ends or another one takes the port, on Stop
All, when the Mac goes to sleep, when you turn the switch off, and when AgentBar quits.
Three pages at most at a time. A link is never opened again by itself.

## How it works

`cloudflared` is pointed at a small proxy inside AgentBar, on loopback, and never at the
dev server. Ending a share closes the proxy, so it is over at once whatever `cloudflared`
does. The proxy also:

- gives the server the `Host` and `Origin` it expects, so Vite and Next do not refuse the
  visitor. Another site's `Origin` is left as it is;
- turns redirects to `http://localhost:…` into ones that work from outside;
- refuses the tools dev servers have for their own person, such as opening a file in your
  editor or restarting the server;
- drops visitors' addresses, and asks search engines to stay away.

`cloudflared` runs with a config of its own (`--config`, so a tunnel of yours in
`~/.cloudflared` is left alone), without your environment's `TUNNEL_…` variables, and with
`--no-autoupdate`. It is held by a small shell script that stops it as soon as AgentBar is
gone, also after a crash. If even that fails, the next start ends it, and only a process
with the same id and the same moment of birth as the one AgentBar wrote down.

`Scripts/share-test.sh` does all of this for real, with one made-up page: opens a link,
looks at it from outside, counts, stops it and looks again.

| Measured 2026-12-24, cloudflared 2026.5.2 and 2026.12.2 | |
| --- | --- |
| From the yes to a link that works | 7 to 21 s |
| After Stop, what the link answers | 530, at once |
| Links before Cloudflare refused more (429) | about a dozen within an hour; still refused 50 minutes later |
| A stranger at a link limited to an address | Cloudflare's sign-in page; nothing reaches the Mac |

The decision record gets a row when a share starts and when it ends: the port, the time,
whether it was limited, and why it ended. Never the link or an address.
