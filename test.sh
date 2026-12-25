#!/bin/bash
# ./test.sh               run the tests
# ./test.sh serve allow   answer every request, for trying a real session (also: deny, hold)
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/test
sed "s|^S=.*|S='$PWD/build/test/agent.sock'|" App/agent-watch-hook.sh > build/test/hook.sh
chmod +x build/test/hook.sh
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos27.3" -o build/test/tests Tests/main.swift \
    App/HookServer.swift App/ToolSummary.swift App/SessionStore.swift App/HookInstaller.swift App/ChatTitle.swift App/SessionOpener.swift App/ClickGuard.swift App/CompactApps.swift App/IslandHover.swift App/UpdateCheck.swift App/RiskyStart.swift Shared/AppLink.swift Shared/IslandViews.swift Shared/AppIcon.swift Shared/AgentActivity.swift
exec build/test/tests "$PWD/build/test" "$@"
