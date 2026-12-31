<p align="center"><img src="docs/images/icon.png" width="112" alt="MacDoc icon"></p>

<h1 align="center">MacDoc</h1>

<p align="center"><b>Find out what filled your Mac's disk, and get the space back.</b><br>
MacDoc measures every part of the disk, cleans the caches that are safe to delete,<br>and shows what your Mac is doing right now. Free and open source.</p>

<p align="center">
  <a href="https://github.com/BaldBit/macdoc/releases/latest"><b>Download for Mac</b></a> ·
  <a href="https://baldbit.github.io/macdoc/">Website</a> ·
  macOS 15 or later, Apple silicon or Intel
</p>

![MacDoc's Overview: live processor, memory, network, storage, VPN, batteries, top apps and a checkup](docs/images/overview.webp)

## Why MacDoc

"Your disk is almost full" doesn't say what filled it. Storage settings lump much of it into "System Data". Cleaner apps scare you with red numbers and want a subscription. MacDoc does five things instead:

- **Shows the whole disk adding up.** Used plus free equals your disk's size, split into your files, apps, macOS, simulators and the rest, so nothing hides.
- **Cleans what is safe to clean.** Developer and app caches that grow quietly (Docker, Xcode, npm, pnpm, Homebrew, Flutter, logs), each with a plain explanation of what goes. You review the list before cleaning, or let the safe items be cleaned automatically when space runs low.
- **Tells you what your Mac is doing.** Processor, memory, network, batteries and apps, in words instead of Activity Monitor's columns.
- **Remembers what happened.** A week of history shows when the Mac slowed down, lost space or drained its battery, and which app was likely behind it.
- **Switches the camera off.** One switch for every app, instead of a sticker over the lens.

## Overview

Everything on one screen, updated every 1.5 seconds and animated smoothly, while using about a tenth of one processor core.

- Processor load with a two-minute graph (point at it to read any moment) and a bar for each core
- What fills your memory: apps, macOS, compressed, cached files, free
- Download and upload speed, disk read and write speed, free space
- Every VPN set up on the Mac, with a switch for each
- Battery charge, health and cycles, plus AirPods, keyboards and mice
- The top five apps by processor or memory
- A checkup of disk space, memory, swap, temperature and whether a restart is due

## Clean Up

![The Clean Up tab: a bar of the whole disk and a row for each cache with its size, grouped into Safe to clean and Check first](docs/images/cleanup.webp)

You only see things your Mac has: without Docker or Xcode, there's nothing about them.

A switch at the top moves between what MacDoc can clean, what to check yourself and recent activity. What can be cleaned is in two lists, **Safe to clean** and **Check first**, biggest on top; what has nothing to clean is folded into one line.

One row per cache, with its size and **Details**: what is removed, what happens afterwards, and the exact folders, projects or devices, in a popup where you can delete one folder or all of them. Pick what to clean, review the list with its total, and watch each step tick off with a live count of space freed, read from the disk itself.

**Cleaned when you choose (or automatically):** Docker unused images and build cache, app caches (skipping macOS's own and any app that's open), Flutter build caches, Xcode build data and device files, unused pnpm packages, old Homebrew versions, uv and npm caches, Docker installer leftovers, old logs and broken Simulator devices.

**Only when you ask:** Dart and Flutter package downloads, Maven and Gradle downloads, and `node_modules` in projects you haven't touched.

**Listed for you to review:** apps with no sign of use for 3 months and installers downloaded over a month ago, wherever you keep them. They're only for you to review: nothing is ticked or removed automatically, and what you remove goes to the Trash. Apps that are running or work in the background aren't listed.

**Yours to decide:** Downloads (its biggest files listed, each with Show in Finder and Move to Trash; Delete all leaves folders and libraries), Trash, iPhone backups, Xcode archives and Time Machine snapshots. MacDoc never deletes these on its own.

## Disk Space

![The Disk Space tab: a bar where used and free add up to the disk's capacity, and a ring chart of what takes space](docs/images/space.webp)

- **One bar for the whole disk**, with each part's share. Point at a part to light it up.
- **Fills in as it measures.** Quick parts show within a second; a faded "Still measuring" part shrinks as the rest arrive.
- **A ring chart you can click into**, from the whole disk down to any folder: the inner ring is what's inside, the outer ring the biggest items in each.
- **Sizes that keep up.** After MacDoc cleans, uninstalls or empties the Trash, the disk is measured again in the background, with the last sizes on screen until it's done. The same goes when free space moves by 2 GB for another reason, or when the sizes are over a day old.
- **The same total as System Settings.** Free space includes what macOS can clear by itself when it needs room, and used and free stay current between measurements. Settings groups files by kind and MacDoc by where they are, so the parts differ.
- **The biggest files** on the Mac, found with Spotlight, each saying what it is when it shouldn't simply be deleted (Docker's disk, app updater copies, cloud files).
- **No pile of permission pop-ups.** Folders macOS protects stay locked until you turn on Full Disk Access.

## Apps & Memory

![The Apps & Memory tab: memory, processor and swap, then one row per app with a Quit button](docs/images/apps.webp)

A plain version of Activity Monitor. Every app's helper processes are added together, so each app is one row. See what each app uses, whether memory is fine, tight or overloaded, and what swap is doing.

**Free up memory** lists the apps holding the most memory, ticks the ones you haven't used for 30 minutes, and quits the ones you choose (each can still ask to save your work). It never "cleans" memory without quitting apps, as memory cleaners do: on a Mac that only slows things down. When a lot of memory is swapped to disk, Clean Up offers the same list.

**Make big apps use less** gives steps for Docker, VS Code, Edge and Chrome when they're using 1 GB or more. macOS can't limit an app's memory, so these use each app's own settings.

**Installed** lists your apps by size and uninstalls one together with what it leaves behind. Files carrying the app's own identifier are ticked; ones that only share its name are listed under **Check first** for you to decide. Files outside your home folder are shown but left alone. It also finds leftovers of apps that are already gone. Everything goes to the Trash.

**Startup** shows the background helpers apps install, when each runs and whether it's running, with a switch for yours. Helpers for the whole Mac are listed but need an administrator, and apps that open at login are managed in System Settings, one click away.

**Camera & Mic** is the fourth part, described next.

## Camera & Mic

A switch turns the camera off for every app, so there's no need for tape or a sticker. It's in the menu bar panel and under **Apps & Memory → Camera & Mic**.

- **Off for every app**, even ones you allowed. It stays off until you turn it back on, also after a restart or without MacDoc
- **Already filming?** macOS doesn't let MacDoc end a picture that's already running, so it names the app and offers to quit it, which also ends a call. You can turn the camera off inside the app instead; it can't start it again
- **Back on without reopening.** Open apps find the camera again. To tell them, MacDoc restarts the macOS helper that lets you use an iPhone as a webcam
- **See who's using them.** Whether the camera and microphone are in use right now, and which apps are recording sound. For the camera, MacDoc names the app that also uses the microphone, as a guess
- **Remove access** clears an app's permission, so it has to ask you again; choose Don't Allow then to keep it blocked. It offers to quit the app too, since an open app may keep the access it has

Choose how the camera is switched off under **Settings → Turning the camera off**:

| | Quick switch (standard) | Profile |
|---|---|---|
| To switch off | One click | Install a profile in System Settings |
| To switch on | One click | One click and an administrator's password |
| Covers | Your account | Every user of the Mac |
| Another program can undo it | Yes, one running as you | Not without an administrator |

The quick switch uses a macOS setting that Apple doesn't document, so a later macOS may ignore it. If you deleted MacDoc with the camera off, `defaults delete com.apple.coremediaio.support "Device Access Allowed"` in Terminal turns it on again. A profile is removed in System Settings, under General → Device Management.

Up to macOS 26 the list shows the apps you allowed, which needs Full Disk Access. From macOS 27 no app can read that, so it shows the apps made to use the camera or microphone; System Settings shows which are allowed.

## History

MacDoc takes one reading a minute while it runs and keeps 7 days on your Mac:

- A timeline of processor, memory, free space and battery. Point at any moment to see the busiest apps
- **What happened**, in plain words: slowdowns, 5 GB or more of space disappearing within an hour, and fast battery drain, in use or asleep
- The app most likely behind each one, when the readings support it, and how often it has happened this week
- Which apps used the processor and wrote to the disk most

macOS doesn't let apps read some system processes, or programs that start and finish between two readings, so MacDoc says when it can't tell.

## Menu bar

<img src="docs/images/panel.webp" width="300" align="right" alt="The menu bar panel with free space, processor, memory, disk, VPN switches, batteries, the camera switch and Keep awake">

MacDoc lives in the menu bar: a small ring each for disk space and memory (and processor, if you choose), filled white for what's used, with the percentage beside it, and a green shield while a VPN is on. A ring turns red when that part needs attention. Settings chooses what shows, hides the percentages, or removes the item; with nothing chosen it shows MacDoc's icon. Point at it for the details; click it for:

- Processor, memory and disk at a glance
- A switch for each VPN
- Battery levels for the Mac and your Bluetooth devices
- Whether the camera or microphone is in use, and by which app, with a switch that turns the camera off for every app
- **Keep awake**: stops the Mac and its screen from sleeping, until you turn it off or quit
- One click to clean the safe items

## Clipboard history

<img src="docs/images/clip-1.webp" width="300" align="right" alt="The clipboard history: a pinned address on top, then recent text, an image and code, each with its shortcut">

Press **⌘⇧V** in any app to see what you copied before, as Windows does with its own clipboard. It's off until you turn it on in Settings.

- Text, images and files, latest copy first. **↑ ↓** to choose, **Return** to paste, **⇧Return** to paste without formatting, **Esc** to close. **⌘1** to **⌘9** paste one of the first nine. Type to search
- An image file copied in Finder shows its picture. One in a folder macOS protects needs Full Disk Access for that
- Also opens from the **Clipboard** button in the menu bar panel
- Opens under the field you're typing in, or at the pointer when there isn't one or the app doesn't say where it is
- **Space** (or the arrows button) shows an image bigger: pinch, **+** and **−** to zoom, drag to move around, **0** for the whole image
- **Pin** (⌘P) keeps an item on top, above a line, until you delete it. Delete one item (⌘⌫), or **Clear all** except pinned ones
- Settings lists the open apps that use ⌘⇧V in their menus and what it does there, and takes it over with one click. Turning the history off gives it back
- Items are kept for 1 hour to 3 months, or until you delete them (1 day unless you change it), up to 500 items and 1 GB. Items over 50 MB aren't kept
- While the screen is shared or recorded, items hide what they say. Settings can keep the clipboard closed instead, or show everything
- Passwords that password managers mark as private are never kept

Pasting for you, opening under the field and listing apps need **Accessibility**. Without it, choose an item and press ⌘V. macOS may also ask whether MacDoc can paste from other apps: choose Allow for it in System Settings.

## Automatic cleaning

Every 30 minutes, if free space is under a limit that suits your disk (13 to 33 GB, shown in Settings), MacDoc cleans the items marked automatic (at most once a day). It never starts before you finish the welcome screen, where you can switch it off. Docker is skipped if it isn't running and keeps its stopped containers, Flutter caches are cleared only in projects not built for 14 days, and `node_modules` is never cleaned automatically. You get a notification if space stays low or a restart is due.

Everything it does is written to `~/Library/Logs/MacDoc.log`.

## Settings, themes and updates

![MacDoc's Settings: general, clipboard, updates, theme, menu bar and turning the camera off, on one page](docs/images/settings.webp)

The gear in the title bar (or **⌘,**) opens Settings over the whole window, with everything on one page. **Done** or Escape closes it:

- **Open at login**, **clean automatically** and **keep a 7-day history** (with a button to delete it)
- **Clipboard:** the ⌘⇧V history, how long items are kept, and what happens while you share the screen
- **Turning the camera off:** the quick switch, or a stricter profile
- **Menu bar:** show or remove MacDoc's menu bar item, choose processor, memory, disk space and VPN, and show or hide percentages. Without the item, open MacDoc from Applications; it keeps cleaning in the background either way
- **Updates:** MacDoc checks for a new version once a day and offers to install it; **Check now** looks straight away
- **Theme:** MacDoc, Sunset, Ocean, Forest or Graphite recolours the window and menu bar panel
- The version, and links to the source and its author

## Private by design

- **No account, no analytics.** MacDoc reads your disk and system on your Mac and sends nothing anywhere. Its history, which includes the names of apps you used, stays in a folder only your account can read. So does the clipboard history, if you turn it on. The only thing it fetches is the list of releases from GitHub, once a day, to see if there's a new version; you can turn that off in Settings.
- **You decide what goes.** You review a list before anything is cleaned. The exception is automatic cleaning, which clears caches, build leftovers and old logs when space is low; you can switch it off on the welcome screen or in Settings. Your own files are only removed when you ask, and go to the Trash, so you can put them back.
- **Permissions asked once.** The welcome screen explains Full Disk Access and Bluetooth and why each helps. Both are optional.

## Install

1. Download **MacDoc-x.y.z.zip** from the [latest release](https://github.com/BaldBit/macdoc/releases/latest) and double-click it.
2. Drag **MacDoc** into your Applications folder.
3. Open it. The first time, macOS says it "could not verify" MacDoc. **Click Done, not Move to Trash**, which would delete MacDoc. The message doesn't mean anything harmful was found: Apple hasn't checked MacDoc, because it isn't notarised yet.

   <img src="docs/images/warning.png" width="260" alt="The macOS warning: MacDoc.app Not Opened. Click Done, the grey button, not Move to Trash, the blue one.">

   Then open **System Settings → Privacy & Security**, scroll down to **Security**, click **Open Anyway** next to MacDoc, and confirm. You only do this once. (Or run `xattr -dr com.apple.quarantine "/Applications/MacDoc.app"` instead.)

   <img src="docs/images/open-anyway.png" width="478" alt="The Security section of System Settings: MacDoc.app was blocked to protect your Mac, with an Open Anyway button beside it.">

   Only do this for a copy from this page or [the website](https://baldbit.github.io/macdoc/). If macOS says MacDoc *will damage your computer*, stop and [open an issue](https://github.com/BaldBit/macdoc/issues).
4. The welcome screen walks you through **Full Disk Access** (one permission, so macOS never asks for each protected folder; MacDoc shows the steps for your version of macOS), **Bluetooth**, **open at login** and **automatic cleaning**. Each step ticks itself off when it's done.

From 1.0.2 on, MacDoc updates itself: it offers each new version and installs it when you say so. The list of updates and every update are checked against the project's signing key before anything is unpacked or installed. Updates keep Full Disk Access: every release is signed with the same certificate, so macOS recognises it as the same app. MacDoc was called Disk Helper until 1.0.2; if you used Disk Helper 1.0.0, remove it from the Full Disk Access list (select it, click −) and add MacDoc once.

Opening the app shows the window; starting at login only puts the icon in the menu bar. Click the icon, then **Open MacDoc**, to bring the window back.

## For developers

```bash
./build.sh            # builds build/MacDoc.app (Apple silicon + Intel)
./build.sh --install  # also copies it to ~/Applications and opens it
./Tests/run.sh        # checks the removal and history rules, on made-up data
```

Needs the Xcode command line tools. The first build downloads [Sparkle](https://sparkle-project.org) (the update framework) into `vendor/` and checks its checksum. Releases are signed with the project's certificate (the `SIGNING_P12` and `SIGNING_PASSWORD` secrets); without it the build is signed ad hoc, and macOS asks for Full Disk Access again after every rebuild. `icon/make-icon.sh` redraws the app icon.

To publish a release, open **Actions → Release → Run workflow** on GitHub and type the new version (for example `1.0.2`). Optionally add what's new; installed copies show it in their update window. It builds, tags, signs the update and its feed with the `SPARKLE_PRIVATE_KEY` secret and publishes the zip with `appcast.xml`, the feed installed copies read. Nothing else runs on GitHub.

To try an update before releasing it, build a copy that reads a local feed: `FEED_URL=http://127.0.0.1:8777/appcast.xml ./build.sh`. The feed must be signed with `sign_update`, as the release workflow does. The website is `docs/`, served by GitHub Pages.

| File | What's in it |
|---|---|
| `Core.swift` | Shell helpers, measuring, Docker and project helpers |
| `Items.swift` | The cleanup items and the places to review yourself |
| `Model.swift` | Thresholds (`autoCleanBelow`, `warnBelow`, `swapWarnGB`, `uptimeWarnDays`), scanning, cleaning and the schedule |
| `SystemMonitor.swift`, `Overview.swift` | Live processor, memory, network, disk and battery readings, and the Overview tab |
| `Smooth.swift` | Animated rings, bars, numbers and charts drawn with Core Animation, so live updates stay light |
| `Space.swift` | Disk Space measuring and the ring chart |
| `Processes.swift`, `ProcessesView.swift` | Per-app memory and processor use, and its tab |
| `MemoryTips.swift` | Steps for making big apps use less memory |
| `Uninstall.swift`, `Startup.swift`, `AppsView.swift` | Finding an app's files, background helpers, and their screens |
| `Privacy.swift`, `PrivacyView.swift` | Who uses the camera and microphone, removing an app's access, and switching the camera off for every app |
| `History.swift`, `HistoryView.swift` | The minute-by-minute recorder, the rules for what happened, and the History tab |
| `Clipboard.swift`, `Shortcut.swift`, `ClipboardView.swift`, `ImageViewer.swift` | The clipboard history, taking over ⌘⇧V, the popup with its settings, and the image viewer |
| `Bluetooth.swift`, `KeepAwake.swift` | Device batteries and Keep awake |
| `Views.swift`, `MenuBar.swift`, `Onboarding.swift` | The window, Clean Up, the menu bar panel and the welcome screen |
| `Settings.swift`, `Theme.swift`, `Updates.swift` | The Settings page, the colour themes and shared button and scroll bar styles, and updates (Sparkle) |
| `App.swift` | App entry point |

## License

MIT. See [LICENSE](LICENSE). Updates use [Sparkle](https://github.com/sparkle-project/Sparkle), also MIT licensed; its licence ships inside the app.
