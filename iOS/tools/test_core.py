#!/usr/bin/env python3
"""Run real portable phone core fixture tests without a device or production keys.

WebKit/UIKit integration is checked by the separate iOS build. The coordinator
type-only shim here lets the unchanged model file compile against macOS WebKit;
it has no behavior and is never part of the phone project.
"""
from pathlib import Path
import shutil, subprocess, tempfile

root=Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory(prefix='ctos-phone-core-tests-') as temporary:
    package=Path(temporary)
    source=package/'Sources'/'PhoneCoreHarness'; source.mkdir(parents=True)
    tests=package/'Tests'/'PhoneCoreHarnessTests'; tests.mkdir(parents=True)
    files=list((root/'Sources/Atlas/Security').glob('*.swift'))
    files += [root/'Sources/Atlas/HomeAPI'/name for name in ['HomeAccountModels.swift','HomeAuthClient.swift','HomeConnectionProfile.swift']]
    files += [root/'iOS/Sources/Core'/name for name in ['PhoneModels.swift','PhoneLibraryStore.swift','PhoneHomeStore.swift','PhoneTabSearchSession.swift','PhoneScrollChromeState.swift','PhoneBannerImage.swift','PhoneBannerStore.swift','PhoneAvatarStore.swift','PhoneAvatarImport.swift','PhoneProfileMediaAdapter.swift']]
    files += [root/'Sources/Atlas/Sync/BrowserSyncModels.swift']
    files += [root/'Sources/Atlas/Profile/ProfileAvatarImage.swift',root/'Sources/Atlas/ProfileMedia/ProfileMediaModels.swift',root/'Sources/Atlas/Accounts/CTOSAccountModels.swift']
    files += [root/'Sources/Atlas/AvatarDecorations'/name for name in ['AvatarDecorationModels.swift','AvatarDecorationStore.swift','AvatarDecorationAssets.swift']]
    files += [root/'Sources/Atlas/Import'/name for name in ['BrowserImportModels.swift','BrowserImportParser.swift','BookmarkHTMLParser.swift','HistoryCSVParser.swift']]
    for path in files: shutil.copy2(path,source/path.name)
    (source/'CoordinatorTypeOnly.swift').write_text('import Foundation\n@MainActor final class PhoneWebCoordinator {}\n')
    for path in (root/'iOS/Tests').glob('*.swift'): shutil.copy2(path,tests/path.name)
    (package/'Package.swift').write_text('// swift-tools-version:6.0\nimport PackageDescription\nlet package=Package(name:"PhoneCoreHarness",platforms:[.macOS(.v14)],targets:[.target(name:"PhoneCoreHarness"),.testTarget(name:"PhoneCoreHarnessTests",dependencies:["PhoneCoreHarness"])])\n')
    subprocess.run(['swift','test'],cwd=package,check=True)
