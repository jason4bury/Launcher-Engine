<p align="center">
  <img src="assets/Launcher-Engine.png" alt="Launcher Engine icon" width="128">
</p>

# Launcher Engine

The shared code behind the Home Launcher: finds tools from the folder layout and shows them as tiles you can search and start.

![Version](https://img.shields.io/badge/version-v1.19-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Launcher-Engine)

## ✨ Features

One PowerShell/WPF codebase, so a fix or feature lands in every launcher at once. Each launcher is a thin wrapper that calls the engine with its own profile file; the engine holds no names, paths or branding of its own.

- **Discovery** from the house-style layout: every `<Project>\` folder under the profile's root(s) that has `Builds\`, `Source\` or a `launcher.json`. Folders starting with `_` or `.` are skipped.
- Reads each tool's own files, with no internet lookups (unless the optional update check below is turned on):

  | From | It reads |
  | --- | --- |
  | `Source\build.json` | `AppName`, `Icon`, `Type` (`html`), `RequireAdmin` / `Ps2exe.RequireAdmin`, `Private`, `Repo` / `GitHubRepo` |
  | `Source\assets\` | `<Folder>.png` / `.ico` as the icon when none is named |
  | `Source\CHANGELOG.md` | Version and date of the newest released entry |
  | `Source\README.md` | The one-line tagline under the title |
  | `Source\docs\` | A help guide (`*Help*` / `*Guide*` `.pdf` or `.html`) |
  | `Source\.git\config` | The `origin` remote, turned into a web link |
  | `Builds\` | `<App Name>.lnk` (a script release made by `Build.cmd`), else the highest `<App Name> v<x.yy>.exe` (or `.html`) |

- Falls back to the main script in `Source\src\` (`build.json`'s `EntryScript`, or `<Folder>.ps1` / `.py` / `.html`) when there's no build.
- Starts exes, script-release shortcuts (`.lnk`), PowerShell and Python scripts, batch files, web pages and web-app URLs, with **Run as admin**.
- **Checks a web app is running** before opening it: if its address doesn't answer (or a proxy says it's unavailable), a message in the launcher's look says so, with **Try again** and **Open anyway**, instead of a browser tab that can't reach the page.
- **Follows Docker ports**: give a web app on this PC its image (`"Image": "someone/web-app"`) and the launcher asks Docker which port its container publishes when you open it, so changing the port in your compose file needs no launcher change. A stopped container can be started from the message with **Start it**, and so can an app with no container yet when its compose folder is added with **Compose folders...** (shown when a tool has an `Image`).
- **Newer version on GitHub** (optional, off by default): the **Updates: Off / On** button turns it on (settings `UpdateCheck`). While on, each public app's GitHub repo (`GitHubRepo` or `Repo` in its `launcher.json` / `build.json`, as `owner/repo` or a GitHub link, else its git `origin`, else the profile's `GitHubRepos` map or `GitHubOwner` + the folder name, for PCs without the `.git` folders) is asked for its latest release at most once a day, with a 15 s time limit per request, and a newer one than the installed build puts a small **v1.xx available** badge on the tile that opens the release page. Plain unauthenticated GETs with a generic User-Agent (the launcher's name): no token, cookie or PC details. Private tools aren't checked; private repos (404) are skipped quietly; GitHub's hourly limit (403) stops the round until it resets, with a line in `launcher.log`. Answers are kept in `update-check.json` beside `settings.json`. `LAUNCHER_GITHUB_API` points it at another API address (the tests use a stand-in server on this PC). Only launchers whose profile has `"UpdateCheck": true` show the button, so a launcher of private tools never sends their repo names anywhere.
- **Loading popup**: while the launcher starts, a small popup in its colours shows a progress bar and which app it is reading, then closes when the window appears.
- The window: tools grouped in sections, shown as tabs (`SectionTabs`) or as headings that fold away (remembered), tiles or a compact list (the View button), search that opens folded sections holding a match, quick links (folder, help, GitHub), status bar, About and Exit buttons, keyboard shortcuts, and colours, logo and titles from the profile.
- **Private-tool lock**: private tools (anything under the profile's `PrivateRoots`, or flagged `"Private": true`) stay hidden until **Unlock** (or Ctrl+Shift+U) and the launcher password. The same button, now **Lock**, the same keys, idle time or closing the window hides them again. Only a salted PBKDF2-SHA256 hash of the password is kept.
- **Vault**: if the profile names a BitLocker VHDX, unlocking also attaches and unlocks it with the same password (UAC prompt), and locking locks and detaches it, unless a tool is still running from it.

## 📋 Requirements

- Windows 10 or 11 with Windows PowerShell 5.1 or PowerShell 7, on an STA thread (`powershell.exe -STA`, or ps2exe `-STA`).

## 📦 Installation

Clone into `E:\Created\_shared\Launcher-Engine\Source\`. Launchers find it there from their own `Source\src\` folder, and their build scripts paste it into the exe, so nothing needs installing on the PCs that run a launcher.

## 🚀 Usage

A wrapper dot-sources the engine and calls `Start-Launcher`:

```powershell
. 'E:\Created\_shared\Launcher-Engine\Source\src\Launcher-Engine.ps1'
$launcherProfile = Get-Content .\profile.home.json -Raw | ConvertFrom-Json
Start-Launcher -LauncherProfile $launcherProfile -LauncherHome 'E:\Created\Home\Home-Launcher' `
    -AppName 'Home Launcher' -AppVersion '1.00' -AppDate '2026-11-11' `
    -AppCopyright 'Copyright (c) 2026 Jason Rhodes' -AssetPath '.\assets'
```

| Parameter | Is |
| --- | --- |
| `LauncherProfile` | The parsed profile (see Configuration) |
| `LauncherHome` | The launcher's project folder; relative `Roots` start here |
| `AppName`, `AppVersion`, `AppDate`, `AppCopyright` | Shown in the title bar and About box; `AppName` also names the settings folder |
| `Assets` | Images embedded by a build, as `@{ 'file.png' = '<base64>' }` |
| `AssetPath` | Folder to load the profile's `Logo` and `Icon` from when not embedded |

The discovery functions (`Get-LauncherTools`, `Get-LauncherTool`, `Resolve-LauncherRoots`, `Invoke-LauncherTool`) and the lock helpers (`New-LauncherPasswordHash`, `Test-LauncherPassword`, `Invoke-LauncherVault`) can be used on their own, without a window.

### Tests

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-EngineTests.ps1
```

Builds a made-up tools folder in `%TEMP%`, checks what discovery finds (including private roots and web apps), the password hashing and the update check against a made-up GitHub on this PC (newer, same, private, rate-limited, no answer, once a day; never the real GitHub), and deletes it again. The vault itself needs a real VHDX, so it is only checked to do nothing when there isn't one.

## ⚙️ Configuration

**Profile** (`profile.<side>.json`, kept in each launcher's repo):

| Setting | Does |
| --- | --- |
| `Name`, `Title`, `Subtitle` | Window and header text |
| `Roots` | Folders to scan: absolute, `%ENV%` or relative to `LauncherHome` |
| `Logo`, `Icon` | Header and window images (file names) |
| `Theme.Accent`, `AccentText`, `Highlight`, `Background` | Colours, `#RRGGBB` |
| `Categories`, `DefaultCategory` | Category order, and the category for tools without one |
| `SectionTabs` | `true` shows one tab per category instead of headings down the page |
| `WindowWidth`, `WindowHeight` | Window size (default 1060 wide, full screen height) |
| `LoadingPopup` | `false` turns off the loading popup shown while the launcher starts (on by default) |
| `GitHubOwner`, `GitHubRepos` | For the update check on a PC without the tools' `.git` folders: an app with no repo of its own is taken to be `<GitHubOwner>/<folder name>`, unless `GitHubRepos` maps its folder to another repo (`"Folder": "Repo"` or `"owner/repo"`; `"-"` = no public repo). Private tools never get one |
| `UpdateCheck` | `true` shows the **Updates** button (newer version on GitHub, still off on each PC until pressed). Leave it out for a launcher of private tools |
| `Exclude` | Folder names to skip |
| `Tools` | Per-tool defaults by folder name (any `launcher.json` setting) |
| `PrivateLock` | `true` turns on the private-tool lock (the Unlock/Lock button and Ctrl+Shift+U) |
| `PrivateRoots` | Folders whose tools are all private, scanned only when unlocked (e.g. `..\Private`) |
| `PrivateCategory` | Group for private tools without a category (default `Private`) |
| `IdleLockMinutes` | Hide private tools again after this long without use (default 10, `0` = only on close) |
| `Vault.Image`, `Vault.MountPath` | The BitLocker VHDX and the folder it mounts at, unlocked with the same password |

**launcher.json** (optional, in a tool's project folder or `Source\`): `Name`, `Category`, `Description`, `Icon`, `Help`, `Repo`, `GitHubRepo` (`owner/repo` for the update check), `RequireAdmin`, `Private`, `Hidden`, `Target` (relative to the project folder), `RunMode` (`exe`, `shortcut`, `powershell`, `python`, `cmd`, `html`, `url`), `Url`, `Image` (a web app's Docker image, to follow its container's port on this PC) and `CheckRunning` (`false` opens a web app without checking it answers first). It wins over the profile, which wins over `build.json`.

**Settings** are saved in `%APPDATA%\<AppName>\settings.json`: `Roots`, when a folder is chosen with **Tools folder...**, `PrivatePassword` (salt and hash only), and `Urls`, which you add yourself to open a web tool at an address on this PC only: `"Urls": { "<tool folder>": "http://192.168.1.20:3060" }` (handy for a web app that runs on a NAS, as the address then never goes in the profile or a repo), and `ComposeFiles`, set with **Compose folders...** (Add folder, Remove folder; each row shows the compose file and its services): compose files or their folders on this PC, such as `"ComposeFiles": [ "D:\\Docker" ]`. When a web app has no container yet, **Start it** runs `docker compose up -d <service>` for the service that uses its image, from that file's folder so its `.env` is read. `UpdateCheck` (`true` while **Updates: On**; off by default). Delete `PrivatePassword` from the file to set a new password on the next unlock. The vault helper runs from `%LOCALAPPDATA%\<AppName>\vault\`.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

MIT, see [LICENSE](LICENSE). Copyright (c) 2026 Jason Rhodes.
