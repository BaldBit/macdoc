# MacDoc

A Mac app that shows how full your disk is, explains what can be cleaned, and cleans it with live progress. It also lives in the menu bar (drive icon with the free GB).

## Download

1. Download **MacDoc-x.y.z.zip** from the [latest release](https://github.com/BaldBit/macdoc/releases/latest) and double-click it.
2. Drag **MacDoc** into your Applications folder.
3. Open it. The app isn't notarised by Apple, so the first time macOS says it can't check it. Click **Done**, open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to MacDoc. (Or run `xattr -dr com.apple.quarantine "/Applications/MacDoc.app"` once.)
4. The welcome screen walks you through three steps: **Full Disk Access** (one switch, so macOS never pops up a request for each protected folder), **open at login**, and **automatic cleaning**. Each step ticks itself off when it's done.

Needs macOS 15 or later, on Apple silicon or Intel.

Updates keep Full Disk Access: every release is signed with the same certificate, so macOS recognises it as the same app. MacDoc was called Disk Helper until 1.0.2. If you used Disk Helper 1.0.0, remove it from the Full Disk Access list (select it, click −) and add MacDoc once.

## Build it yourself

```bash
./build.sh            # builds build/MacDoc.app (Apple silicon + Intel)
./build.sh --install  # also copies it to ~/Applications and opens it
```

Needs the Xcode command line tools. Releases are signed with the project's certificate (the `SIGNING_P12` and `SIGNING_PASSWORD` secrets); without it the build is signed ad hoc, and macOS asks for Full Disk Access again after every rebuild. `icon/make-icon.sh` redraws the app icon. To publish a release: on GitHub open **Actions → Release → Run workflow** and type the new version (for example `1.0.2`). It builds, tags and publishes it. Nothing else runs on GitHub.

Opening the app yourself shows the window; starting at login only puts the icon in the menu bar. Click the icon, then **Open MacDoc**, to bring the window back.

## Overview tab

The first tab is a live picture of the whole Mac, updated every 1.5 seconds:

- **Header**: the Mac's name, chip, macOS version, memory, time since restart, VPN and temperature, and **Keep awake** (also in the menu bar panel): while it's on, the Mac doesn't sleep and the screen stays on. It turns off when MacDoc quits.
- **Processor**: total load with a two-minute graph (point at it to read any moment) and a bar for each core.
- **Memory**: what it's made of (apps, macOS, compressed, cached files, free), how tight it is, and a graph.
- **Network**: download and upload speed with a graph.
- **Storage**: space used and free, disk read and write speed, and a button to Clean Up.
- **VPN**: every VPN set up on the Mac, with a switch to connect or disconnect each one.
- **Batteries**: this Mac's charge, time left, health and charge cycles, plus each connected Bluetooth device (mouse, keyboard, headphones) and its level. AirPods and Apple accessories report on their own; many other devices share their level only once you allow Bluetooth for MacDoc (asked once, on the welcome screen or with the Allow button). Devices report a percentage only, not time left.
- **Top apps**: the top five by processor or memory.
- **Checkup**: disk space, memory, swap, temperature and whether a restart is due, each green or orange.

## Clean Up tab

- **Disk ring**: free space, with tiles for space used, swap, days since restart and how much can be freed. A banner suggests a restart when swap passes 8 GB or the Mac has run 5+ days.
- **Cards**: one per cache, with its size, a safety badge and a checkbox. **What gets deleted** opens what is removed, what happens afterwards, and the exact folders, projects or devices involved.
- **Review & clean**: a confirmation sheet lists everything selected and its size before anything is deleted.
- **Cleaning screen**: each step is ticked off as it runs, with a progress bar, a live "freed so far" count from the disk itself, and a summary when it finishes.
- **Review yourself**: Downloads (its biggest files listed, each with Show in Finder and Move to Trash, after asking), Trash (with Empty Trash, after asking), iPhone backups, Xcode archives and Time Machine snapshots. MacDoc never deletes these on its own.
- **Recent activity**: the last things done.

## Cleanup items

Automatic and safe: Docker unused images and cache, app caches in `~/Library/Caches` (skipping macOS's own and any app that's open), Flutter build caches, Xcode build data and device files, unused pnpm packages, Homebrew old versions, uv and npm caches, Docker installer leftovers, old logs and broken Simulator devices.

Only when you choose: Dart and Flutter package downloads, Maven and Gradle downloads, and `node_modules` in idle projects.

## Disk Space tab

- **Where your disk space goes**: used + free = disk capacity, then one bar splitting the whole disk into your files, Applications, macOS, iPhone simulators, shared apps & tools, swap, other (or locked folders) and free space, each with its share. Point at a part, in the bar or below it, to light it up.
- **What's taking space**: fills in part by part while measuring (quick parts first, a faded "Still measuring" part shrinking as the rest land), then a ring chart that starts with the whole disk, split like the bar (click Your files, Applications or Shared apps & tools to go inside), then any folder. The inner ring is what's in it, the outer ring the biggest items inside each of those (the faded part is everything else). Hover for details, click to go inside, click the middle to go back. Folders macOS protects are shown locked until Full Disk Access is on; they are never opened, so there are no permission pop-ups.
- **Biggest files**: files and app copies over 100 MB that are really on this Mac, found with Spotlight. Each says what it is when it shouldn't simply be deleted (Docker's disk, app updater copies, files synced with the cloud).
- **Move to Trash** (after asking) is offered only for files outside `~/Library`; they can be put back from the Trash.

## Apps & Memory tab

A plain version of Activity Monitor. Every app's helper processes are added together, so each app is one row. It shows how much memory and processor each app uses (refreshed every 2 seconds), whether memory is fine, tight or overloaded, how busy the processor is, and swap. Each app has a Quit button, which asks first and lets the app ask to save your work.

**Free up memory** lists the apps holding the most memory, ticks the ones you haven't used for 30 minutes, and quits the ones you choose (each can still ask to save). It never clears memory without quitting apps, as "memory cleaners" do: on a Mac that only slows things down.

## Automatic cleaning

Every 30 minutes, if free space is under 20 GB, it cleans the items marked automatic (at most once a day). Docker is skipped if it isn't running, Flutter caches are only cleared in projects not built for 14 days, and `node_modules` is never cleaned automatically. It sends a notification if space stays low or a restart is due (at most once a day each).

Everything it does is written to `~/Library/Logs/MacDoc.log`.

## Files

- `Core.swift`: shell helpers, measuring, Docker and project helpers.
- `Items.swift`: the cleanup items (`items`) and the places to review yourself.
- `Processes.swift` and `ProcessesView.swift`: per-app memory and processor use, and its tab.
- `Model.swift`: thresholds (`autoCleanBelow`, `warnBelow`, `swapWarnGB`, `uptimeWarnDays`), scanning, the cleaning run and the schedule.
- `Views.swift`: the window, cards, confirmation, cleaning screen and menu bar panel.
- `App.swift`: app entry point.

Run `./build.sh` after editing.
