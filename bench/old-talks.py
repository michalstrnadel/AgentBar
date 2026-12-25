#!/usr/bin/env python3
"""Made-up conversations to measure the search in old ones (OldTalksTests.bench).

    python3 bench/old-talks.py build/old-talks 2000    # megabytes
    AGENTBAR_FIND_BENCH=$PWD/build/old-talks swift test -c release \\
      -Xswiftc -enable-testing --scratch-path build/release --filter OldTalksTests/bench

Nobody's words are in it: sentences out of a short list, and tool results of noise.
"""
import json, os, random, sys, uuid

root, mb = sys.argv[1], int(sys.argv[2])
rnd = random.Random(7)
words = ("the a button page header total order test build file change move small large cart price error log cache "
         "retry when after before open close user agent košík tlačítko stránka oprav prosím cena chyba soubor "
         "změna spustit hotovo").split()
def say(n): return " ".join(rnd.choice(words) for _ in range(n)).capitalize() + "."
noise = "\n".join("".join(rnd.choices("abcdefghijklmnopqrstuvwxyz ABCDEF0123456789(){}=;/", k=90)) for _ in range(4000))
def result():
    n = int(rnd.lognormvariate(8, 1.3)); at = rnd.randrange(0, max(1, len(noise) - min(n, 300_000)))
    return noise[at:at + n]

left, i, now = mb << 20, 0, 1_790_000_000
while left > 0:
    age = i * 3600; i += 1
    cwd = f"/Users/me/src/project{rnd.randrange(60)}"; codex = i % 4 == 0; sid = str(uuid.UUID(int=rnd.getrandbits(128)))
    path = f"{root}/codex/sessions/2026/{i % 12 + 1:02}/01/rollout-2026-01-01T00-00-00-{sid}.jsonl" if codex else f"{root}/claude/projects/{cwd.replace('/', '-')}/{sid}.jsonl"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        def put(o): f.write(json.dumps(o, ensure_ascii=False, separators=(",", ":")) + "\n")
        ts = "2026-09-20T10:00:00.000Z"
        if codex: put({"timestamp": ts, "type": "session_meta", "payload": {"id": sid, "cwd": cwd}})
        for turn in range(int(rnd.lognormvariate(3, 1)) + 1):
            q, a = say(rnd.randrange(5, 60)), say(rnd.randrange(20, 200))
            if i % 97 == 50 and turn == 0: q += " Příšerně žluťoučký kůň."
            if codex:
                put({"timestamp": ts, "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": q}]}})
                put({"timestamp": ts, "type": "response_item", "payload": {"type": "function_call_output", "call_id": "c", "output": result()}})
                put({"timestamp": ts, "type": "response_item", "payload": {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": a}]}})
                continue
            base = {"parentUuid": sid, "isSidechain": False}
            tail = {"uuid": sid, "timestamp": ts, "cwd": cwd, "sessionId": sid, "version": "2.1.330"}
            put({**base, "type": "user", "message": {"role": "user", "content": q}, **tail})
            for _ in range(rnd.randrange(1, 6)):
                put({**base, "message": {"model": "m", "role": "assistant", "content": [{"type": "tool_use", "id": "t", "name": "Read", "input": {"file_path": cwd + "/a.ts"}}]}, "type": "assistant", **tail})
                put({**base, "type": "user", "message": {"role": "user", "content": [{"tool_use_id": "t", "type": "tool_result", "content": result()}]}, **tail})
            put({**base, "message": {"model": "m", "role": "assistant", "content": [{"type": "text", "text": a}]}, "type": "assistant", **tail})
    os.utime(path, (now - age, now - age)); left -= os.path.getsize(path)
print(i, "conversations")
