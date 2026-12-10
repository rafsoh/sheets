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

Requires Xcode with the iOS 26 SDK. The iPhone Duo layout is compiled only by Xcode 27 (it calls iOS 27.1 APIs). To run on a device, set your own `DEVELOPMENT_TEAM` in `project.yml`, and change the bundle identifier and iCloud container (`iCloud.com.rafaelsoh.sheets`) to ones in your own Apple Developer account.

`scripts/testflight.sh` archives and uploads a build from the maintainer's Mac. `--bump` asks App Store Connect for the next build number. Credentials stay in `~/.appstoreconnect/`; none are stored in this repo. Pushes to `main` upload from GitHub Actions instead. See [TestFlight](#testflight).

## AI

On an empty sheet, "Describe a sheet" builds a starter table. By default this runs on the device with Apple Intelligence, so nothing leaves it.

In Settings → AI, people can instead pick Anthropic, OpenAI or Gemini and paste their own API key. Requests go straight from the device to that provider (`Sheets/Sync/CloudSheetGenerator.swift`); there is no Sheets server. Keys are kept in the Keychain on that device only (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), so they're not synced or backed up. Only the prompt is sent, never existing sheets. The first time someone picks a provider, the app asks them to confirm that prompts will go to it. Default models are in `Sheets/Sync/AIEngine.swift` and can be overridden per provider in Settings.

Because no data reaches the developer, the App Store privacy label can stay at "Data Not Collected".

## Tip jar

Settings has an optional tip jar. Tips are consumable in-app purchases that unlock nothing. Until the products exist in App Store Connect, the jar says tips aren't available and the rest of Settings works.

To turn it on, in App Store Connect → Sheets → Monetization → In-App Purchases, create three **Consumable** products with these IDs (they're in `Sheets/Store/TipJar.swift`):

| Product ID | Suggested name | Suggested price |
| --- | --- | --- |
| `com.rafaelsoh.sheets.tip.small` | Small tip | $0.99 |
| `com.rafaelsoh.sheets.tip.medium` | Kind tip | $2.99 |
| `com.rafaelsoh.sheets.tip.large` | Big tip | $4.99 |

The name shown on each tile is the product's display name, and tiles are sorted by price. Each product needs a display name, a price, and a review screenshot (a screenshot of Settings works). The Paid Apps agreement must be active, and the first products are reviewed together with an app version: attach them to that version before you submit it. TestFlight builds use the sandbox, so tips there are free.

## TestFlight

`.github/workflows/testflight.yml` runs on every push to `main` (a merged pull request) and when someone starts it by hand. It does not run on pull requests. The repository is public, so a fork's pull request must not receive these secrets. The job also checks `github.repository == 'rafsoh/sheets'` before it uses them. Changes that only touch Markdown, `docs/**`, or `LICENSE` do not upload a build.

One upload runs at a time. An upload that has started is left to finish. Each step has its own time limit. After App Store Connect accepts the build, the workflow stops `xcodebuild` and `altool` so the job does not sit in "Complete job" until the workflow timeout.

The runner is the same `xcode-27` image [Dime](https://github.com/rafsoh/dimeApp) uses. The workflow selects the newest non-beta Xcode on that image and stops if the iOS SDK is older than 27.1.

CI installs XcodeGen 2.49.0 and runs `xcodegen generate`. The shared scheme is not committed; `project.yml` is the source of the project that gets archived. There is no test target today. When one is added, the workflow runs it on an iPhone simulator before archiving. Until then it compiles for the simulator, then archives and uploads. `ITSAppUsesNonExemptEncryption` stays `false`.

### Build numbers

The build number is chosen at archive time from App Store Connect. It is one higher than the newest TestFlight build for that marketing version, and one higher than `CURRENT_PROJECT_VERSION` when the marketing version is unchanged. Marketing version `1.0` with TestFlight build `6` uploads as `1.0` (`7`). Git can stay on build 6. The number is not committed, and the workflow token cannot push (`contents: read`, and checkout does not keep credentials), so the upload cannot start another run.

`scripts/testflight.sh --bump` asks App Store Connect for that same next number and writes it into `project.yml` and the Xcode project on the maintainer's Mac. Without `--bump`, the script uploads the committed build only when that build is already higher than TestFlight.

If App Store Connect says the version is closed for new builds, the job moves to the next patch (the last numeric component: `1.0` becomes `1.1`) and tries again, up to three archives. It does not commit that version. Raise `MARKETING_VERSION` in `project.yml` when git should match.

### Signing

Archive and export use the same flags as `scripts/testflight.sh`: `-allowProvisioningUpdates` and the App Store Connect API key. Signing is automatic for team `5UNNTHMF44`. Export uploads to App Store Connect (`method` `app-store-connect`, destination `upload`, `manageAppVersionAndBuildNumber` false, `uploadSymbols` true).

When `DEV_CERT_P12_BASE64` and `DEV_CERT_PASSWORD` are both set, CI imports that development certificate into a temporary keychain so Xcode reuses it instead of creating `Apple Development: Created via API` on every run. Team `5UNNTHMF44` is the same team as Dime, and Apple caps how many certificates the team can hold. Export still uses cloud-managed distribution signing. The `.p8`, the `.p12`, and the password are never printed. The key file and the keychain are deleted at the end of the job, including when the archive fails.

A failed run uploads `build/logs` and any IPA under `build/export` as the `testflight-logs` artifact.

### Repository secrets

Set these on **rafsoh/sheets** under Settings → Secrets and variables → Actions. They use the same names and the same files as Dime. Secrets are not shared between repositories.

| Secret | Required | What to put in it |
| --- | --- | --- |
| `ASC_KEY_ID` | yes | Key ID. The `ASC_KEY_ID` line in `~/.appstoreconnect/testflight.env`. |
| `ASC_ISSUER_ID` | yes | Issuer ID. The `ASC_ISSUER_ID` line in that same file. |
| `ASC_KEY_P8` | yes | The `.p8` file itself: `~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8`, including the `-----BEGIN PRIVATE KEY-----` line. Not base64. |
| `DEV_CERT_P12_BASE64` | no | Base64 of the Apple Development `.p12`. Set it together with the password. |
| `DEV_CERT_PASSWORD` | no | Password for that `.p12`. Required only when `DEV_CERT_P12_BASE64` is set. |

```sh
printf '%s' 'YOUR_KEY_ID' | gh secret set ASC_KEY_ID --repo rafsoh/sheets
printf '%s' 'YOUR_ISSUER_ID' | gh secret set ASC_ISSUER_ID --repo rafsoh/sheets
gh secret set ASC_KEY_P8 --repo rafsoh/sheets < ~/.appstoreconnect/private_keys/AuthKey_YOUR_KEY_ID.p8
base64 -i AppleDevelopment.p12 | gh secret set DEV_CERT_P12_BASE64 --repo rafsoh/sheets
printf '%s' 'YOUR_P12_PASSWORD' | gh secret set DEV_CERT_PASSWORD --repo rafsoh/sheets
```

`base64 -i` is the macOS form. The workflow stops on the small Ubuntu job, before it starts a Mac runner, when any of the three required secrets is missing or `ASC_KEY_P8` is not PEM text. It names the missing secret and does not print the value.

The API key has to be a **team** key with the **Admin** role. An individual key, or a Developer or App Manager key, cannot cloud-sign (`Cloud signing permission error`). Account Holder and Admin can. Download the `.p8` once; Apple does not offer it again. Accept any pending Apple Developer Program agreement before the first upload.

Sheets already exists in App Store Connect (app `6841656343`, bundle `com.rafaelsoh.sheets`, team `5UNNTHMF44`), including CloudKit (`iCloud.com.rafaelsoh.sheets`) and push notifications. Those capabilities have to stay on the App ID.

Export the development certificate from the Mac that has it: Keychain Access → My Certificates → `Apple Development: Rafael Soh` → Export as a `.p12`. Exporting from My Certificates includes the private key. If Apple says the team has reached the maximum number of certificates, revoke every `Apple Development: Created via API` certificate for team `5UNNTHMF44` and leave `Apple Development: Rafael Soh` in place.

### Run it by hand

Actions → TestFlight → Run workflow, with the branch set to `main`. Or:

```sh
gh workflow run testflight.yml --ref main
```

## App Store screenshots

`scripts/appstore-screenshots/` captures the simulator and composes the marketing images in the same caption and symbol-tile style as [Dime](https://github.com/rafsoh/dimeApp/tree/main/scripts/appstore-screenshots). iPhone PNGs (1320×2868) and iPad PNGs (`ipad-*-2064x2752.png`) are in `fastlane/screenshots/en-US/`.

The Screenshots workflow runs that capture on the `xcode-27` runner. Start it from Actions → Screenshots, or with `gh workflow run screenshots.yml --ref main`, then commit the new PNGs. It also runs on a pull request that changes the generator or the sample-data screen.

## License

[GPL-3.0](LICENSE). The bundled Allo font is under the SIL Open Font License (see `Sheets/Resources/Fonts/Allo-OFL.txt`).
