# iPhone release and update delivery

Meridian for iPhone uses Apple's **TestFlight** or **App Store** distribution and update system. The browser never downloads or replaces its own executable. The Mac Sparkle feed is separate from iOS delivery.

Set `ATLAS_IOS_TEAM` before generating a signed project or archiving. A local team identifier can also be stored in the ignored file `.private/ios-team.txt`.

The app retains bundle identifier `com.ziz.ctos.browser.ios` and the same development team so a correctly provisioned update can retain the existing app container and Keychain access. Do not uninstall the current app as part of updating it. Test the actual update path, including signed-in account, profile media, saved sites and tabs.

`iOS/Resources/PrivacyInfo.xcprivacy` declares `UserDefaults` reason `CA92.1`: the browser's settings, sync preferences and separate profile defaults are read/written within this app's sandbox. The iOS source inventory found no direct file-timestamp, boot-time, disk-space or active-keyboard APIs. The similarly named installed-browser database importer uses uptime/file attributes inside `#if os(macOS)` and is excluded on iPhone. This required-reason declaration does not assert App Store privacy labels or replace an accurate account/sync data disclosure in App Store Connect. Recheck the inventory when adding APIs or third-party SDKs. See [Apple's required-reason API reference](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype).

## Prepare the release locally

Generate the existing iOS project after updating `iOS/Config/Info.plist` and the configured public account origin:

```sh
python3 iOS/tools/generate_project.py
python3 iOS/tools/archive_release.py prepare --output /tmp/atlas-ios-release
```

The helper archives the Release scheme, includes dSYM symbols and exports locally with `method=app-store-connect`, `destination=export`. It **never uploads**, creates an API key, accepts an agreement or changes the Apple account. The output directory is private and holds diagnostic logs rather than echoing account/signing details to the terminal. It refuses to overwrite an archive or export.

By default it uses existing signing assets. If the operator authorizes Xcode to create/update managed signing certificates, app IDs or profiles through the existing signed-in developer account, add `--allow-provisioning-updates`. That flag is broader than downloading an existing profile; it may create signing assets. A paid Developer Program membership alone does not prove that an App Store distribution certificate/profile is ready on this Mac.

An existing archive can be exported later without rebuilding:

```sh
python3 iOS/tools/archive_release.py export --output /tmp/atlas-ios-release
```

An archive signed with the existing Apple Development identity may be used for a registered test device. TestFlight/App Store distribution requires Apple to process a properly distribution-signed upload. A locally exported IPA is preparation, not a delivered TestFlight build.

## Deliver through TestFlight

After the archive/export is ready, use the matching App Store Connect app record and complete its required agreements and app metadata. Upload through Xcode Organizer or an explicitly authorized upload command. Wait for Apple's processing, complete export-compliance questions accurately, and make the processed build available to the intended testers. External TestFlight distribution may require beta review. A TestFlight build remains available for testing for up to 90 days.

Install the first TestFlight build on the iPhone, then enable automatic updates for Meridian in TestFlight. Later processed builds can arrive through that channel. App Store releases use the App Store's update controls after review. Keep a higher build number for each new upload and preserve the established app/bundle identity.

Check delivery on the actual iPhone: launch from its home screen without the Xcode debugger, confirm the expected version, verify that encrypted data/account/profile media remain available, and exercise browsing, keyboard focus, tabs, refresh and account sync. An archive, successful upload or processing status alone does not prove the phone received an update.

Official references: [Apple distribution workflow](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases), [testing a Release build](https://developer.apple.com/documentation/xcode/testing-a-release-build), [TestFlight overview](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview).
