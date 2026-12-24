#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
root = Path(sys.argv[1])
with tempfile.TemporaryDirectory(prefix='ctOS-vault-harness-') as temporary:
    package = Path(temporary)
    sources = package / 'Sources' / 'VaultHarness'
    tests = package / 'Tests' / 'VaultHarnessTests'
    sources.mkdir(parents=True)
    tests.mkdir(parents=True)
    for source in (root / 'Sources/Atlas/Security').glob('*.swift'):
        shutil.copy2(source, sources / source.name)
    for relative in ['Stores/LibraryStore.swift', 'Stores/BookmarkIndex.swift', 'Stores/VisitMergeCore.swift', 'Models/SearchPrefilter.swift', 'Sync/BrowserSyncModels.swift',
                     'Import/BrowserImportFileReader.swift', 'Import/BrowserImportModels.swift',
                     'Import/BrowserImportParser.swift', 'Import/BookmarkHTMLParser.swift',
                     'Import/HistoryCSVParser.swift']:
        source = root / 'Sources/Atlas' / relative
        shutil.copy2(source, sources / source.name)
    # Value-model declarations only; no browser process or app entry point is built.
    browser_models = (root / 'Sources/Atlas/Models/BrowserModels.swift').read_text()
    declarations = ['import Foundation\n']
    for name, following in [('SavedTab', '@MainActor'), ('LibraryEntry', 'struct BrowserSession'), ('BrowserSession', 'enum LibrarySection')]:
        start = browser_models.index('struct ' + name)
        end = browser_models.index(following, start)
        declarations.append(browser_models[start:end])
    (sources / 'LibraryModels.swift').write_text('\n'.join(declarations))
    for name in ['EncryptedVaultTests.swift', 'LibraryVaultTests.swift']:
        shutil.copy2(root / 'Tests/AtlasTests' / name, tests / name)
    (package / 'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "VaultHarness", platforms: [.macOS(.v14)], targets: [
    .target(name: "VaultHarness", swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "VaultHarnessTests", dependencies: ["VaultHarness"], swiftSettings: [.swiftLanguageMode(.v5)])
])
''')
    result = subprocess.run(['swift', 'test', '--package-path', str(package)], cwd=root)
    sys.exit(result.returncode)
PY
