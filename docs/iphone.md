# AgentBar on your iPhone

The app shows the agents on your Mac and lets you act on them. It talks to the Mac
directly; there is no account and no server of ours in between. What protects it is in
[SECURITY.md](../SECURITY.md#the-iphone-app).

Seeing your agents, denying, stopping, resuming and notifications are free. Allowing, answering and
the rest are free for a week, and then need the one purchase. There is no app for Android.

## Set it up

1. Get [AgentBar from the App Store](https://apps.apple.com/app/id6852015698) on the iPhone. **Settings ▸
   iPhone App** on the Mac has a code for its camera that opens it there. The first time it shows in
   three pages what it is for; **Skip** goes past them, and **See an example** opens the app
   with made-up agents, without a Mac.
2. Get AgentBar on the Mac, if it is not there yet: [michalstrnadel.com/agentbar](https://michalstrnadel.com/agentbar).
   The app can send the link to the Mac, by AirDrop for one. A tap on the address copies it, and
   with the same Apple Account on both you paste it on the Mac. When you come back to the app it
   goes on from there, also if it was closed meanwhile.
3. On the Mac open **Settings ▸ iPhone App** and turn on **Let my iPhone connect**.
4. Click **Pair an iPhone…** and scan the code with the app. It works for two minutes, once.
5. Both show a six-digit number. If they match, click **Pair** on the Mac.

Then you are with your agents. If none runs yet, start one on the Mac the way you always do.

**Reach this Mac from anywhere** stands on the same page and is on for the first iPhone you
pair, unless you turn it off before that. See [Away from home](#away-from-home).

What else the phone may do then appears on the same page, each with its own switch, all off
at first:

| Switch | Lets the phone |
| --- | --- |
| Prompts and tasks from the iPhone | Prompt a session, start a task, type at one in the background, line tasks up, send photos and marks, search old conversations, change a session's effort or model, compact it |
| Memory on the iPhone | Read and change what your agents remember |
| Preview of local pages | Open a page an agent serves on this Mac |
| Merging from the iPhone, under Advanced | Merge an agent's pull request |

Two more work with and without an iPhone, so they are in **Settings ▸ Sharing & Computers**:

| Switch | Lets the phone |
| --- | --- |
| Sharing local pages | Give somebody a link to such a page. Needs `cloudflared` |
| One-use computers | Open a small Linux computer on this Mac. Needs OrbStack or Docker |

## What is where

At the top of all three places are the bell, which is the [notification centre](#notification-centre),
and the settings. On the other side of the character is **Take a break**: two small games that
step aside when an agent needs you.

**Agents.** What waits is on top, then everything that runs, whichever vendor it is from.
Tap a request to read it whole: a change with its line numbers, a command with what is
dangerous in it, a question to answer with one of its choices or in your own words. Tap a
session to read along and tell it what's next. When its turn has changed something, or its
branch has a pull request, the conversation ends with how that stands: **Changed 6 files +120
−14**, **PR #87 2 checks failed**, **Claude is on it**. Tap it to finish the work (below).
What the agent finished stands there too: an artifact it published on claude.ai
opens in the Claude app or your browser, also while the Mac sleeps, and a document it wrote (PDF,
Word, Excel, PowerPoint, Markdown, a web page, a table, text, a picture) opens right there, up to
20 MB, and can be shared. All of them are in the ⋯ menu under **Files and artifacts**. This works
for Claude Code and Codex. Notes in a project's code, README files and what is only scribbled in a
temporary folder are left out, and a document made by a script is found when the command or what
it printed names it. Plain text a command puts aside is taken for a log. At the bottom are the cup that keeps the Mac
awake, **Hold to stop all**, and a new task.

What you send while an agent works goes into its turn at once. Hold the send button and pick **Send
after this turn**, and it waits over the field until then: touch it to change it, or take it back.
**Start** on New
task can be next in line, at a time, or when the limit refills; **Tasks**, on the Agents tab, has them
all, and you drag them into order. The Mac starts them by itself, with the phone off too, but not while it
sleeps.

After a while away, up to three sentences under what waits say what was finished, what went
wrong and what else needs you. Tap one to go there. Read once, they are gone.

The picture button in the field adds one photo to what you write, chosen or taken, in a
conversation and in a new task. Where it was taken stays on the phone. What you began to write
is there when you come back, for each session, for two weeks. After a turn that changed files
the first ready prompt is **Commit and push**; like the others it only fills the field.

A new task uses the model the agent uses by itself. For Claude and Gemini **Model** offers
others. Codex, Copilot, Cursor, Qwen and OpenCode have no names for them that last, so there
is no choice; pick one in the agent itself.

**Stats.** How it went, for today, a week, a month or a year; pick at the top and the page
follows. How long agents worked and when, what it cost, who you were, and a tap further the
models, projects, agents, changed lines, and your prompts and answers. The cost is an estimate at
API prices, not your bill. A year needs AgentBar 1.79.0 on the Mac.
Under **Year** pick which one, or **All**, and the **Calendar** shows each day of it by work, prompts,
commits or cost; tap a day for what was in it. Both need AgentBar 1.84.0 on the Mac. From 1.85.0 the years also hold what your agents' own logs
still said about the time before AgentBar; hours are in it only where a log had them. **Play** tells it
as a story and the button beside it shares it. Below are your limits and what the agents did and
what you decided, with one filter and a search. The search also finds old conversations, by
what was said or by project, with or without accents: tap one to read it from the line that
matched. Your Mac does the looking, and covers what looks like a secret. Claude Code and Codex
keep whole conversations; of the others there is only what AgentBar noted.
The story ends with a card to share, for a story (1080 × 1920), a post
(1080 × 1350) or a square, as a picture or a silent video of about nine seconds. It is made on the
phone and goes only where you send it, through iOS's own share sheet. Project names and cost are
off until you switch them on; prompts, tasks and paths are never on it. A long run and a game
score can be shared the same way. Instagram may leave a caption out, so copy it if it matters.

**Mac.** How it is doing, processor, memory, network, battery and disk, and what is on it. What there is nothing of yet is one short list,
**You can also**, and each line there says what it is and how to begin.

- What keeps it busy, a tap on the card with processor, memory and disk: your agents first, each
  with what it runs, then the other apps, then the last three hours, memory, disk, power and
  heat. 100% is the whole Mac. It shows only; an agent's row leads to its page, where Stop is.
- Sessions in the background: their screen, live, and keys to type at them, for any agent
  ([desk.md](desk.md)).
- What agents showed you. Draw on a picture and send it back, or lay two versions of a page
  over each other ([show.md](show.md)).
- Pages the agents serve, to open here or to share for a while ([share.md](share.md)).
- One-use computers, to look at and to use with your fingers ([computer.md](computer.md)).
- What your agents remember: every instruction file and note, each once. What holds everywhere
  is first, then a line for each project that opens into its notes. Pick who reads them, or one
  project, or what changed this week, and search by name, first line, project or path (not the
  whole text). A change needs Face ID, and the Mac keeps the old text ([memory.md](memory.md)).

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

**On an Apple Watch**: how it goes at a glance, Deny, and Stop all ([watch.md](watch.md)).

Siri, Shortcuts, the Action button and Control Center can ask what the agents do, show what
waits, start a task, keep the Mac awake and stop everything. None of them can allow
something: that is always read and confirmed in the app.

## Talking with an agent

The microphone next to the message field, and in **New task**, opens one page. Speak, then
pause: the words are shown, and after three seconds they go to the agent. Within them **Don't
send** stops it, and going on speaking adds to it. What you stopped can be sent after all, said
again, or edited in the text field. **Close** puts what was not sent there too.

While the agent works it is quiet, but for one "Still working" in a long turn. Then you hear the
beginning of the answer, about twenty seconds, without code, tables, links or paths. Speak or tap
and it stops and listens anew. After the answer it listens again for ten seconds. The speaker at
the bottom turns reading aloud off. It does not follow the iPhone's silent switch, which iOS does
not show to apps.

- **A request is never answered by voice.** You hear that it needs you, and answer it with the
  buttons, as everywhere.
- **Face ID** is the same as for a written message: once, then good for five minutes while the app
  is in front. A new task always asks.
- **Language.** Your iPhone's, until you tap its name and pick another. The first time, iOS
  gets it from Apple (Czech too). If your iPhone cannot do it by itself, the page says so
  and nothing is sent; **Let Apple listen** is your choice, for that language only, and
  **Only on this iPhone** in the same menu takes it back.
- **In a pocket.** Leave the page open and do not press the side button: the screen goes dark
  against your leg, without locking, and the talk goes on. For a quarter of an hour of an agent's
  work the iPhone does not lock by itself.
- **Locked,** an answer being read is read to its end. The microphone closes, words not sent yet
  wait, and an answer that comes later is read when you are back. A locked iPhone cannot send,
  because sending needs your key, and iOS lets the app do nothing while there is nothing to hear.
  You are notified as usual.
- **A call, or headphones taken off,** stops it. Your words stay.
- **On the loudspeaker** you can interrupt by speaking only on iPhones that can tell their own
  voice from yours (iOS decides). With headphones it always works, and a tap does everywhere.
- **With VoiceOver,** VoiceOver reads the answer, and nothing is sent until you press **Send**.

The microphones elsewhere (a note to a refusal, a desk, a computer, marks on a picture) only fill
their field, in the same language and by the same rule about Apple.

## Finishing the work

A tap on the line at the end of a conversation opens what changed and the pull request it goes
into. For the pull request switch on **Show each branch's pull request** on the Mac, in
Settings ▸ General. It is asked through GitHub's own `gh`, signed in on the Mac.

- **Write a note to a line.** Open a file and tap a line. Notes gather, across files, and one
  button sends them all to that agent as one prompt, with the file, the line and its code. Each
  stays at its line and says **Not sent yet** or when it was sent.
- **Let it fix this**, when checks failed. The agent is told which ones, with their links, and
  looks at the logs itself.
- **Fix failing checks by itself** does the same without a tap. It is off for every session until
  you switch it on, and needs Face ID each time you do. It asks once for a commit and three times
  for a pull request at most, when the agent's turn is over and every check has ended. It goes off
  when the session ends or is stopped, when prompts are switched off, and when AgentBar starts
  again. Each time is in the log. On the Mac it is in the row's right-click menu, to switch off.
- **Hold to merge**, when GitHub says it is ready: nothing fails, nothing runs, and no review is
  missing. Switch on **Merging from the iPhone** first, on the Mac in Settings ▸ iPhone App ▸
  Advanced. It merges what you see or nothing: after one more commit it asks you to look again. The way of
  merging is the repository's own, and the branch stays.

## Notifications

Turn them on in the iPhone app and choose what you want to be told about. There is nothing else
to set up when both are signed in to the same Apple Account: the Mac leaves a sealed note in
your own private iCloud, and Apple tells the iPhone. **Send a test** in the app, or **Send a Test** on the
Mac, shows that it works. In the first minute after you turn them on, one can get lost.

**What iCloud cannot do.** It brings notifications, and nothing else. While the app is closed, what
is on the lock screen, in the Dynamic Island and in widgets stays as it was until a notification
comes or you open the app, and it says when the Mac was last heard. When you answer on the Mac, the
notification goes by itself, unless you swiped the app away; then it goes when you open it. A
second iPhone with the same Apple Account, paired with the same Mac, gets a silent line for each
that was meant for the first.

**With a push key of your own**, or a relay that holds one, those follow too. Only the
team that signed the app can make that key, so this is for a copy you build yourself. Both are in
**Settings ▸ iPhone App ▸ Advanced** on the Mac, and go before iCloud when they are there:

- **Relay ▸ Change…** when you were given the address of a relay that holds the key.
- **Apple push key ▸ Add…** when the key is yours. Make it in your Apple developer account
  under [Keys](https://developer.apple.com/account/resources/authkeys/list), with **Apple Push
  Notifications service** switched on for **Sandbox & Production**, and choose the
  `AuthKey_….p8` file. It goes into this Mac's Keychain.

A copy of AgentBar built from source has no iCloud, so there it needs one of these two.

What you can be told about: something waits for you, a turn failed, an agent goes in circles
(off until you switch it on, [what counts](stuck-agents.md)), a tripwire fired, an agent shows you something, everything has finished, a usage limit is close or back. In the evening, at a time you set, **Your day is ready** says how long your agents worked and opens the
story; it is off until you switch it on and says nothing of an empty day. The Mac sends it. When
the Mac is out of reach the phone says it by itself, with what it last knew and when that was.

Only what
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
| Not signed in to iCloud | Sign in on the one it names, in its System Settings or Settings |
| Different Apple Accounts | Notifications need the same one on the Mac and the iPhone |
| Your iCloud storage is full | Make room, or manage storage in iCloud's settings |
| Update AgentBar on your Mac | An older one can only use a push key |
| Apple did not accept the push key | Check the Key ID and Team ID |
| This push key is for Apple's other environment | Make a key for Sandbox & Production |
| Apple refused the push key for this app | The key has to be from the team that signed the app |
| Apple does not know this iPhone any more | Open the app on the phone once |

**Connection** in the app says how notifications come, when the last one came through iCloud and what
became of it. "Something happened on your Mac" without more means that the iPhone could not fetch
the note: it was not unlocked since a restart, or iCloud did not answer in time. Open the app to see it.

## Notification centre

The bell beside the gear has every notification that came to this iPhone, each once: also those
that came without a sound, that you swiped away, or that were taken back because you answered
on the Mac. A small mark on it means that something came you have not seen there.

What still waits for you is on top, the rest is by day, and what came since your last visit is
in bold with its time in lime. A tap goes where the notification goes: a request opens to be
read and decided as always, and nothing can be answered from the list itself. When the agent is
gone from the Mac, the line opens its conversation if the Mac keeps one (Claude Code and Codex,
with the prompts switch on), or says that it is over. The filter shows only what waits, only
what went wrong, or one agent or project. Swipe a line to remove it; **Clear all** is in the ⋯
menu and leaves what waits.

- **A request that opened the Dynamic Island** is there too, as if it had been a notification.
  Your Mac tells the iPhone of it when you next open the app, unless AgentBar on the Mac was
  started again in between.
- **After a restart** nothing can be opened until you unlock the iPhone once. What comes
  before that is put away sealed and is in the list afterwards.
- A test is not in it.

The list is kept on this iPhone only, for 60 days and up to 300 lines, and is in no backup. It says
no more than the notification did: with **Who and what for** there is no command and no
change in it. Forgetting a Mac deletes its lines, and the app's own lock covers the page like
every other.

## In the Dynamic Island

While agents work or wait they are in the island and on the lock screen, on by default:
**Settings ▸ Agents on the lock screen**. It comes when you leave the app, or by itself when
your Mac has a push key or a relay and you are away from it. Through iCloud it cannot come by
itself, and it changes only while iOS lets the app run.

| What is going on | Small | Opened, with a long press |
| --- | --- | --- |
| Agents work | How many, and one of them | Who works, and a limit that is nearly used |
| One waits for you | An amber clock | Who, what for and since when, with **Read and decide** and **Deny** |
| Several wait | How many, in amber | Who has waited longest and what for |
| Everything is stopped | Stopped | Open the app to resume |
| All finished | A check mark for a moment, then it goes | The same |
| The Mac has not been heard for a while | Closed lids | When it was last heard |

**Read and decide** opens exactly that request in the app. **Deny** goes at once and says
whether it got through. There is no Allow, because that needs Face ID and the whole request,
and no Stop, because Control Center has one. On the lock screen a tap opens the request.

A request comes as a notification. To have the island open by itself instead, turn on
**Requests open the Dynamic Island** in **Settings ▸ What and when**. It is there only with a push
key or a relay. A Focus keeps that silent,
so notifications are how it starts out. If the island cannot be reached, the notification
comes after all.

iOS ends a Live Activity after eight hours. It is back the next time you open the app.

## Away from home

The phone finds the Mac on the same Wi-Fi by itself. Elsewhere it works too, with nothing to
set up: with **Reach this Mac from anywhere** on, the two leave each other sealed notes in your
own private iCloud. Both have to be signed in to the same Apple Account.

| Through iCloud, in some seconds | Over the fast line |
| --- | --- |
| What runs and what waits, limits, your day, the log | A conversation as it goes on, old conversations |
| Allow, Deny, answers, prompts, a new task | A terminal, a one-use computer |
| Stop, resume, rewind, keep awake | Pages, pictures, changed files, memory |

**The fast line** is opened by the Mac when you open something that needs it, and closed two
minutes after you have gone. It takes up to a minute the first time, and the phone says so.
It needs `cloudflared` on the Mac (`brew install cloudflared`), which AgentBar never installs
by itself. Without it, everything on the left works all the same.

The phone always takes the best way there is and changes over by itself: the same Wi-Fi first,
then Tailscale, a relay, the fast line, and iCloud last. Nothing you sent is done twice when it
changes. What did not get to the Mac within a minute is not done at all, and the phone says
"No answer from the Mac".

A phone you had paired before this was there stays as it was: turn the switch on, and open the
app once at home.

**Tailscale** on both, or **a relay** of your own (**Settings ▸ iPhone App ▸ Advanced ▸
Relay**), still work and are quicker than iCloud. A copy of AgentBar built from source has no
iCloud, so there these two are the ways.

Notifications come through Apple. Answering one needs one of the ways above.

## What each action needs

| On the phone | Needs |
| --- | --- |
| See sessions, requests, usage, Your Day | A paired phone |
| Follow a conversation | A Claude Code or Codex session on the Mac. For others, their last words |
| See what an agent changed | A git project on the Mac. Lines that look like a secret are covered, and secret files stay on the Mac |
| Search and read old conversations | The prompts switch |
| Deny, Stop, Keep Mac Awake | Nothing more |
| Stop one agent | Nothing more. See below for which |
| Allow, answer, resume, rewind | Face ID or the passcode, each time |
| Allow something that reaches far | The Mac. The phone can only deny it |
| Merge a pull request | Holding the button, Face ID each time, the merging switch, and `gh` signed in on the Mac |
| Send notes to lines, or let it fix failing checks | The same as a prompt |
| Let it fix checks by itself | Face ID each time you switch it on, and the prompts switch. Switching it off needs nothing |
| Prompt a session, written or spoken | Face ID, the prompts switch, and a Claude Code session with AgentBar's mod |
| Change effort or model, or compact | The same as a prompt, or a Codex or OpenCode session (below). Taking it back needs nothing |
| Send marks on a picture back | The same as a prompt |
| Type at a background session | Face ID, good for that session for five minutes, and the prompts switch |
| Change a memory | Face ID and the memory switch |
| Share a page | Face ID, the sharing switch, and a time limit |
| Open or use a one-use computer | Face ID and its switch. Closing one needs nothing |
| Start a task | Face ID and the prompts switch. It opens in a terminal on the Mac, in a folder you worked in |
| Closed-lid mode | The Mac |

If your terminal takes no command from outside, as Warp does not, a task opens in Terminal
instead. An agent that takes no task on its command line opens and waits for it.

### Effort, model, compact

The line above the field says what the agent runs with; tap it to change that. It holds in
that session only, from its next message, and while the agent works it waits for the turn to
end. The same is in a row's right-click menu on the Mac.

- **Claude Code** needs AgentBar's mod, and a session started with the prompts switch on. The
  terminal's own status line goes on showing the model and effort from before.
- **Codex** 0.157 or later, started as plain `codex`. With `--no-daemon`, `--profile` or most
  `-c` options it keeps to itself, and there is nothing to change from outside.
- **OpenCode** 2, with AgentBar's plugin, which it gets by itself. The models are the newest twelve
  of the provider the session runs on, the levels those its model has; **Default** is the model
  without one. Its own window shows the change. OpenCode keeps it for that session, also when you
  open it again. OpenCode 1 lets nothing be changed from outside its window.
- **Others** have no such way in AgentBar yet, so nothing is shown.

Everything the phone does is in the decision record as yours, marked `phone`.

## Stopping one agent

**Stop** in the menu of a conversation stops that agent and no other, while it works. The menu
says when:

- **After the command it is on**, for Claude Code, Codex, Gemini and Copilot in a terminal. What
  already runs is left to finish, and the next command does not run. An answer it is writing
  is finished too.
- **Right away**, for Claude and Gemini when they run in the background.

There is nothing to resume: write to it and it carries on. For Cursor, Antigravity, Qwen Code,
OpenCode and agents in the cloud there is no Stop of their own, because it does not work
reliably there or was not tried. **Hold to stop all** covers more of them. A session that was
open before the update can be stopped after its next step.

On the Mac it is **Stop This Session**, on a right-click on the session's row.

## A lost phone

**Settings ▸ iPhone App ▸ Remove…** cuts it off at once on every way there is, deletes
its mailbox in your iCloud and forgets what it wanted to be told about. If iCloud cannot be
reached just then, the mailbox is deleted as soon as it can; nobody is behind it meanwhile.

## Feedback

**Settings ▸ Send feedback**, also at the end of **Connection**. Say whether something went wrong
or you have an idea, write it, and add your e-mail if you want an answer. The app fills in a mail
and you send it from your own account. Without a mail account it copies the text and tells you
where to send it. What you began stays in the form until it has gone.

What goes along is on the page before you send it: the version of the app and of iOS and the
kind of iPhone, always; the diagnostics only when you switch them on, and then all of them
are shown. No project, session, path, key or name of your Mac is in either.

After some days of use iOS may ask you once for stars. It is iOS's own question; nothing in
the app depends on it, and iOS Settings ▸ Apps ▸ App Store switches it off for every app.

## When something is wrong

**Settings ▸ Connection** tries each way to the Mac and says which one works and what to do
about the others. **Copy as Text** there gives a report without names, projects or addresses.

**How it runs**, on the same page, shows how fast the app starts and connects, how much it
sends and what iOS noted about crashes and hangs, for 14 days. It is kept on the phone and
sent nowhere; you can delete it.
