#!/usr/bin/env bash
# START_AT (unix seconds, set by the engine): the pod is rented a few minutes before the match so the stream is already up;
# the match is held here until its planned start. A countdown is shown on the captured display when ffplay is present.
if [ -n "${START_AT:-}" ]; then
  HOLD=$(( START_AT - $(date +%s) ))
  if [ "$HOLD" -gt 0 ] && [ "$HOLD" -le 1800 ]; then
    echo "holding the match ${HOLD}s until its planned start"; SLATE=""
    if command -v ffplay >/dev/null 2>&1; then
      ffplay -hide_banner -loglevel error -noborder -x "${W:-960}" -y "${H:-540}" -f lavfi -i "color=c=0x0b0f14:s=${W:-960}x${H:-540}:r=5,drawtext=fontfile=/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf:fontcolor=white:fontsize=34:x=(w-text_w)/2:y=(h-text_h)/2:text='Match starts in %{eif\:max(0\,${HOLD}-t)\:d} s'" >/dev/null 2>&1 &
      SLATE=$!
    fi
    sleep "$HOLD"
    [ -n "$SLATE" ] && kill "$SLATE" 2>/dev/null
  fi
fi
# Ikemen GO (the fighter arena): AI vs AI, best of three, with the release's open-licensed Kung Fu Man characters
# (more characters/stages are fetched at runtime when IKEMEN_ASSETS is a tarball URL). The winner comes from the
# engine's own match statistics: a one-line patch of main.lua writes getGameStatsJson() right after the fight.
set -uo pipefail
export PATH="$PATH:/usr/games:/usr/local/games"
# an empty player list means "use the defaults"
[ -z "${PLAYERS:-}" ] || [ "${PLAYERS}" = "[]" ] && unset PLAYERS
mkdir -p /work/logs
{ echo "caps=${NVIDIA_DRIVER_CAPABILITIES:-} vgl=${VGL_DISPLAY:-} RUN=${RUN:-} display=${DISPLAY:-}"; nvidia-smi --query-gpu=name,memory.used --format=csv,noheader 2>/dev/null | head -1; } 2>&1 | head -c 600
echo
cd /opt/ikemen || { echo 'RESULT {"game":"ikemen","ok":false,"error":"engine missing"}'; exit 0; }
[ -x ./Ikemen_GO_Linux ] || { ls -la /opt/ikemen | head -5; echo 'RESULT {"game":"ikemen","ok":false,"error":"binary missing"}'; exit 0; }
[ -n "${IKEMEN_ASSETS:-}" ] && { curl -fsSL -m 120 "$IKEMEN_ASSETS" | tar -xz -C /opt/ikemen || echo "assets fetch failed"; }
# characters: the arena's PLAYERS [{name, char?}] pick p1/p2 by `char` when it exists on disk; otherwise the bundled KFM pair
pick() { python3 -c "
import json, os
p = json.loads(os.environ.get('PLAYERS') or '[]'); i = $1; d = '$2'
c = (p[i].get('char') if len(p) > i and isinstance(p[i], dict) else None) or ''
print(c if c and os.path.isdir('chars/' + c) else d)"; }
P1=$(pick 0 kfm); P2=$(pick 1 kfm720); [ -d "chars/$P2" ] || P2=kfm
STAGE=${IKEMEN_STAGE:-stage0}; [ -f "stages/$STAGE.def" ] || STAGE=$(ls stages/*.def | head -1 | xargs -n1 basename | sed 's/\.def$//')
# window: windowed at the capture size (defaults for everything else come from the embedded defaultConfig.ini)
mkdir -p save; printf '[Video]\nWindowWidth = %s\nWindowHeight = %s\nFullscreen = 0\nWindowCentered = 1\nVSync = 0\n' "${W:-960}" "${H:-540}" > save/config.ini
# the command-line match ends with game() then os.exit(): dump the statistics as JSON in between (idempotent patch)
grep -q 'ikemen-stats.json' external/script/main.lua || sed -i 's|^\tgame()$|\tgame()\n\tlocal __f = io.open("/work/logs/ikemen-stats.json", "w"); if __f then __f:write(getGameStatsJson()); __f:close() end|' external/script/main.lua
echo "stats hook lines: $(grep -c 'ikemen-stats.json' external/script/main.lua) · chars: $(ls chars | tr '\n' ' ')"
echo "fight: $P1 (ai ${AI1:-8}) vs $P2 (ai ${AI2:-8}) on $STAGE, best of ${ROUNDS:-3}, ${W:-960}x${H:-540}"
# audio + encoder probe one minute in: is the game on the PulseAudio sink, and is ffmpeg keeping up with the frame rate?
( sleep 60; { echo "== audio probe $(date -u +%T)"; pactl list short sinks 2>&1; echo "-- sink-inputs"; pactl list short sink-inputs 2>&1; echo "-- ffmpeg (last lines)"; tail -c 700 /work/logs/ffmpeg.log 2>/dev/null; echo; echo "-- load"; cat /proc/loadavg; nproc; } > /work/logs/audio.log 2>&1 ) &
timeout "${IKEMEN_TIMEOUT:-600}" $RUN ./Ikemen_GO_Linux -p1 "$P1" -p2 "$P2" -p1.ai "${AI1:-8}" -p2.ai "${AI2:-8}" -p1.color 1 -p2.color 2 -rounds "${ROUNDS:-3}" -s "$STAGE" -windowed -nojoy -log /work/logs/ikemen-match.log > /work/logs/ikemen.log 2>&1
echo "engine exit $?"
echo "--- ikemen.log tail"; tail -c 2500 /work/logs/ikemen.log; echo
[ -f /work/logs/ikemen-stats.json ] && { echo "--- stats"; head -c 1500 /work/logs/ikemen-stats.json; echo; }
python3 - "$P1" "$P2" <<'PY'
import json, re, sys
p1, p2 = sys.argv[1], sys.argv[2]
res = {'game': 'ikemen', 'ok': False, 'p1': p1, 'p2': p2}
side = lambda v: 'p1' if v == 0 else 'p2' if v == 1 else 'draw'
try:
    d = json.load(open('/work/logs/ikemen-stats.json')); d = d.get('statsLog', d); m = (d.get('matches') or [])[-1]   # getGameStatsJson wraps the log in {statsLog: {...}}
    w = m.get('wins') or [0, 0]; ws = m.get('winSide')
    winner = 'draw' if w[0] == w[1] else side(ws if ws in (0, 1) else (0 if w[0] > w[1] else 1))
    def rwin(r):   # per round: the side whose fighter carries win=true; life left for the story
        f = r.get('fighters') or [[], []]
        w = 0 if any(x.get('win') for x in (f[0] or [])) else 1 if any(x.get('win') for x in (f[1] or [])) else -1
        return side(w)
    rounds = [rwin(r) for r in (m.get('rounds') or [])]
    life = [[x.get('life') for x in (r.get('fighters') or [[], []])[0] or []] + [x.get('life') for x in (r.get('fighters') or [[], []])[1] or []] for r in (m.get('rounds') or [])]
    res['life'] = life
    res.update(ok=True, winner=winner, wins=w, draws=m.get('draws', 0), rounds=rounds, lastRound=m.get('lastRound'), matchTime=m.get('matchTime'))
except Exception as e:
    try:   # fallback: the -log table dump
        t = open('/work/logs/ikemen-match.log').read()
        ws = re.search(r'winside"?\]?\s*=>\s*(\d+)', t, re.I)
        if ws: res.update(ok=True, winner=side(int(ws.group(1))), source='log')
        else: res['error'] = 'no stats: ' + str(e)[:80]
    except Exception as e2: res['error'] = 'no stats: ' + str(e)[:50] + ' / ' + str(e2)[:30]
try: res['diag'] = open('/work/logs/audio.log').read()[:2500]
except Exception: pass
print('RESULT ' + json.dumps(res))
PY
