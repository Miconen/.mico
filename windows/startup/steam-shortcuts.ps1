# Keeps a Start Menu shortcut for every installed Steam game, so the launcher
# (Flow's Program plugin) finds them. Steam only makes these when the box is
# ticked at install time.
#
# - Shortcuts launch through Steam (steam://rungameid/<appid>); the game's
#   exe is only used for the icon, so a wrong guess just means a wrong icon.
# - Ours go in "Start Menu\Programs\Steam games", which this script owns: it
#   adds new installs, renames on name changes, removes uninstalled games.
# - Games Steam already made a shortcut for are skipped (no duplicates).
#   Steam's own game shortcuts for uninstalled games are removed too; its
#   other entries (Steam.lnk, ...) are left alone.
# - If a library folder is missing (drive unplugged), nothing is removed.
# Run by mico-signin.ps1 at sign-in and by `mico windows`.
param([switch]$DryRun)

$ErrorActionPreference = 'Stop'
$programs = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$ours = Join-Path $programs 'Steam games'
$steamMenu = Join-Path $programs 'Steam'

$steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
if (-not $steam) { Write-Output '  - Steam not installed'; return }
$steam = $steam -replace '/', '\'
$vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
if (-not (Test-Path $vdf)) { Write-Output '  - no Steam libraries'; return }

$libraries = Select-String -Path $vdf -Pattern '^\s*"path"\s+"(.+)"' |
    ForEach-Object { $_.Matches[0].Groups[1].Value -replace '\\\\', '\' }
$allPresent = $true

# Tools and runtimes that show up as apps but aren't games.
$notGames = 'Redistributable|^Proton|Steam Linux Runtime|^Steamworks|Dedicated Server|SDK$'

function Field($text, $key) {
    if ($text -match "(?m)^\s*`"$key`"\s+`"([^`"]*)`"") { $Matches[1] }
}

$games = @{}
foreach ($lib in $libraries) {
    $apps = Join-Path $lib 'steamapps'
    if (-not (Test-Path $apps)) { $allPresent = $false; continue }
    foreach ($m in Get-ChildItem $apps -Filter 'appmanifest_*.acf') {
        $t = [IO.File]::ReadAllText($m.FullName)
        $id = Field $t 'appid'; $name = Field $t 'name'
        if (-not $id -or -not $name -or $name -match $notGames) { continue }
        # StateFlags bit 4 = fully installed (not mid-download/uninstall).
        if (([int](Field $t 'StateFlags') -band 4) -eq 0) { continue }
        $games[$id] = @{ Name = $name; Dir = Join-Path $apps ('common\' + (Field $t 'installdir')) }
    }
}

function Url-AppId($path) {
    $m = Select-String -Path $path -Pattern 'steam://rungameid/(\d+)' -List
    if ($m) { $m.Matches[0].Groups[1].Value }
}

function Remove-Shortcut($path, $why) {
    Write-Output "  - removing $(Split-Path $path -Leaf) ($why)"
    if (-not $DryRun) { Remove-Item -LiteralPath $path }
}

# Steam's own shortcuts: note which games they cover, drop uninstalled ones.
$steamHas = @{}
if (Test-Path $steamMenu) {
    foreach ($f in Get-ChildItem $steamMenu -Filter '*.url') {
        $id = Url-AppId $f.FullName
        if (-not $id) { continue }
        if ($games.ContainsKey($id)) { $steamHas[$id] = $true }
        elseif ($allPresent) { Remove-Shortcut $f.FullName 'not installed' }
    }
}

function Squash($s) { ($s -replace '[^A-Za-z0-9]', '').ToLower() }

function Pick-Icon($dir) {
    $skip = 'crash|unins|setup|redist|vc_?redist|dxsetup|launcher_helper|report|easyanticheat|BEService|start_protected|ffmpeg|_dev\.exe$'
    foreach ($depth in 0, 2) {
        if (-not (Test-Path -LiteralPath $dir)) { break }
        $exes = Get-ChildItem -LiteralPath $dir -Filter '*.exe' -Recurse -Depth $depth -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch $skip } | Sort-Object Length -Descending
        # Prefer one named like the game folder ("Virtual Desktop.exe" over
        # the bigger ffmpeg.exe next to it), else the largest.
        $exe = $exes | Where-Object { (Squash $_.BaseName) -eq (Squash (Split-Path $dir -Leaf)) } | Select-Object -First 1
        if (-not $exe) { $exe = $exes | Select-Object -First 1 }
        if ($exe) { return $exe.FullName }
    }
    Join-Path $steam 'steam.exe'
}

if (-not $DryRun) { New-Item -ItemType Directory -Force $ours | Out-Null }
$keep = @{}
foreach ($id in $games.Keys) {
    if ($steamHas[$id]) { continue }
    $g = $games[$id]
    $file = ($g.Name.Split([IO.Path]::GetInvalidFileNameChars()) -join '').Trim() + '.url'
    $path = Join-Path $ours $file
    $keep[$file] = $true
    $body = "[InternetShortcut]`r`nURL=steam://rungameid/$id`r`nIconFile=$(Pick-Icon $g.Dir)`r`nIconIndex=0`r`n"
    if ((Test-Path -LiteralPath $path) -and [IO.File]::ReadAllText($path) -eq $body) { continue }
    Write-Output "  + $($g.Name)"
    if (-not $DryRun) { [IO.File]::WriteAllText($path, $body, [Text.Encoding]::Default) }
}

# Ours: drop anything not written this run (uninstalled, renamed, or now
# covered by a Steam-made shortcut).
if ((Test-Path $ours) -and $allPresent) {
    foreach ($f in Get-ChildItem -LiteralPath $ours) {
        if (-not $keep[$f.Name]) { Remove-Shortcut $f.FullName 'stale' }
    }
}
if (-not $allPresent) { Write-Output '  ! a Steam library is missing; kept existing shortcuts' }
