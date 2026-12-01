#!/usr/bin/env bash
# smoke.sh <image-ref>
# Run the built image the way it will run in production and prove it works. Any failure exits
# non-zero, which stops the workflow before anything is pushed.
#   1. container starts, /api/health OK, web UI "/" is 200
#   2. entrypoint installed Claude Code; `claude --version` and `opencode --version` run as the daemon user
#   3. the daemon renders the HyperFrames smoke composition to an MP4 (od media scaffold + generate,
#      no LLM, same as od-upgrade.sh); ffprobe checks duration and size
#   4. restart on the same volume with npm unreachable: data survives, the installed claude is reused
set -euo pipefail

IMAGE=${1:?usage: smoke.sh <image-ref>}
HERE=$(cd "$(dirname "$0")" && pwd)
COMPOSITION=${SMOKE_COMPOSITION:-$HERE/../smoke/smoke-composition.html}
NAME=od-smoke-$$
VOL=od-smoke-data-$$
PORT=${SMOKE_PORT:-17456}
TOKEN=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
OD=(node apps/daemon/dist/cli.js)

log() { echo "::group::$*" >&2; }
endlog() { echo "::endgroup::" >&2; }
fail() { echo "::error::smoke test: $*" >&2; dump; exit 1; }
dump() { echo "--- container logs (last 80) ---" >&2; docker logs --tail 80 "$NAME" >&2 2>&1 || true; }
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; docker volume rm -f "$VOL" >/dev/null 2>&1 || true; }
trap cleanup EXIT

start() {  # start [extra docker run args...]
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  # same hardening as upstream's compose file: read-only root, tmpfs /tmp, no-new-privileges
  docker run -d --name "$NAME" -p "127.0.0.1:$PORT:7456" -v "$VOL:/app/.od" \
    --read-only --tmpfs /tmp --security-opt no-new-privileges:true --pids-limit 512 \
    -e OD_API_TOKEN="$TOKEN" -e OD_PORT=7456 "$@" "$IMAGE" >/dev/null
}
wait_health() {
  for _ in $(seq 1 120); do
    if curl -sf -m 3 "http://127.0.0.1:$PORT/api/health" >/dev/null; then return 0; fi
    [[ $(docker inspect -f '{{.State.Running}}' "$NAME") == true ]] || fail "container exited while starting"
    sleep 2
  done
  fail "/api/health did not become healthy in 240s"
}
x() { docker exec "$NAME" "$@"; }   # runs as the image user (the daemon user)

# ---------------------------------------------------------------- 1. start
log "start container"
start
wait_health
code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' -u "open-design:$TOKEN" "http://127.0.0.1:$PORT/")
[[ $code == 200 ]] || fail "web UI / returned $code (expected 200)"
curl -sf -m 10 -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:$PORT/api/projects" >/dev/null || fail "authenticated /api/projects failed"
echo "daemon healthy, UI 200, user: $(x id -un) heap: $(x printenv NODE_OPTIONS)"
[[ $(x id -un) != root ]] || fail "daemon runs as root"
endlog

# ---------------------------------------------------------------- 2. agent CLIs
log "agent CLIs"
docker logs "$NAME" 2>&1 | grep '\[od-entrypoint\]' || true
CLAUDE_V=$(x claude --version) || fail "claude --version failed inside the container"
echo "claude: $CLAUDE_V"
OPENCODE_V=$(x opencode --version) || fail "opencode --version failed inside the container"
echo "opencode: $OPENCODE_V"
x sh -c 'command -v claude opencode ffmpeg ffprobe chromium python3 rsvg-convert' || fail "a tool is missing from PATH"
# the daemon auto-detects agent CLIs on PATH at startup: it must see both
agents=$(curl -sf -m 20 -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:$PORT/api/agents" || true)
echo "$agents" | python3 -c '
import json, sys
d = json.load(sys.stdin)
rows = d.get("agents", d) if isinstance(d, dict) else d
avail = {a.get("id") for a in rows if a.get("available")}
print("agents available to the daemon:", sorted(avail))
missing = {"claude", "opencode"} - avail
sys.exit("daemon does not see: %s" % sorted(missing) if missing else 0)
' || fail "daemon agent detection"
endlog

# ---------------------------------------------------------------- 3. HyperFrames render
log "render the smoke composition"
P=$(x "${OD[@]}" project create --name zz-image-smoke --skill hyperframes --design-system default --json \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["project"]["id"])') || fail "od project create failed"
x "${OD[@]}" media scaffold --project "$P" --composition-dir .hyperframes-cache/smoke --json >/dev/null || fail "od media scaffold failed"
C=/app/.od/projects/$P/.hyperframes-cache/smoke
# root fs is read-only (docker cp can't write there): stream the file into the volume path
docker exec -i "$NAME" sh -c "cat > '$C/index.html'" < "$COMPOSITION" || fail "could not place the composition"
GSAP=$(x sh -c 'ls /opt/od-tools/node_modules/hyperframes/dist/vendor/npm/gsap@*/dist/gsap.min.js | sort -V | tail -1') || fail "no gsap.min.js in the HyperFrames install"
x sh -c "cp '$GSAP' '$C/gsap.min.js'"
gen=$(x "${OD[@]}" media generate --project "$P" --surface video --model hyperframes-html --output smoke.mp4 \
  --composition-dir .hyperframes-cache/smoke 2>/tmp/render.err) || { cat /tmp/render.err >&2; fail "od media generate failed"; }
task=$(echo "$gen" | python3 -c 'import json,sys
d=json.loads(sys.stdin.read().strip().splitlines()[-1]); print("" if d.get("file") else d.get("taskId",""))') || task=""
for _ in $(seq 1 20); do [[ -z $task ]] && break; x "${OD[@]}" media wait "$task" >/dev/null 2>&1 && break; done
MP4=/app/.od/projects/$P/smoke.mp4
x test -s "$MP4" || fail "no smoke.mp4 was rendered"
dur=$(x ffprobe -v error -show_entries format=duration -of csv=p=0 "$MP4")
size=$(x stat -c %s "$MP4")
res=$(x ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=s=x:p=0 "$MP4")
echo "smoke.mp4: ${dur}s, ${size} bytes, ${res}"
python3 - "$dur" "$size" "$res" <<'PY' || fail "smoke.mp4 is not what the composition describes (2 s, 1280x720)"
import sys
dur, size, res = float(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
assert 1.5 <= dur <= 3.5, f"duration {dur}"
assert size > 5000, f"size {size}"
assert res == "1280x720", f"resolution {res}"
PY
endlog

# ---------------------------------------------------------------- 4. restart on the same volume
log "restart with the same volume, npm unreachable"
x sh -c "printf %s '$P' > /app/.od/smoke-project-id"
docker stop -t 20 "$NAME" >/dev/null
start -e npm_config_registry=http://127.0.0.1:9 -e OD_CLAUDE_CODE_INSTALL_TIMEOUT=30
wait_health
LOGS=$(docker logs "$NAME" 2>&1 || true)   # captured: `grep -q` on a pipe would SIGPIPE docker under pipefail
grep '\[od-entrypoint\]' <<<"$LOGS" || true
grep -q 'using existing copy' <<<"$LOGS" || fail "entrypoint did not fall back to the existing claude copy"
CLAUDE_V2=$(x claude --version) || fail "claude --version failed after restart"
[[ $CLAUDE_V2 == "$CLAUDE_V" ]] || fail "claude changed across restart without npm: '$CLAUDE_V' -> '$CLAUDE_V2'"
x test -s "/app/.od/projects/$(x cat /app/.od/smoke-project-id)/smoke.mp4" || fail "project data lost across restart"
PROJ=$(curl -sf -m 10 -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:$PORT/api/projects") || fail "/api/projects failed after restart"
grep -q zz-image-smoke <<<"$PROJ" || fail "project missing from the API after restart"
endlog

echo "SMOKE OK: $IMAGE | claude $CLAUDE_V | opencode $OPENCODE_V | mp4 ${dur}s"
