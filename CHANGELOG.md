# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10).

## [Unreleased]

## [1.21] - 2026-12-28
### Changed
- **Help in pages**, laid out like the other Home apps' Help: topic buttons along the top (Getting started, Finding tools, On each tile, Updates, Private tools once unlocked, More), a big page title, headings in the launcher's colour and bulleted or numbered lines. It's a bigger window (1100 x 880) that scrolls.
### Added
- `"HelpPages"` in a profile adds the launcher's own Help pages: a list of lines in the same format (`=== Page`, `## Heading`, `- bullet`, `1. step`). They go before the More page.

## [1.20] - 2026-12-26
### Changed
- Easier-to-see scrollbars in the light look: the scrollbar handle is now a darker shade, so it stands out from the window behind it. The dark look is unchanged.

## [1.19] - 2026-12-26
### Added
- **Newer version on GitHub (optional, off to start with).** An **Updates: Off** button next to View turns it on.
  While it's on, the launcher asks GitHub, at most once a day for each app, for the newest release of the app's
  GitHub repo, and when that's newer than the version on this PC the tile (or list row) shows a small
  **v1.xx available** badge; click it to open the release page. Handy on the PCs that got the Home tools from the kit.
- The repo comes from `GitHubRepo` or `Repo` in the app's `launcher.json` or `build.json` (`owner/repo` or a
  GitHub link), else from its git `origin`. On a PC without the `.git` folders (one set up from the kit) the profile's
  `GitHubOwner` plus the app's folder name is used, or the profile's `GitHubRepos` map (folder -> repo, `"-"` for none)
  for a folder named differently from its repo. Private tools never get one.
- Nothing personal is sent: a plain request with no account, token or cookie, and a User-Agent that is just the
  launcher's name. Private tools aren't checked, and private repos are skipped quietly. Each request gives up after
  15 seconds. If GitHub says there have been too many checks for now, the launcher stops and waits until GitHub's
  limit resets, and writes one line in `launcher.log`. The answers are kept in `update-check.json`; both files
  are beside `settings.json`.
- The check runs in the background, so the window never waits for it.
- Only launchers whose profile has `"UpdateCheck": true` show the button (the Home Launcher does), so a launcher of
  private tools, such as After Hours, never sends their repo names anywhere. `LAUNCHER_GITHUB_API` points the check at another address
  (the tests use a made-up GitHub on this PC).

## [1.18] - 2026-12-19
### Added
- **A loading popup at startup.** While the launcher reads its tools and builds its window, a small popup in the
  launcher's own colours shows its logo, name and version, a progress bar, and which app it is reading
  ("31 of 74 · Music Stats"). It closes as soon as the main window has drawn. `"LoadingPopup": false` in the profile
  turns it off.

### Changed
- The folder window's code is now compiled the first time a folder window opens, not at every start, so the
  launcher shows something about a quarter of a second sooner.

## [1.17] - 2026-12-13

### Changed
- Choosing a folder (Add folder, Compose folders...) now opens Windows' own Explorer-style folder window (Quick access, search, New folder and a Select Folder button) instead of the old "Browse For Folder" tree. It still opens on the folder already set, or the nearest one above it that still exists.

## [1.16] - 2026-12-02
### Added
- **Start an app that has no container yet.** `"ComposeFiles"` in `settings.json` lists compose files (or their
  folders) on this PC. When a web app has no Docker container at all, the *isn't running* message finds the service
  that uses its image in those files and offers **Start it**, which runs `docker compose up -d <service>` from the
  file's folder (so its `.env` is read), waits for the app to answer and opens it.
- **Compose folders...** in the toolbar (shown when a tool has an `Image`) edits that list: Add folder, Remove folder,
  and each row shows the compose file it found and its services, or that the folder isn't there.
- Without a matching compose file, the message says there's no container yet and how to start it.

## [1.15] - 2026-12-02
### Added
- **Web apps follow their Docker port.** With `"Image"` set for a web app on this PC (in its `launcher.json` or
  profile entry), Open asks Docker which port the app's container publishes and opens that, so a port changed in
  the compose file is picked up without touching the launcher. Containers made by Compose are found by name too.
- **Start it.** When the app's container is stopped, the *isn't running* message offers **Start it**, which starts
  the container, waits up to 30 seconds for the app to answer and then opens it.
- The message says when Docker itself isn't answering.

## [1.14] - 2026-12-02
### Added
- **Web apps are checked before they open.** Open asks the web app's address for a page first. If nothing
  answers (or a proxy says the app is unavailable), the launcher shows a message in its own look, such as
  *Music Stats isn't running*, with **Try again**, **Open anyway** and **Close**, instead of opening a browser
  tab that can't reach the page. `"CheckRunning": false` in a tool's `launcher.json` or profile entry skips the check.
- **Help** mentions the check.

## [1.13] - 2026-12-01
### Changed
- **Help** (Private tools, shown while unlocked) mentions the **Password...** button, which changes the password.

## [1.12] - 2026-11-25

### Added
- **Web addresses kept on this PC.** `"Urls"` in `settings.json` (tool folder name to address, such as
  `{ "Disk-Space-Over-Time": "http://192.168.1.20:3060" }`) opens a web tool at that address instead of
  the profile's, so an app running on a NAS needs no address in the profile or its repo.

## [1.11] - 2026-11-22

### Added
- **Unlock/Lock button.** With `PrivateLock` on, the header has an **Unlock** button that asks for the
  password, and turns into **Lock** while the private tools show. Ctrl+Shift+U still does the same.

## [1.10] - 2026-11-21

### Added
- **Section tabs.** With `"SectionTabs": true` in the profile, each section gets a tab along the
  top with its tool count, and only the chosen tab's tools show. The launcher remembers the tab.
  While you search, matches from every section show under their headings and each tab gives its
  number of matches (tabs with none are dimmed).
- **Window size from the profile.** `WindowWidth` and `WindowHeight` set the window's size (kept
  inside the screen), and a shorter window is centred top to bottom. Without them the window is
  1060 wide and the full height of the screen, as before.
- **Folding sections** (without tabs). Click a section's heading to fold it away, and again to open it. A small
  arrow shows which way it is, the heading keeps its tool count, and the launcher remembers the
  folded sections in `settings.json`.
- **List view.** A **View** button beside Tools folder... switches between the tiles and a compact
  list: one row per tool with its icon, name, version and description, and the same Open, Run as
  admin, Folder, Help and GitHub buttons. The choice is remembered.
- A tool's `launcher.json` `Target` counts as its chosen start file, so a tool that only runs from
  `Source\` (such as a console script) no longer shows the "No build in Builds\" note.

### Changed
- **Search opens folded sections.** While you search, every section that holds a match is shown
  open, folded or not; clearing the search folds them again.
- Help and the search tip say "section" rather than "category", and Help explains folding and the
  list view.

## [1.09] - 2026-11-20

### Fixed
- **Password dialog in the dark look.** The Unlock, Set a password and Change password box kept a
  white body and white password fields in the dark look. Its background, text and password fields
  now follow the look (Light, Dark or Auto) like the rest of the launcher, and the fields are
  rounded with a blue ring while you type.

## [1.08] - 2026-11-19

### Changed
- **Search box.** The search box is now a rounded field with a magnifier icon, a softer border that
  darkens on hover and a blue ring while you type, and a small **x** button to clear it (Esc still
  clears too). It follows the light and dark looks.

## [1.07] - 2026-11-19

### Changed
- **Slim scrollbar.** The tool list and the message box scroll with a thin rounded handle on a clear
  track, with no arrow buttons, instead of Windows' grey scrollbar. It widens a little while the
  pointer is over it and darkens on hover and drag. Its colours go through the same light-to-dark
  map, so it follows the dark look.

## [1.06] - 2026-11-19

### Added
- **Dark look.** A **Look** button in the header cycles **Light** (the profile's colours, the
  default), **Dark** and **Auto** (the same as Windows), saved as `Theme` in the launcher's
  `settings.json` and used the next time it starts. In the dark look every window's colours pass
  through one light-to-dark map (`Convert-LauncherColour`): tiles, bars, buttons, search box,
  message and password boxes, with a dark title bar. The profile's accent header and highlight
  stay; tool names and headings use a lighter mix of the accent. A profile can set
  `Theme.DarkBackground`.
- **Help.** A **Help** button (or F1) explains starting and finding tools, the tile buttons, the
  tools folder, the look and the keys. Private tools are only explained while they're unlocked.

## [1.05] - 2026-11-19

### Changed
- **Messages and questions in the launcher's own look.** The warning box, the "still running
  from the vault" question and the About box now open in a launcher window instead of
  Windows' plain grey message box: an accent-coloured header band (the profile's
  `Theme.Accent`) with a coloured badge and a heading, the message on the profile's
  `Theme.Background`, and the same rounded buttons as the password boxes. The text can be
  selected and copied.
- The vault question has plainly named buttons, **Lock the vault** or **Leave it unlocked**,
  instead of Yes and No. The safe button has the focus, Enter presses the main one and Esc
  or the X leaves the vault unlocked.

### Added
- `Show-LauncherMessage` (owner, text, kind, buttons, heading and theme colours; returns the
  button pressed) and `Get-LauncherDialogStyles`, the shared button styles now used by both
  the password and message boxes.
- `Start-Launcher -AppNote`: an optional line for the About box, such as what's new.

## [1.04] - 2026-11-16

### Changed
- **Nicer password dialog buttons.** The Unlock, Set a password and Change password
  dialogs' **OK** and **Cancel** buttons now use the launcher's own button look: rounded
  corners, a little taller and wider, OK in the accent colour with semibold text, Cancel as
  a quiet white button. Both darken or highlight on hover, press in when clicked and show
  a clear focus outline when tabbed to. Enter is still OK and Esc Cancel.
- `Show-LauncherPasswordDialog` takes `-AccentText` (default white) so OK's text follows
  the profile's `Theme.AccentText`.

## [1.03] - 2026-11-15

### Added
- **Script tools with no exe.** A tool whose `Build.cmd` makes `<App Name> v<x.yy>\` release
  folders and a `Builds\<App Name>.lnk` shortcut (as Homelab does) is found without a
  `Target` in `launcher.json`. The shortcut wins over any old exe left in `Builds\`, and the
  tile's build version comes from the newest release folder.
- `.lnk` targets start as shortcuts: **Run as admin** works on them, and `RequireAdmin`
  tools show "needs admin".

### Changed
- The missing-build note says "No build in Builds\" instead of "No exe in Builds\".
## [1.02] - 2026-11-12

### Added
- **Exit** button in the header, next to **About**. It closes the launcher the same way
  as the window's X, so private tools and the vault are still locked on the way out.

## [1.01] - 2026-11-11
Ready for the Home Launcher.

### Added
- **Private-tool lock.** With the profile's `PrivateLock` on, Ctrl+Shift+U asks for the
  launcher password (set on first use) and shows the private tools; **Lock**, the same
  keys, `IdleLockMinutes` without use (default 10) or closing the window hides them
  again. **Password...** changes it. Only a salted PBKDF2-SHA256 hash is kept, in
  `settings.json`. While locked nothing hints that private tools exist.
- `PrivateRoots` in the profile (e.g. `..\Private`): every tool found there is private,
  so new private tools need no flag. They are only scanned once unlocked.
- `PrivateCategory` (default "Private"): the group private tools go in unless they have
  their own category.
- **Vault**: with `Vault.Image` and `Vault.MountPath` in the profile, unlocking also
  attaches the BitLocker VHDX and unlocks it with the same password, and locking locks
  and detaches it. Both run in an elevated PowerShell (UAC prompt). The vault is left
  unlocked, with a message, while a tool is still running from it.
- Icon fallback: `Source\assets\<Folder>.png` (or `.ico`) when no icon is named, so
  the Docker apps get their own icons.

### Changed
- Home only: the README example, comments and notes now use the Home Launcher
  (`profile.home.json`, `E:\Created\Home\Home-Launcher`). README headings use the
  Home house-style emoji.
- `"Private": true` is now also read from a tool's `build.json`.
- The window opens the full height of the screen (above the taskbar), 1060 wide and
  centred, so all the tiles show without scrolling. It was capped at 880 high.
- `Resolve-LauncherRoots` takes `-Key` to resolve other path lists, and the new
  `Resolve-LauncherPath` resolves a single profile path.

## [1.00] - 2026-11-10
First release.

### Added
- **Discovery** of tools from the house-style folder layout: every `<Project>\` folder
  under the profile's root(s) with a `Builds\`, `Source\` or `launcher.json`. Folders
  starting with `_` or `.` and the profile's `Exclude` list are skipped.
- Reads each tool's name, icon, type and admin flag from `Source\build.json`, its
  version and date from `Source\CHANGELOG.md`, its tagline from `Source\README.md`, its
  help guide from `Source\docs\` and its GitHub link from `Source\.git\config`. Per-tool
  defaults can sit in the profile, and an optional `launcher.json` overrides anything.
- Picks the highest-versioned `<App Name> v<x.yy>.exe` (or `.html`) in `Builds\`, falling
  back to the main script in `Source\src\`.
- Starts exes, PowerShell scripts, Python scripts, batch files, web pages and web-app URLs,
  with **Run as admin** and a quiet message if the UAC prompt is cancelled.
- PowerShell/WPF window: tiles grouped by category, search, quick links (folder, help,
  GitHub), status bar, About box, keyboard shortcuts, colours and logo from the profile.
- Settings (a chosen tools folder) in `%APPDATA%\<launcher name>\settings.json`.
- Private tools (`"Private": true`) are never shown while the profile's `PrivateLock` is
  off. The unlock itself comes with the Home Launcher.
- `tests\Invoke-EngineTests.ps1` checks discovery against a made-up tools folder.
