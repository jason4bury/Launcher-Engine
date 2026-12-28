<#
.SYNOPSIS
    Launcher Engine - the shared code behind the Home Launcher.

.DESCRIPTION
    Finds every tool under the launcher's root folder(s) by the house-style
    folder layout (<Project>\Source\ and <Project>\Builds\), reads each one's
    name, icon, version and date from its own files, and shows them as tiles
    in a PowerShell/WPF window with a search box and quick links.

    This file only defines functions; nothing runs when it is dot-sourced.
    A launcher wrapper (e.g. Home-Launcher.ps1) dot-sources it and calls
    Start-Launcher with its profile. Build scripts paste this file into the
    wrapper so the exe is self-contained.

    For each project folder it reads, in this order (later wins):
      1. Source\build.json         AppName, Icon, Type, RequireAdmin
      2. the profile's Tools entry  per-tool defaults kept in the profile
      3. launcher.json              in the project folder or in Source\
    plus Source\CHANGELOG.md (version and date), Source\README.md (tagline)
    and Source\.git\config (repo link). Nothing is fetched from the internet,
    unless the optional "newer version on GitHub" check is turned on (a profile
    with "UpdateCheck": true shows an Updates button; it stays off on each PC
    until pressed, settings "UpdateCheck"): then each public app's latest GitHub
    release is asked for at most once a day (see Invoke-LauncherUpdateCheck).

    Private tools (the profile's PrivateRoots, e.g. E:\Created\Private\, or any
    tool flagged "Private": true) stay hidden until they are unlocked with
    the launcher password (the Unlock button or Ctrl+Shift+U). If the profile names a Vault, the
    same password also attaches and unlocks the BitLocker VHDX that holds
    them, and locking (button, idle time or closing) locks it again.

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:EngineVersion below and CHANGELOG.md
    Works in Windows PowerShell 5.1 and PowerShell 7 (Windows), STA thread.
#>

#Requires -Version 5.1

$script:EngineName    = 'Launcher Engine'
$script:EngineVersion = '1.21'
$script:EngineDate    = '2026-12-26'

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
#
#  In the launcher the block sits inside Initialize-LauncherFolderDialog, called
#  just before a folder window opens, so it isn't compiled at every start (that
#  took about a quarter of a second before anything showed).
# ---------------------------------------------------------------------------
function Initialize-LauncherFolderDialog {
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}
}


# ===========================================================================
#  Small helpers
# ===========================================================================

function Read-LauncherJson {
    <# Reads a JSON file. Returns $null (and writes a warning to the
       verbose stream) if it is missing or can't be parsed. #>
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch {
        Write-Verbose "Couldn't read ${Path}: $($_.Exception.Message)"
        return $null
    }
}

function Get-LauncherValue {
    <# Returns the first non-empty value found on any of the objects, trying
       each name in turn. Names may be dotted ("Ps2exe.RequireAdmin").
       Objects later in the list win, so pass them lowest priority first. #>
    param([object[]]$Objects, [string[]]$Names)
    $found = $null
    foreach ($obj in $Objects) {
        if ($null -eq $obj) { continue }
        foreach ($name in $Names) {
            $value = $obj
            foreach ($part in $name.Split('.')) {
                if ($null -eq $value) { break }
                if ($value -is [System.Collections.IDictionary]) {
                    $value = $value[$part]
                } else {
                    $prop = $value.PSObject.Properties[$part]
                    $value = if ($prop) { $prop.Value } else { $null }
                }
            }
            if ($null -ne $value -and "$value" -ne '') { $found = $value; break }
        }
    }
    return $found
}

function ConvertTo-LauncherBool {
    param([object]$Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return $Value }
    return ("$Value" -match '^(true|yes|1)$')
}

function ConvertTo-LauncherVersion {
    <# "1.02" -> [version]1.2 so that 1.10 sorts above 1.09. #>
    param([string]$Text)
    if ($Text -match '(\d+)\.(\d+)') {
        return [version]::new([int]$Matches[1], [int]$Matches[2])
    }
    return $null
}

function Get-ChangelogRelease {
    <# Newest released entry in a Keep a Changelog file:
       "## [1.02] - 2026-11-01" -> @{ Version = '1.02'; Date = '2026-11-01' }.
       [Unreleased] is skipped. #>
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        if ($line -match '^\s*##\s*\[?v?(\d+\.\d+)\]?\s*(?:-|\u2013)?\s*(\d{4}-\d{2}-\d{2})?') {
            return @{ Version = $Matches[1]; Date = $Matches[2] }
        }
    }
    return $null
}

function Get-ReadmeTagline {
    <# The first plain paragraph under the README's H1: the house-style
       one-line tagline. Markdown emphasis and links are stripped. #>
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $afterTitle = $false
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        $t = $line.Trim()
        if (-not $afterTitle) {
            if ($t -match '^#\s+\S') { $afterTitle = $true }
            continue
        }
        if ($t -eq '') { continue }
        if ($t -match '^(#|!\[|<|\||```|>|\[!\[)') {
            if ($t -match '^#') { break }   # reached the first section
            continue                        # badges, images, HTML
        }
        $t = $t -replace '\[([^\]]+)\]\([^)]*\)', '$1'
        $t = $t -replace '\*\*|__|`', ''
        return $t
    }
    return $null
}

function Get-GitRemoteUrl {
    <# Reads origin's URL from <repo>\.git\config and returns it as an
       https web link (no network access). #>
    param([string]$RepoPath)
    $config = Join-Path $RepoPath '.git\config'
    if (-not (Test-Path -LiteralPath $config -PathType Leaf)) { return $null }
    $inOrigin = $false
    foreach ($line in (Get-Content -LiteralPath $config)) {
        $t = $line.Trim()
        if ($t -match '^\[') { $inOrigin = ($t -match '^\[remote\s+"origin"\]') ; continue }
        if ($inOrigin -and $t -match '^url\s*=\s*(.+)$') {
            $url = $Matches[1].Trim()
            if ($url -match '^git@([^:]+):(.+)$') { $url = "https://$($Matches[1])/$($Matches[2])" }
            $url = $url -replace '^ssh://git@', 'https://'
            $url = $url -replace '^(https?://)[^/@]+@', '$1'   # drop any user/token
            $url = $url -replace '\.git$', ''
            if ($url -match '^https?://') { return $url }
            return $null
        }
    }
    return $null
}

function Get-LauncherRunMode {
    param([string]$Path)
    switch -Regex ([IO.Path]::GetExtension($Path).ToLowerInvariant()) {
        '^\.exe$'        { return 'exe' }
        '^\.lnk$'        { return 'shortcut' }
        '^\.ps1$'        { return 'powershell' }
        '^\.pyw?$'       { return 'python' }
        '^\.(cmd|bat)$'  { return 'cmd' }
        '^\.html?$'      { return 'html' }
        default          { return 'file' }
    }
}

function Find-NewestBuild {
    <# The highest-versioned "<AppName> v<x.yy>.<ext>" in Builds\. Falls
       back to any versioned file, then to the newest file. #>
    param([string]$BuildsPath, [string]$AppName, [string]$Extension)
    if (-not (Test-Path -LiteralPath $BuildsPath -PathType Container)) { return $null }
    $files = @(Get-ChildItem -LiteralPath $BuildsPath -File -Filter "*$Extension" -ErrorAction SilentlyContinue)
    if ($files.Count -eq 0) { return $null }

    $scored = foreach ($f in $files) {
        $base = [IO.Path]::GetFileNameWithoutExtension($f.Name)
        $ver  = $null
        if ($base -match '\sv?(\d+\.\d+)$') { $ver = ConvertTo-LauncherVersion $Matches[1] }
        $named = [bool]($AppName -and $base -like "$AppName v*")
        [pscustomobject]@{ File = $f; Version = $ver; Named = $named }
    }
    $pick = @($scored | Where-Object { $_.Named -and $_.Version } | Sort-Object Version -Descending)
    if ($pick.Count -eq 0) { $pick = @($scored | Where-Object { $_.Version } | Sort-Object Version -Descending) }
    if ($pick.Count -eq 0) { $pick = @($scored | Sort-Object { $_.File.LastWriteTime } -Descending) }
    return $pick[0].File.FullName
}

function Find-ReleaseShortcut {
    <# A script tool with no exe: Build.cmd makes "<AppName> v<x.yy>\" release
       folders in Builds\ and points Builds\<AppName>.lnk at the newest one.
       Returns @{ Path; Version } or $null. #>
    param([string]$BuildsPath, [string]$AppName)
    if (-not $AppName -or -not (Test-Path -LiteralPath $BuildsPath -PathType Container)) { return $null }
    $lnk = Join-Path $BuildsPath "$AppName.lnk"
    if (-not (Test-Path -LiteralPath $lnk -PathType Leaf)) { return $null }
    $versions = foreach ($d in @(Get-ChildItem -LiteralPath $BuildsPath -Directory -ErrorAction SilentlyContinue)) {
        if ($d.Name -like "$AppName v*" -and $d.Name -match '\sv(\d+\.\d+)$') {
            [pscustomobject]@{ Text = $Matches[1]; Version = ConvertTo-LauncherVersion $Matches[1] }
        }
    }
    $newest = @($versions | Where-Object { $_.Version } | Sort-Object Version -Descending) | Select-Object -First 1
    return @{ Path = $lnk; Version = $(if ($newest) { $newest.Text } else { $null }) }
}

# ===========================================================================
#  Discovery
# ===========================================================================

function Get-LauncherTool {
    <# Reads one project folder. Returns $null if it isn't a tool. #>
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [object]$ProfileEntry,
        [switch]$PrivateRoot
    )
    $folder     = Split-Path -Leaf $ProjectPath
    $sourcePath = Join-Path $ProjectPath 'Source'
    $buildsPath = Join-Path $ProjectPath 'Builds'

    $launcherJsonPath = @(
        (Join-Path $ProjectPath 'launcher.json'),
        (Join-Path $sourcePath 'launcher.json')
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

    $hasLayout = (Test-Path -LiteralPath $sourcePath -PathType Container) -or
                 (Test-Path -LiteralPath $buildsPath -PathType Container) -or $launcherJsonPath
    if (-not $hasLayout) { return $null }

    $build    = Read-LauncherJson (Join-Path $sourcePath 'build.json')
    $launcher = if ($launcherJsonPath) { Read-LauncherJson $launcherJsonPath } else { $null }
    $layers   = @($build, $ProfileEntry, $launcher)

    $name = Get-LauncherValue $layers @('Name', 'DisplayName', 'AppName')
    if (-not $name) { $name = $folder -replace '-', ' ' }

    $tool = [ordered]@{
        Name         = [string]$name
        Folder       = $folder
        ProjectPath  = $ProjectPath
        SourcePath   = $sourcePath
        Category     = [string](Get-LauncherValue @($ProfileEntry, $launcher) @('Category'))
        Description  = [string](Get-LauncherValue @($ProfileEntry, $launcher) @('Description'))
        Version      = $null
        Date         = $null
        BuildVersion = $null
        Target       = $null
        Mode         = $null
        RequireAdmin = ConvertTo-LauncherBool (Get-LauncherValue $layers @('RequireAdmin', 'Ps2exe.RequireAdmin'))
        Private      = ($PrivateRoot -or (ConvertTo-LauncherBool (Get-LauncherValue $layers @('Private'))))
        Hidden       = ConvertTo-LauncherBool (Get-LauncherValue @($ProfileEntry, $launcher) @('Hidden'))
        CheckRunning = ([string](Get-LauncherValue @($ProfileEntry, $launcher) @('CheckRunning')) -ne 'false')
        Image        = [string](Get-LauncherValue @($ProfileEntry, $launcher) @('Image', 'DockerImage'))
        IconPath     = $null
        HelpPath     = $null
        RepoUrl      = $null
        GitHubRepo   = $null
        ReadmePath   = $null
        Warning      = $null
        TargetSet    = $false
    }

    # --- Version and date from the CHANGELOG ---
    $release = Get-ChangelogRelease (Join-Path $sourcePath 'CHANGELOG.md')
    if ($release) { $tool.Version = $release.Version; $tool.Date = $release.Date }

    # --- What to start ---
    $runMode = [string](Get-LauncherValue @($launcher) @('RunMode'))
    $url     = [string](Get-LauncherValue @($ProfileEntry, $launcher) @('Url'))
    $target  = [string](Get-LauncherValue @($ProfileEntry, $launcher) @('Target'))
    $type    = [string](Get-LauncherValue $layers @('Type'))

    if ($runMode -eq 'url' -or ($url -and -not $target)) {
        $tool.Mode = 'url'; $tool.Target = $url
    } else {
        if ($target) {
            $tool.TargetSet = $true
            $candidate = if ([IO.Path]::IsPathRooted($target)) { $target } else { Join-Path $ProjectPath $target }
            if (Test-Path -LiteralPath $candidate) { $tool.Target = (Resolve-Path -LiteralPath $candidate).ProviderPath }
            else { $tool.Warning = "Target not found: $target" }
        }
        if (-not $tool.Target -and -not $tool.Warning -and -not $runMode -and $type -notmatch '^html?$') {
            # Script release with a shortcut (no exe) - checked before exes, so an old
            # exe left in Builds\ doesn't win over the newer script release.
            $release = Find-ReleaseShortcut -BuildsPath $buildsPath -AppName $tool.Name
            if ($release) { $tool.Target = $release.Path; $tool.BuildVersion = $release.Version }
        }
        if (-not $tool.Target -and -not $tool.Warning) {
            $ext = if ($type -match '^html?$') { '.html' } elseif ($runMode -eq 'python') { '.py' } else { '.exe' }
            $tool.Target = Find-NewestBuild -BuildsPath $buildsPath -AppName $tool.Name -Extension $ext
        }
        if (-not $tool.Target -and -not $tool.Warning) {
            # No build yet: fall back to the main script in Source\
            $entry = [string](Get-LauncherValue @($build) @('EntryScript'))
            $candidates = @()
            if ($entry) { $candidates += (Join-Path $sourcePath $entry) }
            foreach ($e in '.ps1', '.py', '.html') { $candidates += (Join-Path $sourcePath "src\$folder$e") }
            $tool.Target = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
            if (-not $tool.Target) {
                $tool.Warning = 'No build in Builds\ and no main script in Source\src\.'
            }
        }
        if ($tool.Target) {
            $tool.Mode = if ($runMode -and $runMode -ne 'exe') { $runMode } else { Get-LauncherRunMode $tool.Target }
            $base = [IO.Path]::GetFileNameWithoutExtension($tool.Target)
            if (-not $tool.BuildVersion -and $base -match '\sv?(\d+\.\d+)$') { $tool.BuildVersion = $Matches[1] }
        }
    }
    if (-not $tool.Version -and $tool.BuildVersion) { $tool.Version = $tool.BuildVersion }

    # --- Icon: launcher.json, else build.json's icon (a .png of the same name if there is one) ---
    $icon = [string](Get-LauncherValue $layers @('Icon'))
    if ($icon) {
        $iconPath = $null
        foreach ($base in @($ProjectPath, $sourcePath)) {
            $p = if ([IO.Path]::IsPathRooted($icon)) { $icon } else { Join-Path $base $icon }
            if (Test-Path -LiteralPath $p -PathType Leaf) { $iconPath = $p; break }
        }
        if ($iconPath -and $iconPath -match '\.ico$') {
            $png = [IO.Path]::ChangeExtension($iconPath, '.png')
            if (Test-Path -LiteralPath $png -PathType Leaf) { $iconPath = $png }
        }
        $tool.IconPath = $iconPath
    }
    if (-not $tool.IconPath) {
        # No icon named anywhere: use assets\<Folder>.png (or .ico) if the
        # tool has one, as the Docker apps do.
        $tool.IconPath = @('.png', '.ico') | ForEach-Object { Join-Path $sourcePath "assets\$folder$_" } |
                         Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    }

    # --- README tagline, help guide, repo link ---
    $readme = Join-Path $sourcePath 'README.md'
    if (Test-Path -LiteralPath $readme -PathType Leaf) { $tool.ReadmePath = $readme }
    if (-not $tool.Description -and $tool.ReadmePath) { $tool.Description = Get-ReadmeTagline $readme }

    $help = [string](Get-LauncherValue @($ProfileEntry, $launcher) @('Help'))
    if ($help) {
        $p = if ($help -match '^https?://' -or [IO.Path]::IsPathRooted($help)) { $help } else { Join-Path $ProjectPath $help }
        if ($help -match '^https?://' -or (Test-Path -LiteralPath $p)) { $tool.HelpPath = $p }
    }
    if (-not $tool.HelpPath) {
        $docs = Join-Path $sourcePath 'docs'
        if (Test-Path -LiteralPath $docs -PathType Container) {
            $guide = @(Get-ChildItem -LiteralPath $docs -File -ErrorAction SilentlyContinue |
                       Where-Object { $_.Name -match 'help|guide' -and $_.Extension -match '^\.(pdf|html?)$' } |
                       Sort-Object { if ($_.Extension -eq '.pdf') { 0 } else { 1 } }, Name)
            if ($guide.Count -gt 0) { $tool.HelpPath = $guide[0].FullName }
        }
    }

    $repo = [string](Get-LauncherValue @($ProfileEntry, $launcher) @('Repo', 'RepoUrl'))
    $tool.RepoUrl = if ($repo) { $repo } else { Get-GitRemoteUrl $sourcePath }

    # GitHub "owner/repo" for the optional newer-version check: "GitHubRepo" or "Repo"
    # in launcher.json / build.json, else the repo link above (its git origin).
    $tool.GitHubRepo = Get-LauncherGitHubRepo ([string](Get-LauncherValue $layers @('GitHubRepo', 'Repo', 'RepoUrl')))
    if (-not $tool.GitHubRepo) { $tool.GitHubRepo = Get-LauncherGitHubRepo $tool.RepoUrl }
    if (-not $tool.RepoUrl -and $tool.GitHubRepo) { $tool.RepoUrl = "https://github.com/$($tool.GitHubRepo)" }

    return [pscustomobject]$tool
}

function Get-LauncherTools {
    <# Every tool under the root folders, sorted by category then name.
       Folders starting with _ or . and the profile's Exclude list are
       skipped. Private tools (flagged "Private", or anything under
       PrivateRoots) are only returned with -IncludePrivate, and never when
       the profile has PrivateLock turned off. Private tools without a
       category go under the profile's PrivateCategory ("Private").
       UrlOverrides (settings.json "Urls", tool folder name -> address) sets
       a web tool's address on this PC only, such as a web app that runs on
       a NAS, so the address never has to go in the profile or a repo. #>
    param(
        [Parameter(Mandatory)][object]$LauncherProfile,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Roots,
        [string[]]$PrivateRoots = @(),
        [switch]$IncludePrivate,
        [object]$UrlOverrides
    )
    $exclude = @(Get-LauncherValue @($LauncherProfile) @('Exclude')) | Where-Object { $_ }
    $entries = Get-LauncherValue @($LauncherProfile) @('Tools')
    $allowPrivate = $IncludePrivate -and (ConvertTo-LauncherBool (Get-LauncherValue @($LauncherProfile) @('PrivateLock')))
    $privateCategory = [string](Get-LauncherValue @($LauncherProfile) @('PrivateCategory'))
    if (-not $privateCategory) { $privateCategory = 'Private' }

    # Each root once, with a flag saying whether everything in it is private.
    $scanList = New-Object System.Collections.Generic.List[object]
    foreach ($r in $Roots) { if ($r) { $scanList.Add(@{ Path = $r; Private = $false }) } }
    if ($allowPrivate) {
        foreach ($r in $PrivateRoots) { if ($r) { $scanList.Add(@{ Path = $r; Private = $true }) } }
    }

    # Every folder to read first, so the loading popup can count them off.
    $folders = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($item in $scanList) {
        $root = $item.Path
        if (-not (Test-Path -LiteralPath $root -PathType Container -ErrorAction SilentlyContinue)) { continue }
        foreach ($dir in (Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
            if ($dir.Name -match '^[_.]' -or $exclude -contains $dir.Name) { continue }
            if ($seen.ContainsKey($dir.FullName)) { continue }
            $seen[$dir.FullName] = $true
            $folders.Add(@{ Dir = $dir; Private = $item.Private })
        }
    }

    $tools = New-Object System.Collections.Generic.List[object]
    $done = 0
    foreach ($f in $folders) {
        $dir = $f.Dir
        $done++
        Update-LauncherSplash -Done $done -Total $folders.Count -Step ('Reading your apps' + [char]0x2026) `
            -Detail ('{0} of {1}  {2}  {3}' -f $done, $folders.Count, [char]0x00B7, ($dir.Name -replace '-', ' '))
        $entry = $null
        if ($entries) { $entry = Get-LauncherValue @($entries) @($dir.Name) }
        try {
            $tool = Get-LauncherTool -ProjectPath $dir.FullName -ProfileEntry $entry -PrivateRoot:($f.Private)
        } catch {
            Write-Verbose "Skipped $($dir.FullName): $($_.Exception.Message)"
            continue
        }
        if (-not $tool -or $tool.Hidden) { continue }
        if (-not $tool.GitHubRepo -and -not $tool.Private) {
            # No repo named and no git folder (a kit PC): the profile's GitHubRepos map
            # (folder -> repo or owner/repo), else GitHubOwner/<folder name>.
            $tool.GitHubRepo = Resolve-LauncherProfileRepo -LauncherProfile $LauncherProfile -Folder $dir.Name
            if ($tool.GitHubRepo -and -not $tool.RepoUrl) { $tool.RepoUrl = "https://github.com/$($tool.GitHubRepo)" }
        }
        if ($UrlOverrides -and $tool.Mode -eq 'url') {
            $own = [string](Get-LauncherValue @($UrlOverrides) @($dir.Name))
            if ($own -match '^https?://') { $tool.Target = $own }
        }
        if ($tool.Private) {
            if (-not $allowPrivate) { continue }
            if (-not $tool.Category) { $tool.Category = $privateCategory }
        }
        $tools.Add($tool)
    }
    return $tools.ToArray()
}

function Resolve-LauncherPath {
    <# One profile path: %ENV% expanded, relative paths taken from the
       launcher's own project folder (e.g. ".." = the folder that holds
       the launcher). #>
    param([string]$Path, [string]$LauncherHome)
    if (-not $Path) { return $null }
    $expanded = [Environment]::ExpandEnvironmentVariables($Path)
    $full = if ([IO.Path]::IsPathRooted($expanded)) { $expanded } else { Join-Path $LauncherHome $expanded }
    try { return [IO.Path]::GetFullPath($full) } catch { return $full }
}

function Resolve-LauncherRoots {
    <# Root folders to scan: the ones saved in settings if they exist,
       else the profile's Roots (or another list named by -Key, such as
       PrivateRoots, which settings never override). #>
    param([object]$LauncherProfile, [string]$LauncherHome, [object]$Settings, [string]$Key = 'Roots')
    if ($Key -eq 'Roots') {
        $saved = @(Get-LauncherValue @($Settings) @('Roots')) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) }
        if ($saved.Count -gt 0) { return @($saved) }
    }
    $roots = foreach ($r in @(Get-LauncherValue @($LauncherProfile) @($Key))) {
        if ($r) { Resolve-LauncherPath -Path ([string]$r) -LauncherHome $LauncherHome }
    }
    return @($roots)
}

# ===========================================================================
#  Actions
# ===========================================================================

function Invoke-LauncherTool {
    <# Starts a tool. Returns 'started' or 'cancelled' (UAC prompt declined);
       throws with a plain message on any other failure. #>
    param([Parameter(Mandatory)][object]$Tool, [switch]$AsAdmin)

    if (-not $Tool.Target) { throw "Nothing to start for $($Tool.Name). $($Tool.Warning)" }
    if ($Tool.Mode -ne 'url' -and -not (Test-Path -LiteralPath $Tool.Target)) {
        throw "$($Tool.Name) isn't where it was: $($Tool.Target). Press F5 to look again."
    }
    $elevate = $AsAdmin -or $Tool.RequireAdmin
    $workDir = if ($Tool.Mode -eq 'url') { $null } else { Split-Path -Parent $Tool.Target }
    $start = @{ ErrorAction = 'Stop' }

    switch ($Tool.Mode) {
        'exe'        { $start.FilePath = $Tool.Target }
        'shortcut'   { $start.FilePath = $Tool.Target }   # the .lnk holds its own folder and arguments
        'cmd'        { $start.FilePath = $Tool.Target }
        'powershell' {
            $start.FilePath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $start.ArgumentList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$($Tool.Target)`"")
        }
        'python' {
            $py = Get-Command 'pyw.exe', 'py.exe', 'pythonw.exe', 'python.exe' -CommandType Application -ErrorAction SilentlyContinue |
                  Select-Object -First 1
            if (-not $py) { throw "$($Tool.Name) is a Python script, and Python isn't installed on this PC." }
            $start.FilePath = $py.Source
            $start.ArgumentList = @("`"$($Tool.Target)`"")
        }
        default {
            # html, url and anything else: hand it to Windows (default browser etc.)
            $elevate = $false
            $start.FilePath = $Tool.Target
        }
    }
    if ($workDir -and @('html', 'file', 'shortcut') -notcontains $Tool.Mode) { $start.WorkingDirectory = $workDir }
    if ($elevate) { $start.Verb = 'RunAs' }

    try {
        Start-Process @start
        return 'started'
    } catch {
        $inner = $_.Exception
        while ($inner.InnerException) { $inner = $inner.InnerException }
        if ($inner -is [System.ComponentModel.Win32Exception] -and $inner.NativeErrorCode -eq 1223) {
            return 'cancelled'
        }
        throw "Couldn't start $($Tool.Name): $($inner.Message)"
    }
}

function Open-LauncherPath {
    <# Opens a folder in Explorer, a web link in the browser or a file in
       its default app (Notepad if the file type has no app). #>
    param([Parameter(Mandatory)][string]$Path)
    if ($Path -match '^https?://') { Start-Process -FilePath $Path -ErrorAction Stop; return }
    if (Test-Path -LiteralPath $Path -PathType Container) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$Path`"" -ErrorAction Stop; return
    }
    try {
        Start-Process -FilePath $Path -ErrorAction Stop
    } catch {
        Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$Path`"" -ErrorAction Stop
    }
}

function Test-LauncherWebApp {
    <# Asks a web app's address for a page and says whether it answered.
       Any reply counts (even "not found" or "please sign in"), except a
       gateway's "nothing behind me" (502, 503, 504), which is what a reverse
       proxy says when the app's container is stopped. A refused connection,
       an unknown name or no reply within $TimeoutMs means it isn't running.
       Addresses that aren't http(s) are taken as answering. #>
    param([Parameter(Mandatory)][string]$Url, [int]$TimeoutMs = 2500)
    if ($Url -notmatch '^https?://') { return $true }
    $response = $null
    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Method = 'GET'
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $req.AllowAutoRedirect = $false
        $req.Proxy = $null                     # no proxy lookup: that alone can take seconds
        $req.UserAgent = "Launcher-Engine/$script:EngineVersion"
        $response = $req.GetResponse()
        return $true
    } catch [System.Net.WebException] {
        $ex = $_.Exception
        if ($ex.Response) {
            $code = [int]$ex.Response.StatusCode
            $ex.Response.Close()
            return (@(502, 503, 504) -notcontains $code)
        }
        # A certificate the PC doesn't trust still means a server answered.
        return (@('TrustFailure', 'SecureChannelFailure') -contains [string]$ex.Status)
    } catch {
        return $false
    } finally {
        if ($response) { $response.Close() }
    }
}

function Invoke-LauncherDocker {
    <# Runs the docker command line, hidden, and gives back what it printed:
       @{ Ok; Lines; Error }. Ok is $false when docker isn't installed, fails
       (Docker Desktop not running, say) or takes longer than $TimeoutMs. #>
    param([Parameter(Mandatory)][string[]]$Arguments, [int]$TimeoutMs = 5000, [string]$WorkingDirectory)
    $result = @{ Ok = $false; Lines = @(); Error = '' }
    $docker = Get-Command 'docker.exe', 'docker' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $docker) { $result.Error = 'Docker is not installed on this PC.'; return $result }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $docker.Source
    $psi.Arguments = ($Arguments | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }   # Compose reads the .env beside the file
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutMs)) {
            try { $proc.Kill() } catch { Write-Verbose "docker already ended: $($_.Exception.Message)" }
            $result.Error = 'Docker took too long to answer.'
            return $result
        }
        $result.Lines = @($outTask.Result -split "`r?`n" | Where-Object { $_ })
        $result.Error = $errTask.Result.Trim()
        $result.Ok = ($proc.ExitCode -eq 0)
    } catch {
        $result.Error = $_.Exception.Message
    }
    return $result
}

function ConvertTo-LauncherImageName {
    # "docker.io/library/nginx:1.27" and "nginx" both become "nginx"; the tag and digest go.
    param([string]$Image)
    # A Compose tag such as ${APP_TAG:-latest} goes first, so its ':' isn't taken for the tag's.
    $i = ($Image.Trim().Trim('"', "'") -replace '\$\{[^}]*\}', '').ToLowerInvariant() -replace '@sha256:.*$', '' -replace ':$', ''
    $slash = $i.LastIndexOf('/')
    $colon = $i.LastIndexOf(':')
    if ($colon -gt $slash) { $i = $i.Substring(0, $colon) }
    $i = $i -replace '^(docker\.io|index\.docker\.io|registry-1\.docker\.io)/', ''
    return ($i -replace '^library/', '')
}

function Find-LauncherContainer {
    <# Finds the containers made from $Image in `docker ps -a` lines
       ("name|image|state|ports"), running ones first. A container whose image
       line is only an ID (its image was pulled again since) still matches by
       name: the image's last part ("mp3-library"), or Compose's
       "<project>-mp3-library-1". Each has Name, State, Running, HostPorts
       (the ports it publishes on the PC) and HostPort (the first, or 0). #>
    param([Parameter(Mandatory)][string]$Image, [string[]]$PsLines)
    $want = ConvertTo-LauncherImageName $Image
    $base = ($want -split '/')[-1]
    $found = foreach ($line in $PsLines) {
        $parts = $line -split '\|', 4
        if ($parts.Count -lt 3) { continue }
        $name = $parts[0].Trim(); $img = $parts[1].Trim(); $st = $parts[2].Trim().ToLowerInvariant()
        $ports = if ($parts.Count -ge 4) { $parts[3] } else { '' }
        $match = ((ConvertTo-LauncherImageName $img) -eq $want) -or
                 ($name -ieq $base) -or ($name -match ('^[\w.-]+[-_]' + [regex]::Escape($base) + '[-_]\d+$'))
        if (-not $match) { continue }
        $hostPorts = @([regex]::Matches($ports, ':(\d+)->\d+/tcp') | ForEach-Object { [int]$_.Groups[1].Value } | Select-Object -Unique)
        $hostPort = if ($hostPorts.Count) { $hostPorts[0] } else { 0 }
        [pscustomobject]@{ Name = $name; State = $st; Running = ($st -eq 'running'); HostPort = $hostPort; HostPorts = $hostPorts }
    }
    return @($found | Sort-Object @{ Expression = { -not $_.Running } }, Name)
}

function Get-LauncherContainer {
    <# Asks Docker on this PC for $Image's container. Returns
       @{ Container (or $null); DockerUp; Error }. #>
    param([Parameter(Mandatory)][string]$Image)
    $ps = Invoke-LauncherDocker @('ps', '-a', '--format', '{{.Names}}|{{.Image}}|{{.State}}|{{.Ports}}')
    if (-not $ps.Ok) { return @{ Container = $null; DockerUp = $false; Error = $ps.Error } }
    return @{ Container = (Find-LauncherContainer -Image $Image -PsLines $ps.Lines | Select-Object -First 1); DockerUp = $true; Error = '' }
}

function Set-LauncherUrlPort {
    # http://localhost:3000/x with 8084 -> http://localhost:8084/x
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][int]$Port)
    $b = New-Object System.UriBuilder $Url
    $b.Port = $Port
    return $b.Uri.AbsoluteUri
}

function Get-LauncherComposeFile {
    # A compose file, or the compose files in a folder (compose.yaml, docker-compose.yml and twins).
    param([string]$Path)
    if (-not $Path) { return @() }
    $p = [Environment]::ExpandEnvironmentVariables($Path)
    if (Test-Path -LiteralPath $p -PathType Container) {
        return @(foreach ($n in 'compose.yaml', 'compose.yml', 'docker-compose.yml', 'docker-compose.yaml') {
            $c = Join-Path $p $n; if (Test-Path -LiteralPath $c -PathType Leaf) { (Resolve-Path -LiteralPath $c).ProviderPath }
        })
    }
    if (Test-Path -LiteralPath $p -PathType Leaf) { return @((Resolve-Path -LiteralPath $p).ProviderPath) }
    return @()
}

function Read-LauncherComposeService {
    <# The services in a compose file's top-level "services:" block, each with
       its name and image (or '' for one built from source). Commented lines
       and keys nested deeper than a service's own keys are skipped. #>
    param([Parameter(Mandatory)][string]$File)
    try { $lines = Get-Content -LiteralPath $File -Encoding UTF8 -ErrorAction Stop } catch { return @() }
    $list = New-Object System.Collections.Generic.List[object]
    $inServices = $false; $indent = -1; $current = $null; $propIndent = -1
    foreach ($line in $lines) {
        if ($line -match '^\s*(#|$)') { continue }
        if ($line -match '^\S') { $inServices = ($line -match '^services:\s*(#.*)?$'); $indent = -1; $current = $null; continue }
        if (-not $inServices) { continue }
        $lead = $line.Length - $line.TrimStart().Length
        if ($indent -lt 0 -and $line -match '^\s+[\w.-]+:\s*(#.*)?$') { $indent = $lead }
        if ($lead -eq $indent -and $line -match '^\s+([\w.-]+):\s*(#.*)?$') {
            $current = [pscustomobject]@{ Service = $Matches[1]; Image = '' }
            $list.Add($current); $propIndent = -1; continue
        }
        if ($current -and $lead -gt $indent -and $propIndent -lt 0) { $propIndent = $lead }   # the service's own keys
        if ($current -and $lead -eq $propIndent -and $line -match '^\s+image:\s*(\S+)') { $current.Image = $Matches[1] }
    }
    return $list.ToArray()
}

function Find-LauncherComposeService {
    <# Looks through compose files for the service that runs $Image, so an app
       with no container yet can be started with `docker compose up -d <service>`.
       $Paths are compose files or folders holding them. Returns
       @{ File; Folder; Service } or $null. #>
    param([Parameter(Mandatory)][string]$Image, [string[]]$Paths)
    $want = ConvertTo-LauncherImageName $Image
    foreach ($p in @($Paths)) {
        foreach ($file in (Get-LauncherComposeFile $p)) {
            foreach ($s in (Read-LauncherComposeService -File $file)) {
                if ($s.Image -and (ConvertTo-LauncherImageName $s.Image) -eq $want) {
                    return @{ File = $file; Folder = (Split-Path -Parent $file); Service = $s.Service }
                }
            }
        }
    }
    return $null
}

function Get-LauncherContainerUrl {
    <# The address to open for a running container: the profile's own port if
       the container publishes it, else the first port it publishes on the PC. #>
    param([Parameter(Mandatory)][string]$Url, [object]$Container)
    if (-not $Container -or -not $Container.Running -or -not $Container.HostPort) { return $Url }
    if (@($Container.HostPorts) -contains ([Uri]$Url).Port) { return $Url }
    return (Set-LauncherUrlPort -Url $Url -Port $Container.HostPort)
}

function Test-LauncherLocalUrl {
    # True for an address on this PC (localhost, 127.0.0.1, [::1]).
    param([string]$Url)
    try { $u = [Uri]$Url } catch { return $false }
    return (@('localhost', '127.0.0.1', '[::1]', '::1') -contains $u.Host.ToLowerInvariant())
}

# ===========================================================================
#  Settings (%APPDATA%\<launcher name>\settings.json)
# ===========================================================================

function Get-LauncherSettingsPath {
    param([string]$LauncherName)
    $safe = ($LauncherName -replace '[\\/:*?"<>|]', '').Trim()
    if (-not $safe) { $safe = 'Launcher' }
    return (Join-Path (Join-Path $env:APPDATA $safe) 'settings.json')
}

function Save-LauncherSettings {
    param([string]$Path, [hashtable]$Settings)
    try {
        $dir = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $Settings | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $Path -Encoding UTF8
    } catch {
        Write-Verbose "Couldn't save settings to ${Path}: $($_.Exception.Message)"
    }
}

function Write-LauncherLog {
    <# One dated line in launcher.log, beside settings.json. Kept small: past
       256 KB the older half is dropped. Never throws. #>
    param([string]$Path, [string]$Text)
    if (-not $Path) { return }
    try {
        $dir = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if ((Test-Path -LiteralPath $Path -PathType Leaf) -and (Get-Item -LiteralPath $Path).Length -gt 256KB) {
            $keep = @(Get-Content -LiteralPath $Path -Encoding UTF8)
            Set-Content -LiteralPath $Path -Value $keep[[int]($keep.Count / 2)..($keep.Count - 1)] -Encoding UTF8
        }
        Add-Content -LiteralPath $Path -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Text) -Encoding UTF8
    } catch {
        Write-Verbose "Couldn't write to the log ${Path}: $($_.Exception.Message)"
    }
}

# ===========================================================================
#  Newer versions on GitHub (optional, off by default: settings "UpdateCheck")
# ===========================================================================
#  For each app with a GitHub repo, asks GitHub's public API for the repo's
#  latest release, at most once a day per repo, and remembers the answers in
#  update-check.json beside settings.json. Plain unauthenticated GETs with a
#  generic User-Agent: no token, no cookies, nothing about the PC. Private
#  repos answer 404 and are skipped quietly; a 403 (GitHub's limit of 60 an
#  hour) stops the round and nothing more is asked until GitHub's limit resets.
#  LAUNCHER_GITHUB_API sets another API address (the tests' stand-in server).

$script:LauncherUpdateTimeoutMs = 15000
$script:LauncherUpdateHours     = 24

function Get-LauncherGitHubRepo {
    <# "owner/repo" from a GitHub link (https://github.com/owner/repo, with or
       without .git) or from "owner/repo" itself. $null for anything else. #>
    param([string]$Text)
    if (-not $Text) { return $null }
    $t = $Text.Trim() -replace '\.git$', '' -replace '/+$', ''
    if ($t -match '^(?:https?://)?(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$') { return "$($Matches[1])/$($Matches[2])" }
    if ($t -match '^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$') { return "$($Matches[1])/$($Matches[2])" }
    return $null
}

function Resolve-LauncherProfileRepo {
    <# The GitHub repo the profile gives a tool folder that names none itself:
       "GitHubRepos": { "<folder>": "<repo>" or "<owner>/<repo>" } first, else
       "GitHubOwner"/<folder>. "-" in the map means no repo. $null when the
       profile has neither. #>
    param([object]$LauncherProfile, [string]$Folder)
    $owner = [string](Get-LauncherValue @($LauncherProfile) @('GitHubOwner'))
    $map = Get-LauncherValue @($LauncherProfile) @('GitHubRepos')
    $mapped = if ($map) { [string](Get-LauncherValue @($map) @($Folder)) } else { '' }
    if ($mapped -eq '-') { return $null }   # "-": this folder has no public repo, don't ask
    if ($mapped) {
        if ($mapped -notmatch '/' -and $owner) { $mapped = "$owner/$mapped" }
        return (Get-LauncherGitHubRepo $mapped)
    }
    if ($owner -and $Folder) { return (Get-LauncherGitHubRepo "$owner/$Folder") }
    return $null
}

function Get-LauncherApiBase {
    $base = [string]$env:LAUNCHER_GITHUB_API
    if ($base -notmatch '^https?://') { $base = 'https://api.github.com' }
    return $base.TrimEnd('/')
}

function Get-LauncherLatestRelease {
    <# Asks GitHub for one repo's latest release. Returns
         @{ Result = 'ok';      Version = '1.27'; Tag = 'v1.27'; Url = <release page> }
         @{ Result = 'missing' }   404: private, renamed or no releases yet
         @{ Result = 'limited'; Until = <DateTime> }   403/429: GitHub's hourly limit
         @{ Result = 'failed';  Message = '...' }      no answer in time, no network...
       Never throws. #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$ApiBase = (Get-LauncherApiBase),
        [int]$TimeoutMs = $script:LauncherUpdateTimeoutMs,
        [string]$UserAgent = 'Home-Launcher',
        [hashtable]$Shared
    )
    $url = '{0}/repos/{1}/releases/latest' -f $ApiBase.TrimEnd('/'), $Repo
    $response = $null
    try {
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Method = 'GET'
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $req.UserAgent = $UserAgent
        $req.Accept = 'application/vnd.github+json'
        $req.UseDefaultCredentials = $false
        $req.PreAuthenticate = $false
        if ($Shared) { $Shared.Request = $req }   # so a closing window can call Abort()
        $response = $req.GetResponse()
        $reader = New-Object System.IO.StreamReader ($response.GetResponseStream(), [Text.Encoding]::UTF8)
        $body = $reader.ReadToEnd()
        $reader.Dispose()
        $json = $body | ConvertFrom-Json
        $tag = [string]$json.tag_name
        if ($tag -notmatch '(\d+\.\d+)') { return @{ Result = 'failed'; Message = "the latest release's tag ($tag) has no version number" } }
        $version = $Matches[1]
        $page = [string]$json.html_url
        if ($page -notmatch '^https://github\.com/') { $page = "https://github.com/$Repo/releases/tag/$([Uri]::EscapeDataString($tag))" }
        return @{ Result = 'ok'; Version = $version; Tag = $tag; Url = $page }
    } catch [System.Net.WebException] {
        $ex = $_.Exception
        if ($ex.Response) {
            $code = [int]$ex.Response.StatusCode
            $reset = $ex.Response.Headers['X-RateLimit-Reset']
            $ex.Response.Close()
            if ($code -eq 404) { return @{ Result = 'missing' } }
            if ($code -eq 403 -or $code -eq 429) {
                $until = (Get-Date).AddHours(1)
                if ("$reset" -match '^\d+$') {
                    $until = [DateTimeOffset]::FromUnixTimeSeconds([long]$reset).LocalDateTime.AddMinutes(1)
                }
                return @{ Result = 'limited'; Until = $until; Message = "GitHub answered $code" }
            }
            return @{ Result = 'failed'; Message = "GitHub answered $code" }
        }
        if ($ex.Status -eq [System.Net.WebExceptionStatus]::Timeout) {
            return @{ Result = 'failed'; Message = "no answer within $([Math]::Round($TimeoutMs / 1000)) s" }
        }
        return @{ Result = 'failed'; Message = $ex.Message }
    } catch {
        return @{ Result = 'failed'; Message = $_.Exception.Message }
    } finally {
        if ($response) { $response.Close() }
    }
}

function Read-LauncherUpdateCache {
    <# update-check.json as @{ Repos = @{ 'owner/repo' = @{ When; Result; Version; Url } }; LimitedUntil } #>
    param([string]$Path)
    $cache = @{ Repos = @{}; LimitedUntil = $null }
    $obj = Read-LauncherJson $Path
    if (-not $obj) { return $cache }
    if ($obj.LimitedUntil) { $cache.LimitedUntil = [string]$obj.LimitedUntil }
    if ($obj.Repos) {
        foreach ($prop in $obj.Repos.PSObject.Properties) {
            $v = $prop.Value
            $cache.Repos[$prop.Name] = @{ When = [string]$v.When; Result = [string]$v.Result; Version = [string]$v.Version; Url = [string]$v.Url }
        }
    }
    return $cache
}

function Save-LauncherUpdateCache {
    param([string]$Path, [hashtable]$Cache)
    try {
        $dir = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        # Written beside it and then swapped in, so the window never reads half a file.
        $temp = "$Path.new"
        $Cache | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $temp -Encoding UTF8
        Move-Item -LiteralPath $temp -Destination $Path -Force
    } catch {
        Write-Verbose "Couldn't save the update check to ${Path}: $($_.Exception.Message)"
    }
}

function ConvertFrom-LauncherStamp {
    # The round-trip date text kept in update-check.json, or $null.
    param([string]$Text)
    if (-not $Text) { return $null }
    try { return [DateTime]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime() }
    catch { return $null }
}

function Invoke-LauncherUpdateCheck {
    <# Checks each repo that hasn't been checked in the last day (and none at
       all while GitHub's limit is in force), saves the answers in the cache
       file and returns the cache. Stops at the first 403. One log line per
       repo that couldn't be checked; private repos (404) are left out of the
       log. Returns @{ Cache; Asked } (Asked = how many requests were made). #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Repos,
        [Parameter(Mandatory)][string]$CachePath,
        [string]$LogPath,
        [string]$ApiBase = (Get-LauncherApiBase),
        [int]$TimeoutMs = $script:LauncherUpdateTimeoutMs,
        [string]$UserAgent = 'Home-Launcher',
        [DateTime]$Now = (Get-Date),
        [hashtable]$Shared   # synchronized: Stop = $true ends the round; Request is the one in progress
    )
    $cache = Read-LauncherUpdateCache $CachePath
    $asked = 0
    $limitedUntil = ConvertFrom-LauncherStamp $cache.LimitedUntil
    if ($limitedUntil -and $limitedUntil -gt $Now) { return @{ Cache = $cache; Asked = 0 } }
    $cache.LimitedUntil = $null
    foreach ($repo in @($Repos | Where-Object { $_ } | Sort-Object -Unique)) {
        if ($Shared -and $Shared.Stop) { break }
        $old = $cache.Repos[$repo]
        $when = if ($old) { ConvertFrom-LauncherStamp $old.When } else { $null }
        if ($when -and ($Now - $when).TotalHours -lt $script:LauncherUpdateHours -and $when -le $Now) { continue }
        $asked++
        $r = Get-LauncherLatestRelease -Repo $repo -ApiBase $ApiBase -TimeoutMs $TimeoutMs -UserAgent $UserAgent -Shared $Shared
        if ($Shared -and $Shared.Stop) { break }   # stopped part-way: that answer isn't kept
        if ($r.Result -eq 'limited') {
            $cache.LimitedUntil = $r.Until.ToUniversalTime().ToString('o')
            Write-LauncherLog $LogPath ("Update check: GitHub's limit for checks without an account was reached at {0} ({1}); no more checks until {2:HH:mm}." -f $repo, $r.Message, $r.Until)
            break
        }
        $entry = @{ When = $Now.ToUniversalTime().ToString('o'); Result = $r.Result; Version = [string]$r.Version; Url = [string]$r.Url }
        if ($r.Result -eq 'failed') { Write-LauncherLog $LogPath "Update check: couldn't check ${repo}: $($r.Message)" }
        $cache.Repos[$repo] = $entry
        Save-LauncherUpdateCache -Path $CachePath -Cache $cache   # after each one, so the window can show it straight away
    }
    Save-LauncherUpdateCache -Path $CachePath -Cache $cache
    return @{ Cache = $cache; Asked = $asked }
}

function Get-LauncherUpdateFor {
    <# The cache entry for a tool when GitHub has a newer version than the one
       installed (its newest build, else its CHANGELOG), else $null. #>
    param([object]$Tool, [hashtable]$Cache)
    if (-not $Tool -or -not $Cache -or -not $Tool.GitHubRepo) { return $null }
    $entry = $Cache.Repos[$Tool.GitHubRepo]
    if (-not $entry -or $entry.Result -ne 'ok') { return $null }
    $have = if ($Tool.BuildVersion) { $Tool.BuildVersion } else { $Tool.Version }
    $haveV = ConvertTo-LauncherVersion $have
    $newV = ConvertTo-LauncherVersion $entry.Version
    if (-not $haveV -or -not $newV -or $newV -le $haveV) { return $null }
    return $entry
}

# ===========================================================================
#  Private-tool lock: password and vault
# ===========================================================================
#  The password is a privacy curtain: it only decides whether private tiles
#  are shown. The real protection is the BitLocker vault (a VHDX mounted at
#  E:\Created\Private\), which the same password unlocks when the profile has a
#  Vault. Only a salted PBKDF2-SHA256 hash is kept, in settings.json.

function ConvertFrom-LauncherSecureString {
    <# The text of a SecureString as UTF-8 bytes. Callers clear the array
       when done. #>
    param([Security.SecureString]$Secure)
    if ($null -eq $Secure) { return [byte[]]@() }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try {
        return [Text.Encoding]::UTF8.GetBytes([Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr))
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Get-LauncherPasswordKey {
    param([Security.SecureString]$Password, [byte[]]$Salt, [int]$Iterations)
    $bytes = ConvertFrom-LauncherSecureString $Password
    try {
        $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($bytes, $Salt, $Iterations,
            [System.Security.Cryptography.HashAlgorithmName]::SHA256)
        try { return $kdf.GetBytes(32) } finally { $kdf.Dispose() }
    } finally {
        [Array]::Clear($bytes, 0, $bytes.Length)
    }
}

function New-LauncherPasswordHash {
    <# A new random salt and the PBKDF2-SHA256 hash of the password, ready
       to save. The password itself is never stored. #>
    param([Parameter(Mandatory)][Security.SecureString]$Password, [int]$Iterations = 120000)
    $salt = New-Object byte[] 16
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
    $key = Get-LauncherPasswordKey -Password $Password -Salt $salt -Iterations $Iterations
    return [ordered]@{
        Algorithm  = 'PBKDF2-SHA256'
        Iterations = $Iterations
        Salt       = [Convert]::ToBase64String($salt)
        Hash       = [Convert]::ToBase64String($key)
    }
}

function Test-LauncherPassword {
    <# $true if the password matches the saved hash (constant-time compare). #>
    param([Security.SecureString]$Password, [object]$Stored)
    $saltText = [string](Get-LauncherValue @($Stored) @('Salt'))
    $hashText = [string](Get-LauncherValue @($Stored) @('Hash'))
    $iter = [int](Get-LauncherValue @($Stored) @('Iterations'))
    if (-not $Password -or -not $saltText -or -not $hashText -or $iter -lt 1) { return $false }
    try {
        $expected = [Convert]::FromBase64String($hashText)
        $actual = Get-LauncherPasswordKey -Password $Password -Salt ([Convert]::FromBase64String($saltText)) -Iterations $iter
    } catch { return $false }
    if ($expected.Length -ne $actual.Length) { return $false }
    $diff = 0
    for ($i = 0; $i -lt $expected.Length; $i++) { $diff = $diff -bor ($expected[$i] -bxor $actual[$i]) }
    return ($diff -eq 0)
}

function Get-LauncherVault {
    <# The profile's Vault ({ "Image": "..\\_vault\\Private.vhdx", "MountPath":
       "..\\Private" }) with full paths, or $null if there is none. #>
    param([object]$LauncherProfile, [string]$LauncherHome)
    $v = Get-LauncherValue @($LauncherProfile) @('Vault')
    if (-not $v) { return $null }
    $image = Resolve-LauncherPath -Path ([string](Get-LauncherValue @($v) @('Image'))) -LauncherHome $LauncherHome
    $mount = Resolve-LauncherPath -Path ([string](Get-LauncherValue @($v) @('MountPath'))) -LauncherHome $LauncherHome
    if (-not $image -or -not $mount) { return $null }
    return [pscustomobject]@{ Image = $image; MountPath = $mount }
}

function Test-LauncherVaultOpen {
    <# $true when the vault's folder can be read, i.e. the VHDX is attached
       and unlocked. A locked or detached vault leaves an unreadable or
       empty mount folder. #>
    param([object]$Vault)
    if (-not $Vault) { return $false }
    try {
        $item = Get-Item -LiteralPath $Vault.MountPath -Force -ErrorAction Stop
        $null = Get-ChildItem -LiteralPath $Vault.MountPath -Force -ErrorAction Stop | Select-Object -First 1
        # Mounted volumes show up as a reparse point on the folder.
        return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
    } catch {
        return $false
    }
}

function Get-LauncherProcessesIn {
    <# Names of running programs started from inside a folder, so the vault
       isn't locked under a tool that is still using it. #>
    param([string]$Folder)
    if (-not $Folder) { return @() }
    $prefix = $Folder.TrimEnd('\') + '\'
    return @(Get-Process -ErrorAction SilentlyContinue |
             Where-Object { $_.Path -and $_.Path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } |
             ForEach-Object { $_.ProcessName } | Sort-Object -Unique)
}

# The script run elevated (UAC) to attach/unlock or lock/detach the vault.
# Kept as text so a build can paste it into the exe with the engine.
$script:VaultHelperScript = @'
param(
    [ValidateSet('Unlock', 'Lock')][string]$Action,
    [string]$ImagePath, [string]$MountPath, [string]$SecretFile, [string]$ResultFile
)
$ErrorActionPreference = 'Stop'
function Write-Result([int]$Code, [string]$Text) {
    [IO.File]::WriteAllText($ResultFile, $Text)
    exit $Code
}
function Get-VaultVolume([object]$Partition, [string]$Mount) {
    Get-BitLockerVolume -ErrorAction SilentlyContinue |
        Where-Object { $Partition.AccessPaths -contains $_.MountPoint -or $_.MountPoint -eq $Mount } |
        Select-Object -First 1
}
$attachedHere = $false
try {
    Import-Module Storage, BitLocker -ErrorAction Stop
    $mount = $MountPath.TrimEnd('\') + '\'
    if ($Action -eq 'Unlock') {
        $secure = ([IO.File]::ReadAllText($SecretFile)).Trim() | ConvertTo-SecureString
        Remove-Item -LiteralPath $SecretFile -Force -ErrorAction SilentlyContinue
        if (-not (Get-DiskImage -ImagePath $ImagePath).Attached) {
            Mount-DiskImage -ImagePath $ImagePath -StorageType VHDX -NoDriveLetter | Out-Null
            $attachedHere = $true
        }
        $disk = Get-DiskImage -ImagePath $ImagePath | Get-Disk
        $part = Get-Partition -DiskNumber $disk.Number |
                Where-Object { $_.Type -ne 'Reserved' -and $_.Size -gt 0 } |
                Sort-Object Size -Descending | Select-Object -First 1
        if (-not $part) { throw 'The vault disk has no data partition.' }
        $volume = Get-VaultVolume $part $mount
        if ($volume -and $volume.LockStatus -eq 'Locked') {
            Unlock-BitLocker -MountPoint $volume.MountPoint -Password $secure | Out-Null
        }
        if ($part.AccessPaths -notcontains $mount) {
            if (-not (Test-Path -LiteralPath $mount)) { New-Item -ItemType Directory -Path $mount | Out-Null }
            Add-PartitionAccessPath -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber -AccessPath $mount
        }
        Write-Result 0 'Unlocked.'
    } else {
        $image = Get-DiskImage -ImagePath $ImagePath
        if ($image.Attached) {
            try {
                $disk = $image | Get-Disk
                $part = Get-Partition -DiskNumber $disk.Number | Sort-Object Size -Descending | Select-Object -First 1
                $volume = Get-VaultVolume $part $mount
                if ($volume -and $volume.LockStatus -ne 'Locked') { Lock-BitLocker -MountPoint $volume.MountPoint -ForceDismount | Out-Null }
            } catch {
                Write-Verbose "Lock-BitLocker: $($_.Exception.Message)"   # detaching locks it anyway
            }
            Dismount-DiskImage -ImagePath $ImagePath | Out-Null
        }
        Write-Result 0 'Locked.'
    }
} catch {
    $message = $_.Exception.Message
    if ($SecretFile -and (Test-Path -LiteralPath $SecretFile)) { Remove-Item -LiteralPath $SecretFile -Force -ErrorAction SilentlyContinue }
    if ($attachedHere) { try { Dismount-DiskImage -ImagePath $ImagePath | Out-Null } catch { Write-Verbose 'Already detached.' } }
    Write-Result 1 $message
}
'@

function Invoke-LauncherVault {
    <# Unlocks (attach + BitLocker unlock) or locks (BitLocker lock +
       detach) the vault through an elevated PowerShell, which shows a UAC
       prompt. The password goes to it in a DPAPI-encrypted file only this
       Windows user can read, deleted straight after. Returns
       @{ Result = 'ok' | 'cancelled' | 'failed'; Message = '...' }. #>
    param(
        [Parameter(Mandatory)][ValidateSet('Unlock', 'Lock')][string]$Action,
        [Parameter(Mandatory)][object]$Vault,
        [Security.SecureString]$Password,
        [string]$AppName = 'Launcher'
    )
    if (-not (Test-Path -LiteralPath $Vault.Image -PathType Leaf)) {
        return @{ Result = 'failed'; Message = "The vault file isn't there: $($Vault.Image)" }
    }
    $safe = ($AppName -replace '[\\/:*?"<>|]', '').Trim()
    $work = Join-Path (Join-Path $env:LOCALAPPDATA $safe) 'vault'
    $id = [guid]::NewGuid().ToString('N')
    $helper = Join-Path $work 'Vault-Helper.ps1'
    $secret = Join-Path $work "$id.key"
    $result = Join-Path $work "$id.txt"
    try {
        if (-not (Test-Path -LiteralPath $work)) { New-Item -ItemType Directory -Path $work -Force | Out-Null }
        [IO.File]::WriteAllText($helper, $script:VaultHelperScript, (New-Object System.Text.UTF8Encoding($true)))
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$helper`"",
                     '-Action', $Action, '-ImagePath', "`"$($Vault.Image)`"", '-MountPath', "`"$($Vault.MountPath)`"",
                     '-ResultFile', "`"$result`"")
        if ($Action -eq 'Unlock') {
            if (-not $Password) { return @{ Result = 'failed'; Message = 'No password given for the vault.' } }
            [IO.File]::WriteAllText($secret, (ConvertFrom-SecureString -SecureString $Password))
            $argList += @('-SecretFile', "`"$secret`"")
        }
        $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        try {
            $proc = Start-Process -FilePath $ps -ArgumentList $argList -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
        } catch {
            $inner = $_.Exception
            while ($inner.InnerException) { $inner = $inner.InnerException }
            if ($inner -is [System.ComponentModel.Win32Exception] -and $inner.NativeErrorCode -eq 1223) {
                return @{ Result = 'cancelled'; Message = 'The administrator prompt was cancelled.' }
            }
            return @{ Result = 'failed'; Message = $inner.Message }
        }
        $text = if (Test-Path -LiteralPath $result) { ([IO.File]::ReadAllText($result)).Trim() } else { '' }
        if ($proc.ExitCode -eq 0) { return @{ Result = 'ok'; Message = $text } }
        if (-not $text) { $text = "The vault helper stopped with code $($proc.ExitCode)." }
        return @{ Result = 'failed'; Message = $text }
    } finally {
        foreach ($f in $secret, $result) {
            if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
        }
    }
}

# ===========================================================================
#  Window
# ===========================================================================

function Get-LauncherImage {
    <# An ImageSource from base64 (embedded in the exe) or a file. For .ico
       files the largest frame is used, so icons stay sharp at 150%. #>
    param([string]$Base64, [string]$Path)
    try {
        if ($Base64) {
            $bytes = [Convert]::FromBase64String($Base64)
            $img = New-Object System.Windows.Media.Imaging.BitmapImage
            $img.BeginInit()
            $img.StreamSource = New-Object System.IO.MemoryStream(, $bytes)
            $img.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            $img.EndInit(); $img.Freeze()
            return $img
        }
        if ($Path -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
            $uri = New-Object System.Uri((Resolve-Path -LiteralPath $Path).ProviderPath)
            if ($Path -match '\.ico$') {
                $decoder = [System.Windows.Media.Imaging.BitmapDecoder]::Create($uri,
                    [System.Windows.Media.Imaging.BitmapCreateOptions]::None,
                    [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
                $frame = $decoder.Frames | Sort-Object PixelWidth -Descending | Select-Object -First 1
                $frame.Freeze()
                return $frame
            }
            $img = New-Object System.Windows.Media.Imaging.BitmapImage
            $img.BeginInit()
            $img.UriSource = $uri
            $img.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            $img.EndInit(); $img.Freeze()
            return $img
        }
    } catch {
        Write-Verbose "Couldn't load image ${Path}: $($_.Exception.Message)"
    }
    return $null
}

function Format-LauncherDate {
    param([string]$Date)
    if (-not $Date) { return $null }
    try {
        return ([datetime]::ParseExact($Date, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)).ToString('d MMM yyyy', [Globalization.CultureInfo]::GetCultureInfo('en-GB'))
    } catch { return $Date }
}

# ---------------------------------------------------------------- look
# Light (the profile's colours) or dark. In the dark look every window's XAML and
# every colour made in code passes through Convert-LauncherColour, which swaps each
# light grey or white for its dark partner. The profile's accent (the header band)
# and highlight stay the same. $script:LauncherDark is set by Start-Launcher.
$script:LauncherDark = $false
$script:LauncherDarkColours = @{
    '#FFFFFF' = '#20232B'; '#F3F4F7' = '#15171C'; '#EEF0F6' = '#2A2E38'; '#E2E5EF' = '#323745'; '#DADDE6' = '#343844'
    '#C9CDD8' = '#3E4350'; '#8A90A2' = '#8E95A6'; '#5A6072' = '#A3A9B8'; '#3A4052' = '#C3C8D3'; '#333A4D' = '#D5D9E3'
    '#1F2430' = '#E6E8EE'; '#A15C00' = '#E0A040'; '#B00020' = '#FF6B7D'
    '#83899B' = '#3E4350'; '#6B7183' = '#8E95A6'; '#4F5566' = '#A3A9B8'   # the scrollbar handle: darker in the light look only
}
function Convert-LauncherColour {
    param([string]$Text)
    if (-not $script:LauncherDark -or -not $Text) { return $Text }
    return [regex]::Replace($Text, '#[0-9A-Fa-f]{6}\b', {
        param($m)
        $k = $m.Value.ToUpperInvariant()
        if ($script:LauncherDarkColours.ContainsKey($k)) { $script:LauncherDarkColours[$k] } else { $m.Value }
    })
}
function Test-LauncherDark {
    <# True for the dark look: Theme is Dark, or System while Windows' apps are dark. #>
    param([string]$Mode)
    if ($Mode -eq 'Dark') { return $true }
    if ($Mode -eq 'System') {
        try { return ([int](Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) } catch { return $false }
    }
    return $false
}
function Set-LauncherTitleBar {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    param($Win)
    if (-not $script:LauncherDark) { return }
    try {
        if (-not ('LauncherEngine.Dwm' -as [type])) {
            Add-Type -Namespace 'LauncherEngine' -Name 'Dwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);'
        }
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($Win)).Handle
        $v = 1
        if ($hwnd -ne [IntPtr]::Zero) { [void][LauncherEngine.Dwm]::DwmSetWindowAttribute($hwnd, 20, [ref]$v, 4) }
    } catch { Write-Verbose $_.Exception.Message }
}

function Get-LauncherScrollStyle {
    <# A slim rounded scrollbar for every list and dialog: a thin handle with no arrow
       buttons on a clear track. It widens a little while the pointer is over the
       scrollbar and darkens on hover and drag. Its greys pass through
       Convert-LauncherColour with the rest of the XAML, so it follows the dark look. #>
    return @"
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/>
          <Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template">
            <Setter.Value>
              <ControlTemplate TargetType="ScrollBar">
                <Grid Background="Transparent">
                  <Track x:Name="PART_Track" IsDirectionReversed="True">
                    <Track.DecreaseRepeatButton>
                      <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False" IsTabStop="False"/>
                    </Track.DecreaseRepeatButton>
                    <Track.Thumb>
                      <Thumb>
                        <Thumb.Template>
                          <ControlTemplate TargetType="Thumb">
                            <Border x:Name="ThumbBar" Width="6" Margin="0,3" CornerRadius="4" HorizontalAlignment="Center" Background="#83899B"/>
                            <ControlTemplate.Triggers>
                              <DataTrigger Binding="{Binding IsMouseOver, RelativeSource={RelativeSource AncestorType=ScrollBar}}" Value="True">
                                <Setter TargetName="ThumbBar" Property="Width" Value="9"/>
                              </DataTrigger>
                              <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="ThumbBar" Property="Background" Value="#6B7183"/>
                              </Trigger>
                              <Trigger Property="IsDragging" Value="True">
                                <Setter TargetName="ThumbBar" Property="Background" Value="#4F5566"/>
                              </Trigger>
                            </ControlTemplate.Triggers>
                          </ControlTemplate>
                        </Thumb.Template>
                      </Thumb>
                    </Track.Thumb>
                    <Track.IncreaseRepeatButton>
                      <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False" IsTabStop="False"/>
                    </Track.IncreaseRepeatButton>
                  </Track>
                </Grid>
              </ControlTemplate>
            </Setter.Value>
          </Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
"@
}

function Get-LauncherDialogStyles {
    <# The XAML styles for the launcher's dialog buttons: DialogOk (accent, semibold)
       and DialogCancel (quiet white), both rounded with hover, pressed and focus
       states. Shared by the password and message boxes. #>
    param([string]$Accent = '#252D63', [string]$AccentText = '#FFFFFF')
    return @"
    <Style x:Key="DialogButton" TargetType="Button">
      <Setter Property="MinWidth" Value="92"/>
      <Setter Property="Height" Value="32"/>
      <Setter Property="Padding" Value="16,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
    </Style>
    <Style x:Key="DialogOk" TargetType="Button" BasedOn="{StaticResource DialogButton}">
      <Setter Property="Foreground" Value="$AccentText"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="$Accent" BorderBrush="$Accent" BorderThickness="1" CornerRadius="4">
              <Grid>
                <Border x:Name="Shade" Background="#000000" Opacity="0" CornerRadius="3"/>
                <Border x:Name="Ring" BorderBrush="#99FFFFFF" BorderThickness="1" CornerRadius="3" Margin="1" Visibility="Collapsed"/>
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Shade" Property="Opacity" Value="0.12"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Ring" Property="Visibility" Value="Visible"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Shade" Property="Opacity" Value="0.25"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Bd" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="DialogCancel" TargetType="Button" BasedOn="{StaticResource DialogButton}">
      <Setter Property="Foreground" Value="#333A4D"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="#FFFFFF" BorderBrush="#C9CDD8" BorderThickness="1" CornerRadius="4">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#EEF0F6"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="$Accent"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="$Accent"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Background" Value="#E2E5EF"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
"@
}

function Show-LauncherMessage {
    <# A message or question box in the launcher's own look, instead of Windows'
       plain grey MessageBox: an accent-coloured header band with a coloured badge
       and a heading, the message (selectable, scrolls when long) and rounded
       buttons. $Kind is Information, Warning, Error or Question. The first of
       $Buttons is the main (accent) button and Enter presses it; the last is
       pressed by Esc or the X and has the focus, so a stray Space doesn't
       confirm. Returns the text of the button pressed. #>
    param(
        [System.Windows.Window]$Owner,
        [string]$Text,
        [string]$Kind = 'Information',
        [string[]]$Buttons = @('OK'),
        [string]$Heading = '',
        [string]$Accent = '#252D63',
        [string]$AccentText = '#FFFFFF',
        [string]$Background = '#F3F4F7'
    )
    $kinds = @{
        Information = @{ Glyph = 'i';               Color = '#2F80ED'; Heading = 'Good to know' }
        Warning     = @{ Glyph = '!';               Color = '#E08A00'; Heading = 'Heads up' }
        Error       = @{ Glyph = [string][char]0xD7; Color = '#C62828'; Heading = 'Something went wrong' }
        Question    = @{ Glyph = '?';               Color = '#2F80ED'; Heading = 'Just checking' }
    }
    $k = $kinds[$Kind]; if (-not $k) { $k = $kinds['Information'] }
    if (-not $Heading) { $Heading = $k.Heading }
    if (-not $Buttons -or $Buttons.Count -eq 0) { $Buttons = @('OK') }
    $width = 460; if ($Text.Length -gt 380) { $width = 560 }
    $dlgXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="$width" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True" Background="$Background">
  <Window.Resources>
$(Get-LauncherDialogStyles -Accent $Accent -AccentText $AccentText)
$(Get-LauncherScrollStyle)
  </Window.Resources>
  <DockPanel Background="$Background">
    <Border DockPanel.Dock="Top" Background="$Accent" Padding="20,14">
      <StackPanel Orientation="Horizontal">
        <Border x:Name="Badge" Width="28" Height="28" CornerRadius="14" VerticalAlignment="Center">
          <TextBlock x:Name="Glyph" FontSize="15" FontWeight="Bold" Foreground="#FEFEFE" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <TextBlock x:Name="HeadingText" Foreground="$AccentText" FontSize="18" FontWeight="SemiBold" Margin="12,0,0,0" VerticalAlignment="Center"/>
      </StackPanel>
    </Border>
    <StackPanel x:Name="ButtonRow" DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="18,0,18,14"/>
    <ScrollViewer MaxHeight="420" Margin="20,16,20,16" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Focusable="False">
      <TextBox x:Name="MessageText" IsReadOnly="True" IsTabStop="False" TextWrapping="Wrap" BorderThickness="0" Padding="0"
               Background="Transparent" Foreground="#1F2430"/>
    </ScrollViewer>
  </DockPanel>
</Window>
"@
    $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Convert-LauncherColour $dlgXaml))))
    $dlg.Add_SourceInitialized({ Set-LauncherTitleBar $this })
    $dlg.Title = $Heading
    if ($Owner -and $Owner.IsVisible) { $dlg.Owner = $Owner; $dlg.Icon = $Owner.Icon }
    else { $dlg.WindowStartupLocation = 'CenterScreen'; $dlg.Topmost = $true; $dlg.ShowInTaskbar = $true }
    $dlg.FindName('Badge').Background = (New-Object Windows.Media.BrushConverter).ConvertFromString($k.Color)
    $dlg.FindName('Glyph').Text = $k.Glyph
    $dlg.FindName('HeadingText').Text = $Heading
    $dlg.FindName('MessageText').Text = $Text
    $row = $dlg.FindName('ButtonRow')
    $pressed = @{ Value = $Buttons[-1] }
    for ($i = 0; $i -lt $Buttons.Count; $i++) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $Buttons[$i]
        $b.Tag = $Buttons[$i]
        if ($i -eq 0) { $b.Style = $dlg.FindResource('DialogOk'); $b.IsDefault = $true }
        else { $b.Style = $dlg.FindResource('DialogCancel') }
        if ($i -lt $Buttons.Count - 1) { $b.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0 }
        if ($i -eq $Buttons.Count - 1) { $b.IsCancel = $true }
        $b.Add_Click({ $pressed.Value = [string]$this.Tag; [System.Windows.Window]::GetWindow($this).Close() })
        [void]$row.Children.Add($b)
    }
    $dlg.Add_ContentRendered({ [void]$this.Activate(); $r = $this.FindName('ButtonRow'); [void]$r.Children[$r.Children.Count - 1].Focus() })
    $null = $dlg.ShowDialog()
    return $pressed.Value
}

function Show-LauncherHelp {
    <# Help in pages, laid out like the other Home apps' Help: topic buttons along the
       top, the page's title, "## " headings in the accent colour, "- " bullets and
       "1. " steps with coloured markers. $Text starts each page with "=== Name".
       $HeadingColour colours the headings and markers (the accent in the light look,
       the highlight in the dark look, where the accent is too dark to read). #>
    param(
        [System.Windows.Window]$Owner,
        [string]$Text,
        [string]$Title = 'Help',
        [string]$Accent = '#252D63',
        [string]$AccentText = '#FFFFFF',
        [string]$Background = '#F3F4F7',
        [string]$HeadingColour = ''
    )
    if (-not $HeadingColour) { $HeadingColour = $Accent }
    $helpXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        FontFamily="Segoe UI" FontSize="14.5" UseLayoutRounding="True" Background="$Background" Foreground="#1F2430">
  <Window.Resources>
$(Get-LauncherDialogStyles -Accent $Accent -AccentText $AccentText)
$(Get-LauncherScrollStyle)
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button x:Name="HelpClose" Content="Close" Style="{StaticResource DialogOk}" IsCancel="True" IsDefault="True"/>
    </StackPanel>
    <Border BorderBrush="#D8DCE5" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Focusable="False">
        <StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/>
      </ScrollViewer>
    </Border>
  </DockPanel>
</Window>
"@
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Convert-LauncherColour $helpXaml))))
    $w.Add_SourceInitialized({ Set-LauncherTitleBar $this })
    $w.Title = $Title
    if ($Owner -and $Owner.IsVisible) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    else { $w.WindowStartupLocation = 'CenterScreen' }
    $brushes = New-Object Windows.Media.BrushConverter
    $headBrush = $brushes.ConvertFromString((Convert-LauncherColour $HeadingColour))
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{}; Head = $headBrush }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $st.Buttons[$k].Style = $st.Window.FindResource($(if ($k -eq $Page) { 'DialogOk' } else { 'DialogCancel' }))
        }
        $titleText = New-Object Windows.Controls.TextBlock
        $titleText.Text = $Page; $titleText.FontSize = 22; $titleText.FontWeight = 'SemiBold'; $titleText.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($titleText)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = $st.Head; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = $st.Head; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if ($pages.Count -gt 0) { & $state.Show $state (@($pages.Keys)[0]) }
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    $null = $w.ShowDialog()
}

function Show-LauncherPasswordDialog {
    <# A small modal password box. With -AskTwice it asks twice (for a new
       password) and insists on 6+ characters. Returns a SecureString, or
       $null if cancelled. OK and Cancel use the launcher's own rounded
       button look (accent and quiet), with hover, pressed and focus states;
       Enter is OK and Esc is Cancel. #>
    param(
        [System.Windows.Window]$Owner,
        [string]$Title,
        [string]$Prompt,
        [switch]$AskTwice,
        [string]$Accent = '#252D63',
        [string]$AccentText = '#FFFFFF'
    )
    $confirmRow = if ($AskTwice) {
        '<TextBlock Text="Type it again" Margin="0,10,0,4"/><PasswordBox x:Name="Pw2"/>'
    } else { '' }
    $dlgXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="$([Security.SecurityElement]::Escape($Title))" Width="380" SizeToContent="Height"
        ResizeMode="NoResize" WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True" Background="#F3F4F7" Foreground="#1F2430">
  <Window.Resources>
$(Get-LauncherDialogStyles -Accent $Accent -AccentText $AccentText)
$(Get-LauncherScrollStyle)
    <!-- The password boxes in the launcher's look: rounded, a blue ring while typing. -->
    <Style TargetType="PasswordBox">
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="Foreground" Value="#1F2430"/>
      <Setter Property="CaretBrush" Value="#1F2430"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="PasswordBox">
            <Border x:Name="Bd" CornerRadius="6" BorderThickness="1" BorderBrush="#C9CDD8" Background="{TemplateBinding Background}" Padding="9,0">
              <ScrollViewer x:Name="PART_ContentHost" VerticalAlignment="Center" Focusable="False"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="#8A90A2"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Bd" Property="BorderBrush" Value="#2F80ED"/><Setter TargetName="Bd" Property="BorderThickness" Value="2"/><Setter TargetName="Bd" Property="Padding" Value="8,0"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <StackPanel Margin="18,16,18,14">
    <TextBlock x:Name="PromptText" TextWrapping="Wrap" Margin="0,0,0,8"/>
    <PasswordBox x:Name="Pw1"/>
    $confirmRow
    <TextBlock x:Name="ErrorText" Foreground="#B00020" TextWrapping="Wrap" Margin="0,8,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button x:Name="OkButton" Style="{StaticResource DialogOk}" Content="OK" Margin="0,0,8,0" IsDefault="True"/>
      <Button x:Name="CancelButton" Style="{StaticResource DialogCancel}" Content="Cancel" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
"@
    $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Convert-LauncherColour $dlgXaml))))
    $dlg.Add_SourceInitialized({ Set-LauncherTitleBar $this })
    if ($Owner) { $dlg.Owner = $Owner; $dlg.Icon = $Owner.Icon }
    $pw1 = $dlg.FindName('Pw1'); $pw2 = $dlg.FindName('Pw2'); $err = $dlg.FindName('ErrorText')
    $dlg.FindName('PromptText').Text = $Prompt
    $out = @{ Value = $null }
    $dlg.FindName('OkButton').Add_Click({
        $problem = $null
        if ($pw1.SecurePassword.Length -eq 0) { $problem = 'Type the password.' }
        elseif ($AskTwice) {
            if ($pw1.SecurePassword.Length -lt 6) { $problem = 'Use at least 6 characters.' }
            else {
                $a = ConvertFrom-LauncherSecureString $pw1.SecurePassword
                $b = ConvertFrom-LauncherSecureString $pw2.SecurePassword
                $same = ([Convert]::ToBase64String($a) -ceq [Convert]::ToBase64String($b))
                [Array]::Clear($a, 0, $a.Length); [Array]::Clear($b, 0, $b.Length)
                if (-not $same) { $problem = "The two passwords don't match." }
            }
        }
        if ($problem) { $err.Text = $problem; $err.Visibility = 'Visible'; $pw1.Focus() | Out-Null; return }
        $out.Value = $pw1.SecurePassword.Copy()
        $dlg.DialogResult = $true
    })
    $dlg.Add_ContentRendered({ $pw1.Focus() | Out-Null })
    $null = $dlg.ShowDialog()
    return $out.Value
}

function Show-LauncherComposeDialog {
    <# The Compose folders window: the folders (or files) whose compose files
       the launcher may use to start a web app that has no container yet. Add
       folder... and Remove folder edit the list, each row says what's there,
       and Save returns the new list ($null if cancelled). #>
    param(
        [System.Windows.Window]$Owner,
        [string[]]$Folders,
        [string]$Accent = '#252D63',
        [string]$AccentText = '#FFFFFF'
    )
    $dlgXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Compose folders" Width="620" SizeToContent="Height"
        ResizeMode="NoResize" WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True" Background="#F3F4F7" Foreground="#1F2430">
  <Window.Resources>
$(Get-LauncherDialogStyles -Accent $Accent -AccentText $AccentText)
$(Get-LauncherScrollStyle)
  </Window.Resources>
  <StackPanel Margin="18,16,18,14">
    <TextBlock TextWrapping="Wrap" Margin="0,0,0,10"
               Text="Folders that hold your Docker compose files. When a web app has no container yet, Start it looks here for the service that uses the app's image and runs docker compose up for that service only. Apps that already have a container don't need this."/>
    <Border CornerRadius="6" BorderThickness="1" BorderBrush="#C9CDD8" Background="#FFFFFF" Padding="2">
      <ListBox x:Name="FolderList" Height="170" BorderThickness="0" Background="#FFFFFF" Foreground="#1F2430"
               ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
    </Border>
    <TextBlock x:Name="EmptyNote" Text="No folders yet. Press Add folder... to choose one." Foreground="#5A6072" Margin="4,6,0,0"/>
    <DockPanel Margin="0,14,0,0" LastChildFill="False">
      <Button x:Name="AddButton" DockPanel.Dock="Left" Style="{StaticResource DialogCancel}" Content="Add folder..." Margin="0,0,8,0"/>
      <Button x:Name="RemoveButton" DockPanel.Dock="Left" Style="{StaticResource DialogCancel}" Content="Remove folder" IsEnabled="False"/>
      <Button x:Name="CancelButton" DockPanel.Dock="Right" Style="{StaticResource DialogCancel}" Content="Cancel" IsCancel="True"/>
      <Button x:Name="SaveButton" DockPanel.Dock="Right" Style="{StaticResource DialogOk}" Content="Save" Margin="0,0,8,0" IsDefault="True"/>
    </DockPanel>
  </StackPanel>
</Window>
"@
    $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Convert-LauncherColour $dlgXaml))))
    $dlg.Add_SourceInitialized({ Set-LauncherTitleBar $this })
    if ($Owner -and $Owner.IsVisible) { $dlg.Owner = $Owner; $dlg.Icon = $Owner.Icon }
    else { $dlg.WindowStartupLocation = 'CenterScreen' }
    $list = $dlg.FindName('FolderList'); $remove = $dlg.FindName('RemoveButton'); $empty = $dlg.FindName('EmptyNote')
    $converter = New-Object Windows.Media.BrushConverter
    $muted = $converter.ConvertFromString((Convert-LauncherColour '#5A6072'))
    $items = New-Object System.Collections.Generic.List[string]
    foreach ($x in @($Folders | Where-Object { $_ })) { $items.Add([string]$x) }

    $describe = {
        param([string]$Path)
        $files = @(Get-LauncherComposeFile $Path)
        if (-not $files.Count) {
            if (Test-Path -LiteralPath ([Environment]::ExpandEnvironmentVariables($Path))) { return 'No compose file here (docker-compose.yml or compose.yaml).' }
            return "This folder isn't there at the moment."
        }
        $names = @($files | ForEach-Object { Read-LauncherComposeService -File $_ } | ForEach-Object Service)
        $shown = ($names | Select-Object -First 8) -join ', '
        if ($names.Count -gt 8) { $shown += ", and $($names.Count - 8) more" }
        return ('{0}: {1} service{2}{3}' -f (($files | ForEach-Object { Split-Path -Leaf $_ }) -join ', '), $names.Count, $(if ($names.Count -eq 1) { '' } else { 's' }), $(if ($shown) { " ($shown)" } else { '' }))
    }
    $fill = {
        $list.Items.Clear()
        foreach ($path in $items) {
            $row = New-Object System.Windows.Controls.StackPanel
            $row.Margin = New-Object System.Windows.Thickness 6, 4, 6, 4
            $row.Tag = $path
            $a = New-Object System.Windows.Controls.TextBlock; $a.Text = $path; $a.FontWeight = 'SemiBold'; $a.TextTrimming = 'CharacterEllipsis'
            $b = New-Object System.Windows.Controls.TextBlock; $b.Text = (& $describe $path); $b.Foreground = $muted; $b.FontSize = 12; $b.TextWrapping = 'Wrap'
            [void]$row.Children.Add($a); [void]$row.Children.Add($b)
            [void]$list.Items.Add($row)
        }
        $empty.Visibility = if ($items.Count) { 'Collapsed' } else { 'Visible' }
        $remove.IsEnabled = $false; $remove.Opacity = 0.5
    }
    & $fill
    $list.Add_SelectionChanged({ $remove.IsEnabled = ($null -ne $list.SelectedItem); $remove.Opacity = if ($remove.IsEnabled) { 1 } else { 0.5 } })
    $dlg.FindName('AddButton').Add_Click({
        Initialize-LauncherFolderDialog
        $pick = New-Object HomeTools.FolderDialog
        $pick.Description = 'Choose a folder that holds a docker-compose.yml (or compose.yaml).'
        $pick.ShowNewFolderButton = $false
        if ($pick.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $path = $pick.SelectedPath.TrimEnd('\')
            if (-not ($items | Where-Object { $_ -ieq $path })) { $items.Add($path) }
            & $fill
        }
    })
    $remove.Add_Click({
        if ($list.SelectedItem) { [void]$items.Remove([string]$list.SelectedItem.Tag); & $fill }
    })
    $out = @{ Value = $null }
    $dlg.FindName('SaveButton').Add_Click({ $out.Value = $items.ToArray(); $dlg.DialogResult = $true })
    $null = $dlg.ShowDialog()
    if ($null -eq $out.Value) { return $null }
    return , $out.Value
}

# ---------------------------------------------------------------- loading popup
# A small window in the launcher's own colours that shows while the launcher
# starts: its logo and name, a progress bar and which app it is reading.
# Start-Launcher opens it before it builds the main window and closes it once
# the main window has drawn. Everything runs on the one UI thread, so each
# update lets the popup repaint before the work carries on.
# It never takes the focus (it stays on top instead), so the main window is the
# one Windows brings to the front when it opens, as it was before the popup.
# It has no title bar, so it never calls Set-LauncherTitleBar: a wrapper that
# takes the first window it sees there as the main window (After Hours) isn't
# fooled by it.
$script:LauncherSplash = $null

function Show-LauncherSplash {
    <# Opens the loading popup. Logo and Icon are ImageSources (or $null). #>
    param(
        [string]$Title = 'Launcher',
        [string]$Version = '',
        [object]$Logo,
        [object]$Icon,
        [string]$Accent = '#252D63',
        [string]$AccentText = '#FFFFFF',
        [string]$Highlight = '#ED1C24',
        [string]$Background = '#F3F4F7'
    )
    Close-LauncherSplash
    $esc = { param($s) [Security.SecurityElement]::Escape([string]$s) }
    $splashXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="$(& $esc $Title)" Width="440" SizeToContent="Height"
        WindowStyle="None" ResizeMode="NoResize" WindowStartupLocation="CenterScreen" ShowInTaskbar="True"
        ShowActivated="False" Topmost="True"
        Background="$Background" FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True" TextOptions.TextFormattingMode="Display">
  <Border Background="$Background" BorderBrush="$Accent" BorderThickness="1">
  <StackPanel>
    <Border Background="$Accent" Padding="20,16">
      <DockPanel>
        <Border x:Name="LogoPlate" DockPanel.Dock="Left" Background="#FFFFFE" CornerRadius="6" Padding="6" Margin="0,0,14,0" VerticalAlignment="Center">
          <Image x:Name="LogoImage" Height="40" RenderOptions.BitmapScalingMode="HighQuality"/>
        </Border>
        <StackPanel VerticalAlignment="Center">
          <TextBlock x:Name="TitleText" Foreground="$AccentText" FontSize="20" FontWeight="SemiBold"/>
          <TextBlock x:Name="VersionText" Foreground="$AccentText" Opacity="0.8" Margin="0,2,0,0"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <StackPanel Margin="20,16,20,18">
      <TextBlock x:Name="StepText" Foreground="#1F2430" FontWeight="SemiBold"/>
      <Grid Height="8" Margin="0,10,0,8">
        <Grid.ColumnDefinitions>
          <ColumnDefinition x:Name="DoneColumn" Width="0*"/>
          <ColumnDefinition x:Name="LeftColumn" Width="100*"/>
        </Grid.ColumnDefinitions>
        <Border Grid.ColumnSpan="2" Background="#E2E5EF" CornerRadius="4"/>
        <Border Grid.Column="0" Background="$Highlight" CornerRadius="4"/>
      </Grid>
      <TextBlock x:Name="DetailText" Foreground="#5A6072" FontSize="12" TextTrimming="CharacterEllipsis" Text=" "/>
    </StackPanel>
  </StackPanel>
  </Border>
</Window>
"@
    try {
        $win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Convert-LauncherColour $splashXaml))))
        $win.FindName('TitleText').Text = $Title
        $verText = $win.FindName('VersionText')
        if ($Version) { $verText.Text = "v$Version" } else { $verText.Visibility = 'Collapsed' }
        if ($Logo) { $win.FindName('LogoImage').Source = $Logo } else { $win.FindName('LogoPlate').Visibility = 'Collapsed' }
        if ($Icon) { $win.Icon = $Icon }
        $script:LauncherSplash = @{
            Window   = $win
            Step     = $win.FindName('StepText')
            Detail   = $win.FindName('DetailText')
            Done     = $win.FindName('DoneColumn')
            Left     = $win.FindName('LeftColumn')
            ScanFrom = 10   # Get-LauncherTools fills the bar from here...
            ScanTo   = 90   # ...to here, one step per app folder
        }
        $win.Show()
        Update-LauncherSplash -Percent 3 -Step ('Getting ready' + [char]0x2026)
    } catch {
        Write-Verbose "No loading popup: $($_.Exception.Message)"
        $script:LauncherSplash = $null
    }
}

function Update-LauncherSplash {
    <# Moves the loading popup on: Percent (0-100) or Done of Total (the app
       folders read so far, mapped onto ScanFrom-ScanTo), the step and the small
       line under the bar. Does nothing when the popup isn't open (F5, Unlock). #>
    param(
        [double]$Percent = -1,
        [int]$Done = -1,
        [int]$Total = 0,
        [string]$Step,
        [string]$Detail
    )
    $s = $script:LauncherSplash
    if (-not $s) { return }
    try {
        if ($Done -ge 0 -and $Total -gt 0) { $Percent = $s.ScanFrom + ($s.ScanTo - $s.ScanFrom) * $Done / $Total }
        if ($Step) { $s.Step.Text = $Step }
        if ($PSBoundParameters.ContainsKey('Detail')) { $s.Detail.Text = if ($Detail) { $Detail } else { ' ' } }
        if ($Percent -ge 0) {
            $v = [Math]::Max(0, [Math]::Min(100, $Percent))
            $s.Done.Width = New-Object System.Windows.GridLength($v, [System.Windows.GridUnitType]::Star)
            $s.Left.Width = New-Object System.Windows.GridLength((100 - $v), [System.Windows.GridUnitType]::Star)
        }
        # The UI thread is busy until the main window opens: let the popup repaint now.
        $s.Window.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background)
    } catch { Write-Verbose "Loading popup: $($_.Exception.Message)" }
}

function Close-LauncherSplash {
    <# Closes the loading popup, if it's open. #>
    $s = $script:LauncherSplash
    $script:LauncherSplash = $null
    if ($s) { try { $s.Window.Close() } catch { Write-Verbose "Loading popup: $($_.Exception.Message)" } }
}

function Start-Launcher {
    <#
    .SYNOPSIS
        Shows the launcher window (with the loading popup while it starts).
        Returns when it is closed. The parameters are Show-LauncherWindow's.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
        Justification = 'Passed on whole through PSBoundParameters.')]
    param(
        [Parameter(Mandatory)][object]$LauncherProfile,
        [Parameter(Mandatory)][string]$LauncherHome,
        [string]$AppName = 'Launcher',
        [string]$AppVersion = '',
        [string]$AppDate = '',
        [string]$AppCopyright = '',
        [string]$AppNote = '',
        [hashtable]$Assets = @{},
        [string]$AssetPath
    )
    # The popup goes whatever happens, so an error message isn't left behind it.
    try { Show-LauncherWindow @PSBoundParameters } finally { Close-LauncherSplash }
}

function Show-LauncherWindow {
    <#
    .SYNOPSIS
        Shows the launcher window. Returns when it is closed.
    .PARAMETER LauncherProfile
        The profile (parsed profile.<side>.json).
    .PARAMETER LauncherHome
        The launcher's own project folder; relative Roots in the profile
        are resolved from here.
    .PARAMETER AppName / AppVersion / AppDate / AppCopyright
        The wrapper's identity, shown in the title bar and About box.
    .PARAMETER AppNote
        An optional line for the About box, such as what's new in this version.
    .PARAMETER Assets
        Images embedded by the build: file name -> base64.
    .PARAMETER AssetPath
        Folder to load the profile's Logo and Icon from when they aren't
        embedded (running from source).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
        Justification = 'LauncherHome, AppDate, AppCopyright, AppNote, Assets and AssetPath are used inside the event-handler scriptblocks and nested helpers below, which the rule does not follow.')]
    param(
        [Parameter(Mandatory)][object]$LauncherProfile,
        [Parameter(Mandatory)][string]$LauncherHome,
        [string]$AppName = 'Launcher',
        [string]$AppVersion = '',
        [string]$AppDate = '',
        [string]$AppCopyright = '',
        [string]$AppNote = '',
        [hashtable]$Assets = @{},
        [string]$AssetPath
    )

    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

    $p = $LauncherProfile
    $theme = Get-LauncherValue @($p) @('Theme')
    function Get-ThemeColour([string]$Key, [string]$Default) {
        $v = [string](Get-LauncherValue @($theme) @($Key))
        if ($v -match '^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$') { return $v } else { return $Default }
    }
    $accent     = Get-ThemeColour 'Accent'     '#252D63'
    $accentText = Get-ThemeColour 'AccentText' '#FFFFFF'
    $highlight  = Get-ThemeColour 'Highlight'  '#ED1C24'
    $background = Get-ThemeColour 'Background' '#F3F4F7'

    $title    = [string](Get-LauncherValue @($p) @('Title', 'Name'))
    if (-not $title) { $title = $AppName }
    $subtitle = [string](Get-LauncherValue @($p) @('Subtitle'))
    $defaultCategory = [string](Get-LauncherValue @($p) @('DefaultCategory'))
    if (-not $defaultCategory) { $defaultCategory = 'Tools' }
    $categoryOrder = @(Get-LauncherValue @($p) @('Categories')) | Where-Object { $_ }
    # "SectionTabs": true shows one tab per section instead of headings down the page.
    $sectionTabs = ConvertTo-LauncherBool (Get-LauncherValue @($p) @('SectionTabs'))
    $winWidth  = Get-LauncherValue @($p) @('WindowWidth')
    $winHeight = Get-LauncherValue @($p) @('WindowHeight')

    # Private-tool lock (profile PrivateLock, IdleLockMinutes, PrivateRoots, Vault)
    $privateLock = ConvertTo-LauncherBool (Get-LauncherValue @($p) @('PrivateLock'))
    $idleMinutes = 10
    $idleSetting = Get-LauncherValue @($p) @('IdleLockMinutes')
    if ($null -ne $idleSetting -and "$idleSetting" -match '^\d+$') { $idleMinutes = [int]$idleSetting }
    $vault = if ($privateLock) { Get-LauncherVault -LauncherProfile $p -LauncherHome $LauncherHome } else { $null }

    $settingsPath = Get-LauncherSettingsPath $AppName
    $settingsObj  = Read-LauncherJson $settingsPath
    $settings = @{}
    if ($settingsObj) { foreach ($prop in $settingsObj.PSObject.Properties) { $settings[$prop.Name] = $prop.Value } }

    # Look: Light (the profile's colours), Dark, or System (follow Windows), saved in settings.json.
    $themeMode = [string]$settings['Theme']
    if ($themeMode -notin 'Light', 'Dark', 'System') { $themeMode = 'Light' }
    $script:LauncherDark = Test-LauncherDark $themeMode
    if ($script:LauncherDark) {
        $background = Get-ThemeColour 'DarkBackground' '#15171C'
        # White text on the accent stays white (the colour map would turn white into a dark tile colour)
        if ($accentText -eq '#FFFFFF') { $accentText = '#FEFEFE' }
    }

    # Images: embedded first, then the asset folder
    function Get-ProfileImage([string]$Key) {
        $file = [string](Get-LauncherValue @($p) @($Key))
        if (-not $file) { return $null }
        $b64 = if ($Assets.ContainsKey($file)) { $Assets[$file] } else { $null }
        $path = if ($AssetPath) { Join-Path $AssetPath $file } else { $null }
        return (Get-LauncherImage -Base64 $b64 -Path $path)
    }
    $logo = Get-ProfileImage 'Logo'
    $winIcon = Get-ProfileImage 'Icon'

    # The loading popup, while the window is built and the tools are read
    # ("LoadingPopup": false in the profile turns it off).
    if ([string](Get-LauncherValue @($p) @('LoadingPopup')) -ne 'false') {
        Show-LauncherSplash -Title $title -Version $AppVersion -Logo $logo -Icon $winIcon `
            -Accent $accent -AccentText $accentText -Highlight $highlight -Background $background
    }

    # ---------------------------------------------------------------- XAML
    $xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="$([Security.SecurityElement]::Escape("$AppName v$AppVersion"))"
        Width="1060" Height="720" MinWidth="560" MinHeight="420"
        WindowStartupLocation="CenterScreen" Background="$background" Foreground="#1F2430"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
  <Window.Resources>
$(Get-LauncherScrollStyle)
    <Style x:Key="PrimaryButton" TargetType="Button">
      <Setter Property="Background" Value="$accent"/>
      <Setter Property="Foreground" Value="$accentText"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="14,5"/>
      <Setter Property="Margin" Value="0,0,6,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="4" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.88"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.88"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.75"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Bd" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="QuietButton" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#333A4D"/>
      <Setter Property="BorderBrush" Value="#C9CDD8"/>
      <Setter Property="Padding" Value="10,5"/>
      <Setter Property="Margin" Value="0,0,6,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="1" CornerRadius="4" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#EEF0F6"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="$accent"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="$accent"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Background" Value="#E2E5EF"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="HeaderButton" TargetType="Button" BasedOn="{StaticResource QuietButton}">
      <Setter Property="Foreground" Value="$accentText"/>
      <Setter Property="BorderBrush" Value="#66FFFFFF"/>
      <Setter Property="Margin" Value="8,0,0,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="Transparent" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="1" CornerRadius="4" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Background" Value="#22FFFFFF"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Bd" Property="Background" Value="#22FFFFFF"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Background" Value="#44FFFFFF"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <Border Grid.Row="0" Background="$accent" Padding="20,14">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <Border x:Name="LogoPlate" Grid.Column="0" Background="#FFFFFE" CornerRadius="6" Padding="6" Margin="0,0,14,0" VerticalAlignment="Center">
          <Image x:Name="LogoImage" Height="44" RenderOptions.BitmapScalingMode="HighQuality"/>
        </Border>
        <StackPanel Grid.Column="1" VerticalAlignment="Center">
          <TextBlock x:Name="TitleText" Foreground="$accentText" FontSize="21" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
          <TextBlock x:Name="SubtitleText" Foreground="$accentText" Opacity="0.78" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
        </StackPanel>
        <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="PasswordButton" Style="{StaticResource HeaderButton}" Content="Password..." Visibility="Collapsed"
                  ToolTip="Change the password for private tools"/>
          <Button x:Name="LockButton" Style="{StaticResource HeaderButton}" Content="Unlock" Visibility="Collapsed"
                  ToolTip="Show the private tools (Ctrl+Shift+U)"/>
          <Button x:Name="LookButton" Style="{StaticResource HeaderButton}" Content="Look" ToolTip="Light, dark, or the same as Windows. Used the next time the launcher starts."/>
          <Button x:Name="HelpButton" Style="{StaticResource HeaderButton}" Content="Help" ToolTip="How the launcher works (F1)"/>
          <Button x:Name="AboutButton" Style="{StaticResource HeaderButton}" Content="About" ToolTip="Version, licence and keyboard shortcuts"/>
          <Button x:Name="ExitButton" Style="{StaticResource HeaderButton}" Content="Exit" ToolTip="Close the launcher (Alt+F4)"/>
        </StackPanel>
      </Grid>
    </Border>

    <Border Grid.Row="1" Background="#FFFFFF" BorderBrush="#DADDE6" BorderThickness="0,0,0,1" Padding="20,10">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*" MaxWidth="460"/>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <Grid Grid.Column="0">
          <!-- Rounded search box: magnifier on the left, a clear button on the right, a blue ring while typing. -->
          <TextBox x:Name="SearchBox" Height="36" VerticalContentAlignment="Center" Foreground="#1F2430" CaretBrush="#1F2430"
                   ToolTip="Search by name, description or section (Ctrl+F). Enter starts the only match; Esc clears.">
            <TextBox.Template>
              <ControlTemplate TargetType="TextBox">
                <Border x:Name="Bd" CornerRadius="18" BorderThickness="1" BorderBrush="#C9CDD8" Background="#FFFFFF" Padding="38,0,36,0">
                  <ScrollViewer x:Name="PART_ContentHost" VerticalAlignment="Center" Focusable="False"/>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="Bd" Property="BorderBrush" Value="#8A90A2"/>
                  </Trigger>
                  <Trigger Property="IsKeyboardFocused" Value="True">
                    <Setter TargetName="Bd" Property="BorderBrush" Value="#2F80ED"/>
                    <Setter TargetName="Bd" Property="BorderThickness" Value="2"/>
                    <Setter TargetName="Bd" Property="Padding" Value="37,0,35,0"/>
                  </Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </TextBox.Template>
          </TextBox>
          <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="14" Foreground="#8A90A2" Margin="15,0,0,0"
                     VerticalAlignment="Center" HorizontalAlignment="Left" IsHitTestVisible="False"/>
          <TextBlock x:Name="SearchHint" Text="Search tools" Foreground="#8A90A2" Margin="40,0,0,0"
                     VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Button x:Name="SearchClear" Width="26" Height="26" Margin="0,0,6,0" HorizontalAlignment="Right" VerticalAlignment="Center"
                  Visibility="Collapsed" Cursor="Hand" Focusable="False" ToolTip="Clear the search (Esc)">
            <Button.Template>
              <ControlTemplate TargetType="Button">
                <Border x:Name="Cb" CornerRadius="13" Background="Transparent">
                  <TextBlock Text="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="#5A6072" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="Cb" Property="Background" Value="#E2E5EF"/>
                  </Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </Button.Template>
          </Button>
        </Grid>
        <StackPanel Grid.Column="2" Orientation="Horizontal">
          <Button x:Name="ViewButton" Style="{StaticResource QuietButton}" Margin="8,0,0,0" Content="View: Tiles"
                  ToolTip="Show the tools as tiles or as a compact list"/>
          <Button x:Name="ComposeButton" Style="{StaticResource QuietButton}" Margin="8,0,0,0" Content="Compose folders..." Visibility="Collapsed"
                  ToolTip="Folders with your Docker compose files, so Start it can start a web app that has no container yet"/>
          <Button x:Name="UpdateButton" Style="{StaticResource QuietButton}" Margin="8,0,0,0" Content="Updates: Off"
                  ToolTip="Look on GitHub, once a day, for newer versions of your apps (off until you turn it on)"/>
          <Button x:Name="FolderButton" Style="{StaticResource QuietButton}" Margin="8,0,0,0" Content="Tools folder..."
                  ToolTip="Choose the folder the launcher looks in for tools"/>
          <Button x:Name="RefreshButton" Style="{StaticResource QuietButton}" Margin="8,0,0,0" Content="Refresh"
                  ToolTip="Look for tools again (F5)"/>
        </StackPanel>
      </Grid>
    </Border>

    <DockPanel Grid.Row="2">
    <Border x:Name="TabBar" DockPanel.Dock="Top" BorderBrush="#DADDE6" BorderThickness="0,0,0,1" Padding="20,6,20,0" Visibility="Collapsed">
      <WrapPanel x:Name="TabPanel"/>
    </Border>
    <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Focusable="False">
      <StackPanel Margin="20,16,8,8">
        <TextBlock x:Name="EmptyText" Visibility="Collapsed" TextWrapping="Wrap" Foreground="#5A6072" FontSize="14" Margin="0,8,12,0"/>
        <StackPanel x:Name="ToolPanel"/>
      </StackPanel>
    </ScrollViewer>
    </DockPanel>

    <Border Grid.Row="3" Background="#FFFFFF" BorderBrush="#DADDE6" BorderThickness="0,1,0,0" Padding="20,6">
      <TextBlock x:Name="StatusText" Foreground="#5A6072" TextTrimming="CharacterEllipsis"/>
    </Border>
  </Grid>
</Window>
"@

    $reader = New-Object System.Xml.XmlNodeReader ([xml](Convert-LauncherColour $xaml))
    $window = [Windows.Markup.XamlReader]::Load($reader)
    $window.Add_SourceInitialized({ Set-LauncherTitleBar $this })
    $ui = @{}
    foreach ($n in 'LogoPlate', 'LogoImage', 'TitleText', 'SubtitleText', 'PasswordButton', 'LockButton', 'LookButton', 'HelpButton', 'AboutButton', 'ExitButton', 'SearchBox', 'SearchHint', 'SearchClear',
                   'ViewButton', 'ComposeButton', 'UpdateButton', 'FolderButton', 'RefreshButton', 'EmptyText', 'ToolPanel', 'StatusText', 'TabBar', 'TabPanel') {
        $ui[$n] = $window.FindName($n)
    }

    # Full height of the screen (above the taskbar) so every tile fits without
    # scrolling, 1060 wide, centred left to right.
    $workArea = [System.Windows.SystemParameters]::WorkArea
    # The profile's WindowWidth / WindowHeight, when set, are used instead (kept inside the screen).
    if ("$winWidth" -match '^\d+$') { $window.Width = [double]$winWidth }
    $window.Height = if ("$winHeight" -match '^\d+$') { [Math]::Min([double]$winHeight, $workArea.Height) } else { $workArea.Height }
    $window.Height = [Math]::Max($window.MinHeight, $window.Height)
    $window.Width  = [Math]::Max($window.MinWidth, [Math]::Min($window.Width, $workArea.Width - 40))
    $window.WindowStartupLocation = 'Manual'
    $window.Top  = $workArea.Top + [Math]::Max(0, ($workArea.Height - $window.Height) / 2)
    $window.Left = $workArea.Left + [Math]::Max(0, ($workArea.Width - $window.Width) / 2)

    if ($logo) { $ui.LogoImage.Source = $logo } else { $ui.LogoPlate.Visibility = 'Collapsed' }
    if ($winIcon) { $window.Icon = $winIcon }

    $ui.TitleText.Text = $title

    $dot = [string][char]0x00B7   # middle dot, kept out of the source so the file stays plain ASCII
    $bc = New-Object System.Windows.Media.BrushConverter
    $brushAccent    = $bc.ConvertFromString($accent)
    $brushHighlight = $bc.ConvertFromString($highlight)
    $brushBorder    = $bc.ConvertFromString((Convert-LauncherColour '#DADDE6'))
    $brushMuted     = $bc.ConvertFromString((Convert-LauncherColour '#5A6072'))
    $brushWarn      = $bc.ConvertFromString((Convert-LauncherColour '#A15C00'))
    $brushTile      = $bc.ConvertFromString((Convert-LauncherColour '#FFFFFF'))
    $brushDesc      = $bc.ConvertFromString((Convert-LauncherColour '#3A4052'))
    $brushTabHover  = $bc.ConvertFromString((Convert-LauncherColour '#E6E9F1'))
    # Tool names and category headings use the accent; in the dark look a lighter mix of it, so they read on dark tiles.
    $brushName = $brushAccent
    if ($script:LauncherDark) {
        $ac = [System.Windows.Media.ColorConverter]::ConvertFromString($accent)
        $brushName = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb([byte](($ac.R + 255 * 2) / 3), [byte](($ac.G + 255 * 2) / 3), [byte](($ac.B + 255 * 2) / 3)))
    }

    # Shared state for the event handlers below
    $state = @{ Tools = @(); Roots = @(); Shown = @(); Unlocked = $false; VaultOpenedByUs = $false; LastActivity = Get-Date }
    # View (Tiles or List) and the folded sections, both kept in settings.json.
    $state.View = if ([string]$settings['View'] -eq 'List') { 'List' } else { 'Tiles' }
    $state.Collapsed = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($c in @($settings['Collapsed'])) { if ($c) { $null = $state.Collapsed.Add([string]$c) } }
    $state.Tab = [string]$settings['Tab']

    # Newer versions on GitHub: only for launchers whose profile has "UpdateCheck": true (it shows
    # the Updates button), and then off on each PC until settings "UpdateCheck" is true (that button).
    # A launcher of private tools leaves it out, so their repo names are never sent anywhere.
    $updateAllowed = ConvertTo-LauncherBool (Get-LauncherValue @($p) @('UpdateCheck'))
    $dataDir = Split-Path -Parent $settingsPath
    $updateCachePath = Join-Path $dataDir 'update-check.json'
    $logPath = Join-Path $dataDir 'launcher.log'
    $updateAgent = ($AppName -replace '[^A-Za-z0-9]+', '-').Trim('-')
    if (-not $updateAgent) { $updateAgent = 'Launcher' }
    $state.UpdateOn = $updateAllowed -and (ConvertTo-LauncherBool $settings['UpdateCheck'])
    $state.UpdateCache = if ($state.UpdateOn) { Read-LauncherUpdateCache $updateCachePath } else { $null }
    $state.UpdateJob = $null

    # ------------------------------------------------------------ helpers
    $setStatus = {
        param([string]$Text)
        $ui.StatusText.Text = $Text
    }

    $showError = {
        param([string]$Text)
        $null = Show-LauncherMessage -Owner $window -Text $Text -Kind 'Warning' -Accent $accent -AccentText $accentText -Background $background
    }

    # Before a web app opens in the browser, check it answers. If it doesn't,
    # say so in the launcher's own look instead of a "can't reach this page"
    # tab. A web app with an Image on this PC gets its port from Docker, so a
    # port changed in the compose file is followed, and a stopped container
    # can be started from the message. Returns the address to open, or $null.
    $pump = { $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render) }
    $checkWebApp = {
        param([object]$Tool)
        $url = $Tool.Target
        if ($Tool.Mode -ne 'url' -or $url -notmatch '^https?://') { return $url }
        $useDocker = $Tool.Image -and (Test-LauncherLocalUrl $url)
        if (-not $Tool.CheckRunning -and -not $useDocker) { return $url }
        while ($true) {
            & $setStatus "Checking $($Tool.Name) is running..."
            $window.Cursor = [System.Windows.Input.Cursors]::Wait
            & $pump
            $box = $null
            try {
                if ($useDocker) {
                    $box = Get-LauncherContainer -Image $Tool.Image
                    $url = Get-LauncherContainerUrl -Url $Tool.Target -Container $box.Container
                }
                $up = (-not $Tool.CheckRunning) -or (Test-LauncherWebApp -Url $url)
            } finally { $window.Cursor = $null }
            if ($up) { return $url }

            & $setStatus "$($Tool.Name) isn't answering at $url."
            $buttons = @('Try again', 'Open anyway', 'Close')
            $plan = $null
            $text = "$($Tool.Name) didn't answer at $url, so it isn't running at the moment.`n`n"
            if ($box -and $box.Container -and -not $box.Container.Running) {
                $plan = @{ Kind = 'container'; Name = $box.Container.Name }
                $text = "$($Tool.Name)'s Docker container, $($box.Container.Name), is stopped.`n`n" +
                        "Press Start it and the launcher starts the container, then opens $($Tool.Name) once it answers."
                & $setStatus "$($Tool.Name)'s container, $($box.Container.Name), is stopped."
            } elseif ($box -and -not $box.DockerUp) {
                $text += "Docker isn't answering on this PC either ($($box.Error)). Start Docker Desktop and its container, give it a moment, then press Try again."
            } elseif ($box -and $box.Container) {
                $text += "Its Docker container, $($box.Container.Name), is running but the app isn't answering yet. Give it a moment, then press Try again."
            } elseif ($box) {
                # Docker is up but has no container for it: look in this PC's compose files.
                $svc = Find-LauncherComposeService -Image $Tool.Image -Paths @($settings['ComposeFiles'])
                if ($svc) {
                    $plan = @{ Kind = 'compose'; Name = $svc.Service; File = $svc.File; Folder = $svc.Folder }
                    $text = "There's no Docker container for $($Tool.Name) on this PC yet.`n`n" +
                            "It's the $($svc.Service) service in $($svc.File). Press Start it and the launcher runs docker compose up for that service only, then opens $($Tool.Name) once it answers."
                    & $setStatus "$($Tool.Name) has no container yet ($($svc.Service) in $($svc.File))."
                } else {
                    $text = "There's no Docker container for $($Tool.Name) on this PC yet.`n`n" +
                            "Start it with docker compose up -d in the folder with its compose file, then press Try again. To let the launcher start it for you, add the folder that holds its compose file with Compose folders... at the top of the launcher."
                }
            } else {
                $text += "If it runs in Docker, start its container (or the PC or NAS it runs on), give it a moment, then press Try again."
            }
            if ($plan) { $buttons = @('Start it', 'Open anyway', 'Close') }
            $pick = Show-LauncherMessage -Owner $window -Text $text -Kind 'Warning' -Heading "$($Tool.Name) isn't running" `
                        -Buttons $buttons -Accent $accent -AccentText $accentText -Background $background
            if ($pick -eq 'Open anyway') { return $url }
            if ($pick -eq 'Start it' -and $plan) {
                $name = $plan.Name
                & $setStatus "Starting $name..."
                $window.Cursor = [System.Windows.Input.Cursors]::Wait
                & $pump
                try {
                    $started = if ($plan.Kind -eq 'compose') {
                        Invoke-LauncherDocker @('compose', '-f', $plan.File, 'up', '-d', $plan.Name) -TimeoutMs 180000 -WorkingDirectory $plan.Folder
                    } else {
                        Invoke-LauncherDocker @('start', $name) -TimeoutMs 30000
                    }
                    if (-not $started.Ok) {
                        $window.Cursor = $null
                        & $showError "Couldn't start $name.`n`n$($started.Error)"
                        continue
                    }
                    # Wait up to 30 seconds for the app inside to answer.
                    $until = (Get-Date).AddSeconds(30)
                    while ((Get-Date) -lt $until) {
                        & $setStatus "Started $name. Waiting for $($Tool.Name) to answer..."
                        & $pump
                        $now = Get-LauncherContainer -Image $Tool.Image
                        $url = Get-LauncherContainerUrl -Url $Tool.Target -Container $now.Container
                        if (Test-LauncherWebApp -Url $url -TimeoutMs 1500) { return $url }
                        Start-Sleep -Milliseconds 500
                    }
                } finally { $window.Cursor = $null }
                continue
            }
            if ($pick -ne 'Try again') { return $null }
        }
    }

    $runAction = {
        param([hashtable]$Tag)
        $tool = $Tag.Tool
        try {
            switch ($Tag.Action) {
                'Open' {
                    if ($tool.Mode -eq 'url' -and $tool.Target) {
                        $openUrl = & $checkWebApp $tool
                        if (-not $openUrl) { break }
                        if ($openUrl -ne $tool.Target) { $tool = $tool.PSObject.Copy(); $tool.Target = $openUrl }
                    }
                    $result = Invoke-LauncherTool -Tool $tool
                    if ($result -eq 'cancelled') { & $setStatus "Didn't start $($tool.Name): the administrator prompt was cancelled." }
                    else { & $setStatus ("Started {0}{1} at {2:HH:mm}." -f $tool.Name, $(if ($tool.RequireAdmin) { ' as administrator' } else { '' }), (Get-Date)) }
                }
                'Admin' {
                    $result = Invoke-LauncherTool -Tool $tool -AsAdmin
                    if ($result -eq 'cancelled') { & $setStatus "Didn't start $($tool.Name): the administrator prompt was cancelled." }
                    else { & $setStatus ("Started {0} as administrator at {1:HH:mm}." -f $tool.Name, (Get-Date)) }
                }
                'Folder' { Open-LauncherPath $tool.ProjectPath }
                'Repo'   { Open-LauncherPath $tool.RepoUrl }
                'Help'   { Open-LauncherPath $tool.HelpPath }
                'Readme' { Open-LauncherPath $tool.ReadmePath }
            }
        } catch {
            & $showError $_.Exception.Message
            & $setStatus $_.Exception.Message
        }
    }

    $newButton = {
        param([string]$Text, [string]$Style, [string]$Tip, [hashtable]$Tag)
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $Text
        $b.Style = $window.FindResource($Style)
        $b.ToolTip = $Tip
        $b.Tag = $Tag
        $b.Add_Click({ param($s, $e) & $runAction $s.Tag; $e.Handled = $true })
        return $b
    }

    # Notes: missing build, or the build is older than the CHANGELOG
    $getNote = {
        param([object]$Tool)
        $note = $Tool.Warning
        if (-not $note -and -not $Tool.TargetSet -and @('exe', 'shortcut') -notcontains $Tool.Mode -and $Tool.Mode -ne 'html' -and $Tool.Mode -ne 'url' -and $Tool.Target -like "$($Tool.SourcePath)*") {
            $note = 'No build in Builds\ yet: runs the script from Source\.'
        }
        if (-not $note -and $Tool.BuildVersion -and $Tool.Version -and $Tool.BuildVersion -ne $Tool.Version) {
            $note = "Newest build is v$($Tool.BuildVersion); the CHANGELOG is at v$($Tool.Version)."
        }
        return $note
    }

    # Tool icon, or a letter badge in the accent when the tool has none.
    $newIcon = {
        param([object]$Tool, [int]$Size)
        $iconImage = if ($Tool.IconPath) { Get-LauncherImage -Path $Tool.IconPath } else { $null }
        if ($iconImage) {
            $img = New-Object System.Windows.Controls.Image
            $img.Source = $iconImage
            $img.Width = $Size; $img.Height = $Size
            [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($img, 'HighQuality')
            return $img
        }
        $badge = New-Object System.Windows.Controls.Border
        $badge.Width = $Size; $badge.Height = $Size
        $badge.CornerRadius = [Math]::Round($Size / 6)
        $badge.Background = $brushAccent
        $letter = New-Object System.Windows.Controls.TextBlock
        $letter.Text = $Tool.Name.Substring(0, 1).ToUpperInvariant()
        $letter.Foreground = [System.Windows.Media.Brushes]::White
        $letter.FontSize = [Math]::Round($Size * 0.46); $letter.FontWeight = 'SemiBold'
        $letter.HorizontalAlignment = 'Center'; $letter.VerticalAlignment = 'Center'
        $badge.Child = $letter
        return $badge
    }

    # "v1.27 available": a small badge when GitHub has a newer release; a click opens its page.
    $newUpdateBadge = {
        param([object]$Tool)
        if (-not $state.UpdateOn -or $Tool.Private) { return $null }
        $entry = Get-LauncherUpdateFor -Tool $Tool -Cache $state.UpdateCache
        if (-not $entry) { return $null }
        $have = if ($Tool.BuildVersion) { $Tool.BuildVersion } else { $Tool.Version }
        $pill = New-Object System.Windows.Controls.Border
        $pill.Background = $brushHighlight
        $pill.CornerRadius = 8
        $pill.Padding = '7,1,7,2'
        $pill.HorizontalAlignment = 'Left'
        $pill.VerticalAlignment = 'Center'
        $pill.Cursor = [System.Windows.Input.Cursors]::Hand
        $pill.Tag = [string]$entry.Url
        $pill.ToolTip = "A newer version is on GitHub: v$($entry.Version) (this PC has v$have).`nClick to open the release page.`n$($entry.Url)"
        $pillText = New-Object System.Windows.Controls.TextBlock
        $pillText.Text = "v$($entry.Version) available"
        $pillText.FontSize = 11; $pillText.FontWeight = 'SemiBold'
        $pillText.Foreground = [System.Windows.Media.Brushes]::White
        $pill.Child = $pillText
        $pill.Add_MouseLeftButtonUp({
            param($s, $e)
            $e.Handled = $true
            try {
                if ([string]$s.Tag -match '^https?://') { Open-LauncherPath ([string]$s.Tag) }
            } catch { & $showError "Couldn't open the release page: $($_.Exception.Message)" }
        })
        return $pill
    }

    $newTile = {
        param([object]$Tool)
        $border = New-Object System.Windows.Controls.Border
        $border.Width = 318
        $border.Margin = '0,0,12,12'
        $border.Padding = '14,14,14,8'
        $border.Background = $brushTile
        $border.BorderBrush = $brushBorder
        $border.BorderThickness = 1
        $border.CornerRadius = 6
        $border.Tag = @{ Tool = $Tool; Action = 'Open' }
        $border.ToolTip = if ($Tool.Target) { "Double-click to start`n$($Tool.Target)" } else { $Tool.Warning }
        $border.Add_MouseEnter({ $args[0].BorderBrush = $brushName })
        $border.Add_MouseLeave({ $args[0].BorderBrush = $brushBorder })
        $border.Add_MouseLeftButtonDown({
            param($s, $e)
            if ($e.ClickCount -eq 2 -and $s.Tag.Tool.Target) { & $runAction $s.Tag; $e.Handled = $true }
        })

        $stack = New-Object System.Windows.Controls.StackPanel

        # Top row: icon + name + version
        $top = New-Object System.Windows.Controls.DockPanel
        $icon = & $newIcon $Tool 48
        $icon.Margin = '0,0,12,0'
        $top.Children.Add($icon) | Out-Null
        [System.Windows.Controls.DockPanel]::SetDock($top.Children[0], 'Left')

        $names = New-Object System.Windows.Controls.StackPanel
        $names.VerticalAlignment = 'Center'
        $nameText = New-Object System.Windows.Controls.TextBlock
        $nameText.Text = $Tool.Name
        $nameText.FontSize = 15; $nameText.FontWeight = 'SemiBold'
        $nameText.Foreground = $brushName
        $nameText.TextTrimming = 'CharacterEllipsis'
        $names.Children.Add($nameText) | Out-Null

        $metaParts = @()
        if ($Tool.Version) { $metaParts += "v$($Tool.Version)" }
        $niceDate = Format-LauncherDate $Tool.Date
        if ($niceDate) { $metaParts += $niceDate }
        switch ($Tool.Mode) {
            'exe'        { if ($Tool.RequireAdmin) { $metaParts += 'needs admin' } }
            'shortcut'   { if ($Tool.RequireAdmin) { $metaParts += 'needs admin' } }
            'html'       { $metaParts += 'web page' }
            'url'        { $metaParts += 'web app' }
            'powershell' { $metaParts += 'script' }
            'python'     { $metaParts += 'Python script' }
            'cmd'        { $metaParts += 'batch file' }
        }
        $meta = New-Object System.Windows.Controls.TextBlock
        $meta.Text = ($metaParts -join "  $dot  ")
        $meta.Foreground = $brushMuted
        $meta.FontSize = 12
        $meta.Margin = '0,2,0,0'
        $meta.TextTrimming = 'CharacterEllipsis'
        $names.Children.Add($meta) | Out-Null
        $updateBadge = & $newUpdateBadge $Tool
        if ($updateBadge) { $updateBadge.Margin = '0,4,0,0'; $names.Children.Add($updateBadge) | Out-Null }
        $top.Children.Add($names) | Out-Null
        $stack.Children.Add($top) | Out-Null

        # Description: fixed height (3 lines) so tiles line up
        $desc = New-Object System.Windows.Controls.TextBlock
        $desc.Text = if ($Tool.Description) { $Tool.Description } else { $Tool.Folder }
        $desc.TextWrapping = 'Wrap'
        $desc.TextTrimming = 'WordEllipsis'
        $desc.Foreground = $brushDesc
        $desc.Margin = '0,10,0,8'
        $desc.LineHeight = 18
        $desc.LineStackingStrategy = 'BlockLineHeight'
        $desc.Height = 54
        $desc.ToolTip = $Tool.Description
        $stack.Children.Add($desc) | Out-Null

        $note = & $getNote $Tool
        if ($note) {
            $noteText = New-Object System.Windows.Controls.TextBlock
            $noteText.Text = $note
            $noteText.Foreground = $brushWarn
            $noteText.FontSize = 12
            $noteText.TextWrapping = 'Wrap'
            $noteText.Margin = '0,0,0,8'
            $stack.Children.Add($noteText) | Out-Null
        }

        # Buttons: start actions on the first line, links on the second, so
        # every tile has the same shape instead of wrapping wherever it runs
        # out of room.
        if ($Tool.Target) {
            $buttons = New-Object System.Windows.Controls.WrapPanel
            $openText = if ($Tool.RequireAdmin) { 'Open as admin' } else { 'Open' }
            $buttons.Children.Add((& $newButton $openText 'PrimaryButton' "Start $($Tool.Name)" @{ Tool = $Tool; Action = 'Open' })) | Out-Null
            if (-not $Tool.RequireAdmin -and @('exe', 'shortcut', 'powershell', 'cmd', 'python') -contains $Tool.Mode) {
                $buttons.Children.Add((& $newButton 'Run as admin' 'QuietButton' 'Start it as administrator (UAC prompt)' @{ Tool = $Tool; Action = 'Admin' })) | Out-Null
            }
            $stack.Children.Add($buttons) | Out-Null
        }
        $links = New-Object System.Windows.Controls.WrapPanel
        $links.Children.Add((& $newButton 'Folder' 'QuietButton' "Open $($Tool.ProjectPath)" @{ Tool = $Tool; Action = 'Folder' })) | Out-Null
        if ($Tool.HelpPath) {
            $links.Children.Add((& $newButton 'Help' 'QuietButton' "Open the help guide`n$($Tool.HelpPath)" @{ Tool = $Tool; Action = 'Help' })) | Out-Null
        } elseif ($Tool.ReadmePath) {
            $links.Children.Add((& $newButton 'Readme' 'QuietButton' "Open the README`n$($Tool.ReadmePath)" @{ Tool = $Tool; Action = 'Readme' })) | Out-Null
        }
        if ($Tool.RepoUrl) {
            $links.Children.Add((& $newButton 'GitHub' 'QuietButton' "Open the repo in the browser`n$($Tool.RepoUrl)" @{ Tool = $Tool; Action = 'Repo' })) | Out-Null
        }
        $stack.Children.Add($links) | Out-Null

        $border.Child = $stack
        return $border
    }

    # List view: one compact row per tool. Icon, name, version and description on one line,
    # the same buttons as a tile on the right.
    $newRow = {
        param([object]$Tool)
        $border = New-Object System.Windows.Controls.Border
        $border.Margin = '0,0,12,6'
        $border.Padding = '10,6,4,6'
        $border.Background = $brushTile
        $border.BorderBrush = $brushBorder
        $border.BorderThickness = 1
        $border.CornerRadius = 6
        $border.Tag = @{ Tool = $Tool; Action = 'Open' }
        $border.ToolTip = if ($Tool.Target) { "Double-click to start`n$($Tool.Target)" } else { $Tool.Warning }
        $border.Add_MouseEnter({ $args[0].BorderBrush = $brushName })
        $border.Add_MouseLeave({ $args[0].BorderBrush = $brushBorder })
        $border.Add_MouseLeftButtonDown({
            param($s, $e)
            if ($e.ClickCount -eq 2 -and $s.Tag.Tool.Target) { & $runAction $s.Tag; $e.Handled = $true }
        })

        $dock = New-Object System.Windows.Controls.DockPanel
        $icon = & $newIcon $Tool 28
        $icon.Margin = '0,0,10,0'
        [System.Windows.Controls.DockPanel]::SetDock($icon, 'Left')
        $dock.Children.Add($icon) | Out-Null

        # Buttons in fixed slots (Open, Run as admin, Folder, Help or Readme, GitHub) that share their
        # widths across every row, so each kind of button lines up in a column down the list.
        $buttons = New-Object System.Windows.Controls.Grid
        $buttons.VerticalAlignment = 'Center'
        foreach ($slot in 'Open', 'Admin', 'Folder', 'Help', 'Repo') {
            $cd = New-Object System.Windows.Controls.ColumnDefinition
            $cd.Width = [System.Windows.GridLength]::Auto
            $cd.SharedSizeGroup = "Row$slot"
            $buttons.ColumnDefinitions.Add($cd)
        }
        $put = {
            param([int]$Column, $Button)
            $Button.Margin = '6,0,0,0'; $Button.Padding = '10,3'
            [System.Windows.Controls.Grid]::SetColumn($Button, $Column)
            $buttons.Children.Add($Button) | Out-Null
        }
        if ($Tool.Target) {
            $openText = if ($Tool.RequireAdmin) { 'Open as admin' } else { 'Open' }
            & $put 0 (& $newButton $openText 'PrimaryButton' "Start $($Tool.Name)" @{ Tool = $Tool; Action = 'Open' })
            if (-not $Tool.RequireAdmin -and @('exe', 'shortcut', 'powershell', 'cmd', 'python') -contains $Tool.Mode) {
                & $put 1 (& $newButton 'Run as admin' 'QuietButton' 'Start it as administrator (UAC prompt)' @{ Tool = $Tool; Action = 'Admin' })
            }
        }
        & $put 2 (& $newButton 'Folder' 'QuietButton' "Open $($Tool.ProjectPath)" @{ Tool = $Tool; Action = 'Folder' })
        if ($Tool.HelpPath) {
            & $put 3 (& $newButton 'Help' 'QuietButton' "Open the help guide`n$($Tool.HelpPath)" @{ Tool = $Tool; Action = 'Help' })
        } elseif ($Tool.ReadmePath) {
            & $put 3 (& $newButton 'Readme' 'QuietButton' "Open the README`n$($Tool.ReadmePath)" @{ Tool = $Tool; Action = 'Readme' })
        }
        if ($Tool.RepoUrl) {
            & $put 4 (& $newButton 'GitHub' 'QuietButton' "Open the repo in the browser`n$($Tool.RepoUrl)" @{ Tool = $Tool; Action = 'Repo' })
        }
        [System.Windows.Controls.DockPanel]::SetDock($buttons, 'Right')
        $dock.Children.Add($buttons) | Out-Null
        $updateBadge = & $newUpdateBadge $Tool
        if ($updateBadge) {
            $updateBadge.Margin = '8,0,0,0'
            [System.Windows.Controls.DockPanel]::SetDock($updateBadge, 'Right')
            $dock.Children.Add($updateBadge) | Out-Null
        }

        $grid = New-Object System.Windows.Controls.Grid
        $grid.VerticalAlignment = 'Center'
        foreach ($w in 210, 70) {
            $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $w; $grid.ColumnDefinitions.Add($cd)
        }
        $grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
        $nameText = New-Object System.Windows.Controls.TextBlock
        $nameText.Text = $Tool.Name
        $nameText.FontSize = 14; $nameText.FontWeight = 'SemiBold'
        $nameText.Foreground = $brushName
        $nameText.TextTrimming = 'CharacterEllipsis'
        $nameText.VerticalAlignment = 'Center'
        $grid.Children.Add($nameText) | Out-Null
        $ver = New-Object System.Windows.Controls.TextBlock
        $ver.Text = if ($Tool.Version) { "v$($Tool.Version)" } elseif ($Tool.Mode -eq 'url') { 'web app' } else { '' }
        $ver.Foreground = $brushMuted; $ver.FontSize = 12
        $ver.VerticalAlignment = 'Center'
        [System.Windows.Controls.Grid]::SetColumn($ver, 1)
        $grid.Children.Add($ver) | Out-Null
        $note = & $getNote $Tool
        $desc = New-Object System.Windows.Controls.TextBlock
        $desc.Text = if ($note) { $note } elseif ($Tool.Description) { $Tool.Description } else { $Tool.Folder }
        $desc.Foreground = if ($note) { $brushWarn } else { $brushDesc }
        $desc.TextTrimming = 'CharacterEllipsis'
        $desc.VerticalAlignment = 'Center'
        $desc.Margin = '0,0,8,0'
        $desc.ToolTip = if ($note) { "$note`n$($Tool.Description)" } else { $Tool.Description }
        [System.Windows.Controls.Grid]::SetColumn($desc, 2)
        $grid.Children.Add($desc) | Out-Null
        $dock.Children.Add($grid) | Out-Null

        $border.Child = $dock
        return $border
    }

    # One tab: the section name and its count, underlined in the highlight colour when chosen.
    $newTab = {
        param([string]$Name, [int]$Count, [bool]$Selected, [bool]$Enabled)
        $tab = New-Object System.Windows.Controls.Border
        $tab.Padding = '14,7,14,6'
        $tab.Margin = '0,0,4,0'
        $tab.BorderThickness = '0,0,0,3'
        $tab.BorderBrush = if ($Selected) { $brushHighlight } else { [System.Windows.Media.Brushes]::Transparent }
        $tab.Background = [System.Windows.Media.Brushes]::Transparent
        $tab.CornerRadius = '4,4,0,0'
        $tab.Tag = $Name
        $line = New-Object System.Windows.Controls.StackPanel
        $line.Orientation = 'Horizontal'
        $t = New-Object System.Windows.Controls.TextBlock
        $t.Text = $Name
        $t.FontSize = 14
        $t.FontWeight = if ($Selected) { 'SemiBold' } else { 'Normal' }
        $t.Foreground = if ($Selected) { $brushName } else { $brushDesc }
        $line.Children.Add($t) | Out-Null
        $n = New-Object System.Windows.Controls.TextBlock
        $n.Text = "$Count"
        $n.FontSize = 12
        $n.Foreground = $brushMuted
        $n.Margin = '7,1,0,0'
        $n.VerticalAlignment = 'Center'
        $line.Children.Add($n) | Out-Null
        $tab.Child = $line
        if (-not $Enabled) { $tab.Opacity = 0.45; return $tab }
        $tab.Cursor = [System.Windows.Input.Cursors]::Hand
        $tab.Add_MouseEnter({ $args[0].Background = $brushTabHover })
        $tab.Add_MouseLeave({ $args[0].Background = [System.Windows.Media.Brushes]::Transparent })
        $tab.Add_MouseLeftButtonUp({
            param($s, $e)
            $state.Tab = [string]$s.Tag
            $settings['Tab'] = $state.Tab
            Save-LauncherSettings -Path $settingsPath -Settings $settings
            if ($ui.SearchBox.Text) { $ui.SearchBox.Text = '' } else { & $render }   # clearing the search renders
            $e.Handled = $true
        })
        return $tab
    }

    $saveFolds = {
        $settings['Collapsed'] = @($state.Collapsed | Sort-Object)
        Save-LauncherSettings -Path $settingsPath -Settings $settings
    }

    $render = {
        $panel = $ui.ToolPanel
        [System.Windows.Controls.Grid]::SetIsSharedSizeScope($panel, $true)   # list rows line their buttons up
        $panel.Children.Clear()
        $query = $ui.SearchBox.Text.Trim()
        $shown = @($state.Tools | Where-Object {
            if (-not $query) { return $true }
            $q = "*$query*"
            ($_.Name -like $q) -or ($_.Description -like $q) -or ($_.Category -like $q) -or ($_.Folder -like $q)
        })
        $state.Shown = $shown

        if ($state.Tools.Count -eq 0) {
            $where = if ($state.Roots.Count) { $state.Roots -join '; ' } else { '(no folder set)' }
            $ui.EmptyText.Text = "No tools found in $where.`n`nEach tool needs its own folder there with a Builds\ or Source\ folder inside. Use 'Tools folder...' to choose a different folder."
            $ui.EmptyText.Visibility = 'Visible'
            return
        }
        if ($shown.Count -eq 0) {
            $ui.EmptyText.Text = "No tools match '$query'. Press Esc to clear the search."
            $ui.EmptyText.Visibility = 'Visible'
            return
        }
        $ui.EmptyText.Visibility = 'Collapsed'

        $sectionOf = { if ($_.Category) { $_.Category } else { $defaultCategory } }
        $orderBy = @{ Expression = {
                $i = [array]::IndexOf([object[]]$categoryOrder, $_.Name)
                if ($i -lt 0) { 1000 } else { $i }
            } }
        $groups = $shown | Group-Object $sectionOf
        $ordered = $groups | Sort-Object $orderBy, Name

        if ($sectionTabs) {
            # Tabs: every section with tools gets a tab. Without a search only the chosen tab's tools
            # show; while searching, every match shows under its section heading, and the tabs give
            # the number of matches (sections with none are dimmed).
            $ui.TabBar.Visibility = 'Visible'
            $ui.TabPanel.Children.Clear()
            $allGroups = @($state.Tools | Group-Object $sectionOf | Sort-Object $orderBy, Name)
            $names = @($allGroups | ForEach-Object { $_.Name })
            if ($names -notcontains $state.Tab) { $state.Tab = $names[0] }
            foreach ($ag in $allGroups) {
                $hits = @($ordered | Where-Object { $_.Name -eq $ag.Name })
                $count = if ($query) { if ($hits) { $hits[0].Count } else { 0 } } else { $ag.Count }
                $selected = (-not $query) -and ($ag.Name -eq $state.Tab)
                $ui.TabPanel.Children.Add((& $newTab $ag.Name $count $selected ((-not $query) -or $count -gt 0))) | Out-Null
            }
            if (-not $query) { $ordered = @($ordered | Where-Object { $_.Name -eq $state.Tab }) }
        } else {
            $ui.TabBar.Visibility = 'Collapsed'
        }

        foreach ($g in $ordered) {
            # A search opens every section that holds a match; otherwise folded sections stay folded.
            $folded = (-not $sectionTabs) -and (-not $query) -and $state.Collapsed.Contains($g.Name)
            if ($sectionTabs -and -not $query) {
                $box = if ($state.View -eq 'List') { New-Object System.Windows.Controls.StackPanel } else { New-Object System.Windows.Controls.WrapPanel }
                foreach ($t in ($g.Group | Sort-Object Name)) {
                    $box.Children.Add($(if ($state.View -eq 'List') { & $newRow $t } else { & $newTile $t })) | Out-Null
                }
                $panel.Children.Add($box) | Out-Null
                continue
            }
            $header = New-Object System.Windows.Controls.Border
            $header.Background = [System.Windows.Media.Brushes]::Transparent
            $header.Margin = '0,4,12,10'
            $header.Tag = $g.Name
            if (-not $query -and -not $sectionTabs) {
                $header.Cursor = [System.Windows.Input.Cursors]::Hand
                $header.ToolTip = if ($folded) { 'Click to open this section' } else { 'Click to fold this section away' }
                $header.Add_MouseLeftButtonUp({
                    param($s, $e)
                    $name = [string]$s.Tag
                    if (-not $state.Collapsed.Remove($name)) { $null = $state.Collapsed.Add($name) }
                    & $saveFolds
                    & $render
                    $e.Handled = $true
                })
            }
            $line = New-Object System.Windows.Controls.DockPanel
            $chev = New-Object System.Windows.Controls.TextBlock
            $chev.Text = if ($folded) { [string][char]0xE76C } else { [string][char]0xE70D }   # chevron right / down
            if ($sectionTabs) { $chev.Visibility = 'Collapsed' }
            $chev.FontFamily = 'Segoe MDL2 Assets'; $chev.FontSize = 10
            $chev.Foreground = $brushMuted
            $chev.VerticalAlignment = 'Center'; $chev.Width = 14; $chev.Margin = '0,1,4,0'
            $line.Children.Add($chev) | Out-Null
            $bar = New-Object System.Windows.Controls.Border
            $bar.Width = 4; $bar.CornerRadius = 2; $bar.Background = $brushHighlight; $bar.Margin = '0,1,8,1'
            $line.Children.Add($bar) | Out-Null
            $h = New-Object System.Windows.Controls.TextBlock
            $h.Text = "$($g.Name)  ($($g.Count))"
            $h.FontSize = 14; $h.FontWeight = 'SemiBold'
            $h.Foreground = $brushName
            $line.Children.Add($h) | Out-Null
            $header.Child = $line
            $panel.Children.Add($header) | Out-Null
            if ($folded) { continue }

            if ($state.View -eq 'List') {
                $box = New-Object System.Windows.Controls.StackPanel
                $box.Margin = '0,0,0,12'
                foreach ($t in ($g.Group | Sort-Object Name)) { $box.Children.Add((& $newRow $t)) | Out-Null }
            } else {
                $box = New-Object System.Windows.Controls.WrapPanel
                $box.Margin = '0,0,0,10'
                foreach ($t in ($g.Group | Sort-Object Name)) { $box.Children.Add((& $newTile $t)) | Out-Null }
            }
            $panel.Children.Add($box) | Out-Null
        }
    }

    $scan = {
        $state.Roots = @(Resolve-LauncherRoots -LauncherProfile $p -LauncherHome $LauncherHome -Settings $settings)
        $privateRoots = @(Resolve-LauncherRoots -LauncherProfile $p -LauncherHome $LauncherHome -Key 'PrivateRoots')
        $state.Tools = @(Get-LauncherTools -LauncherProfile $p -Roots $state.Roots -PrivateRoots $privateRoots -IncludePrivate:($state.Unlocked) -UrlOverrides $settings['Urls'])
        $ui.ComposeButton.Visibility = if (@($state.Tools | Where-Object { $_.Image }).Count) { 'Visible' } else { 'Collapsed' }
        $count = $state.Tools.Count
        $toolWord = if ($count -eq 1) { 'tool' } else { 'tools' }
        $sub = if ($subtitle) { "$subtitle  $dot  " } else { '' }
        $ui.SubtitleText.Text = "$sub$count $toolWord"
        & $render
        $where = if ($state.Roots.Count) { $state.Roots -join '; ' } else { '(no folder)' }
        & $setStatus ("{0} {1} in {2}  $dot  looked at {3:HH:mm}" -f $count, $toolWord, $where, (Get-Date))
    }

    # ------------------------------------------------------- private lock
    $forceRender = {
        # Let the status bar repaint before a UAC prompt blocks the window.
        $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
    }

    $showUnlocked = {
        param([bool]$On)
        # One button for both: Unlock while locked, Lock while unlocked (Ctrl+Shift+U does the same).
        $ui.LockButton.Visibility = if ($privateLock) { 'Visible' } else { 'Collapsed' }
        $ui.LockButton.Content = if ($On) { 'Lock' } else { 'Unlock' }
        $ui.LockButton.ToolTip = if ($On) { 'Hide the private tools again (Ctrl+Shift+U)' } else { 'Show the private tools: asks for the password (Ctrl+Shift+U)' }
        $ui.PasswordButton.Visibility = if ($On) { 'Visible' } else { 'Collapsed' }
    }

    $unlock = {
        if (-not $privateLock -or $state.Unlocked) { return }
        $stored = $settings['PrivatePassword']
        $password = $null
        if (-not $stored) {
            $password = Show-LauncherPasswordDialog -Owner $window -Title 'Set a password' -AskTwice -Accent $accent -AccentText $accentText `
                -Prompt $(if ($vault) { 'Choose the password for private tools. Use the same password as the vault (BitLocker), so one password opens both.' } else { 'Choose the password for private tools.' })
            if (-not $password) { return }
            $settings['PrivatePassword'] = New-LauncherPasswordHash -Password $password
            Save-LauncherSettings -Path $settingsPath -Settings $settings
        } else {
            $password = Show-LauncherPasswordDialog -Owner $window -Title 'Unlock' -Prompt 'Password' -Accent $accent -AccentText $accentText
            if (-not $password) { return }
            if (-not (Test-LauncherPassword -Password $password -Stored $stored)) {
                Start-Sleep -Milliseconds 800   # slows down guessing
                & $setStatus 'Wrong password.'
                $password.Dispose()
                return
            }
        }

        $vaultNote = ''
        if ($vault -and (Test-Path -LiteralPath $vault.Image -PathType Leaf) -and -not (Test-LauncherVaultOpen $vault)) {
            & $setStatus 'Unlocking the vault (accept the administrator prompt)...'
            & $forceRender
            $r = Invoke-LauncherVault -Action Unlock -Vault $vault -Password $password -AppName $AppName
            switch ($r.Result) {
                'ok'        { $state.VaultOpenedByUs = $true }
                'cancelled' { $vaultNote = ' The vault is still locked: the administrator prompt was cancelled.' }
                default     {
                    $vaultNote = ' The vault is still locked.'
                    & $showError "Windows couldn't unlock the vault:`n$($r.Message)`n`nThe vault's BitLocker password has to be the same as the launcher password."
                }
            }
        }
        $password.Dispose()
        $state.Unlocked = $true
        $state.LastActivity = Get-Date
        & $showUnlocked $true
        & $scan
        $idleNote = if ($idleMinutes -gt 0) { " They hide again after $idleMinutes minutes idle, or when the launcher closes." } else { ' They hide again when the launcher closes.' }
        & $setStatus ("Private tools unlocked.$idleNote$vaultNote")
    }

    $lock = {
        param([string]$Reason = 'manual')
        if (-not $state.Unlocked -and -not $state.VaultOpenedByUs) { return }
        $state.Unlocked = $false
        & $showUnlocked $false
        $note = 'Private tools hidden.'
        if ($vault -and (Test-LauncherVaultOpen $vault)) {
            $running = @(Get-LauncherProcessesIn $vault.MountPath)
            $doLock = $true
            if ($running.Count -gt 0) {
                if ($Reason -eq 'idle') {
                    $doLock = $false
                } else {
                    $answer = Show-LauncherMessage -Owner $window -Kind 'Warning' -Accent $accent -AccentText $accentText -Background $background `
                        -Text "$($running -join ', ') is still running from the vault.`n`nLock the vault anyway? Close the tool first if you can, or leave the vault unlocked for now." `
                        -Buttons @('Lock the vault', 'Leave it unlocked')
                    $doLock = ($answer -eq 'Lock the vault')
                }
            }
            if ($doLock) {
                & $setStatus 'Locking the vault (accept the administrator prompt)...'
                & $forceRender
                $r = Invoke-LauncherVault -Action Lock -Vault $vault -AppName $AppName
                switch ($r.Result) {
                    'ok'        { $state.VaultOpenedByUs = $false; $note = 'Private tools hidden and the vault locked.' }
                    'cancelled' { $note = 'Private tools hidden, but the vault is still unlocked: the administrator prompt was cancelled.' }
                    default     { $note = "Private tools hidden, but the vault didn't lock: $($r.Message)" }
                }
            } else {
                $note = "Private tools hidden. The vault stays unlocked while $($running -join ', ') runs from it."
            }
        } else {
            $state.VaultOpenedByUs = $false
        }
        if ($Reason -ne 'closing') {
            & $scan
            if ($Reason -eq 'idle') { $note = "$note (idle for $idleMinutes minutes)" }
            & $setStatus $note
        }
    }

    # ------------------------------------------------------------ events
    $ui.SearchBox.Add_TextChanged({
        $ui.SearchHint.Visibility = if ($ui.SearchBox.Text) { 'Collapsed' } else { 'Visible' }
        $ui.SearchClear.Visibility = if ($ui.SearchBox.Text) { 'Visible' } else { 'Collapsed' }
        & $render
    })
    $ui.SearchClear.Add_Click({ $ui.SearchBox.Text = ''; $ui.SearchBox.Focus() | Out-Null })
    $ui.SearchBox.Add_KeyDown({
        $e = $args[1]
        if ($e.Key -eq 'Escape') { $ui.SearchBox.Text = ''; $e.Handled = $true }
        elseif ($e.Key -eq 'Return') {
            $runnable = @($state.Shown | Where-Object { $_.Target })
            if ($runnable.Count -eq 1) { & $runAction @{ Tool = $runnable[0]; Action = 'Open' } }
            elseif ($runnable.Count -gt 1) { & $setStatus "$($runnable.Count) tools match. Type a bit more, or double-click one." }
            $e.Handled = $true
        }
    })
    $ui.RefreshButton.Add_Click({ & $scan })
    $setViewText = { $ui.ViewButton.Content = "View: $($state.View)" }
    & $setViewText
    $ui.ViewButton.Add_Click({
        $state.View = if ($state.View -eq 'List') { 'Tiles' } else { 'List' }
        $settings['View'] = $state.View
        Save-LauncherSettings -Path $settingsPath -Settings $settings
        & $setViewText
        & $render
        & $setStatus $(if ($state.View -eq 'List') { 'Showing the tools as a compact list.' } else { 'Showing the tools as tiles.' })
    })
    $ui.FolderButton.Add_Click({
        Initialize-LauncherFolderDialog
        $dlg = New-Object HomeTools.FolderDialog
        $dlg.Description = "Choose the folder that holds the tool folders (each with Builds\ and Source\ inside)."
        $dlg.ShowNewFolderButton = $false
        if ($state.Roots.Count -and (Test-Path -LiteralPath $state.Roots[0])) { $dlg.SelectedPath = $state.Roots[0] }
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $settings['Roots'] = @($dlg.SelectedPath)
            Save-LauncherSettings -Path $settingsPath -Settings $settings
            & $scan
        }
    })
    $ui.ComposeButton.Add_Click({
        $now = Show-LauncherComposeDialog -Owner $window -Folders @($settings['ComposeFiles']) -Accent $accent -AccentText $accentText
        if ($null -eq $now) { return }
        $settings['ComposeFiles'] = @($now)
        Save-LauncherSettings -Path $settingsPath -Settings $settings
        & $setStatus $(if (@($now).Count) { "Compose folders saved: $(@($now) -join '; ')." } else { 'No compose folders now.' })
    })
    # --------------------------------------------- newer versions on GitHub
    # The check runs in a background runspace (each request can take up to 15 s), so the
    # window never waits for it. The runspace gets copies of the few functions it needs.
    $updateFunctions = 'Write-LauncherLog', 'Get-LauncherApiBase', 'Get-LauncherLatestRelease', 'Read-LauncherJson',
                       'Read-LauncherUpdateCache', 'Save-LauncherUpdateCache', 'ConvertFrom-LauncherStamp', 'Invoke-LauncherUpdateCheck'
    $countNewer = { @($state.Tools | Where-Object { -not $_.Private -and (Get-LauncherUpdateFor -Tool $_ -Cache $state.UpdateCache) }).Count }
    $updateTimer = New-Object System.Windows.Threading.DispatcherTimer
    $updateTimer.Interval = [TimeSpan]::FromMilliseconds(500)
    $updateTimer.Add_Tick({
        $job = $state.UpdateJob
        if (-not $job) { return }
        if (-not $job.Handle.IsCompleted) {
            # Still checking: show what's been found so far, at most every 3 seconds.
            if (((Get-Date) - $job.Shown).TotalSeconds -lt 3) { return }
            $job.Shown = Get-Date
            $stamp = try { (Get-Item -LiteralPath $updateCachePath -ErrorAction Stop).LastWriteTimeUtc } catch { $null }
            if ($stamp -and $stamp -ne $job.Stamp) {
                $job.Stamp = $stamp
                $state.UpdateCache = Read-LauncherUpdateCache $updateCachePath
                & $render
            }
            return
        }
        $updateTimer.Stop()
        $state.UpdateJob = $null
        $asked = 0
        try {
            $out = @($job.Shell.EndInvoke($job.Handle))
            if ($out.Count) { $asked = [int]$out[-1] }
            foreach ($err in @($job.Shell.Streams.Error)) { Write-LauncherLog $logPath "Update check: $($err.Exception.Message)" }
        } catch {
            Write-LauncherLog $logPath "Update check stopped: $($_.Exception.Message)"
        } finally { $job.Shell.Dispose() }
        if (-not $state.UpdateOn) { return }
        $state.UpdateCache = Read-LauncherUpdateCache $updateCachePath
        & $render
        $newer = & $countNewer
        $what = if ($newer -eq 1) { '1 app has a newer version' } elseif ($newer) { "$newer apps have a newer version" } else { 'nothing newer' }
        if ($asked -gt 0) { & $setStatus ("Looked on GitHub at {0:HH:mm}: {1}." -f (Get-Date), $what) }
    })
    $startUpdateCheck = {
        if (-not $state.UpdateOn -or $state.UpdateJob) { return }
        $repos = @($state.Tools | Where-Object { $_.GitHubRepo -and -not $_.Private } | ForEach-Object { $_.GitHubRepo } | Sort-Object -Unique)
        if ($repos.Count -eq 0) { return }
        $defs = foreach ($n in $updateFunctions) { "function $n {`n$((Get-Item -LiteralPath "function:$n").ScriptBlock)`n}" }
        $code = "param(`$Repos, `$CachePath, `$LogPath, `$ApiBase, `$UserAgent, `$TimeoutMs, `$Hours, `$Shared)`n" + ($defs -join "`n") + @'

$script:LauncherUpdateTimeoutMs = $TimeoutMs
$script:LauncherUpdateHours = $Hours
$r = Invoke-LauncherUpdateCheck -Repos $Repos -CachePath $CachePath -LogPath $LogPath -ApiBase $ApiBase -UserAgent $UserAgent -TimeoutMs $TimeoutMs -Shared $Shared
$r.Asked
'@
        $shared = [hashtable]::Synchronized(@{ Stop = $false; Request = $null })
        $shell = [powershell]::Create()
        $null = $shell.AddScript($code).AddArgument($repos).AddArgument($updateCachePath).AddArgument($logPath).
            AddArgument((Get-LauncherApiBase)).AddArgument($updateAgent).AddArgument($script:LauncherUpdateTimeoutMs).AddArgument($script:LauncherUpdateHours).AddArgument($shared)
        $state.UpdateJob = @{ Shell = $shell; Handle = $shell.BeginInvoke(); Shown = Get-Date; Stamp = $null; Shared = $shared }
        $updateTimer.Start()
    }
    $setUpdateText = {
        $ui.UpdateButton.Content = if ($state.UpdateOn) { 'Updates: On' } else { 'Updates: Off' }
        $ui.UpdateButton.ToolTip = if ($state.UpdateOn) { 'Looking on GitHub once a day for newer versions of your apps. Click to stop.' } else { 'Look on GitHub, once a day, for newer versions of your apps (off until you turn it on)' }
    }
    if ($updateAllowed) { & $setUpdateText } else { $ui.UpdateButton.Visibility = 'Collapsed' }
    $ui.UpdateButton.Add_Click({
        $state.UpdateOn = -not $state.UpdateOn
        $settings['UpdateCheck'] = $state.UpdateOn
        Save-LauncherSettings -Path $settingsPath -Settings $settings
        & $setUpdateText
        if ($state.UpdateOn) {
            $state.UpdateCache = Read-LauncherUpdateCache $updateCachePath
            & $render
            & $setStatus 'Looking on GitHub for newer versions of your apps (once a day)...'
            & $startUpdateCheck
        } else {
            & $render
            & $setStatus 'No longer looking on GitHub for newer versions.'
        }
    })
    $window.Add_Closing({
        # A check still running is simply dropped; what it found so far is already saved.
        $job = $state.UpdateJob
        if ($job) {
            $updateTimer.Stop()
            # Abort the request in progress and BeginStop (not Stop), so a request waiting on
            # GitHub doesn't keep the launcher running for up to 15 s after its window has gone.
            $job.Shared.Stop = $true
            try { if ($job.Shared.Request) { $job.Shared.Request.Abort() } } catch { Write-Verbose "Update check request not aborted: $($_.Exception.Message)" }
            try { $null = $job.Shell.BeginStop($null, $null) } catch { Write-Verbose "Update check not stopped cleanly: $($_.Exception.Message)" }
            $state.UpdateJob = $null
        }
    })

    $ui.LockButton.Add_Click({ if ($state.Unlocked) { & $lock 'manual' } else { & $unlock } })
    & $showUnlocked $false
    $ui.PasswordButton.Add_Click({
        $current = Show-LauncherPasswordDialog -Owner $window -Title 'Change password' -Prompt 'Current password' -Accent $accent -AccentText $accentText
        if (-not $current) { return }
        $ok = Test-LauncherPassword -Password $current -Stored $settings['PrivatePassword']
        $current.Dispose()
        if (-not $ok) { & $setStatus 'Wrong password: nothing changed.'; return }
        $new = Show-LauncherPasswordDialog -Owner $window -Title 'Change password' -AskTwice -Accent $accent -AccentText $accentText `
            -Prompt $(if ($vault) { 'New password. Change the vault''s BitLocker password to match, so one password still opens both.' } else { 'New password' })
        if (-not $new) { return }
        $settings['PrivatePassword'] = New-LauncherPasswordHash -Password $new
        $new.Dispose()
        Save-LauncherSettings -Path $settingsPath -Settings $settings
        & $setStatus 'Password changed.'
    })
    $ui.AboutButton.Add_Click({
        $lines = @(
            "$AppName v$AppVersion$(if ($AppDate) { " ($AppDate)" })",
            "Built on $script:EngineName v$script:EngineVersion.",
            '',
            "$AppCopyright. MIT licence.",
            '',
            'Finds the tools in:',
            "    $($state.Roots -join "`n    ")",
            '',
            'Shortcuts: Ctrl+F search, Enter start the only match, Esc clear, F5 refresh.',
            "Settings: $settingsPath"
        )
        if ($AppNote) { $lines += @('', $AppNote) }
        if ($state.Unlocked) { $lines += @('', 'Private tools are unlocked. Lock (or Ctrl+Shift+U) hides them again.') }
        $null = Show-LauncherMessage -Owner $window -Text ($lines -join "`n") -Kind 'Information' -Heading "About $AppName" -Buttons @('Close') `
            -Accent $accent -AccentText $accentText -Background $background
    })
    # Look: Light -> Dark -> Follow Windows. Saved now; used the next time the launcher starts.
    $state.ThemeMode = $themeMode
    $setLookText = { $ui.LookButton.Content = switch ($state.ThemeMode) { 'Dark' { 'Look: Dark' } 'System' { 'Look: Auto' } default { 'Look: Light' } } }
    & $setLookText
    $ui.LookButton.Add_Click({
        $state.ThemeMode = switch ($state.ThemeMode) { 'Light' { 'Dark' } 'Dark' { 'System' } default { 'Light' } }
        $settings['Theme'] = $state.ThemeMode
        Save-LauncherSettings -Path $settingsPath -Settings $settings
        & $setLookText
        $word = switch ($state.ThemeMode) { 'Dark' { 'Dark look' } 'System' { 'The same look as Windows' } default { 'Light look' } }
        & $setStatus "$word from the next time the launcher starts."
    })
    $showHelp = {
        # Pages: "=== Page", "## Heading", "- bullet", "1. step" (see Show-LauncherHelp).
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.AddRange([string[]]@(
            '=== Getting started',
            '## What it does',
            "$title lists every tool in the folders it looks in, as a tile or as a row in a list, with one tab for each section.",
            '## Start a tool',
            '1. Find its tile: click its tab, or type part of its name in the search box.',
            '2. Double-click the tile, or press Open.',
            '- Run as admin starts it as administrator (Windows asks first).',
            "- A tile says when a tool has no build yet, so there's nothing to start.",
            '',
            '=== Finding tools',
            '## Search',
            "- Type in the search box (Ctrl+F) to find a tool by its name, its description or its section.",
            $(if ($sectionTabs) { '- While you search, matches from every tab show, and each tab gives its number of matches.' } else { '- Sections that hold a match open while you search.' }),
            '- Enter starts the only match. Esc clears the search.',
            $(if ($sectionTabs) { '## Tabs' } else { '## Sections' }),
            $(if ($sectionTabs) { '- Each section has a tab along the top: click one to show its tools. The launcher remembers the last tab.' } else { "- Click a section's heading to fold it away or open it again. The launcher remembers which are folded." }),
            "- A tool's section comes from Category in its launcher.json.",
            '## Tiles or a list',
            '- View switches between tiles and a compact list. The launcher remembers your choice.',
            '',
            '=== On each tile',
            '## Buttons',
            '- Open starts the tool, and Run as admin starts it as administrator.',
            "- Folder opens the tool's folder.",
            '- Readme, Help and GitHub open its README, its guide and its GitHub page, when it has them.',
            "- The version and date are the newest build's.",
            '## Web apps',
            "- A web app is checked before the browser opens. If it isn't answering, the launcher says so (start its container, then Try again) instead of opening a page that can't be reached.",
            "- A web app on this PC whose Docker image the launcher knows opens on the port its container uses.",
            '- A stopped container, or an app in one of your Compose folders... with no container yet, can be started from that message with Start it.'
        ))
        if ($updateAllowed) {
            $lines.AddRange([string[]]@('',
                '=== Updates',
                '## Newer versions on GitHub',
                "- Updates: Off / On (off to start with) turns on a check for newer versions.",
                "- While it's on, the launcher asks GitHub, at most once a day for each app, for the newest release of the app's GitHub repo (from its launcher.json, build.json or git link, else the launcher's GitHub owner and the app's folder name, as on a PC set up from the kit).",
                "- When it's newer than the version on this PC, the tile shows a small 'v1.xx available' badge. Click the badge to open the release page.",
                '## What it sends',
                '- Only GitHub''s public release list is read: no account, password or details about this PC are sent. Private repos and apps without a repo are skipped.',
                '- If GitHub is slow (15 seconds) or says too many checks for now, the launcher tries again later and notes it in launcher.log, beside settings.json. The answers are kept in update-check.json in the same folder.'))
        }
        # Private tools are only explained once they're unlocked, so the Help gives nothing away.
        if ($privateLock -and $state.Unlocked) {
            $lines.AddRange([string[]]@('',
                '=== Private tools',
                '## Unlock and lock',
                '- Private tools show while unlocked with your password (the Unlock button or Ctrl+Shift+U).',
                "- Lock, closing the launcher or $idleMinutes minutes without use hides them again.",
                '- Password... (shown while unlocked) changes the password.'))
            if ($vault) { $lines.Add('- Unlocking also opens the Private vault (Windows asks for administrator rights), and locking closes it.') }
        }
        # A launcher can add its own pages with "HelpPages" in its profile: a list of
        # lines in the same "=== Page" format.
        $extra = @(Get-LauncherValue @($p) @('HelpPages'))
        if ($extra.Count -gt 0 -and $extra[0]) { $lines.Add(''); foreach ($x in $extra) { $lines.Add([string]$x) } }
        $lines.AddRange([string[]]@('',
            '=== More',
            '## The tools folder',
            '- Tools folder... chooses where the launcher looks.',
            '- Refresh (F5) looks again after you add or build a tool.',
            '## Look',
            '- Look switches between Light, Dark and the same as Windows. The new look is used the next time the launcher starts.',
            '## Keys',
            '- Ctrl+F: search',
            '- Enter: start the only match',
            '- Esc: clear the search',
            '- F5: refresh',
            '- F1: this help'))
        if ($privateLock -and $state.Unlocked) { $lines.Add('- Ctrl+Shift+U: unlock or lock') }
        $lines.Add('## Looking in')
        foreach ($r in $state.Roots) { $lines.Add("- $r") }
        Show-LauncherHelp -Owner $window -Text ($lines -join "`n") -Title "$title Help" `
            -Accent $accent -AccentText $accentText -Background $background -HeadingColour $(if ($script:LauncherDark) { $highlight } else { $accent })
    }
    $ui.HelpButton.Add_Click($showHelp)
    # Exit closes the window the same way as the title bar's X, so the Closing
    # handler still re-locks private tools and the vault.
    $ui.ExitButton.Add_Click({ $window.Close() })
    $window.Add_PreviewKeyDown({
        $e = $args[1]
        $ctrl = ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne 0
        $shift = ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Shift) -ne 0
        if ($e.Key -eq 'F5') { & $scan; $e.Handled = $true }
        elseif ($e.Key -eq 'F1') { & $showHelp; $e.Handled = $true }
        elseif ($privateLock -and $ctrl -and $shift -and $e.Key -eq 'U') {
            if ($state.Unlocked) { & $lock 'manual' } else { & $unlock }
            $e.Handled = $true
        }
        elseif ($ctrl -and $e.Key -eq 'F') { $ui.SearchBox.Focus() | Out-Null; $ui.SearchBox.SelectAll(); $e.Handled = $true }
    })
    $window.Add_ContentRendered({
        # The window has drawn: the loading popup can go.
        if ($script:LauncherSplash) { Close-LauncherSplash; [void]$window.Activate() }
        $ui.SearchBox.Focus() | Out-Null
        & $startUpdateCheck   # only when Updates is on; anything checked today comes from the cache
    })

    if ($privateLock) {
        # Anything the person does in the window counts as activity.
        $window.Add_PreviewMouseMove({ $state.LastActivity = Get-Date })
        $window.Add_PreviewMouseDown({ $state.LastActivity = Get-Date })
        $window.Add_PreviewKeyDown({ $state.LastActivity = Get-Date })
        if ($idleMinutes -gt 0) {
            $idleTimer = New-Object System.Windows.Threading.DispatcherTimer
            $idleTimer.Interval = [TimeSpan]::FromSeconds(30)
            $idleTimer.Add_Tick({
                if ($state.Unlocked -and ((Get-Date) - $state.LastActivity).TotalMinutes -ge $idleMinutes) {
                    & $lock 'idle'
                }
            })
            $idleTimer.Start()
        }
        # Closing re-locks: hides the tiles and locks the vault if it was opened.
        $window.Add_Closing({
            if ($state.Unlocked -or $state.VaultOpenedByUs) { & $lock 'closing' }
        })
    }

    Update-LauncherSplash -Percent $script:LauncherSplash.ScanFrom -Step ('Finding your apps' + [char]0x2026) -Detail ''
    & $scan
    Update-LauncherSplash -Percent 96 -Step ('Opening the window' + [char]0x2026) -Detail "$($state.Tools.Count) apps found"
    $window.ShowDialog() | Out-Null
}
