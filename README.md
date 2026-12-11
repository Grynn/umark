# umark: universal bookmarks for the Mac

**Press ⌃H in any Mac app to bookmark exactly what you're looking at.** umark copies a link to it. That might be the file in Finder, the email in Gmail, the block in Roam, the note in Apple Notes, or the sentence you selected on a web page.

The *u* in umark stands for **universal**:

- **any app:** one hotkey bookmarks a file, a page, an email, a block or a note;
- **any device:** wherever possible the bookmark is a standard link that opens on your other Macs, iPhone or iPad, with or without umark;
- **every Mac:** your bookmarks sync between your Macs through your own iCloud Drive or Dropbox.

umark is a free, open-source menu-bar app in the spirit of [Hookmark](https://hookproductivity.com).

> **Installing?** The easiest way is to give this to your coding agent (Claude Code, Codex, Cursor, …):
>
> *Install umark from https://github.com/Grynn/umark by following its INSTALL.md.*
>
> [INSTALL.md](INSTALL.md) is written for agents. It runs the install and checks it, and it tells you which steps only you can do, such as granting macOS permissions. To do it by hand: `brew install grynn/tap/umark && umark install`, then see [Install](#install).

## What it does

Press **⌃H** (Control-H). umark works out the most specific thing in the front app and copies a link to it. A small toast confirms what was copied, and the bookmark goes into a searchable list in the menu bar.

| Front app | What ⌃H links to |
|---|---|
| **Finder** | the selected file or folder; with nothing or several items selected, the front window's folder (the Desktop if no window is open) |
| **Chrome, Arc, Edge, Brave, Vivaldi** (and web apps installed from them) | the page. If you selected text, a link that jumps to that text (`#:~:text=…`) |
| **Safari** | the page. If you selected text, a link that jumps to that text |
| **Gmail**, in a browser tab or a web app installed from Chrome, Arc, Edge, Brave or Vivaldi | the open email; else the first email you checked in the list; else the list. Email links carry the Gmail API thread id (`#all/1a2b…`), the id `gog` and other Gmail API tools take |
| **Roam Research**, desktop app or browser tab | the block you're editing or have highlighted; else the page. Daily Notes links to today's page |
| **Telegram Desktop** | the message under the pointer, else the chat, as a `tg://` link that opens it in Telegram. Telegram has no links for private chats and small groups, so those get a `umark://telegram` bookmark that opens Telegram and searches for the chat by name |
| **Claude** desktop app | the open conversation. Chats and cloud sessions get their claude.ai link, which opens on any device; local Code and Cowork sessions get a `claude://` link that opens in the app on that Mac |
| **ChatGPT** desktop app | the open ChatGPT conversation, as a private `https://chatgpt.com/c/…` link you can open while signed in to the same account |
| **Codex** chats in the ChatGPT or Codex desktop app | the open thread, as a `codex://threads/…` link. Open a local thread on the Mac that holds it |
| **Apple Notes** | the selected note, as the same `applenotes:` link Notes itself uses. That needs Full Disk Access and an iCloud note; otherwise you get a `umark://note` link that opens on this Mac |
| **Word, Excel, PowerPoint** | the open document (Excel adds the sheet name to the title) |
| **Any other app** | the document in the front window, if the app reports one |

Paste the link anywhere. Plain-text fields get the URL. Rich-text apps (Roam, Notes, Mail, Google Docs, …) get a link with a readable title.

## Why umark

Hookmark pioneered "copy a link to whatever you're looking at" on the Mac, and it's an excellent app. umark takes the same idea in a different direction, towards bookmarks that work everywhere:

- **Free and open source.** MIT licensed.
- **Standard links first.** When something already has a real link, umark copies that link:
  - web URLs, including links to selected text
  - Roam block URLs
  - Gmail thread URLs, with the thread id in the clear
  - Apple Notes `applenotes:` links
  - private Dropbox, OneDrive and Google Drive links

  These open on any of your devices, with or without umark.
- **Readable fallback links.** Some things have no real link, such as files in iCloud Drive or on your disk. Only then does umark make its own `umark://file?root=dropbox&path=/Projects/plan.pdf` link. The path is relative to the synced folder, so the link opens on every Mac where umark is installed and that folder syncs.
- **Your data stays yours.** Your bookmarks are plain [JSON Lines](https://jsonlines.org) in your own iCloud Drive or Dropbox, one file per Mac. There's no account, no server and no telemetry.
- **Small and native.** One Swift binary in the menu bar.

**umark is not affiliated with Hookmark or CogSci Apps.** It doesn't use Hookmark, Hookmark's `hook://` links, its database or any of its file formats, and it doesn't need Hookmark installed. If you use both, the optional scripts in [`extras/hookmark/`](extras/hookmark/) let Hookmark link Roam blocks through umark.

## Install

umark runs on macOS 15 or later. Install the signed release with Homebrew:

```bash
brew install --cask grynn/tap/umark
```

Open `~/Applications/umark.app`. If you already use the old source formula, follow the one-time [migration steps](INSTALL.md#moving-from-the-old-formula) first. You can also download the universal zip from [GitHub Releases](https://github.com/Grynn/umark/releases/latest). See [INSTALL.md](INSTALL.md) for first-open instructions or to build from source.

umark checks GitHub at launch and every six hours. It downloads signed updates automatically and installs them when you quit. Settings shows the running version and build. Choose **Check for Updates…** for an immediate check or **Restart to Update** when a download is ready.

**Then grant permissions.** While Accessibility is missing, umark opens its **Settings** window when it starts (without taking focus). The window lists each macOS permission, what it's for and whether it's granted. It has buttons that open the right page of System Settings, and it updates as you flip switches. You can open it later from the gear in the menu-bar list. **Accessibility** is the only permission umark requires; grant the others when you want those features.

| Permission | Used for |
|---|---|
| Accessibility (required) | reading the page in Chrome and web apps, the block in Roam, and other apps' documents |
| Automation, per app | asking Finder, Safari, Notes, Word, Excel or PowerPoint what's open; running page JavaScript in Chrome, Arc, Edge, Brave or Vivaldi; System Events copies highlighted Roam blocks. macOS asks once per app |
| Full Disk Access (optional) | Apple Notes links that open on every device. Notes keeps the note's iCloud id in its own database |
| Allow JavaScript from Apple Events (optional, browser setting) | exact links for emails you check in Gmail's list, and Roam blocks in browser tabs. Also needs Automation for that browser |

To check everything from a terminal (or have your agent check it):

```bash
umark doctor     # without Homebrew: ~/Applications/umark.app/Contents/MacOS/umark doctor
```

## Using it

- **⌃H** copies a link. If there was a problem, the toast says what went wrong and how to fix it.
- **Click the menu-bar icon** for your bookmarks:
  - search, then double-click or press Return to open a link;
  - right-click to copy a link as Markdown, reveal a file in Finder, or delete a link;
  - the gear opens Settings.
- **Links between Macs:** a `umark://` link opens the same file on any of your Macs that has umark and syncs that folder.

## Files in cloud folders

For a file inside a synced cloud folder, umark makes the most portable link it can:

| Folder | Link |
|---|---|
| Dropbox | `umark://file?root=dropbox&path=…`, which opens the item from the Dropbox folder on any Mac with umark and Dropbox, and on its `dropbox.com` page (which only you can open) on a Mac without them. Nothing is shared. To share, click **Copy Share Link** in the toast or in the history's right-click menu: umark copies the item's Dropbox shared link (the existing one, else a new one with your account's default settings). If it can't (rclone missing or logged out), it opens the item on dropbox.com, where the Share button makes one |
| OneDrive | the file's web link, which only you can open unless you've shared it |
| Google Drive | `drive.google.com/open?id=…`, which is private unless you've shared it |
| iCloud Drive, apps' iCloud folders (e.g. Obsidian vaults), Box, Proton Drive and other `~/Library/CloudStorage` folders | `umark://file?root=<provider>&path=…` |
| anywhere else | `umark://file?path=/full/path` |

Dropbox share links and OneDrive links are made through [rclone](https://rclone.org), which logs in to your account once (`brew install rclone`, then `rclone config`). Google Drive links come from Drive for desktop; rclone is needed only for files Drive for desktop has no id for. umark uses rclone's login and stores no passwords of its own. If rclone is missing or a share link fails, umark copies the `umark://` link instead, and the toast says why.

## Where things are kept

| What | Where |
|---|---|
| The app | `~/Applications/umark.app` |
| Bookmarks | `iCloud Drive/umark/links-<Mac name>.jsonl`. If your history is already in `Dropbox/Apps/umark/` (where earlier versions kept it), or you have no iCloud Drive, it stays in Dropbox. With neither, set `store` in the optional settings, or umark won't start |
| Last permission check (for `umark doctor`) | `~/Library/Application Support/umark/status.json` |
| Optional settings | `~/.config/umark/config.json` |

Each Mac appends only to its own history file, so syncing never conflicts. The list merges all the files.

To move the history between iCloud Drive and Dropbox, open Settings › History and click **Move History to iCloud Drive** (or **to Dropbox**). umark copies every Mac's file, merging with any copy already there, reads the copy back to check it, then switches and records the new folder in `config.json`. The old files stay where they were, since older umark versions on your other Macs still use them, along with a `MOVED.json` that tells your other Macs to follow the next time umark starts. To undo, move it back. If iCloud has offloaded a history file, umark downloads it first; Settings says when files are still downloading.

Optional settings look like this:

```json
{ "store": "~/somewhere/synced", "remotes": { "dropbox": "dbx", "onedrive": "od", "gdrive": "gd" } }
```

`store` sets where the history is (Settings writes it when you move the history; editing it by hand doesn't copy anything). `remotes` picks which rclone remote to use when you have more than one of a type.

## Privacy

- umark reads only what ⌃H needs from the front app, using Accessibility or Apple Events.
- For Notes links, it opens Notes' database read-only and reads two values: the selected note's id and its owner.
- It checks GitHub Releases for app updates. For files in OneDrive or Google Drive, it may look the file up through rclone and the provider's API, using your rclone login. ⌃H on a Dropbox item makes no network call; only **Copy Share Link** talks to Dropbox (through rclone), to find or create that item's shared link.
- To get a highlighted Roam block, it sends ⌘C to Roam, reads the block id from the clipboard, and then puts your clipboard back.
- In the ChatGPT desktop app, umark can read the conversation URL from the chat title menu. For Codex, it can invoke the app’s **Copy deeplink** command. Both use the existing Accessibility permission.
- Nothing else leaves your Mac. There's no analytics.

## Command line

The app binary doubles as a command-line tool, for scripts and agents. Homebrew puts it on your `PATH` as `umark`. Otherwise it's inside the app:

```bash
U=umark   # or ~/Applications/umark.app/Contents/MacOS/umark without Homebrew
$U doctor [--json]          # permissions and setup of the running app (exit 0 ready, 1 not ready, 2 not running)
$U settings                 # open the Settings window
$U capture [bundle-id]      # print the link ⌃H would make for the front (or named) app
$U link <path>              # print the link for a file
$U roam                     # print the link for the front Roam window
$U version
```

`capture`, `link` and `roam` run with the permissions of whatever runs them (your terminal or your agent), not umark's own. `doctor` asks the running app, so it always reports umark's own permissions.

### From Linux or a headless agent

Use the companion CLI from a checkout. It requires Python 3.8+ and does not
read or upload files, access cloud accounts, or write bookmark history:

```bash
python3 scripts/umark.py link --root dropbox '/Statements/April + May.pdf'
python3 scripts/umark.py link --root icloud '/Statements/April + May.pdf'
```

The command prints one raw `umark://file` URL. Use the slash-prefixed path within
the selected sync folder **on the receiving Mac**, not a path from the agent's
workspace. Omit `--root` only to point to an absolute path on that Mac. The file
must already be there or accessible via the owner's Dropbox account. The link
includes the path; it is a bookmark, not a file upload or a permission grant.
If the file already has a native private URL (for example, a Gmail message with
the original attachment), prefer that URL.

## Limitations

- The hotkey is fixed at ⌃H. In terminals and Emacs, ⌃H means backspace, and umark takes it from them. Hookmark also uses ⌃H by default, so change Hookmark's shortcut if you use both.
- Releases are signed with umark's own self-signed certificate and aren't notarized. On first open, macOS may ask you to approve umark in System Settings › Privacy & Security. Source builds signed ad hoc need their permissions granted again after each rebuild.
- Gmail and Roam-in-browser features that need page JavaScript stay off until you enable *Allow JavaScript from Apple Events* in your browser. Until then you get a search link (Gmail) or the page link (Roam).

## Contributing

[AGENTS.md](AGENTS.md) explains how the code is laid out, how to build and test it, and how to add support for a new app. It's written so a coding agent can work on umark without extra context. The workflow in `.github/workflows/build.yml` runs the tests and builds the app on GitHub.

## License

[MIT](LICENSE). Use it, change it, ship it.
