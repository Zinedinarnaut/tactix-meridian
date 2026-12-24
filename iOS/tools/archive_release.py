#!/usr/bin/env python3
"""Archive/export an iPhone release locally. This command never uploads a build."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from signing_team import signing_team

IOS = Path(__file__).resolve().parent.parent
TEAM = signing_team()
BUNDLE = "com.ziz.ctos.browser.ios"


def command(arguments, log):
    with log.open("wb") as output:
        result = subprocess.run(arguments, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"Xcode failed; private diagnostic log: {log}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["archive", "export", "prepare"])
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--allow-provisioning-updates", action="store_true",
                        help="Explicitly allow Xcode to create/update signing assets in the developer account.")
    args = parser.parse_args()
    if not TEAM:
        parser.error("Set ATLAS_IOS_TEAM before archiving or exporting.")
    info = plistlib.loads((IOS / "Config/Info.plist").read_bytes())
    root = args.output.absolute()
    root.mkdir(parents=True, exist_ok=True)
    root.chmod(0o700)
    archive = root / "TACTIX Meridian.xcarchive"
    provision = ["-allowProvisioningUpdates"] if args.allow_provisioning_updates else []
    try:
        if args.action in ("archive", "prepare"):
            if archive.exists():
                raise RuntimeError("The archive already exists. Preserve this release or choose a fresh output directory.")
            command(["xcrun", "xcodebuild", "-project", str(IOS / "ctOSBrowser.xcodeproj"),
                     "-scheme", "CTOSBrowser", "-configuration", "Release", "-destination", "generic/platform=iOS",
                     "-archivePath", str(archive), "-derivedDataPath", str(root / "DerivedData"),
                     *provision, f"DEVELOPMENT_TEAM={TEAM}", "CODE_SIGN_IDENTITY=Apple Development",
                     "DEBUG_INFORMATION_FORMAT=dwarf-with-dsym", "archive"], root / "archive.log")
        if args.action in ("export", "prepare"):
            if not archive.is_dir():
                raise RuntimeError("Create the Release archive before exporting.")
            app_info = plistlib.loads((archive / "Products/Applications/TACTIX Meridian.app/Info.plist").read_bytes())
            if (app_info.get("CFBundleIdentifier") != BUNDLE
                    or app_info.get("CFBundleDisplayName") != info.get("CFBundleDisplayName")
                    or app_info.get("CFBundleVersion") != info.get("CFBundleVersion")
                    or app_info.get("CFBundleShortVersionString") != info.get("CFBundleShortVersionString")):
                raise RuntimeError("The archive identity/version does not match this release configuration.")
            manifest = archive / "Products/Applications/TACTIX Meridian.app/PrivacyInfo.xcprivacy"
            if not manifest.is_file():
                raise RuntimeError("The archive does not contain the required privacy manifest; regenerate the project and archive again.")
            options = root / "ExportOptions.plist"
            options.write_bytes(plistlib.dumps({"method": "app-store-connect", "destination": "export",
                "signingStyle": "automatic", "teamID": TEAM, "manageAppVersionAndBuildNumber": False,
                "uploadSymbols": True, "stripSwiftSymbols": True, "testFlightInternalTestingOnly": False}))
            export = root / "AppStoreConnect"
            if export.exists():
                raise RuntimeError("The export directory already exists. Keep exported artifacts immutable.")
            temporary = Path(tempfile.mkdtemp(prefix=".AppStoreConnect-export-", dir=root))
            try:
                command(["xcrun", "xcodebuild", "-exportArchive", "-archivePath", str(archive),
                         "-exportOptionsPlist", str(options), "-exportPath", str(temporary), *provision], root / "export.log")
                if not list(temporary.glob("*.ipa")):
                    raise RuntimeError("Xcode completed without an IPA. Inspect the private export log.")
                temporary.rename(export)
            finally:
                if temporary.exists():
                    shutil.rmtree(temporary)
        print(json.dumps({"archive": str(archive), "version": info.get("CFBundleShortVersionString"),
                          "build": info.get("CFBundleVersion"), "upload_performed": False}))
    except (OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"iPhone distribution preparation failed: {error}\n")


if __name__ == "__main__":
    main()
