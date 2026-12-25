# AgentBar on your iPhone

The app shows the agents on your Mac and lets you act on them. It talks to the Mac
directly; there is no account and no server of ours in between. What protects it is in
[SECURITY.md](../SECURITY.md#the-iphone-app).

The app is in a closed test. This page is for people in it. Everybody else can answer
requests from any phone with **Settings ▸ Phone**.

## Set it up

1. Install AgentBar on the iPhone from your TestFlight invitation.
2. On the Mac open **Settings ▸ iPhone App** and turn on **Let my iPhone connect**.
3. Click **Pair an iPhone…** and scan the code with the app. It works for two minutes, once.
4. Both show a six-digit number. If they match, click **Pair** on the Mac.

What else the phone may do then appears on the same page, each with its own switch, all off
at first:

| Switch | Lets the phone |
| --- | --- |
| Prompts and tasks from the iPhone | Prompt a session, start a task, type at one in the background, send marks |
| Memory on the iPhone | Read and change what your agents remember |
| Preview of local pages | Open a page an agent serves on this Mac |

Two more work with and without an iPhone, so they are in **Settings ▸ Sharing & Computers**:

| Switch | Lets the phone |
| --- | --- |
| Sharing local pages | Give somebody a link to such a page. Needs `cloudflared` |
| One-use computers | Open a small Linux computer on this Mac. Needs OrbStack or Docker |

## What is where

**Agents.** What waits is on top, then everything that runs, whichever vendor it is from.
Tap a request to read it whole: a change with its line numbers, a command with what is
dangerous in it, a question to answer with one of its choices or in your own words. Tap a
session to read along and tell it what's next. At the bottom are the cup that keeps the Mac
awake, **Hold to stop all**, and a new task.

**Today.** How it went: how much is left of your limits, Your Day, and what the agents did and
what you decided, with one filter and a search. Two small games are at its end.

**Mac.** How it is doing, and what is on it. What there is nothing of yet is one short list,
**You can also**, and each line there says what it is and how to begin.

- Sessions in the background: their screen, live, and keys to type at them, for any agent
  ([desk.md](desk.md)).
- What agents showed you. Draw on a picture and send it back, or lay two versions of a page
  over each other ([show.md](show.md)).
- Pages the agents serve, to open here or to share for a while ([share.md](share.md)).
- One-use computers, to look at and to use with your fingers ([computer.md](computer.md)).
- What your agents remember: every instruction file and note, each once. A change needs Face
  ID, and the Mac keeps the old text ([memory.md](memory.md)).

**Usage.** How much of each limit is left, whether it lasts to its reset, and what used it.
Slide along the chart to read any moment; tap a project to see its sessions and its part of
the chart. The provider reports how much is used, and when it resets. Which project used it is
an estimate from the logs on your Mac (for agents without logs, from who was working), and
dollars are API prices, not your bill. Where a model has no known price yet, the page says "over
$12.40" or shows tokens, never $0. After an update the Mac starts to count by the quarter
hour, so tokens for the five hours are missing at first, and for a week the projects come from
who was working.

**Settings** (the gear, in the same corner of all three): notifications, the agents on the lock
screen, sound and haptics each have a switch right there. Under them are the Mac and the
connection, the app's own lock, your character, how the app moves, widgets and Siri.

Before a Mac is paired the app says so on each of the three and has one thing to do, **Pair
your Mac**. **See an example** fills it with made-up agents. A line at the bottom marks it as an
example the whole time, **Leave** ends it, and so does closing the app.

Siri, Shortcuts, the Action button and Control Center can ask what the agents do, show what
waits, start a task, keep the Mac awake and stop everything. None of them can allow
something: that is always read and confirmed in the app.

## Notifications

Apple lets an app be notified only with a push key from the developer team that signed it.
In the test there are two ways, both in **Settings ▸ iPhone App ▸ Advanced**:

- **Relay ▸ Change…** when you were given the address of a relay that holds the key.
- **Apple push key ▸ Add…** when the key is yours. Make it in your Apple developer account
  under [Keys](https://developer.apple.com/account/resources/authkeys/list), with **Apple Push
  Notifications service** switched on for **Sandbox & Production**, and choose the
  `AuthKey_….p8` file. It goes into this Mac's Keychain.

Then turn notifications on in the iPhone app, choose what you want to be told about, and
click **Send a Test** on the Mac. Without either, **Settings ▸ Phone** still sends requests
through ntfy.

What you can be told about: something waits for you, a turn failed, a tripwire fired, an
agent shows you something, everything has finished, a usage limit is close or back. Only what
waits for you is time-sensitive, so only that comes through a Focus or a scheduled summary.
By default only while you are away from
the Mac: its screen is locked or nobody has touched it for a while. Under **Send them** in the
app's notification settings choose **Always** to get them on the sofa too. With **Always**, a
request whose own terminal tab is in front of you waits until you have not touched the Mac for
half a minute. The Mac hears of a change at once, or as soon as the iPhone reaches it. Nothing is sent while
the app is open, because you are looking at it. A request answered elsewhere takes its
notification back.

The words are sealed on the Mac and opened on the phone. A notification says which agent,
which project and what kind of thing it wants, not the command or the change itself. To see
those on the lock screen too, choose **The whole request** under **What and when ▸ How much it
says**.

Switched off, notifications are off altogether: the Mac is told to send none, what already came
is taken away and the icon counts nothing. Agents on the lock screen have their own switch.

**Deny** on a notification goes at once, also from a locked phone. **Deny with a note** opens
the request with your words in it and asks for Face ID, because the note tells the agent what
to do. There is no Allow on a notification.

With several Macs paired, each sends its own. The icon counts what waits on all of them, and a
tap or a Deny goes to the Mac the notification came from.

**Send a test**, in the app or on the Mac, says what became of it. If it does not arrive, it
says why. The usual reasons:

| It says | Do |
| --- | --- |
| Apple did not accept the push key | Check the Key ID and Team ID |
| This push key is for Apple's other environment | Make a key for Sandbox & Production |
| Apple refused the push key for this app | The key has to be from the team that signed the app |
| Apple does not know this iPhone any more | Open the app on the phone once |

## Away from home

The phone finds the Mac on the same Wi-Fi by itself. Elsewhere there are two ways:

- **Tailscale** on both. Nothing to set in AgentBar.
- **A relay**, when you have the address of one. Type it into **Settings ▸ iPhone App ▸
  Advanced ▸ Relay** before you pair. It sees only encrypted data.

Notifications come through Apple and need neither, but answering one does: the phone has to
reach the Mac.

## What each action needs

| On the phone | Needs |
| --- | --- |
| See sessions, requests, usage, Your Day | A paired phone |
| Follow a conversation | A Claude Code or Codex session on the Mac. For others, their last words |
| Deny, Stop, Keep Mac Awake | Nothing more |
| Allow, answer, resume, rewind | Face ID or the passcode, each time |
| Allow something that reaches far | The Mac. The phone can only deny it |
| Prompt a session | Face ID, the prompts switch, and a Claude Code session with AgentBar's mod |
| Send marks on a picture back | The same as a prompt |
| Type at a background session | Face ID, good for that session for five minutes, and the prompts switch |
| Change a memory | Face ID and the memory switch |
| Share a page | Face ID, the sharing switch, and a time limit |
| Open or use a one-use computer | Face ID and its switch. Closing one needs nothing |
| Start a task | Face ID and the prompts switch. It opens in a terminal on the Mac, in a folder you worked in |
| Closed-lid mode | The Mac |

If your terminal takes no command from outside, as Warp does not, a task opens in Terminal
instead. An agent that takes no task on its command line opens and waits for it.

Everything the phone does is in the decision record as yours, marked `phone`.

## A lost phone

**Settings ▸ iPhone App ▸ Remove…** cuts it off at once and forgets what it wanted to be
told about.

## When something is wrong

**Settings ▸ Connection** tries each way to the Mac and says which one works and what to do
about the others. **Copy as Text** there gives a report without names, projects or addresses.

**How it runs**, on the same page, shows how fast the app starts and connects, how much it
sends and what iOS noted about crashes and hangs, for 14 days. It is kept on the phone and
sent nowhere; you can delete it.
