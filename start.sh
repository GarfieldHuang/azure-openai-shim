#!/usr/bin/env bash
# Start the shim and a Cloudflare quick tunnel, without stacking duplicates.
#
# The naive `nohup ... & nohup ... &` form starts a second copy every time you
# run it: the shim dies on "address already in use" while each cloudflared
# happily opens another tunnel with a different URL. This script checks first.

set -uo pipefail
cd "$(dirname "$0")"

KEEP_TUNNEL=0
if [ "${1:-}" = "--keep-tunnel" ]; then
  KEEP_TUNNEL=1
fi

PORT="$(grep -E '^PORT=' .env 2>/dev/null | cut -d= -f2)"
PORT="${PORT:-9000}"
SHIM_LOG=/tmp/shim.log
CF_LOG=/tmp/cf.log

shim_pid()  { lsof -nP -tiTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | head -1; }
tunnel_pid() { pgrep -f "cloudflared tunnel --url http://localhost:$PORT" | head -1; }

tunnel_url() {
  # cloudflared prints the URL to its log a few seconds after start.
  for _ in $(seq 1 30); do
    url=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$CF_LOG" 2>/dev/null | tail -1)
    [ -n "$url" ] && { echo "$url"; return 0; }
    sleep 1
  done
  return 1
}

# Called with the name and PID of an already-running process. Return 0 to kill
# it and start fresh, 1 to reuse it.
#
# Always restart. Reusing would keep the tunnel URL stable, but a running shim
# holds whatever .env it read at startup — so after editing API_KEYS or
# DEPLOYMENT_MAP you would be debugging a 401 that no longer exists in the
# config. Config correctness beats URL stability; a quick tunnel's URL is
# disposable anyway.
restart_policy() {
  local name="$1" pid="$2"
  # --keep-tunnel narrows the restart to the shim. Picking up a code change or
  # an edited .env only needs the shim to come back, and leaving cloudflared
  # alone keeps the URL — which every client has hardcoded somewhere.
  if [ "$name" = tunnel ] && [ "$KEEP_TUNNEL" = 1 ]; then
    return 1
  fi
  return 0
}

start_shim() {
  local pid; pid=$(shim_pid)
  if [ -n "$pid" ]; then
    if restart_policy shim "$pid"; then
      echo "shim    restarting (was pid $pid)"
      kill "$pid"; sleep 2
    else
      echo "shim    already on :$PORT (pid $pid)"
      return
    fi
  fi
  nohup .venv/bin/python main.py > "$SHIM_LOG" 2>&1 &
  sleep 3
  if [ -z "$(shim_pid)" ]; then
    echo "shim    FAILED to start — last lines of $SHIM_LOG:"
    tail -5 "$SHIM_LOG"
    exit 1
  fi
  echo "shim    started on :$PORT (pid $(shim_pid))"
}

start_tunnel() {
  local pid; pid=$(tunnel_pid)
  if [ -n "$pid" ]; then
    if restart_policy tunnel "$pid"; then
      echo "tunnel  restarting (was pid $pid)"
      kill "$pid"; sleep 3
    else
      echo "tunnel  already running (pid $pid)"
      tunnel_url && return
      echo "tunnel  running but URL not in $CF_LOG — check it manually"
      return
    fi
  fi
  nohup cloudflared tunnel --url "http://localhost:$PORT" > "$CF_LOG" 2>&1 &
  url=$(tunnel_url) || { echo "tunnel  FAILED — see $CF_LOG"; exit 1; }
  echo "tunnel  $url"
}

start_shim
start_tunnel

url=$(tunnel_url)

echo
echo "endpoint  $url"
echo "api key   $(grep -E '^API_KEYS=' .env | cut -d= -f2 | cut -d, -f1)"
curl -s --max-time 10 "http://127.0.0.1:$PORT/health"
echo

# Right PDF cannot take this URL directly — it insists on an *.openai.azure.com
# endpoint — so it runs a redirector that needs the bare host. See
# clients/rightpdf/README.md.
echo
echo "For a Right PDF client, put this line in clients/rightpdf/config.bat:"
echo "  set \"SHIM_TARGET=${url#https://}\""
