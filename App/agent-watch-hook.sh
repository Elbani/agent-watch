#!/bin/sh
# Passes a Claude Code hook event to Agent Watch and prints its answer, if any.
# No app, no answer or any error: prints nothing and exits 0, so Claude Code asks as usual.
# $1 is how many seconds to wait. $PPID is Claude Code, which lets the app notice when it's gone.
# The entrypoint tells a script's "claude -p" from a session with someone at the keyboard.
S="$HOME/Library/Application Support/AgentWatch/agent.sock"
[ -S "$S" ] || exit 0
/usr/bin/curl -sf --unix-socket "$S" --max-time "$1" -H 'Expect:' -H 'Content-Type: application/json' \
  -H "X-Claude-Pid: $PPID" -H "X-Claude-Entrypoint: $CLAUDE_CODE_ENTRYPOINT" --data-binary @- http://localhost/hook 2>/dev/null
exit 0
