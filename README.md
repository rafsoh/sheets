# Sheets

Sheets is a minimal spreadsheet app for iPhone and iPad, built with SwiftUI. Sheets are stored and synced through CloudKit, can be shared with other people, and can be exported as CSV. It can also draft a new sheet from a text prompt using Apple's on-device language model when it is available.

Sheets is free and open source (GPLv3), like [Dime](https://github.com/rafsoh/dimeApp).

## Build

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate
open Sheets.xcodeproj
```

Requires Xcode with the iOS 26 SDK. To run on a device, set your own `DEVELOPMENT_TEAM` in `project.yml`, and change the bundle identifier and iCloud container (`iCloud.com.rafaelsoh.sheets`) to ones in your own Apple Developer account.

`scripts/testflight.sh` archives and uploads a build to TestFlight. It reads App Store Connect API credentials from `~/.appstoreconnect/` on the maintainer's machine; none are stored in this repo.

## License

[GPL-3.0](LICENSE). The bundled Allo font is under the SIL Open Font License (see `Sheets/Resources/Fonts/Allo-OFL.txt`).
