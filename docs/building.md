# Building, testing and translating Gubu

## Build it yourself

Requirements: a Swift 6.3 toolchain. The Command Line Tools are enough; Xcode
is not needed.

```sh
./Scripts/make-app.sh release      # builds build/Gubu.app for this Mac
./Scripts/make-app.sh release --universal   # one app for Apple silicon and Intel
ditto build/Gubu.app /Applications/Gubu.app
open /Applications/Gubu.app
```

For a quick debug run: `./Scripts/make-app.sh debug && open build/Gubu.app`,
or `swift run Gubu`.

A build made this way shows a development version in Settings, such as
`0.3.1-dev+ae9dd5e` (the commit it was built from), with `.modified-<date-time>`
added when there were changes not committed yet. Only `Scripts/release.sh`
builds the plain version.

## Signing (keeps macOS permissions across builds)

`make-app.sh` signs with a certificate named **Gubu Local Signing** when the
keychain has one, and ad-hoc otherwise. An ad-hoc signature changes with every
build, so macOS forgets the folder access it granted and asks again. To create
the certificate once, open Keychain Access ▸ Certificate Assistant ▸
Create a Certificate…, enter the name `Gubu Local Signing`, and choose the
certificate type **Code Signing**. The first build after that may ask for
keychain access; choose “Always Allow”.

`GUBU_SIGN_IDENTITY` picks another identity, and `GUBU_SIGN_IDENTITY=-`
forces ad-hoc signing.

## Notarization (release builds)

`Scripts/release.sh` signs the release with a **Developer ID Application**
certificate, with the hardened runtime and `Resources/Gubu.entitlements`,
sends it to Apple's notary service and staples the ticket to the app, so
macOS opens downloads without the Open Anyway detour. Without such a
certificate in the keychain the release stays ad-hoc signed, as before.

Once, after the paid Apple Developer Program membership is active:

1. Xcode › Settings › Accounts › your team (not “Personal Team”) ›
   Manage Certificates… › + › **Developer ID Application**.
2. Create an app-specific password at account.apple.com › Sign-In and
   Security › App-Specific Passwords, then store it for notarytool:

   ```sh
   xcrun notarytool store-credentials gubu-notary --apple-id <your Apple ID> --team-id <team ID>
   ```

   It asks for the app-specific password and keeps it in the keychain.

`GUBU_DEVELOPER_ID` picks a certificate by name, `GUBU_NOTARY_PROFILE` another
stored profile.

## Icon

The icon is `Resources/Gubu.icns`, made from `Resources/gubu-logo.png` (the logo in full size, 1024 px): the sticker is cut out and placed on an anthracite body in the macOS icon shape.
After changing the logo, run `./Scripts/make-icon.sh`.

## Tests

```sh
swift run -c release GubuSelfTest
```

A dependency-free runner with over 950 checks, from sorting and transfers to
archives, folder sync, Finder tags and the drag-and-drop rules. It also
checks that the fast listing of large folders says exactly what the plain
one says, on a test folder and on real folders of the Mac.

```sh
./Scripts/volume-test.sh
```

Copy and move across volume borders, as a grid: every source volume against
every destination (the internal disk and small disk images with APFS,
case-sensitive APFS, HFS+, exFAT and FAT32, made for the run without
administrator rights). Each pair is tried with a whole tree, undo, conflicts,
merging, links, odd names, names that differ only in case, cancelling and a
destination that is too small. Takes about two minutes.

```sh
./Scripts/ui-test.sh
```

Tests of the running app: it is started in a test mode (no Dock icon, no
focus taken, its own settings and saved windows) and steered from outside,
with no Accessibility or Automation permission. Checks what the window shows
after opening, sorting, filtering, selecting, copying and moving to the other
pane, undo, tabs and changes made by other apps, and measures the promise of
the spec: a folder of 100 000 files is drawn in under a second
(`--only performance`, `--only interface`, `--verbose`).

## Adding a language

All visible text goes through `NSLocalizedString`, with the English text as
the key. To add a language:

1. Copy `Resources/de.lproj` to `Resources/<code>.lproj` (for example `fr.lproj`).
2. Translate the right-hand side of every line, keeping `%@` / `%ld` placeholders.
3. Add `<code>` to `CFBundleLocalizations` in `Resources/Info.plist`.

The language then shows up in Settings ▸ General ▸ Language. No code changes are needed.
