# Release CI: the Mac mini runner

macOS and iOS releases are built by GitHub Actions on a self-hosted Mac mini,
because the apps (and the cgo Go library inside them) can only be built with
Xcode on macOS. The workflows do the same steps as releasing by hand:

| Workflow | Trigger | Runs on | Does |
|---|---|---|---|
| `.github/workflows/mac.yml` | tag `mac-X.Y.Z` / `mac-X.Y.Z-rc.N` | Mac mini | Go library, archive, Developer ID export, notarize app, DMG (dmgbuild), notarize DMG, Sparkle signature, `appcast.xml` and `<version>.xml`, draft GitHub release |
| `.github/workflows/ios.yml` | tag `ios-X.Y.Z` / `ios-X.Y.Z-rc.N` | Mac mini | Go library, archive, upload to App Store Connect (TestFlight), draft GitHub release |
| `.github/workflows/test.yml` | pull requests, pushes to `main`/`dev` | GitHub-hosted macOS | `go vet`, unsigned macOS and iOS builds |

The build logic lives in `scripts/release/` so it can also be run by hand
(see [Local dry run](#local-dry-run)). The small jobs (checking the tag,
drafting the release) run on GitHub's Ubuntu runners; only the builds use the
Mac mini.

**Versions come from the tag.** `scripts/release/version.sh` sets
`CFBundleShortVersionString` to `X.Y.Z` and `CFBundleVersion` to
`MAJOR*1000000 + MINOR*10000 + PATCH*100 + N` (N is the release candidate
number, 99 for the final release): `mac-0.17.0-rc.1` → `0.17.0 (170001)`,
`mac-0.17.0` → `0.17.0 (170099)`. Build numbers always go up, as Sparkle and
App Store Connect need, so `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in
the Xcode project no longer need bumping for releases.

---

## 1. Gather the signing material (on your own Mac)

Do this once on the Mac you release from today. Keep the files out of the
repository and delete them once they are in place.

### 1.1 App Store Connect API key

One team key is used for notarization, iOS automatic signing and the
App Store upload.

1. [App Store Connect](https://appstoreconnect.apple.com) → **Users and Access** →
   **Integrations** → **App Store Connect API** → **Team Keys** → **+**.
2. Name it `GitHub Actions release`, access **Admin**. (Admin is needed for
   Xcode to manage iOS signing certificates and profiles with
   `-allowProvisioningUpdates`.)
3. Download `AuthKey_XXXXXXXXXX.p8` (it can be downloaded only once). Note the
   **Key ID** and the **Issuer ID** shown above the list.

### 1.2 Developer ID Application certificate (.p12)

Only needed if the mini doesn't have the identity yet (check in §2.4: if
`sign.sh` works on the mini, it does).

Your keychain has two `Developer ID Application: Fossorial, LLC (4668XHFAHF)`
identities. Xcode currently signs with the one whose SHA-1 starts with
`84F39F4B` (the newer one); export that one:

```sh
security find-identity -v -p codesigning | grep "Developer ID Application"
```

1. Open **Keychain Access** → **login** → **My Certificates**.
2. Find `Developer ID Application: Fossorial, LLC (4668XHFAHF)` with the later
   expiry date (double-click → **Details** → the SHA-1 fingerprint should
   start with `84 F3 9F 4B`).
3. Expand it so the private key shows, select the certificate, **File → Export
   Items…**, save as `DeveloperID.p12` with a strong password.

### 1.3 Sparkle private key

The appcast is signed with the EdDSA key in your login keychain. Export it:

```sh
GK=$(find ~/Library/Developer/Xcode/DerivedData/Pangolin-*/SourcePackages/artifacts/sparkle/Sparkle/bin -name generate_keys | head -1)
"$GK" -p          # prints the public key: must be it0RcWHf76QE8eC1HVDTy2nP3xi7NrcyZRaW7F7jQtE=
"$GK" -x sparkle_private.key
```

The file's contents become the `SPARKLE_ED_PRIVATE_KEY` secret. **Back this
key up somewhere safe** (a password manager): if it is lost, existing
installs can no longer verify updates.

### 1.4 macOS provisioning profiles

The app and the system extension are signed manually with the Developer ID
profiles **Pangolin Profile 2** (`net.pangolin.Pangolin`) and **Tunnel Packet
Profile 2** (`net.pangolin.Pangolin.PacketTunnel`). Either download both from
[developer.apple.com](https://developer.apple.com/account/resources/profiles/list),
or copy the current ones from this Mac (older copies are also installed, so
take the newest unexpired one of each name):

```sh
cd ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles
for f in *.provisionprofile; do
  p=$(security cms -D -i "$f" 2>/dev/null)
  name=$(plutil -extract Name raw -o - - <<<"$p")
  case "$name" in "Pangolin Profile 2"|"Tunnel Packet Profile 2")
    echo "$name | expires $(plutil -extract ExpirationDate raw -o - - <<<"$p") | $f";;
  esac
done
```

The iOS targets use automatic signing, so they need no profiles: Xcode makes
them with the API key.

---

## 2. Set up the Mac mini

Everything runs in your own account on the mini, the one that already signs
the Go binaries with `sign.sh`. The runner runs as you, with your files and
keychain, so the GitHub-side protections in §3.2 are what keep strangers'
code off this account: don't skip them.

Signing uses your **login keychain**, the same as when you sign by hand. Don't
make a second keychain with a copy of the Developer ID identity: `sign.sh`
picks the identity by its SHA-1, and `codesign` refuses an identity that is in
two searched keychains ("ambiguous").

### 2.1 Keep it on, awake and logged in

The runner runs as a LaunchAgent in your login session (codesign, the
keychain and disk images need a logged-in user), so the Mac must log you in by
itself and never sleep.

```sh
sudo pmset -a sleep 0 disksleep 0 displaysleep 0 womp 1 autorestart 1
sudo systemsetup -setrestartfreeze on

# Don't let the login keychain lock itself (no idle timeout, no lock on sleep)
security set-keychain-settings ~/Library/Keychains/login.keychain-db
```

- System Settings → Users & Groups → **Automatically log in as** → your
  account. macOS allows this only with **FileVault off**. If you'd rather keep
  FileVault on, log in by hand (e.g. over Screen Sharing) after every restart:
  until then the runner is offline and release jobs wait in the queue.
- System Settings → General → Software Update → turn off automatic install of
  macOS updates, and update deliberately (see [Maintenance](#maintenance)).
- Optional: System Settings → General → Sharing → **Remote Login** and
  **Screen Sharing**, to look after the mini without a display.

### 2.2 Xcode

Install the same Xcode you release with today (currently **Xcode 27.2**) at
`/Applications/Xcode.app` (from the App Store or
[developer.apple.com/download](https://developer.apple.com/download/all/)).

```sh
sudo xcode-select -s /Applications/Xcode.app
sudo xcodebuild -license accept
sudo xcodebuild -runFirstLaunch
xcodebuild -downloadPlatform iOS
```

To keep a second Xcode side by side, set the `XCODE_PATH` variable (§3.1) to
the one releases should use; the workflows select it with `DEVELOPER_DIR`,
without `sudo`.

Go needs no install: the workflows install the version in
`PangolinGo/go.mod` with `actions/setup-go`.

### 2.3 The DMG: nothing to install

CI builds the installer DMG with [dmgbuild](https://github.com/dmgbuild/dmgbuild),
not DMG Canvas. Each run makes a throwaway Python environment with Xcode's
`/usr/bin/python3` and installs the hash-pinned packages in
`scripts/release/dmg/requirements.txt` into it, so the mini needs nothing
beyond Xcode and internet access to PyPI.

The Finder layout comes from `scripts/release/dmg/DS_Store`, the `.DS_Store`
of the DMG Canvas-built 0.16.0 installer, so the window opens at the same
place and size with the same icons as with DMG Canvas (dmgbuild's own window
settings can't express DMG Canvas's; see `settings.py`). DMG Canvas is still
the default for builds by hand (`scripts/release/build-mac.sh` without
`DMG_TOOL`). If you change the layout in DMG Canvas, build a DMG with it and
copy that DMG's `.DS_Store` over `scripts/release/dmg/DS_Store`.

### 2.4 The Developer ID identity in your login keychain

Check whether the identity is already there (it is if `sign.sh` works on the
mini):

```sh
security find-identity -v -p codesigning | grep "Developer ID Application"
```

If the identity `84F39F4B…` is listed, skip the import. Otherwise copy
`DeveloperID.p12` from §1.2 to the mini and import it:

```sh
read -rs "P12PW?.p12 password: "; echo     # zsh; in bash: read -rsp ".p12 password: " P12PW
security import DeveloperID.p12 -k ~/Library/Keychains/login.keychain-db -P "$P12PW" \
  -T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/productbuild
unset P12PW
rm DeveloperID.p12
```

Make sure Apple's intermediate certificates are there, so signatures chain to
Apple's root (an "already exists" message is fine):

```sh
cd /tmp
curl -fsSLO https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
curl -fsSLO https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer
security import DeveloperIDG2CA.cer -k ~/Library/Keychains/login.keychain-db
security import AppleWWDRCAG3.cer -k ~/Library/Keychains/login.keychain-db
rm DeveloperIDG2CA.cer AppleWWDRCAG3.cer
```

Then let `codesign` and Apple's tools use the login keychain's keys without a
"codesign wants to access key" dialog, which would hang an unattended job. It
asks for your Mac login password:

```sh
security set-key-partition-list -S apple-tool:,apple:,codesign: -s ~/Library/Keychains/login.keychain-db
```

Check: `security find-identity -v -p codesigning` lists the Developer ID
identity, and `scripts/release/unlock-keychain.sh` (from a checkout) ends
without an error. That script runs at the start of every release job: it
checks the login keychain is unlocked and has the identity, and never locks it
or changes your default keychain.

### 2.5 Provisioning profiles

Copy the two `.provisionprofile` files from §1.4 into Xcode's profile folder
(if you have archived the Mac app on the mini before, they may already be
there: run the loop from §1.4 on the mini to check):

```sh
mkdir -p ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles
cp <uuid1>.provisionprofile <uuid2>.provisionprofile ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/
```

### 2.6 Install the GitHub runner

1. On GitHub: **fosrl/apple → Settings → Actions → Runners → New self-hosted
   runner**, choose **macOS** / **ARM64**. Keep the page open for its download
   commands and registration token.
2. Run the page's **Download** commands in `~/actions-runner`.
3. Configure it with the `pangolin-release` label (the workflows run on
   `[self-hosted, macOS, ARM64, pangolin-release]`; the first three labels are
   added automatically):
   ```sh
   cd ~/actions-runner
   ./config.sh --url https://github.com/fosrl/apple --token <TOKEN> \
     --name pangolin-mac-mini --labels pangolin-release --unattended
   ```
4. Install it as a service (on macOS this is a LaunchAgent for your account,
   so it starts when you log in):
   ```sh
   ./svc.sh install
   ./svc.sh start
   ./svc.sh status
   ```
5. The runner shows as **Idle** under Settings → Actions → Runners.

Jobs check out and build in `~/actions-runner/_work`, apart from your own
clones, and clean up after themselves.

Registering at the organization level instead (fosrl → Settings → Actions →
Runner groups) lets you put the runner in a group limited to this repository
and, where your plan allows, to the `mac.yml` and `ios.yml` workflows only.

### 2.7 Check the setup by hand

With a checkout of the repository, this builds a full macOS release without
notarizing or uploading anything:

```sh
git clone https://github.com/fosrl/apple.git /tmp/apple-check && cd /tmp/apple-check
VERSION=0.0.1 MARKETING_VERSION=0.0.1 BUILD_NUMBER=1 NOTARIZE=0 DMG_TOOL=dmgbuild \
  SPARKLE_ED_PRIVATE_KEY="$(openssl rand -base64 32)" \
  scripts/release/build-mac.sh
```

(Go must be on `PATH` for this, e.g. `brew install go`; the workflows install
their own.) It ends with the DMG, `appcast.xml` and `<version>.xml` in
`build/release/`.
The throwaway Sparkle key only stands in for the real one. Delete
`/tmp/apple-check` afterwards.


---

## 3. Configure the repository on GitHub

### 3.1 Secrets and variables

**Settings → Secrets and variables → Actions**.

GitHub doesn't give repository secrets to workflows run for pull requests from
forks, but any workflow on a branch pushed to this repository can read them, so
only people with write access can get at them.

- **Repository secrets** (**Secrets** tab):

  | Secret | Value |
  |---|---|
  | `ASC_API_KEY_P8` | full contents of `AuthKey_XXXXXXXXXX.p8`, including the `BEGIN`/`END` lines |
  | `SPARKLE_ED_PRIVATE_KEY` | contents of `sparkle_private.key` from §1.3 |

- **Repository variables** (**Variables** tab; `ASC_KEY_ID` and `ASC_ISSUER_ID`
  also work as secrets):

  | Variable | Value |
  |---|---|
  | `ASC_KEY_ID` | the API key's Key ID |
  | `ASC_ISSUER_ID` | the Issuer ID |
  | `XCODE_PATH` | optional, default `/Applications/Xcode.app` |

Then delete `AuthKey_*.p8` and `sparkle_private.key` from your Mac (keep the
backup from §1.3).

### 3.2 Keep untrusted code off the Mac mini

The repository is public, so anyone can open a pull request. The release
workflows never run for pull requests, and `test.yml` runs on GitHub's
machines, but a pull request could add a workflow of its own that asks for the
self-hosted runner. To stop that:

- **Settings → Actions → General → Approval for running fork pull request
  workflows from contributors** → **Require approval for all external
  contributors**. Read a fork's changes to `.github/workflows/` before
  approving it.
- **Settings → Rules → Rulesets → New tag ruleset**: target tags `mac-*` and
  `ios-*`, restrict **creations**, **updates** and **deletions**, with only
  maintainers in the bypass list. Pushing a release tag runs the
  workflow at that tag on the Mac mini, so only maintainers should be able to.

### 3.3 Commit the Swift package pins

The builds use `-disableAutomaticPackageResolution`, so the Sparkle version
comes from the committed
`Pangolin.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
(`.gitignore` now allows it). Commit it with `contents.xcworkspacedata`, and
commit it again whenever you update packages in Xcode, or the builds fail with
an out-of-date `Package.resolved` error.

---

## 4. First run

Try a release candidate first. It makes a draft prerelease that nobody sees,
and the appcast is not uploaded:

```sh
git tag mac-0.17.0-rc.1 && git push origin mac-0.17.0-rc.1
```

Watch **Actions → macOS release**. Then download the DMG from the draft release
on another Mac, check it opens without Gatekeeper warnings, install it, and
confirm the system extension loads. Delete the draft release (and the tag) if
you don't need them.

For iOS, start with a **dry run**: **Actions → iOS release → Run workflow**
from `main`, enter a tag such as `ios-0.16.0-rc.1` (it only sets the version
and doesn't need to exist) and tick **dry run**. It archives and signs the app
for the App Store and attaches the `.ipa` to the run as `ios-dry-run`, without
uploading anything or drafting a release. Xcode may create signing
certificates or profiles in the developer account the first time; that is all
it changes.

After that, an `ios-X.Y.Z-rc.N` tag uploads a build to TestFlight (as version
`X.Y.Z`, with a build number below the final release's).

---

## 5. Releasing

### macOS

1. Merge to `main`, then tag and push:
   ```sh
   git tag mac-0.17.0 && git push origin mac-0.17.0
   ```
2. **macOS release** builds, notarizes and attaches
   `Pangolin_Installer_0.17.0.dmg`, its `.sha256`, `appcast.xml` and
   `0.17.0.xml` (the same appcast under the version's name) to a
   **draft** release for the tag.
3. Write the release notes and **publish** the release.
4. Only after publishing (the appcast links to the release download, which is
   private while the release is a draft): upload `appcast.xml` to the update
   server as `/mac-client/appcast.xml`, i.e.
   `https://static.pangolin.net/mac-client/appcast.xml`. Don't do this for
   `-rc` releases.

To rebuild an existing tag: **Actions → macOS release → Run workflow** from
`main`, with the tag.

### iOS

1. Tag and push `ios-0.17.0`.
2. **iOS release** archives the app and uploads it to App Store Connect, then
   opens a draft GitHub release for the notes.
3. Once Apple finishes processing (TestFlight shows the build), submit it for
   review in App Store Connect as usual, and publish the GitHub release.

A build number can be uploaded only once, so re-running an iOS tag that
already uploaded fails at the upload; tag a new version (or a new `-rc.N`)
instead.

---

## Local dry run

The scripts run on any Mac with your usual signing setup (keychain identities
and Xcode account), not only on the runner:

```sh
# macOS: everything but notarization; uses the Sparkle key in your keychain.
# The DMG comes from DMG Canvas; add DMG_TOOL=dmgbuild to build it as CI does.
VERSION=0.17.0 MARKETING_VERSION=0.17.0 BUILD_NUMBER=170099 NOTARIZE=0 \
  scripts/release/build-mac.sh

# iOS: export an .ipa instead of uploading
MARKETING_VERSION=0.17.0 BUILD_NUMBER=170099 UPLOAD=0 scripts/release/build-ios.sh
```

Use `scripts/release/version.sh mac-0.17.0 mac` to see the versions a tag
gives. Both scripts run `make clean` first, so rebuild the other platform's Go
library afterwards (`make build`) before building in Xcode.

---

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Job stays **Queued** | Runner offline: check the mini is on, you're logged in, and `~/actions-runner/svc.sh status`. |
| `errSecInternalComponent` or a hang while signing | Login keychain locked, or a "codesign wants to access key" dialog is waiting on the mini's screen. Run the `set-key-partition-list` line from §2.4 again. |
| `No signing certificate "Developer ID Application" found` | The identity isn't in the login keychain (§2.4), or the login keychain isn't in the search list (`security list-keychains -d user`). |
| `ambiguous (matches …)` | The same identity is in two keychains in the search list; remove the extra copy (or the extra keychain). |
| `No profile for team … matching 'Pangolin Profile 2'` | Profile missing or expired in `~/Library/Developer/Xcode/UserData/Provisioning Profiles` (§2.5), or it doesn't include the signing certificate. |
| `Package.resolved … out of date` | Commit the updated `Package.resolved` (§3.3). |
| Notarization `Invalid` | The job prints Apple's notarization log; it names the files and problems. |
| `dmgbuild` install fails (`THESE PACKAGES DO NOT MATCH THE HASHES`, network errors) | The mini can't reach PyPI, or a pinned package changed; check `scripts/release/dmg/requirements.txt`. |
| iOS upload: `The bundle version must be higher` / already used | The build number for that tag was uploaded already; tag a new version. |
| iOS signing: `No Accounts` / `not authorized` | API key variables or secret missing, or the key isn't **Admin**. |

---

## Maintenance

- **Xcode:** when you move to a new Xcode for releases, install it on the mini
  too, run §2.2's first-launch commands, and update or set `XCODE_PATH`. Keep
  local and CI on the same version.
- **macOS updates:** install them deliberately, then check the mini still
  logs you in automatically and the runner comes back **Idle**.
- **Developer ID certificate renewal:** import the new `.p12` into
  the login keychain (§2.4), install the profiles regenerated for it (§2.5),
  and update `SIGN_ID` in `sign.sh` if you sign Go binaries there.
- **Profiles:** if the app's capabilities change, regenerate the Developer ID
  profiles and replace them on the mini.
- **API key:** if it is revoked or rotated, update `ASC_API_KEY_P8` and
  `ASC_KEY_ID`.
- **The runner** updates itself. If you rebuild the mini, repeat §2; nothing
  else lives only on it.
