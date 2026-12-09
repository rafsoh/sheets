# CI

Three workflows. None of them commit secrets, and none of them commit the build number.

| Workflow | When | What it does |
| --- | --- | --- |
| [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) | Every pull request | Generates the Xcode project with XcodeGen 2.49.0 and compiles Sheets. Runs tests when a test target exists. No signing. |
| [`.github/workflows/auto-merge.yml`](../.github/workflows/auto-merge.yml) | A non-draft pull request from this repository is opened or updated | Asks GitHub to squash-merge it after the required checks pass. |
| [`.github/workflows/testflight.yml`](../.github/workflows/testflight.yml) | Push to `main`, or a manual run | Archives a signed Release build and uploads it to TestFlight. |

The Mac jobs use the `xcode-27` runner and the newest stable Xcode on that image. Sheets calls iOS 27.1 APIs (`verticalBarEdge`). Xcode 26 compiles that code out, so the pull request check and the TestFlight archive have to use the same image.

There is no unit-test or UI-test target today. `scripts/ci_build.sh` compiles for the iOS Simulator with `CODE_SIGNING_ALLOWED=NO`. When a `bundle.unit-test` or `bundle.ui-testing` target is added to `project.yml`, that script runs it on an iPhone simulator instead.

The pull request workflow has no path filter. A documentation-only pull request still builds. A skipped required check would leave auto-merge waiting forever.

## Why signing looks like this

Archive and export use the same flags as `scripts/testflight.sh`: automatic signing for team `5UNNTHMF44`, `-allowProvisioningUpdates`, and an App Store Connect API key. Distribution signing is cloud-managed. Apple holds the distribution private key, and Xcode creates or downloads the App Store provisioning profile for `com.rafaelsoh.sheets` (CloudKit container `iCloud.com.rafaelsoh.sheets`, push notifications). A distribution `.p12` and fastlane match are not used. This repo has no Ruby toolchain, and a second certificate repository would duplicate what the API key already does.

Runners are ephemeral. Automatic signing can otherwise create a new `Apple Development: Created via API` certificate on every run, and team `5UNNTHMF44` has a certificate cap (the same team as Dime). When `DEV_CERT_P12_BASE64` and `DEV_CERT_PASSWORD` are set, CI imports that development certificate into a temporary keychain and reuses it. The `.p12` and the password are deleted at the end of the job. Without them the upload still runs, and Xcode may create another development certificate until the cap is hit.

The build number is chosen at archive time and is not committed. For the marketing version already in `project.yml`, it is one higher than the newest TestFlight build and one higher than `CURRENT_PROJECT_VERSION`. A marketing version App Store Connect has not seen starts at `1`, or one higher than TestFlight if that version already has builds. The workflow token cannot push, so the upload cannot start another run. Marketing version `1.0` with TestFlight build `6` and git build `6` uploads as `1.0` (`7`).

## Secrets

Set these on **rafsoh/sheets** (Settings → Secrets and variables → Actions → Repository secrets). They are not shared with Dime, even when the values are the same files. Names have to match exactly.

| Secret | Required | Contents |
| --- | --- | --- |
| `ASC_KEY_ID` | yes | App Store Connect API key ID. Ten alphanumeric characters, the middle of `AuthKey_<KEY_ID>.p8`. |
| `ASC_ISSUER_ID` | yes | Issuer ID. A UUID shown above the Team Keys list. |
| `ASC_KEY_P8` | yes | The `.p8` file as PEM text, including `-----BEGIN PRIVATE KEY-----` and `-----END PRIVATE KEY-----`. Not base64. |
| `DEV_CERT_P12_BASE64` | no | Base64 of the Apple Development `.p12`. Set it only together with the password. |
| `DEV_CERT_PASSWORD` | no | Password chosen when that `.p12` was exported. |

The TestFlight workflow stops on the Ubuntu job, before a Mac runner starts, when a required secret is missing or `ASC_KEY_P8` is not PEM. It prints the secret's name and not its value.

### App Store Connect API key

1. Sign in to [App Store Connect](https://appstoreconnect.apple.com) as an Account Holder or Admin of team `5UNNTHMF44` (Rafael Soh).
2. Open **Users and Access → Integrations → App Store Connect API**. Accept any pending Apple Developer Program license agreement first. A pending agreement fails the upload with a signing or agreement error.
3. Copy the **Issuer ID** at the top of the page. That value is `ASC_ISSUER_ID`.
4. Under **Team Keys**, generate a key:
   - Name: `Sheets GitHub Actions` (the name is a label; the Key ID is what CI uses).
   - Access: **Admin**.
5. Download `AuthKey_<KEY_ID>.p8` immediately. Apple does not offer the file again. The Key ID column is `ASC_KEY_ID`.
6. `ASC_KEY_P8` is that file's text, unchanged.

The key has to be a **team** key with the **Admin** role. An individual key, or a Developer or App Manager key, cannot cloud-sign (`Cloud signing permission error`). Account Holder and Admin can.

Do not commit the `.p8`. `.gitignore` already ignores `*.p8`.

From the Mac that already has `~/.appstoreconnect/` (the same files `scripts/testflight.sh` reads):

```sh
printf '%s' 'YOUR_KEY_ID' | gh secret set ASC_KEY_ID --repo rafsoh/sheets
printf '%s' 'YOUR_ISSUER_ID' | gh secret set ASC_ISSUER_ID --repo rafsoh/sheets
gh secret set ASC_KEY_P8 --repo rafsoh/sheets < ~/.appstoreconnect/private_keys/AuthKey_YOUR_KEY_ID.p8
```

`YOUR_KEY_ID` and `YOUR_ISSUER_ID` are the two lines in `~/.appstoreconnect/testflight.env`.

### Apple Development certificate (optional, both secrets or neither)

1. On the Mac whose keychain already holds the certificate, open **Keychain Access → login → My Certificates**.
2. Select **Apple Development: Rafael Soh**. Expand it and confirm a private key is nested under the certificate. Exporting from **My Certificates** includes that key. Exporting the certificate alone cannot sign.
3. File → Export Items. Format: **Personal Information Exchange (.p12)**. Choose a password. That password is `DEV_CERT_PASSWORD`.
4. Base64-encode the file. `base64 -i` is the macOS form:

```sh
base64 -i AppleDevelopment.p12 | gh secret set DEV_CERT_P12_BASE64 --repo rafsoh/sheets
printf '%s' 'YOUR_P12_PASSWORD' | gh secret set DEV_CERT_PASSWORD --repo rafsoh/sheets
```

If the certificate is not in the keychain: Xcode → Settings → Accounts → team `5UNNTHMF44` → Manage Certificates → + → Apple Development. Then export it as above.

If Apple says the team has reached the maximum number of certificates, revoke every `Apple Development: Created via API` certificate for team `5UNNTHMF44` and leave `Apple Development: Rafael Soh` in place. Do not revoke the certificate whose `.p12` is stored in the secret.

No distribution certificate and no provisioning profile are stored as secrets. Cloud signing creates the App Store profile from the API key. The App ID already has the capabilities the profile must include:

- Bundle ID `com.rafaelsoh.sheets`
- iCloud with container `iCloud.com.rafaelsoh.sheets`
- Push Notifications
- The App Store Connect app record (app `6841656343`)

Those have to stay enabled. CI does not create the app record or the container.

## Auto-merge and branch protection

Auto-merge does nothing until these are set. The first pull request that adds these workflows has to be merged by hand. After the `build` check has completed once, GitHub will offer it in the status-check picker. Confirm the current flag with `gh api repos/rafsoh/sheets --jq .allow_auto_merge`. It has to be `true`.

Do not require the TestFlight workflow. It runs after the merge, on the push to `main`. Requiring it would make the pull request wait for a check that has not started.

Do not require the Auto-merge workflow's `enable` job. That job only arms the merge. The check the merge waits for is `build`.

### 1. Allow auto-merge

Repository **Settings → General → Pull Requests**:

- **Allow auto-merge**: on
- **Allow squash merging**: on (the workflow passes `--squash`, which matches the squash commit already on `main`)

### 2. Let Actions merge

**Settings → Actions → General → Workflow permissions**:

- **Read and write permissions**

The auto-merge workflow sets `contents: write` and `pull-requests: write` on `GITHUB_TOKEN`. A repository maximum of read-only drops those back to read, and `gh pr merge --auto` cannot arm the merge. The pull request workflow only needs contents read, which it sets itself.

### 3. Protect `main`

**Settings → Rules → Rulesets → New ruleset → New branch ruleset**:

- Ruleset name: `Protect main`
- Enforcement status: **Active**
- Bypass list: empty, so a green check is actually required. Add yourself later only if you need an emergency bypass.
- Target branches: **Include default branch** (`main`)
- **Require a pull request before merging**
  - Required approvals: **0**, so a green pull request merges with no review. Raise this if a person should approve first. Auto-merge waits for the approvals and then merges when `build` passes.
  - Leave "Require review from Code Owners" off. There is no CODEOWNERS file.
- **Require status checks to pass**
  - **Require branches to be up to date before merging**: on
  - Required check: `build` (the job in the CI workflow; the pull request page shows it as `CI / build`)
- **Block force pushes**: on

Classic branch protection (**Settings → Branches → Add branch protection rule**, branch name pattern `main`) is the same three requirements: pull request, the `build` status check, branch up to date.

### 4. Re-run auto-merge on pull requests that are already open

The auto-merge job exits successfully and does nothing while `allow_auto_merge` is off, so those pull requests are not stuck red. After the settings above are saved, re-run the **Auto-merge** job on each open pull request (or push another commit). The job summary says whether the merge was armed.

Pull requests from forks are skipped. GitHub may also hold a first-time contributor's workflow until a maintainer approves the run. Auto-merge cannot see a green `build` until that run is approved.

A pull request that is behind `main` stays open until the branch is updated. Auto-merge then merges it. The workflow does not update the branch itself.

## Shipping a new marketing version

CI does not change `MARKETING_VERSION`. Edit it in `project.yml` (today `1.0`) and merge that pull request. The upload uses the new version string. For a version App Store Connect has not seen, the build number starts at `1` unless TestFlight already has builds for it. If App Store Connect says the current version is closed, the upload moves to the next patch for that run only (`1.0` → `1.1`, up to three attempts) and still does not commit the change.

`scripts/testflight.sh --bump` on the maintainer's Mac writes the next build number into `project.yml` and the Xcode project. The GitHub upload does not need that commit.

## Run TestFlight by hand

Actions → TestFlight → Run workflow, branch `main`. Or:

```sh
gh workflow run testflight.yml --ref main
```

Markdown-only pushes to `main` do not upload. A pull request still builds.
