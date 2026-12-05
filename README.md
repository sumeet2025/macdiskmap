# MacDiskMap

A native macOS disk-usage app: see which drives, folders and files are using space, in a sortable folder tree and a squarified treemap.

**Status: M0 + M1 (first usable build).** Done: drives list, parallel scan with progress and cancel, sortable outline with sizes and "% of parent", treemap synced with the selection, drill-down and breadcrumbs, Reveal in Finder, Copy Path, "Size on Disk" / "File Size" toggle, Full Disk Access banner (with a Show App in Finder button and a clickable list of unreadables), and the About window. Next: pie chart and Move to Trash (M2), comparing and copying between two folders or a phone (M3, done), export and search (M4).


## Download & install

A ready-to-run build is on the [Releases](https://github.com/sumeet2025/macdiskmap/releases) page (macOS 14 or later, Apple Silicon and Intel). Every feature is included: the app is not sandboxed and is not on the App Store.

1. Download the **MacDiskMap-*version*.dmg** file from the latest release.
2. Open it and drag **MacDiskMap** into **Applications**.
3. The first time you open it, macOS will say it can't verify the app, because this is an unsigned build of a free indie app. Then:
   - **macOS 15 or later:** click OK (or Done), open **System Settings › Privacy & Security**, scroll to the message about MacDiskMap, and click **Open Anyway**. You may need to confirm with your password or Touch ID.
   - **macOS 14 or earlier:** in Finder, **right-click** (or Control-click) MacDiskMap in Applications, choose **Open**, then confirm.
4. Optional, if you'd rather clear the quarantine flag in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/MacDiskMap.app
   ```

5. For a complete scan of the startup disk, grant **Full Disk Access**: System Settings › Privacy & Security › Full Disk Access, click +, add MacDiskMap from Applications, turn the switch on, then quit and reopen the app (the in-app banner has a **Show App in Finder** button if you need it).

Each release includes `SHA256SUMS.txt`. To check a download:

```bash
shasum -a 256 -c SHA256SUMS.txt
```

To build from source instead, see [Build](#build). How I cut a release is in [docs/RELEASING.md](docs/RELEASING.md).

## Build

You need a Mac with Xcode 16 or later (macOS 14 Sonoma or later to run the app).

```bash
git clone https://github.com/sumeet2025/macdiskmap.git
cd macdiskmap
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then set DEVELOPMENT_TEAM and MACDISKMAP_BUNDLE_ID_PREFIX (an existing Local.xcconfig that still sets SPACEMAP_BUNDLE_ID_PREFIX keeps working)
open MacDiskMap.xcodeproj
```

Pick the **MacDiskMap** scheme and **My Mac**, and press Run (⌘R). `MacDiskMap.xcodeproj` is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen); after changing `project.yml` or adding files, run `brew install xcodegen && xcodegen`.

The app isn't sandboxed, because a whole-disk scanner can't live in the App Sandbox. For a complete scan of the startup disk, grant it **Full Disk Access** in System Settings → Privacy & Security → Full Disk Access, then rescan. Without it, protected folders (Mail, Messages, Safari, other users' folders, Time Machine backups) are shown with a lock and left out of the totals.

| Path | What it is |
|---|---|
| `App/` | The SwiftUI macOS app: sidebar with drives, outline, treemap, status bar, About window. |
| `MacDiskMapKit/` | A Swift package with no UI: the parallel scanner, the file tree model and sorting, the squarified treemap layout, size formatting, and the Android (MTP) reader. Builds and tests on macOS and Linux (`swift test`); the USB transport is macOS-only. |
| `project.yml`, `Config/` | The XcodeGen spec and build settings. Your signing team goes in the git-ignored `Config/Local.xcconfig`. |

### Tests

```bash
cd MacDiskMapKit
swift test
```

## How it works

- **Scanning.** `DiskScanner` walks folders with `opendir`/`readdir` and `lstat`, so symbolic links are never followed (a symlink shows as a leaf with its own tiny size). Directory listings run in parallel on a small pool of workers. Cancelling the scan stops the workers.
- **Sizes.** Every item stores two sizes:
  - **Size on Disk** (default): allocated blocks (`st_blocks` × 512), the space actually used.
  - **File Size**: the content length (`st_size`).
- **Hard links.** A file with several hard links is counted once per scan, in both Size on Disk and File Size (keyed by device and inode); the other names are marked as duplicates.
- **Other volumes.** Any folder whose device (`st_dev`) differs from the scan root's device is treated as a mount point of another volume and isn't entered, wherever it sits in the tree: external drives and disk images under `/Volumes`, cloud-storage/FUSE mounts inside your home folder, and mounted snapshots. Scan those volumes from the sidebar instead.
- **APFS firmlinks.** On the startup disk, folders such as `/Users` also appear under `/System/Volumes/Data`. The scanner reads `/usr/share/firmlinks` and skips the `/System/Volumes/Data/...` copies so nothing is counted twice.
- **APFS clones.** Copies made by the Finder or `cp -c` can share storage. Like most disk tools, MacDiskMap counts each clone's full allocated size, so totals can be a little higher than the space you'd free by deleting them. Clone-aware counting is a later option.
- **Android phones (MTP).** Phones don't mount as drives on a Mac; they speak MTP over USB. MacDiskMap talks MTP itself, in Swift, through Apple's `IOUSBHost` framework: no kernel extension, no libusb, nothing to install. `MacDiskMapKit/Sources/MacDiskMapKit/MTP` has the protocol (containers, datasets, sessions) and `MTPScanner`, which walks a storage folder by folder and builds the same file tree as a disk scan. Each folder is listed with `GetObjectHandles`; for folders with several items, names, sizes, types and dates come from one `GetObjectPropList` request per property, and anything missing falls back to `GetObjectInfo`. Files over 4 GB get their 64-bit size with `GetObjectPropValue`. Only one app at a time can use a phone's MTP connection. The protocol layer is written from the MTP 1.1 and PTP (ISO 15740) specs; open-source MTP clients were used as references only.
- **Treemap.** The squarified treemap layout (Bruls, Huizing, van Wijk, 2000) lays out the children of the current folder, largest first, in a fixed palette. Click a tile to select it (it highlights in the outline too), double-click a folder tile to go into it, and use the breadcrumb bar or the back chevron to go up. Sizes at or below zero are left out.

## Features in this build

- Sidebar with mounted drives (used / total space and a usage bar) and folders you've chosen. Mounted read-only disk images (installer DMGs) are hidden by default; turn on **View → Show Disk Images** to list them in a separate **Disk Images** section.
- Scan results are kept per drive or folder: switching to another sidebar item and back shows the previous result right away, with the time it was scanned and a **Rescan** button (⌘R). A scan that's still running keeps going in the background when you switch away.
- Above the results, the **scanned total** is shown next to the **volume's used space** (and its capacity), so a mismatch is easy to spot.
- **Compare** (⇧⌘C, toolbar, File menu, or the sidebar's Compare… button): two panes side by side, like Beyond Compare. Each pane has a header with its folder, drive or phone, its totals (items and size) and a **Choose…** menu: browse for a folder, pick a mounted drive or a sidebar folder, or pick a connected Android phone's storage. The left pane lists the left side's tree with name, size, Δ, items and modified date; the right pane lists the right side's. A narrow centre gutter holds a single status symbol for each row pair (an arrow for only-left or only-right, ≠ for a difference — pointing at the larger or newer side when it's a size or date — and a muted = when they match). Hover the symbol for a short explanation; right-click it to copy toward either side. Rows are lined up by relative path, with a blank "not here" cell where an item exists on only one side. Opening a folder, scrolling and selecting happen on both panes together. Click a column header (Name, Size, Δ size, Modified, or the centre status gutter) to sort both panes together at every folder level; the arrow shows the active column and direction, and the choice is remembered. Status puts differences first (only left, only right, different, identical). Size and Modified can sort by the larger or newer of both sides (the default), or by the left or right side alone. A Folders first option keeps directories above files. Rows are coloured and iconed by status (only here, newer/older, larger/smaller, differs, same), and a filter (All, Differences, Only in Left, Only in Right, Changed, Identical) narrows them. Swap sides, Recompare (reuses recent scans; the menu rescans both sides) and Reveal in Finder per side (greyed out for phone items). A phone side reuses its MTP scan (or scans it first) and is compared by size and modified date, never by contents; **Compare contents** (SHA-256) applies to Mac folders only.
- **Ignore:** Compare skips junk names by default (`.DS_Store`, AppleDouble `._*`, `.Trashes`, `Thumbs.db`, `desktop.ini`, and a few other Finder and Windows files). They don't count as differences, aren't listed, and aren't copied when you copy or move a folder. The Ignore button in Compare lets you turn this off, edit the pattern list (`*.log` or `.log`, `*.tmp`, and so on), reset to defaults, or show ignored files greyed out. A count of ignored items is in the status bar. “Ignore in scans too” (off by default) also omits matching names from the main file tree on the next scan.
- **Compare by:** Size only, Size and date, or Contents (Mac only). Size only is the default when a phone is one of the sides, because copies of phone files often get a new modified date and would otherwise all look different. Size and date treats dates within 2 seconds as the same, and also dates that differ by a whole number of hours (a common timezone / UTC-vs-local mismatch). Each row’s status says whether the difference is size or date (Newer / Older, Larger / Smaller).
- **Copy and Move between the panes.** Select one or more rows (click, ⌘-click to add or remove, ⇧-click for a range, ⌘A for all) and use **← Move**, **← Copy**, **Copy →**, **Move →** in the toolbar or the right-click menu (shortcuts: ⌥⌘← / ⌥⌘→ copy, ⌃⌥⌘← / ⌃⌥⌘→ move). Items land at the same relative path on the other side; selecting a folder takes everything in it that the other side lacks or has different, and folders are created as needed. A sheet lists what will happen, the total size and any files that exist on both sides with different contents, each with **Replace**, **Skip** or **Keep Both** (and "For all"); nothing is written, replaced or removed until you confirm, and a conflict you don't answer is skipped. A progress card shows bytes and files with **Cancel**. Afterwards the sides are read again and the rows refresh. On the Mac, replaced files and moved originals go to the **Trash**; a move inside one volume is a rename. A move is always copy, verify the size, then remove the source, so a failed copy never costs you the original.
- **Copying with an Android phone.** Phone → Mac and Mac → phone both work over MTP (`GetObject` streamed to disk; `SendObjectInfo` + `SendObject` streamed from disk, in 1 MiB pieces), including folders, replace and keep-both. Before a phone file is read or deleted it is looked up again and its size checked, so something changed or deleted on the phone since the scan is reported rather than touched. An upload is read back (size) and a short one is deleted. A phone has no Trash: moving from the phone, or replacing a file on it, deletes permanently, and the sheet says so. Limits: phone-to-phone between two different phones isn't supported (copy via the Mac); the phone is busy for the whole transfer; cancelling a big transfer part-way abandons the phone's connection (click Connect to reconnect) because MTP can't abort a data phase from here; after a transfer that touched a phone the phone is rescanned, which takes as long as a scan; file dates are not set on the phone (Android ignores them) and time zones are the Mac's.
- Scan any drive or folder, with live progress (items, bytes, current path) and Cancel.
- Sortable outline: Name, Size, % of Parent (with a bar), Items, Modified. Click a column header to sort; every level of the tree is sorted.
- Treemap of the current folder, with selection shared with the outline.
- Reveal in Finder and Copy Path from the toolbar or right-click menus.
- Size on Disk / File Size toggle. Size on Disk is the default. File Size counts the full length of sparse files (such as `Docker.raw` and VM disk images) and each APFS clone, so it can add up to more than the disk holds.
- Banner when Full Disk Access isn't granted, with a button to the Privacy settings.
- **Android** section in the sidebar: plug in an Android phone and its storage (internal, and an SD card if there is one) appears with a usage bar. Pick it to scan it into the same outline and treemap, with progress, Cancel, cached results and Rescan. The sidebar tells you when the phone is locked (it reconnects by itself once you unlock it), not set to File Transfer, or in use by another app. Phone items can't be revealed in Finder. Compare two sides, or copy and move between a phone and the Mac, from the Compare view. Right-click the phone to disconnect it so another app can use it.
- About MacDiskMap window (app menu) with my Nostr npub, a **Follow on Primal** QR code and a **Send a Zap** QR code, drawn with Core Image.

## Scanning an Android phone

1. Quit **Android File Transfer** (and its menu-bar helper, **Android File Transfer Agent**), **OpenMTP**, and any other phone-transfer app. Only one app at a time can use the phone's connection; if one is still running, MacDiskMap says so and names it if it can.
2. Unlock the phone and connect it with a USB data cable (some cables are charge-only).
3. On the phone, tap the **Charging this device via USB** notification and choose **File Transfer** (sometimes called **Transferring files** or **MTP**). If you choose **Photo transfer (PTP)** instead, only photo folders are visible.
4. The phone appears under **Android** in the sidebar. Click its storage to scan.

If the phone shows **Unlock your phone**, unlock it and wait a few seconds. Android only shares the folders apps can see (photos, downloads, documents, media), not app data or the system, so the scanned total is usually smaller than the used space the phone reports. Sizes are file sizes; the phone doesn't report allocated blocks, so **Size on Disk** shows the same numbers.

## Apps on an Android phone (USB debugging)

File Transfer doesn't show installed apps, their data or cache. To see what they use, turn on USB debugging; the phone then gets an **Apps** item under it in the sidebar.

1. On the phone, open **Settings › About phone** and tap **MIUI version** (**OS version** on HyperOS, **Build number** on most other phones) seven times.
2. Open **Developer options** (**Settings › Additional settings** on Xiaomi, **Settings › System** on most others) and turn on **USB debugging**. Xiaomi's **USB debugging (Security settings)** switch isn't needed.
3. Keep the phone unlocked and connected, click **Apps**, and when **Allow USB debugging?** appears, tick **Always allow from this computer** and tap **Allow**.

The Apps view lists each app's size, data and cache in a sortable table and a treemap, and splits the used space into Apps, App data, Cache, Media & files, Other and System. Reading runs `dumpsys diskstats`, `pm list packages` and `getprop`. Apps you installed can be uninstalled (`pm uninstall`) or have their data cleared (`pm clear`): select one or more rows, then use the right-click menu or the buttons under the table, and confirm. System apps are never offered. Some phones refuse these until an extra switch is on; on Xiaomi (MIUI/HyperOS) turn on **USB debugging (Security settings)** in Developer options. The per-app numbers are Android's own, which it refreshes about once a day while the phone is idle and charging.

MacDiskMap speaks the adb protocol itself, so Android platform tools aren't required. It signs in with its own key, kept in `~/Library/Application Support/MacDiskMap/adbkey`; delete that file (and revoke USB debugging authorizations on the phone) to start over. If an adb server already holds the phone (from Android Studio or `adb`), MacDiskMap uses that `adb` instead. It looks in Homebrew (`brew install --cask android-platform-tools`), `~/Library/Android/sdk/platform-tools` and `ANDROID_HOME`. File Transfer and USB debugging can both be on at the same time.

## iPhone and iPad

Plug in an iPhone or iPad with a cable, unlock it and tap **Trust** when it asks (if it doesn't ask, open Finder, click the device under Locations and trust it there). It appears under **iPhone** in the sidebar:

- **The device row** shows used and total space; click it for the storage overview: total, used and free, split into Apps, App data, Photos & videos, System and Other.
- **Apps** lists every installed app with its app size and its documents & data, in a sortable table and a treemap. Apps you installed can be uninstalled (select rows, then right-click or **Uninstall…** under the table, and confirm); this deletes their documents and data too. Built-in apps are never offered.
- **Camera Roll** scans the photos and videos in DCIM into the usual outline and treemap, with cached results and Rescan. Items can't be revealed in Finder or deleted.

Apart from uninstalling apps you confirm, nothing is installed or changed on the device. MacDiskMap talks to macOS's own device service (usbmuxd) and uses the pairing macOS created when you tapped Trust: lockdownd for the storage figures (`com.apple.disk_usage`), installation_proxy `Browse` for app sizes and `Uninstall` for removal, and AFC `ReadDirectory`/`GetFileInfo` for the Camera Roll. The protocol code is in `MacDiskMapKit/Sources/MacDiskMapKit/iOS` and is tested on Linux against a fake device. Lockdown switches an open connection to TLS part-way, which Network.framework can't do, so the TLS layer uses Secure Transport with the pairing certificate (imported into a throwaway keychain in the temporary folder, kept out of your keychain list). If that ever fails, MacDiskMap falls back to libimobiledevice's tools when they're installed (`brew install libimobiledevice ideviceinstaller`) for the overview and Apps; it never bundles them. Every read opens fresh connections and retries once after a dropped connection or timeout; if it still fails, the message ends with the step that failed (for example `Step: lockdown GetValue (com.apple.disk_usage)`), and each step is logged to Console under the subsystem `com.appfarm33.macdiskmap`, category `iOS`.

## Privacy

MacDiskMap has no networking, analytics or accounts. It only reads file names and sizes on your Mac (and on an Android phone, iPhone or iPad you connect), and nothing leaves it. It only writes to or deletes anything on a phone, or on your Mac, when you confirm a Copy or Move in the Compare view. The Apps views only change a phone or iPhone when you confirm Uninstall or Clear Data for apps you installed; files are never written to an iPhone or iPad.

## License

MIT. See [LICENSE](LICENSE).
