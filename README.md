# MacDiskMap

A native macOS disk-usage and safe-cleanup app for seeing what's using space on your Mac, and on an Android phone, iPhone or iPad you plug in over USB. Browse folders in a sortable tree and a squarified treemap, spot safe-to-clean items and duplicates, undo deletes from a built-in Vault, compare two folders or a phone with a backup, and uninstall apps you no longer need. It isn't sandboxed, so every feature works, and it isn't on the App Store.

Requires macOS 14 or later (Apple Silicon and Intel).

![Scanning an external drive in MacDiskMap, with a folder tree and a treemap](docs/screenshots/disk-scan-treemap.png)

*A scan of an external drive: the outline shows size, % of parent, item counts and modified dates, with a treemap of the current folder.*

## Features

### Disk scanning

- A sortable folder tree with name, size, **% of parent** (with a bar), item count and modified date.
- A squarified treemap of the current folder, kept in sync with the tree. Click a tile to select it, double-click a folder to open it, and use the breadcrumbs or the back chevron to go up.
- **Size on Disk** (the space actually used) or **File Size** (the content length).
- Hard links are counted once per scan. APFS firmlinks (for example `/Users` and its copy under `/System/Volumes/Data`) aren't counted twice.
- The scanner stops at mount boundaries, so other volumes, disk images and cloud or FUSE mounts aren't mixed into the totals. Scan those from the sidebar instead.
- The last scan for each drive or folder is kept, so switching away and back shows it immediately, with the time it was scanned and **Rescan**.
- A **Full Disk Access** banner when protected folders couldn't be read, with a **Show App in Finder** button and a list of unreadables.
- **Move to Trash** with a confirmation. On a phone, delete is permanent and the confirmation says so.
- An optional **Ignore in scans too** setting hides junk names such as `.DS_Store` from the tree (off by default).
- Live progress with an elapsed timer and Cancel, **Reveal in Finder** and **Copy Path**. Mounted installer disk images are hidden unless you turn on **View → Show Disk Images**.

### Safe cleanup

- **Reclaimable space bar:** A clickable segmented bar above the tree shows how much space you can reclaim across **Safe to clean**, **Duplicates**, and **In the Vault**, with each drive's result remembered when you switch views.
- **Safety colours & badges:** Items are flagged as **Safe to clean** (caches, logs, developer leftovers), **Check first** (old downloads, installers), or **Protected** (system and critical files). Colours, icons, and treemap badge size can be customised in Settings.
- **Cleanup filter (`Show:` menu):** Filter the tree and treemap from the toolbar to show **All**, **Safe to clean**, **Check first**, **Duplicates**, **Large files**, or individual categories (Caches, Developer leftovers, Logs and crash reports, Installers, Downloads, Trash, Old iPhone/iPad backups, Old files).
- **Vault (Undo Delete):** On a Mac, deleted items can be moved into a reversible **Vault** so you can restore anything to its original path or empty the Vault when you're ready.
- **Quick Look preview:** Preview files and photos with Quick Look before deleting them.

### Duplicate Finder

- Finds exact duplicate files and photos with parallel hashing, a live elapsed timer, and an ETA. Open it from the toolbar, the reclaim bar, or the bottom-left sidebar.
- **Scope & exclusions:** Search a chosen folder (defaulting to your Home folder on the startup disk), skip system/protected folders, app bundles, and developer caches by default, and filter by minimum file size.
- **File-type pills & partial removal:** Filter results by **Pictures**, **Videos**, **Audio**, **Documents**, **Archives**, or **Other**, and clean a few groups at a time with **Select extras** on any group.
- **Side-by-side preview:** A resizable, hideable Quick Look preview pane (docked at the bottom or top) shows copies side by side with full paths, sizes, modified dates, and safety badges before moving extras to the Vault.

### Compare

- Two panes side by side, each with its own folder, drive or phone, chosen from a picker at the top.
- Compare by size, size and date, or contents (SHA-256, Mac folders only). A phone side is compared by size and date, never by contents.
- Sort both panes together by name, size, date or the centre status column. Status puts differences first. Folders can stay above files.
- A single centre status column (only left, only right, different, identical) to save width. Hover for a short explanation.
- **Copy** and **Move** in either direction, for one item or many. A confirmation lists what will happen; on the Mac, replaced files and moved originals go to the Trash. A phone has no Trash, and the confirmation says so.
- Multi-select (click, ⌘-click, ⇧-click, ⌘A) and **Delete** on either side, with a confirmation.
- An **Ignore** list so junk such as `.DS_Store`, `._*` AppleDouble files, `Thumbs.db` and `desktop.ini` doesn't count as a difference and isn't copied with a folder. You can add your own patterns (`*.log`), turn groups on or off, or show ignored items greyed out.

![Comparing a phone with a backup folder, with the Ignore list open](docs/screenshots/compare-ignore.png)

*Comparing a phone's internal storage with a backup folder. The Ignore list is open; junk files are skipped so the differences are the ones that matter.*

### Android over USB

- Browse, scan, copy, move and delete over **MTP**. Nothing extra to install: MacDiskMap talks to the phone itself through USB. Unlock the phone and choose **File Transfer**.
- An **Apps** view when **USB debugging** is on: each app's size, data and cache in a table and a treemap, plus a category bar (apps, app data, cache, media, system).
- **Uninstall** and **Clear Data** for apps you installed, for one app or several, with a confirmation. System apps stay greyed out and can't be removed.

![Android Apps view with a storage category bar, a table and a treemap](docs/screenshots/android-apps.png)

*The Android Apps view: used space split into categories, and each app's size, data and cache in a table and a treemap.*

![Right-click Uninstall and Clear Data on one Android app](docs/screenshots/android-uninstall.png)

*Right-click a user app to uninstall it or clear its data. System apps aren't offered.*

![Uninstalling several Android apps at once](docs/screenshots/android-multi-uninstall.png)

*Select several user apps, then **Uninstall 4 Apps…**. You'll see a confirmation with their names and sizes before anything is removed.*

### iPhone and iPad over USB

- Plug in the device, unlock it and tap **Trust**. Nothing extra to install.
- A storage breakdown (apps, app data, photos, system and free space).
- An **Apps** list with each app's size, including its documents and data, as a table or a treemap. Apps you installed can be uninstalled (this also deletes their data). Built-in apps stay protected. iOS doesn't allow clearing only an app's data while keeping the app.
- A **Camera Roll** scan of the photos and videos in DCIM, into the same tree and treemap. Items there can't be deleted or revealed in Finder.

### Privacy & safety

- Everything stays on your Mac. There is no networking, analytics or accounts, and nothing is sent anywhere.
- Copy, move, delete, uninstall and clear data all ask for confirmation first. System and built-in apps can't be removed.
- Apart from a copy, move, delete, uninstall or clear-data you confirm, nothing is installed or changed on a phone. Files are never written to an iPhone or iPad.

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

## About

The About window (in the app menu) has my Nostr npub, a **Follow on Primal** QR code, a **Send a Zap** QR code, and a link to my X account, [@5um33t](https://x.com/5um33t). MacDiskMap is free and open source; if it helps you, a zap is welcome. Feedback and feature requests can go in [GitHub Issues](https://github.com/sumeet2025/macdiskmap/issues), or message me on Nostr or X.

## Privacy

MacDiskMap has no networking, analytics or accounts. It only reads file names and sizes on your Mac (and on an Android phone, iPhone or iPad you connect), and nothing leaves it. It only writes to or deletes anything on a phone, or on your Mac, when you confirm a Copy or Move in the Compare view. The Apps views only change a phone or iPhone when you confirm Uninstall or Clear Data for apps you installed; files are never written to an iPhone or iPad.

## Roadmap

Still to come:

- A pie chart of the current folder
- Export
- Search, including a largest-files list
- Counting APFS clones without double-counting shared blocks

## License

MIT. See [LICENSE](LICENSE).
