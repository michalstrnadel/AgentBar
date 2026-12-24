#!/bin/bash
# One-use computers for real (docs/computer.md): build, open, the project's copy, a page
# from this Mac, a picture, a click, typing, the fence, a file out, close, and proof that
# nothing is left, also when AgentBar is killed. No window, nothing of yours is touched:
# a state folder of its own, and only containers with its own label.
#   swift build --build-tests && Scripts/computer-test.sh [folder for the pictures]
# Needs a running engine (`orb start` starts OrbStack without a window). The first run
# downloads about 320 MB. Not in CI.
set -uo pipefail
cd "$(dirname "$0")/.."
home="$(mktemp -d "${TMPDIR:-/tmp}/agentbar-computer.XXXXXX")"; home="$(cd "$home" && pwd -P)"
export AGENTBAR_HOME="$home/state" AGENTBAR_COMPUTER_TEST=1 AGENTBAR_COMPUTER_RECIPE="$PWD/Scripts/computer"
mkdir -p "$AGENTBAR_HOME/state.d" "$home/site"
cli="$PWD/Scripts/cli/agentbar"; site="$home/site"; bad=0; shots="${1:-$home}"; mkdir -p "$shots"
ok(){ echo "ok    $1"; }; no(){ echo "FAIL  $1"; bad=1; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1: $2" ;; esac; }
lacks(){ case "$2" in *"$3"*) no "$1: $2" ;; *) ok "$1" ;; esac; }
now(){ python3 -c 'import time;print(int(time.time()*1000))'; }
took(){ echo "      $1: $(( $(now) - $2 )) ms"; }
c(){ (cd "$site" && "$cli" computer "$@"); }
field(){ python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1],""))' "$1"; }

cat > "$site/index.html" <<'H'
<!doctype html><meta charset="utf-8"><title>A page on the Mac</title>
<style>body{font:28px sans-serif;margin:40px}button{width:300px;height:90px;font-size:28px}textarea{width:900px;height:120px;font:28px sans-serif;display:block;margin:30px 0}#m{width:60px;height:60px;background:#7a0}</style>
<h1>Příliš žluťoučký kůň</h1><button onclick="fetch('/clicked');document.title='Clicked'">Press me</button>
<textarea id="t" autofocus oninput="fetch('/typed?'+encodeURIComponent(this.value))"></textarea><div id="m"></div>
<script>let x=0;setInterval(()=>{x=(x+9)%900;m.style.marginLeft=x+'px'},30)</script>
H
( cd "$site" && git init -q && printf 'SECRET=1\n' > .env && printf 'hello' > note.txt && head -c 3000000 /dev/urandom > big.bin && git add index.html note.txt )
cp "$site/big.bin" "$home/big"; ( cd "$site" && echo big.bin > .gitignore )
port=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(20000+s.getsockname()[1]%20000)')
( cd "$site" && exec python3 -m http.server "$port" --bind 127.0.0.1 ) > "$home/web.log" 2>&1 & web=$!
s=$(date +%s)
printf '{"agent":"codex","sessionId":"s1","state":"tool","started":true,"label":"x","project":"site","cwd":"%s","pid":%s,"ts":%s,"startedAt":%s}' "$site" $$ "$s" "$s" > "$AGENTBAR_HOME/state.d/s1.json"

hold(){ swift test --skip-build --filter ComputerLiveTests > "$home/app.log" 2>&1 & app=$!
  for _ in $(seq 600); do [ -d "$AGENTBAR_HOME/computers/asks" ] && c status 2>/dev/null | grep -q '"engine"' && return; sleep .3; done
  echo "FAIL  the app's half did not start"; tail -20 "$home/app.log"; exit 1; }
trap 'touch "$AGENTBAR_HOME/test-done"; kill $web 2>/dev/null; wait ${app:-} 2>/dev/null' EXIT
mine(){ docker ps --all --filter "label=com.agentbar.owner=$owner" --format '{{.Names}} {{.Status}}'; }

hold
echo "engine: $(c status | field engine)"
t=$(now); r=$(c open --wait 1500); took "opening (with the image's build when it was missing)" "$t"
has "open" "$r" '"state":"ready"'; id=$(printf %s "$r" | field id)
owner=$(docker inspect --format '{{index .Config.Labels "com.agentbar.owner"}}' "agentbar-computer-$id"); [ -n "$owner" ] || no "no owner on it"
has "it belongs to its session" "$r" '"session":"s1"'
has "a secret stayed out" "$r" '".env"'
r=$(c run 'ls -A; cat note.txt; id -u; env')
has "the project went in" "$r" 'hello'; lacks "no .env inside" "$r" '.env\n'; lacks "nothing ignored" "$r" 'big.bin'
lacks "nothing of the person's environment" "$r" "$HOME"
sleep 11  # the ports are looked at every ten seconds
t=$(now); r=$(c go "localhost:$port"); took "a page from this Mac" "$t"; has "the page from this Mac" "$r" 'A page on the Mac'
t=$(now); r=$(c shot); took "a picture, as an agent gets it" "$t"; p=$(printf %s "$r" | field path)
file "$p" | grep -q 'PNG image data, 1280 x 800' && ok "a picture" || no "a picture: $r"; cp "$p" "$shots/page.png"
r=$(c type 'Žluťoučký 😀 "$(id)"'); has "type" "$r" '"ok":true'; sleep 1
grep -q '%C5%BDlu%C5%A5ou%C4%8Dk%C3%BD%20%F0%9F%98%80%20%22%24(id)%22' "$home/web.log" && ok "typed, as text" || no "typed: $(tail -2 "$home/web.log")"
r=$(c click 190 240); has "click" "$r" '"ok":true'; sleep 1; grep -q 'GET /clicked' "$home/web.log" && ok "clicked" || no "clicked"
c shot > /dev/null; cp "$AGENTBAR_HOME/computers/$id/screen-2.png" "$shots/clicked.png" 2>/dev/null
printf %s "$id" > "$AGENTBAR_HOME/test-look"; sleep 5; : > "$AGENTBAR_HOME/test-look"; sleep 1
echo "      watching a page that moves: $(cat "$AGENTBAR_HOME/test-looked" 2>/dev/null)"
# The person's hand goes first; the agent waits, is told, looks again and goes on.
printf %s "$id" > "$AGENTBAR_HOME/test-touch"; sleep .5; t=$(now); r=$(c click 190 240); took "a click while the person has it" "$t"
has "it was held back" "$r" '"person":true'; [ $(( $(now) - t )) -gt 3000 ] && ok "after waiting for them" || no "it did not wait"
r=$(c click 190 240); has "not without a new look" "$r" '"person":true'
c shot > /dev/null; r=$(c click 190 240); has "and then again" "$r" '"ok":true'; sleep 3.5
printf %s "$id" > "$AGENTBAR_HOME/test-trail"; sleep 1; r=$(cat "$AGENTBAR_HOME/test-trailed" 2>/dev/null); cp "$AGENTBAR_HOME/test-trail.jpg" "$shots/trail.jpg" 2>/dev/null
echo "      $r"; has "what was done" "$r" 'agent: Typed'; has "and by whom" "$r" 'you: Clicked'; has "with its picture" "$r" '[picture]'; lacks "not what was typed" "$r" 'Žlu'
r=$(c go localhost:1); has "not any port" "$r" '"ok":false'
r=$(c go "localhost:$((port + 1))"); has "not a port nobody serves" "$r" 'No agent on this Mac'
r=$(c go file:///etc/passwd); has "not a file" "$r" '"ok":false'

# The fence, from inside: the internet yes, this Mac and the network around it no.
r=$(c run 'curl -s -m 15 -o /dev/null -w "%{http_code}" https://example.com'); has "the internet" "$r" '"out":"200"'
gate=$(route -n get default 2>/dev/null | awk '/gateway/{print $2}'); me=$(ipconfig getifaddr en0 || ipconfig getifaddr en1)
python3 -m http.server $((port + 7)) --bind 0.0.0.0 --directory "$home/site" > /dev/null 2>&1 & open=$!; sleep 1
curl -s -m 5 -o /dev/null "http://${me:-127.0.0.1}:$((port + 7))/" && ok "(a server on this Mac does answer this Mac)" || no "the check has nothing to check"
for to in "host.docker.internal:$((port + 7))" "${me:-192.168.1.1}:$((port + 7))" "$gate:80" "$gate:53" "169.254.169.254:80" "[fe80::1]:80"; do
  r=$(c run "timeout 6 bash -c 'exec 3<>/dev/tcp/$(printf %s "${to%:*}" | tr -d '[]')/${to##*:}' 2>/dev/null && echo REACHED || echo no way"); lacks "no way to $to" "$r" REACHED
done
kill $open; wait $open 2>/dev/null
r=$(c run 'nft flush ruleset; echo $?; touch /usr/x; echo $?; grep -h Cap /proc/self/status'); lacks "it cannot take the fence down" "$r" '"out":"0'
has "no rights at all" "$r" 'CapBnd:\t0000000000000000'

c run 'mkdir -p out && echo result > out/r.txt && ln -s /etc/passwd out/l && head -c 3000000 /dev/zero > out/z' > /dev/null
r=$(c get out/r.txt); has "a file came out" "$(cat "$(printf %s "$r" | field path)")" result
r=$(c get out/l); has "a link does not" "$r" '"ok":false'; r=$(c get out); has "a folder does not" "$r" '"ok":false'
r=$(c put big.bin); has "a file goes in" "$r" '"files":1'
r=$(c run 'sha256sum big.bin'); has "whole" "$r" "$(shasum -a 256 "$home/big" | cut -d' ' -f1)"
r=$(c put .env); has "a secret does not" "$r" 'secret'
c run 'exit 7' > /dev/null; [ $? = 7 ] && ok "a command's exit code" || no "a command's exit code"
r=$(c run 'npm --version && node -e "console.log(6*7)" && python3 -c "print(1)" && git --version'); has "the tools" "$r" '\n42\n1\ngit'
docker stats --no-stream --format '      in use: {{.MemUsage}}, {{.CPUPerc}} CPU' "agentbar-computer-$id" 2>/dev/null

[ -n "$(mine)" ] && ok "the engine has it" || no "the engine does not know it"
t=$(now); r=$(c close); took "closing" "$t"; has "close" "$r" '"gone":true'
[ -z "$(mine)" ] && ok "gone, says the engine" || no "left: $(mine)"
t=$(now); c open > /dev/null; took "opening again" "$t"
[ -n "$(mine)" ] || no "the second did not open"
# The way a crash ends: nothing gets to say goodbye.
pkill -9 -f -- "--test-bundle-path $PWD/" || no "nothing to kill"; kill -9 $app 2>/dev/null
for _ in $(seq 50); do [ -z "$(mine)" ] && break; sleep .2; done
[ -z "$(mine)" ] && ok "gone after AgentBar was killed" || no "left after a kill: $(mine)"
echo "image: $(docker image ls agentbar-computer --format '{{.Tag}} {{.Size}}' | tr '\n' ' ')"
echo "state: $home"
exit $bad
