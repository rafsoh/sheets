# App Store screenshots

Same caption-and-device treatment as [Dime](https://github.com/rafsoh/dimeApp/tree/main/scripts/appstore-screenshots): a white canvas, a small colored SF Symbol tile, a medium-weight caption, and the app inside a titanium phone frame. Sheets uses six screens instead of Dime's hero pair and cover-screen set.

`capture.sh` builds a Debug simulator app and writes raw screens to `out/raw/<locale>/iphone/` and `out/raw/<locale>/ipad/`. The iPad is an iPad Pro 13-inch on iOS 27.2, rotated to portrait. The app is launched with `-screenshot <screen>`, which fills in sample sheets and does not start CloudKit. `generate.sh` only composes those captures, so captions and framing can be redone without launching the simulator again.

From the repo root, on a Mac with Xcode:

```bash
scripts/appstore-screenshots/capture.sh
scripts/appstore-screenshots/generate.sh
```

Both take locale codes. With no arguments they use `en-US`.

```bash
scripts/appstore-screenshots/capture.sh en-US
scripts/appstore-screenshots/generate.sh en-US
```

`capture.sh` also takes `--skip-build` once `out/derived` already holds a Debug build.

`generate.sh` reads both raw directories and writes `fastlane/screenshots/<locale>/`. iPhone files are 1320×2868. The composition canvas matches Dime's (1290×2796) and is scaled to that size. iPad files are named `ipad-<screen>-2064x2752.png`. They use the same caption and symbol tile, on a 2064×2752 canvas, inside a thin iPad bezel.

Screens, from `captions.json`:

| File | Launch | Caption |
| --- | --- | --- |
| `01-sheets` | `-screenshot home` | All Your Sheets. |
| `02-grid` | `-screenshot grid` | Format Every Cell. |
| `03-together` | `-screenshot together` | Edit Together. |
| `04-prompt` | `-screenshot prompt` | Just Describe It. |
| `05-share` | `-screenshot share` | Made To Share. |
| `06-dark` | `-screenshot dark` | Gorgeous In Black. |

GitHub Actions can run the capture on the `xcode-27` runner. Actions → Screenshots → Run workflow. The job uploads `fastlane/screenshots` and the raw captures. Commit the composed PNGs after a run when the App Store set should change.
