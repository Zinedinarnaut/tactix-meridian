# TACTIX Meridian

<img src="PublisherCredit.png" width="176" alt="TACTIX Engineering">

**TACTIX Engineering** publishes the browser as **TACTIX Meridian**. Use **Meridian** in running text and compact controls. Use **Dot** for the assistant.

Meridian’s mark is an angular white M on black. Keep the original proportions, clipped feet and clear space around the letter. The Mac icon uses an inset rounded plate. The iPhone and in-app views apply their own corner masks to the square artwork.

## Source artwork

| Asset | Purpose |
| --- | --- |
| [TACTIX-Engineering.png](TACTIX-Engineering.png) | Original transparent publisher wordmark shared by the Mac and iPhone apps |
| [PublisherCredit.png](PublisherCredit.png) | The [SwiftUI publisher credit](../../Sources/Atlas/Brand/AtlasBrand.swift) rendered at 3× for documentation in light and dark themes |
| [Meridian-Master.png](Meridian-Master.png) | Original square artwork shared by all targets |
| `Meridian-macOS.png` | Mac plate rendered from the shared SwiftUI mark with transparent margins |
| `Meridian.iconset` | Mac icon sizes at standard and Retina scales |
| `Meridian.icns` | Compiled Mac app icon |

To update the app icon, replace only `Meridian-Master.png`. Run `bash script/prepare_brand_assets.sh` from the repository root on a Mac with Xcode to regenerate the Mac plate, icon set, compiled icon and iPhone assets.

Existing platform asset identifiers remain stable. For example, the iPhone asset catalogue uses `AppIcon.appiconset/Atlas.png` and `AtlasMark.imageset/AtlasMark.png` under `iOS/Resources/Assets.xcassets`. Use the Meridian artwork at those paths.
