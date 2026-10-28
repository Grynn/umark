# umark

A small menu-bar app: press **⌃H** anywhere and it copies a link to the most specific thing in the front app, then logs it to a list that syncs between Macs.

| Front app | Link |
|---|---|
| Finder | the single selected item, else the front window's folder (same rule as Hookmark) |
| Chrome / Arc / Edge / Brave / Safari | tab URL; with text selected, a `#:~:text=` link to the highlight |
| Roam Research (app or browser tab) | block being edited or highlighted, else the page; Daily Notes → today's page |
| Word / Excel / PowerPoint | the open document (Excel adds the sheet name to the title) |
| anything else | the focused window's document (`AXDocument`), if it has one |

Files then become the most portable link available:

- **Dropbox**: a shared link with audience *no one* (only people who already have access, which is just you). This goes through the rclone `dropbox` remote. If that fails, umark uses the owner-only `dropbox.com/home/…?preview=` URL.
- **OneDrive**: the item's `webUrl` (only you can open it). Needs an rclone `onedrive` remote.
- **Google Drive**: `drive.google.com/open?id=…`. The id comes from Drive for desktop's xattr, or from rclone.
- **iCloud Drive or local-only files**: `umark://file?root=icloud&path=/…`, which umark opens on any Mac that has the same folder synced.

Only the plain URL goes on the clipboard. umark also adds an HTML `<a>` with the title, so pasting into Roam, Mail or Notes gives a titled link.

## Install

```bash
./scripts/build.sh
```

This builds with Xcode's toolchain and signs with your Apple Development identity, so permissions survive rebuilds. It then installs to `~/Applications/umark.app` and launches it. Turn on **Launch at login** from the popover.

The first time you use it, grant:
- **Accessibility**, for Roam and for other apps' documents.
- **Automation** for Finder, the browsers and Office. You get one prompt per app the first time you link from it.
- **Allow JavaScript from Apple Events**, only if you want highlight links and Roam blocks from browser tabs. In Chrome it's under View › Developer; in Safari it's under Develop.

### ⌃H conflicts
- Hookmark's "Copy link" hotkey is also ⌃H. Rebind or clear it in Hookmark › Settings, or the two will fight over the key.
- ⌃H is also backspace in terminals and Emacs. A global hotkey takes it from them.

## Storage

Links are stored in `~/Library/CloudStorage/Dropbox/Apps/umark/links-<Mac name>.jsonl`, or in iCloud Drive's `umark/` folder when there's no Dropbox. The log is append-only and each Mac writes only its own file, so sync never conflicts. Readers merge all the files.

`~/.config/umark/config.json` is optional:

```json
{ "store": "~/somewhere/synced", "remotes": { "dropbox": "dbx", "onedrive": "od" } }
```

If you leave out `remotes`, umark uses the only rclone remote of each type, provided it is rooted at the drive root.

## CLI

```bash
~/Applications/umark.app/Contents/MacOS/umark roam                # Roam page/block as [title](url)
~/Applications/umark.app/Contents/MacOS/umark capture <bundle-id> # what ⌃H would produce for that app
~/Applications/umark.app/Contents/MacOS/umark link <path>         # link a file (cloud share link if possible)
```

## Hookmark script for Roam

`hookmark/roam-get-address.applescript` and `roam-get-name.applescript` add Roam support to Hookmark. Paste them into Hookmark › Settings › Scripts › add *Roam Research* › **Get Address** / **Get Name**. They call `umark roam`, so umark.app must be installed.
