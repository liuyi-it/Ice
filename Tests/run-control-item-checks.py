#!/usr/bin/env python3
"""Exercise production control-item subscriptions at simulated AppKit boundaries."""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parent.parent
source_root = Path(sys.argv[1]) if len(sys.argv) > 1 else root
build = root / 'build/RegressionTests'
build.mkdir(parents=True, exist_ok=True)
production = (source_root / 'Ice/MenuBar/ControlItem/ControlItem.swift').read_text()
production = production[:production.index('    /// Performs the control item\'s action.')]
production += '    @objc private func performAction() { }\n}\n'
for original, replacement in {
    'NSStatusItem': 'TestStatusItem',
    'NSStatusBar.system': 'TestStatusBar.system',
    'NSLayoutConstraint': 'TestConstraint',
    'NSWindow': 'TestWindow',
}.items():
    production = production.replace(original, replacement)
# Menu construction and membership changes are unrelated to control-item sizing.
production += '''
extension ControlItem {
    func addToMenuBar() { TestStatusBar.system.item.isVisible = true }
    func removeFromMenuBar() { TestStatusBar.system.item.isVisible = false }
}
'''
source = build / 'ControlItemTests.swift'
source.write_text(production + (root / 'Tests/ControlItemTests.swift').read_text())
executable = build / 'ControlItemTests'
subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5',
                '-module-cache-path', str(build / 'ModuleCache'),
                str(source), '-o', str(executable)], check=True)
sys.exit(subprocess.run([str(executable)], timeout=15).returncode)
