#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
test_build="$project_root/build/RegressionTests"
mkdir -p "$test_build"

xcrun swiftc -swift-version 5 -module-cache-path "$test_build/ModuleCache" \
    "$project_root/Ice/Events/MouseState.swift" \
    "$project_root/Ice/Events/EventMonitors/LocalEventMonitor.swift" \
    "$project_root/Ice/Events/EventMonitors/GlobalEventMonitor.swift" \
    "$project_root/Ice/Events/EventMonitors/UniversalEventMonitor.swift" \
    "$project_root/Ice/Utilities/TaskTimeout.swift" \
    "$project_root/Ice/Utilities/AsyncSerialQueue.swift" \
    "$project_root/Tests/RegressionTests.swift" \
    -o "$test_build/RegressionTests"

"$test_build/RegressionTests"

python3 "$project_root/Tests/run-movement-checks.py"

python3 "$project_root/Tests/run-layout-checks.py"

python3 "$project_root/Tests/run-window-checks.py"

python3 "$project_root/Tests/run-control-item-checks.py"

python3 "$project_root/Tests/run-settings-checks.py"

python3 "$project_root/Tests/run-ice-bar-checks.py"

xcrun swiftc -swift-version 5 -module-cache-path "$test_build/ModuleCache" \
    "$project_root/Ice/MenuBar/Applications/MenuBarApplicationLayout.swift" \
    "$project_root/Ice/MenuBar/Applications/MenuBarGlyph.swift" \
    "$project_root/Tests/ApplicationLayoutTests.swift" \
    -o "$test_build/ApplicationLayoutTests"

"$test_build/ApplicationLayoutTests"

xcrun swiftc -swift-version 5 -module-cache-path "$test_build/ModuleCache" \
    "$project_root/Ice/Utilities/AsyncSerialQueue.swift" \
    "$project_root/Ice/MenuBar/Applications/MenuBarApplicationLayout.swift" \
    "$project_root/Ice/MenuBar/Applications/MenuBarApplicationController.swift" \
    "$project_root/Tests/ApplicationControllerTests.swift" \
    -o "$test_build/ApplicationControllerTests"

"$test_build/ApplicationControllerTests"
