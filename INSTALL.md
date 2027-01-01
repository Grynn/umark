# Installing umark: a runbook for agents

This is for an AI coding agent (Claude Code, Codex, Cursor, …) installing umark on a user's Mac. People can follow it too.

Each step says what to run, what success looks like, and when to stop and hand over to the user. Steps marked **[USER]** need a person, because macOS only lets the person at the Mac grant permissions.

umark (universal bookmarks) is a menu-bar app. Pressing ⌃H in any app bookmarks what's open there and copies a link to it. [README.md](README.md) explains it.

## Rules for agents

1. **Don't drive the GUI.**
   - Don't click in System Settings or permission dialogs.
   - Don't send keystrokes to other apps or `activate` them.
   - Don't bring apps to the front, especially in a loop. The user may be typing, and anything that takes focus sends their keystrokes into the wrong app.
2. **Check permissions with `umark doctor`, nothing else.** A permission check run in your own shell reports *your* terminal's permissions, not umark's. `doctor` asks the running umark app.
3. **Never print secrets.** `rclone config dump`, `~/.config/rclone/rclone.conf` and rclone's output may contain OAuth tokens.
4. **Ask before anything that leaves the Mac.** That means `umark link`, or `umark capture` on a file in OneDrive or Google Drive. These look the file up with the provider. Tell the user first. (Dropbox and iCloud files get a `umark://` link with no network call.)
5. **Report back.** At the end, summarize what's installed, what `umark doctor` says, and which [USER] steps remain.
6. **Warn before focus changes.**
   - `umark settings` brings umark's Settings window to the front. Tell the user first and wait for them to say go.
   - Starting umark (`./scripts/build.sh` or `open -g`) doesn't take focus. While Accessibility is missing it shows the Settings window behind the user's work, so tell them to expect it.

Each code block below is self-contained: run it as one shell call. umark's command-line tool is the app binary, `~/Applications/umark.app/Contents/MacOS/umark`. A Homebrew install also puts it on `PATH` as `umark`.

## 1. Check the Mac

```bash
sw_vers -productVersion            # must be 15.0 or later
command -v brew                   # for the cask install
```

Use the cask on macOS 15 or later. The release zip also works without Homebrew. Only a source build needs Xcode.

## 2. Install

### Moving from the old formula

Version 0.2.0 has no updater. **[USER]** Quit umark from its popover before replacing it. If installed from the formula, run `brew uninstall --formula grynn/tap/umark` to remove the old CLI wrapper. Move the existing `~/Applications/umark.app` to the Trash so the cask can take its place. Keep the bookmark history and settings. Continue with the cask or release zip.

### Homebrew

```bash
brew install --cask grynn/tap/umark
```

The cask installs the signed app at `~/Applications/umark.app` and links its CLI as `umark`. It needs a published release and the updated tap. **[USER]** Open the app and look for the link icon in the menu bar. If macOS blocks the first open, review the source of the download and use System Settings › Privacy & Security › **Open Anyway** if you trust it. Releases are signed with umark's own self-signed certificate and aren't notarized, so macOS can't vouch for them.

### Advanced: install without Homebrew

Download `umark-X.Y.Z.zip` from the [latest GitHub release](https://github.com/Grynn/umark/releases/latest), expand it and move `umark.app` into `~/Applications`. **[USER]** Open it as above. The release zip supports Apple silicon and Intel.

For a source build, install full Xcode, then run:

```bash
git clone https://github.com/Grynn/umark.git ~/src/umark
cd ~/src/umark
./scripts/build.sh
```

The script builds, signs and starts the app. Use `./scripts/build.sh --no-install` for a build only. Check the running app with:

```bash
pgrep -x umark
~/Applications/umark.app/Contents/MacOS/umark version
```

### Signing certificate

macOS ties umark's permissions to the certificate that signs it. `build.sh` signs with a code-signing certificate named `umark` from the login Keychain if there is one, else the first Apple Development certificate, else ad hoc, and then macOS asks for the permissions again after every rebuild. To make your own `umark` certificate once (self-signed: `codesign` doesn't need a certificate authority to vouch for it):

```bash
cat > /tmp/umark-cert.cfg <<'CFG'
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = umark
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CFG
cd "$(mktemp -d)"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 7300 -config /tmp/umark-cert.cfg
/usr/bin/openssl pkcs12 -export -inkey key.pem -in cert.pem -name umark -out umark.p12 -passout pass:umark
security import umark.p12 -k ~/Library/Keychains/login.keychain-db -P umark -T /usr/bin/codesign
rm -P key.pem umark.p12
```

Your certificate isn't the one the releases use, so moving between a source build and a release means granting the permissions once more.

## 3. Grant permissions [USER]

While Accessibility is missing, umark shows its **Settings** window when it starts, without taking focus. If the user can't see it, ask them to click the menu-bar link icon and then the gear. Run `~/Applications/umark.app/Contents/MacOS/umark settings` only after telling them, because it brings the window to the front. The window lists every permission with its live status and a button that opens the right System Settings page.

Tell the user, in this order:

1. **Accessibility** (required). In umark Settings, click *Request Access*. Then, in System Settings › Privacy & Security › Accessibility, turn on **umark**.
2. **Automation** (per app, as needed). macOS asks once per app, the first time umark talks to it. To get these out of the way now, click **Ask** next to each app they use. The useful ones:
   - Finder, for file links;
   - System Events, for highlighted Roam blocks;
   - Notes;
   - Safari;
   - Word, Excel and PowerPoint;
   - Chrome, Arc, Edge, Brave or Vivaldi, but only together with item 4 (page JavaScript).

   If they previously clicked "Don't Allow": System Settings › Privacy & Security › Automation › umark.
3. **Full Disk Access** (optional, for Apple Notes links that open on every device and exact WhatsApp chat links). In umark Settings, click *Open System Settings*, then **+**, choose `~/Applications/umark.app` (or drag it in from the Finder window *Show umark in Finder* opens), and turn it on. Without it, Notes links open only on this Mac and WhatsApp links only search for the chat by name.
4. **Allow JavaScript from Apple Events** (optional, a browser setting). It's for exact links to emails checked in Gmail's list and for Roam blocks in browser tabs. It also needs Automation for that browser (item 2).
   - Chrome, Edge, Brave, Vivaldi: View › Developer › Allow JavaScript from Apple Events.
   - Safari: Develop › Allow JavaScript from Apple Events (Develop needs Safari › Settings › Advanced › Show features for web developers).

Then stop and wait for the user to say they're done. Or check quietly, without bringing anything to the front:

```bash
for i in $(seq 60); do ~/Applications/umark.app/Contents/MacOS/umark doctor >/dev/null && break; sleep 5; done
```

Never rerun `umark settings` in a loop. Then check:

```bash
~/Applications/umark.app/Contents/MacOS/umark doctor          # readable report
~/Applications/umark.app/Contents/MacOS/umark doctor --json   # the same as JSON; see "Reference" below
echo $?              # 0 ready, 1 a required item is missing, 2 umark isn't running
```

**Ready** means `READY` / exit status 0: the hotkey is registered and Accessibility is granted. Other items are optional. Ask which of those apps the user actually uses, and relay only those hints (the `→` lines).

## 4. Try it [USER]

Ask the user to:

1. select a file in Finder and press **⌃H**. A toast "Copied: <file name>" appears under the menu bar.
2. paste into any text field. A link appears.

You can read what was copied with `pbpaste`, but only after they've pressed ⌃H.

`~/Applications/umark.app/Contents/MacOS/umark capture com.apple.finder` prints the link ⌃H would make in Finder. It runs with your permissions, not umark's, so it checks the logic, not the setup. Ask the user first: macOS may show an Automation prompt for your terminal, and if the selected file is in OneDrive it looks it up there. `umark capture --app <bundle-id>` has the running app do the same capture with *its* permissions (nothing is copied or logged), and `umark ax <bundle-id>` prints the outline of that app's front window as umark's Accessibility sees it: use them when a capture fails for the user but you can't reproduce it.

## 5. Optional: private share links for cloud files

Without this, files in Dropbox or OneDrive get `umark://` links, which open on the user's own Macs.

```bash
brew install rclone                      # or https://rclone.org/install/
rclone listremotes                       # existing remotes, names only (safe to print)
```

**[USER]** runs `rclone config` in their terminal and creates a `onedrive` remote at the drive root (Dropbox needs none). Logging in opens a browser. It's interactive, so let them drive it. Google Drive needs no setup if Drive for desktop is installed.

Check: in `~/Applications/umark.app/Contents/MacOS/umark doctor`, the `rclone (cloud share links)` line starts with `ok`, and the line under it gives rclone's path and remote names. In `--json`, the check with id `rclone` has state `ok` and a `detail`. Dropbox needs no rclone remote. For OneDrive, ask the user first:

```bash
~/Applications/umark.app/Contents/MacOS/umark link "$HOME/Library/CloudStorage/OneDrive-Personal/<some file>"   # expect an https://onedrive.live.com/… or sharepoint link
```

If it prints a `umark://` link with a `note:` about a failed share link, follow the note. The usual fix is `rclone config reconnect <remote>:`, which **[USER]** runs because it opens a browser login.

When there are several remotes of one type, name the right one in `~/.config/umark/config.json`:

```json
{ "remotes": { "dropbox": "<remote name>", "onedrive": "<remote name>" } }
```

## 6. Optional: start at login [USER]

umark Settings › General › **Launch at login**.

## Update

From 0.3.0 on, the running app checks for updates at launch and every six hours. Sparkle verifies the signed feed and download, then restarts umark into the update as soon as its popover and Settings window are closed. For an immediate check, open Settings and click **Check for Updates…**. Once a background download is ready, click **Restart to Update** to install it immediately.

Keep the app at the same path. When moving from an ad-hoc or differently signed build, **[USER]** may need to grant permissions once more. Check with `umark doctor`.

From 0.2.0 to 0.3.0, umark's bundle id changes to `com.grynn.umark` and its signing certificate to umark's own. **[USER]** grants Accessibility (and any Automation) once more, and turns **Launch at login** back on in Settings if it was on.

## Uninstall

```bash
pkill -x umark
brew uninstall --cask grynn/tap/umark   # for a cask install
rm -rf ~/Applications/umark.app "$HOME/Library/Application Support/umark"
tccutil reset All com.grynn.umark      # forget umark's permissions
```

The link history is left alone, because it's the user's data. It's in `iCloud Drive/umark/` or `Dropbox/Apps/umark/` (the `store` path in `~/.config/umark/config.json` if set; `doctor`'s `links:` line shows it). After a move, the old folder still holds the earlier files and a `MOVED.json`. If umark was set to launch at login, **[USER]** removes it in System Settings › General › Login Items.

## Troubleshooting

| Symptom | Check | Fix |
|---|---|---|
| ⌃H does nothing | `~/Applications/umark.app/Contents/MacOS/umark doctor`: hotkey and Accessibility | **[USER]** grants Accessibility. If another app also uses ⌃H (Hookmark does by default), **[USER]** changes that app's shortcut. |
| Toast says an app "isn't allowed" or "Not authorized to send Apple events" | Automation row for that app in `doctor` | **[USER]** clicks Ask in Settings, or turns the app on under Privacy & Security › Automation › umark |
| Roam links the page, not the highlighted block | Automation › System Events in `doctor` | **[USER]** clicks Ask next to System Events |
| Notes links are `umark://note?…` | Full Disk Access in `doctor` | **[USER]** adds umark to Full Disk Access |
| WhatsApp links are `umark://whatsapp?chat=…` with no `group=` | the toast's note; Full Disk Access in `doctor` | **[USER]** adds umark to Full Disk Access. If two chats share the name, that's expected |
| Gmail links are `#search/…`, not exact | the browser's JavaScript setting, and that browser's Automation row in `doctor` | **[USER]** enables *Allow JavaScript from Apple Events* and clicks Ask next to the browser in umark Settings |
| Dropbox or OneDrive files get `umark://` links | the `note:` from `~/Applications/umark.app/Contents/MacOS/umark link <file>` | install or reconnect rclone (step 5) |
| `doctor` exits 2, "umark isn't running" | `pgrep -x umark` | Tell the user (rule 6), then `open -g ~/Applications/umark.app`. If it quits again at once, run `~/Applications/umark.app/Contents/MacOS/umark link "$HOME"` (it doesn't start the app) and read the error. `no Dropbox or iCloud Drive folder found` → create `~/.config/umark/config.json` with `{ "store": "~/<a folder for the history>" }`. `bad …/config.json` → fix or delete that file. |
| The list is empty or short after updating | `links:` in `doctor`; Settings › History | A history in `Dropbox/Apps/umark/` stays there; a new one goes to `iCloud Drive/umark/`. To move it, **[USER]** clicks Move History in Settings › History. Never copy or move the history files yourself. If Settings says files are still downloading, wait for iCloud. |
| `doctor` exits 2, "umark didn't answer" | an older umark is still running | Tell the user (rule 6), then `pkill -x umark; sleep 1; open -g ~/Applications/umark.app` and rerun doctor |
| Settings shows a permission as granted but the toast says it isn't | the app was rebuilt with a different signature | **[USER]** turns the permission off and on again in System Settings, or `tccutil reset All com.grynn.umark`, then grants it again |

## Reference: `umark doctor --json`

```jsonc
{
  "version": "0.2.0",
  "app": "/Users/<user>/Applications/umark.app",
  "pid": 12345,
  "checked": "2026-10-29T05:00:00Z",
  "ready": true,                       // every required check is "ok"
  "store": "/Users/<user>/Library/CloudStorage/Dropbox/Apps/umark",
  "checks": [
    {
      "id": "accessibility",           // also: hotkey, automation:<bundle id>, full-disk-access, browser-javascript, rclone
      "name": "Accessibility",
      "state": "ok",                   // ok | missing | not-asked | not-running | info
      "required": true,
      "purpose": "…what it's for…",
      "fix": "…what to do while it isn't ok…",
      "detail": "…extra facts, when there are any (rclone: path and remotes)…"
    }
  ],
  "request": "…"                       // the doctor request this report answers
}
```

States:

- `not-asked`: macOS hasn't asked the user about that app yet.
- `not-running`: macOS can only check Automation while that app is running; the Ask button starts it hidden.
- `info`: nothing umark can check, such as a browser setting.
