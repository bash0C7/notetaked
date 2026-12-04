#!/bin/bash
# Notetake.app（make install-appで/Applicationsへ配置した成果物）をstderr/stdoutを/tmp/notetake-app.logへ流して起動する。
# 直接binaryを起動するとメニューバーUIが壊れるため必ず`open`を使う。既に動いていればpidを指定したquitで止めてから起動する。
set -eo pipefail
APP=${NOTETAKE_APP_PATH:-/Applications/Notetake.app}
LOG=${1:-/tmp/notetake-app.log}
SERVE_LOG="$HOME/Library/Logs/Notetake/serve.log"
if [ ! -d "$APP" ]; then
  echo "missing $APP; run 'make install-app' first" >&2
  exit 1
fi
if pgrep -x Notetake >/dev/null; then
  for pid in $(pgrep -x Notetake); do osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid).terminate" >/dev/null || true; done
  for _ in $(seq 1 20); do pgrep -x Notetake >/dev/null || break; sleep 0.5; done
  if pgrep -x Notetake >/dev/null; then
    echo "Notetake.app did not exit before deployment restart" >&2
    exit 1
  fi
fi
size=$(stat -f %z "$SERVE_LOG" 2>/dev/null || echo 0)
appended() { tail -c +$((size + 1)) "$SERVE_LOG" 2>/dev/null || true; }
: > "$LOG"
open --stderr "$LOG" --stdout "$LOG" "$APP"
ready=false
for _ in $(seq 1 60); do
  if appended | grep ' log: serve ready' >/dev/null; then ready=true; break; fi
  sleep 1
done
if [ "$ready" != true ]; then
  echo "Notetake.app did not reach serve ready after deployment restart" >&2
  appended | tail -n 30 >&2
  exit 1
fi
menu_items=$("$(dirname "$0")/ntmenu.sh" --list)
if [[ "$menu_items" == *"ログイン時自動起動を登録できませんでした: Notetake.appが見つかりません"* ]]; then
  echo "Notetake.app still reports the login-launch registration error" >&2
  exit 1
fi
errors=$(appended | grep -E '^[0-9-]+ [0-9:]+ error: ' || true)
if [ -n "$errors" ]; then
  echo "Notetake.app reported a daemon error after deployment restart" >&2
  echo "$errors" >&2
  exit 1
fi
echo "launched; log=$LOG"; appended | tail -n 3
