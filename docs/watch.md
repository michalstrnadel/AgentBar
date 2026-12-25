# AgentBar on your Apple Watch

A look at your agents, and the two brakes. It comes with the iPhone app: install AgentBar on
the watch in the iPhone's Watch app if it is not there already. There is nothing to pair and
nothing to set.

## What is there

**One screen.** The character in the mood it has on the iPhone, and one sentence: "3 agents
working", "Rodokmen waits for you". Turn the crown for the agents: which project, what it
does, for how long.

**A request.** Tap it to read it, and **Deny** it. There is no Allow on the watch and there
will not be one: a yes is read and given on the iPhone, behind Face ID. A question is shown
with its answers and answered on the iPhone.

How much of a request the watch shows follows the iPhone: **Settings ▸ Notifications ▸ What
and when ▸ How much it says**. With **Who and what for**, which is how it comes, the watch
says that Claude wants to run a command and not which one. With **The whole request** you can
read it on your wrist.

**Hold to stop all** is at the end of the list. Going on again is the iPhone's.

**On a watch face and in the Smart Stack** (round, corner, wide and one line): how many work,
or how many wait for you.

## What you feel

| Moment | On the wrist |
| --- | --- |
| Somebody waits for you | A tap and a long hum |
| Everything has finished, after long or shared work | Two taps, going up |
| Everything stopped | One thud |

Only while the app is open on the watch. At any other time a notification does it, and only
once. A single finished turn is not felt. The Haptics switch in the iPhone app counts here too.

## Notifications

They are the iPhone's ([iphone.md](iphone.md#notifications)). iOS shows one on the watch
instead of the phone when the phone is locked and the watch is on your wrist. **Deny** is under
it there too, and a tap opens the request in the watch app.

## How fresh it is

The watch knows what the iPhone has told it, and says so whenever that is not now: "iPhone out
of reach", "Mac out of reach", and the time it last heard, in the past tense. Deny and Stop
work only while what you see is now.

| | When it is up to date |
| --- | --- |
| The app, open | When it opens it asks the iPhone, which asks the Mac, also with the app closed there. Changes come at once while you look |
| A watch face, iPhone app open | Within moments for who waits and for a stop; other changes within a minute |
| A watch face, iPhone app closed | When iOS next lets the iPhone app run: now and then, not at once. After 5 minutes without word it shows the time instead of a number |
| A notification | At once. It does not need the watch app |

Apple allows a watch face 50 quick updates a day. They are kept for who waits, for a stop, and
for the first agent that starts and the last that ends.

## Under the hood

For whoever changes it.

- The watch app talks to the iPhone app over WatchConnectivity and to nobody else. There is no
  key on it, no address, and no way to the Mac.
- `WatchState` is all it is ever sent, and `WatchCommand` all it may ask: look, Deny, Stop.
  Both are in `WatchShared`. A session and a request are named by a hash.
- The iPhone (`WatchDoor`, `WatchLink`) takes a command once and only within 20 seconds, asks
  the Mac how things are, and denies only the request with the same identity and the same words
  as the one that was on the wrist. Then it is the app's own Deny: the Mac checks it again and
  writes it down as `phone`. Nothing is queued: with no iPhone in reach nothing is sent.
- While somebody looks, the iPhone keeps its line to the Mac open and lets go 14 seconds after
  the last look. A request that comes on an open line is not a notification, so this has to
  stay under the Mac's 20 (`PhonePush.seenAfter`).
- With the wrist down nothing animates and nothing is asked.
- The character is the iPhone's, file for file (`Stage`). `StandIns.swift` holds the
  few names those files mention that a watch does not have.
- `--stage waits --open` as launch arguments put a state on a simulator's screen;
  `WristStage` lists them.
