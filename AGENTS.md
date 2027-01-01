# Working on umark: notes for coding agents

umark (the *u* is for universal) is a macOS menu-bar app for universal bookmarks. Pressing ⌃H copies a link to the most specific item in the front app, and the bookmark is logged to a history that syncs between Macs. [README.md](README.md) says what it does for users. [INSTALL.md](INSTALL.md) is the install runbook. This file is for changing the code.

## Build and test

```bash
swift test                          # unit tests; no permissions, apps or network needed (CI runs these)
                                    # with the Command Line Tools selected, this fails ("Unknown error parsing property list");
                                    # use: DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
./scripts/build.sh --no-install     # build build/umark.app
./scripts/build.sh                  # build, install to ~/Applications, restart umark
./scripts/build.sh --zip            # universal build + build/umark.zip (ad-hoc CI artifact)
~/Applications/umark.app/Contents/MacOS/umark doctor   # the running app's permissions
```

- **Toolchain:** Swift 6 tools in Swift 5 language mode, macOS 15+. SwiftPM also resolves Sparkle 2.
- **Xcode:** you need a full Xcode, because SwiftUI's macros aren't in the Command Line Tools. `build.sh` finds Xcode on its own; for a bare `swift build` or `swift test`, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if `xcode-select -p` points to the Command Line Tools.

## Layout

| File | Role |
|---|---|
| `Sources/umark/main.swift` | CLI commands (`doctor`, `settings`, `capture`, `capture --app`, `ax`, `link`, `roam`, `version`); with no arguments, starts the app |
| `App.swift` | `AppDelegate`: menu-bar item, popover, Settings window, the ⌃H handler (`capture()`), `umark://` URLs, `doctor`/`settings`/`capture --app`/`ax` requests from the CLI |
| `Updater.swift` | Sparkle controller, manual checks and the install-on-quit callback used by Settings |
| `HotKey.swift` | Carbon global hotkey; needs no permission |
| `Capture.swift` | `Capture.front(app)` picks a capturer by bundle id and returns `Captured` (`.web`, `.roam` or `.file`). Also Finder, Office, Safari, the generic `AXDocument` capturer, and `TextFragment` |
| `Chromium.swift` | Chromium browsers and their web apps: the page from Accessibility, JavaScript sent as raw Apple Events to the browser's pid |
| `Gmail.swift` | open email (its `FMfcgz…` URL token decoded to the API thread id, else the id from page JavaScript), else the first checked row (exact id via page JavaScript, else a search link), else the list. Links are `#all/<hex thread id>` |
| `Roam.swift` | Roam desktop: the block being edited (AX), the highlighted block (⌘C, then decode `roam/data`), else the page; plus the in-browser JavaScript |
| `Telegram.swift` | Telegram Desktop: right-clicks the message under the pointer (else the last visible one), presses Copy Post/Message Link, converts the t.me link to `tg://`; clipboard and pointer restored |
| `WhatsApp.swift` | WhatsApp: the open chat's name (AX header button), looked up in `ChatStorage.sqlite` (read-only) for the phone number or group id; opens `umark://whatsapp` links by pressing the chat's row, else filling the search bar |
| `Claude.swift` | Claude desktop app: the conversation from the claude.ai `AXWebArea`'s URL, mapped to its best link |
| `Notes.swift` | Apple Notes: AppleScript gives the note id; `NoteStore.sqlite` (read-only) gives the uuid and owner for the `applenotes:` link |
| `Linker.swift` | `Captured` → `Link`: cloud share links, `umark://` fallbacks, resolving `umark://` links: `umark://[account@]provider:/path` (and the older `umark://file?root=…`) open the local copy, else `Cloud.webPage` |
| `Cloud.swift` | OneDrive and Google Drive links via rclone's OAuth tokens; web pages for items a Mac lacks (`webPage`: Dropbox's `dropbox.com/home` page by path, the others' home or search). Dropbox and iCloud make no API calls |
| `Config.swift` | `~/.config/umark/config.json` (read, and "store" written after a move), the current history folder, `CloudRoots` (synced folders and their provider names) |
| `Store.swift` | `Link`; the history log: append-only JSONL, one file per Mac, merged on read, deletes are tombstones. Reads never block on iCloud-evicted files; they start the download and report them |
| `Migration.swift` | where the history defaults to (`StoreRoots`: iCloud Drive `umark/`, unless a history is already in Dropbox `Apps/umark/`), moving it between the two (copy and merge every Mac's file, verify, switch, leave `MOVED.json`), and following another Mac's `MOVED.json` at launch |
| `Setup.swift` | permission checks, the `status.json` report, `Doctor` |
| `SettingsView.swift` | the Settings window (`SetupModel` rechecks every 2 s while it's open) |
| `ListView.swift` | the popover list and the clipboard writer (plain URL + HTML `<a>`) |
| `AX.swift` | Accessibility helpers, `Script` (NSAppleScript on one serial queue), `CaptureError` |
| `Toast.swift` | the HUD under the menu bar, optionally with one button (Dropbox's **Share…**) that works without taking focus |
| `Tests/umarkTests/` | unit tests: pure logic with synthetic fixtures |
| `extras/hookmark/` | optional AppleScripts for people who also use Hookmark; umark itself never uses Hookmark |

What happens on ⌃H:

1. `HotKey` calls `AppDelegate.capture()`.
2. That runs `Capture.front(app)` on `Script.queue`.
3. `Linker.make` turns the result into a `Link`.
4. Back on the main thread, `Clipboard.copy` runs, `Store.add` logs the link, and the toast shows.

## Rules

- **Links:** a standard link beats a umark link. Use a real URL whenever one exists (web, Gmail, Roam, `applenotes:`, cloud share links). Fall back to `umark://[account@]<provider>:/<relative path>`, `umark://file?path=…` or `umark://note?id=…` only when there's no real one. Dropbox is the deliberate exception (owner's choice): its items get the `umark://` link, which opens the local file, else dropbox.com. Keep old `umark://` links resolving (`umark://file?root=…&path=…`).
- **History format:** older versions on other Macs read the same JSONL. Add optional fields only, and never rename a `Link.Kind` value.
- **History location:** never move or switch the history silently. A move copies, verifies, then switches; it never deletes the old files, because older versions on other Macs still read and write them. `config.json` keeps "store" as a plain path, which older versions understand.
- **Threading:** all AppleScript, Accessibility and Apple Event work runs on `Script.queue`, never on the main thread. The UI runs on main.
- **Targeting processes:** target the process (pid), not the bundle id. `tell application id "com.google.Chrome"` can reach a headless Chrome launched by a test harness.
- **Accessibility first:** prefer Accessibility over AppleScript where both work. It needs one permission instead of one per app, and it reaches web apps.
- **Electron and Chromium:** they build their AX tree only after `AXManualAccessibility` is set (`AX.enableWebAccessibility`). Chrome 159 dropped that attribute (-25205): it builds the page tree for `AXEnhancedUserInterface` instead, set on the browser process (an installed web app's shim ignores it), even though the call reports -25208. Until it does, a window shows only an `AXGroup` carrying the page URL (`AX.enableChromiumAccessibility`, `AX.pageURLElement`).
- **Comments:** they explain *why*, especially the platform quirks. Keep the existing density.

## Testing without harming the user's Mac

The user is usually working while you run things.

- **Never drive their GUI:** no `open -b`/`activate` loops, no synthetic keystrokes (System Events `keystroke`/`key code`, `CGEventPost`), no clicks. Stealing focus has sent the user's typing into their notes. A test that truly needs an app in front is a **[USER]** step: ask them.
- **Safe to run:**
  - `swift test`
  - `umark capture <bundle-id>` against apps that are *not* in front. It doesn't change the app, and Roam's ⌘C path runs only when Roam is in front. But for a file in Dropbox, OneDrive or Google Drive it may create a private share link (ask first, as for `link`), and the first AppleScript to an app can make macOS show an Automation prompt for your terminal.
  - `umark link <file>`, which may look up a OneDrive or Google Drive file through rclone, so ask first. Dropbox and iCloud links are made locally.
  - `umark doctor`
  - `umark capture --app <bundle-id>`: the running app captures with its own permissions; nothing is copied or logged. Use it when a capture fails for the user but `capture` can't reproduce it from your terminal.
  - `umark ax <bundle-id>`: the outline of that app's front window as umark's Accessibility sees it (roles, titles, identifiers, descriptions, values, URLs). It includes text on screen, such as chat messages, so mask it before printing. It switches on the app's web accessibility first, as a capture does.
- **Permissions:** `capture`, `link` and `roam` run with the caller's permissions (your terminal's), not umark.app's. Only `doctor` reports umark's own.
- **Checking UI without showing it:** host the SwiftUI view in an `NSHostingView` inside a borderless window that is never ordered front, then `cacheDisplay(in:to:)` it to a PNG. For `SettingsView`, render `.content`.
- **History moves:** never run a move against the real history. Tests pass a `StoreRoots` of temporary folders and their own config path (`Config.writeStore(_:file:)`).
- **Fixtures and secrets:** test fixtures must be synthetic. Never commit real note ids, Roam graph names, email ids or file paths. Never print `rclone config dump` or token files.

## Adding support for an app

1. Find out what identifies the item:
   - Accessibility: `AXDocument`, `AXURL` on an `AXWebArea`, `AXDOMIdentifier`;
   - AppleScript: check the app's `.sdef`;
   - a documented URL scheme;
   - the app's own data.

   Prefer whatever gives a link that opens without umark.
2. Add a case to `Capture.front` (a new file if it's more than a few lines) that returns `Captured`.
3. If it uses AppleScript, add the app to `Setup.scripted` so Settings and `doctor` show its Automation permission.
4. Add tests for any parsing, using synthetic data.
5. Update the tables in README.md, and INSTALL.md if a new permission is involved.

## Release

Build releases on the signing Mac. Releases are signed with the self-signed `umark` code-signing certificate in its login Keychain; `build.sh` picks it by default and `UMARK_SIGN_IDENTITY` overrides it by name or SHA-1. Don't replace it casually: macOS ties every user's Accessibility grant to that certificate, so a new one makes everyone grant permissions again. Sparkle uses a separate EdDSA key in the login Keychain under the bundle identifier (`com.grynn.umark`). The public half is in `Resources/Info.plist`.

```bash
scripts/release.sh --dry-run 0.3.0
```

The rehearsal runs the tests, builds the signed universal app, verifies the archived bundle and both Sparkle signatures, and writes the versioned zip, appcast and cask under `build/dry-run/v0.3.0/`. Only the built app receives the new version and build. For a later rehearsal, set `UMARK_PREVIOUS_APPCAST` to a local copy of the last published feed.

After review, use a clean `main` checkout with the release changes merged, the repository public, and GitHub CLI authenticated:

```bash
scripts/release.sh prepare 0.3.0
scripts/release.sh tag 0.3.0
scripts/release.sh push 0.3.0
scripts/release.sh publish 0.3.0
scripts/release.sh tap 0.3.0
```

`prepare` reads the published feed, increments the source build by one and requires that it exceed every published build. It keeps earlier entries and their version-specific URLs. Inspect the candidate under `build/release/v0.3.0/`. `tag` commits the plist bump and tags it. `push` pushes the commit and tag together. `publish` creates the GitHub release with the zip and signed appcast. `tap` downloads both public assets, checks HTTP 200, signatures and digests, and writes `Casks/umark.rb` in the local tap (`TAP_DIR` overrides its location). Review and commit the tap separately. Use `verify` to repeat just the public checks.

`scripts/release.sh X.Y.Z` runs those five steps in order. After a partial release, resume with the remaining subcommands. CI runs tests and attaches an ad-hoc universal zip to the workflow run.

## Platform notes

- **Permissions and signatures:** macOS ties permissions to the code signature. A build signed with the same certificate (the self-signed `umark` one, or an Apple Development one) keeps them across rebuilds. An ad-hoc build doesn't, and the user has to grant them again.
- **Automation status:** `AEDeterminePermissionToAutomateTarget` can only check an app that is running. It returns -600 otherwise, which umark shows as `not-running`.
- **Distributed notifications:** they reach an inactive (menu-bar) app only with `suspensionBehavior: .deliverImmediately`.
- **status.json dates:** `JSONEncoder`'s `.iso8601` drops fractions of a second. Compare report times with a 1 s tolerance.
- **Roam highlights:** a highlighted ("blue") block can't be seen through Accessibility or roamAlphaAPI. Copying it puts `roam/data` (transit JSON) into the pasteboard's `org.chromium.web-custom-data`.
- **Notes ids:** `x-coredata://…/ICNote/p<pk>` ids are local to one Mac. The note's `ZIDENTIFIER` and the account's `ZUSERRECORDNAME` make the `applenotes:note/<uuid>?ownerIdentifier=<owner>` link that works on every device.
- **WhatsApp:** a Catalyst app: elements have no titles, but stable `AXIdentifier`s (`NavigationBar_HeaderViewButton`, `ChatListView_TableView`, `TokenizedSearchBar_TextView`) and the text in `AXDescription`, wrapped in invisible direction marks. A chat's id is `<number>@s.whatsapp.net`, `<opaque>@lid` (the number is then in `ZCONTACTIDENTIFIER`) or `<id>@g.us`. Never set a value on anything but the search bar: the message box is settable too.
