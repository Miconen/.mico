# Runs once at sign-in (Run key "mico-signin", installed by `mico windows`).
# 1. Waits for komorebi, then re-tiles: apps that started before it (Firefox,
#    Discord) otherwise keep their own size instead of filling their space.
#    Then focuses Discord once: it can be tiled while still hidden.
# 2. Opens Windows Terminal (Arch, so WSL is warm) on workspace u of the main
#    monitor, then goes back to y. komorebi sees a new window before it gets
#    its title, so rules can't place it: it's moved once it has focus.
$komorebic = 'C:\Program Files\komorebi\bin\komorebic.exe'
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline) {
    & $komorebic state *> $null
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 2
}
# Let the apps that start with Windows finish opening their windows.
Start-Sleep -Seconds 10
& $komorebic retile *> $null
# Discord starts hidden and komorebi can tile it while it is still cloaked,
# leaving an empty gap. Focusing it uncloaks it (retile doesn't); then go
# back to y so Windows Terminal opens on the main monitor.
& $komorebic eager-focus Discord.exe *> $null
Start-Sleep -Milliseconds 500
& $komorebic focus-monitor-workspace 0 0 *> $null
Start-Process "$env:LOCALAPPDATA\Microsoft\WindowsApps\wt.exe" -ArgumentList '--title', 'mico-start', '-p', '__WSL_DISTRO__'

function Focused-Title {
    $s = (& $komorebic state 2>$null) -join "`n" | ConvertFrom-Json
    $m = $s.monitors.elements[$s.monitors.focused]
    $w = $m.workspaces.elements[$m.workspaces.focused]
    if (-not $w.containers.elements) { return '' }
    $c = $w.containers.elements[$w.containers.focused]
    $c.windows.elements[$c.windows.focused].title
}
$deadline = (Get-Date).AddSeconds(20)
while ((Get-Date) -lt $deadline) {
    if ((Focused-Title) -eq 'mico-start') {
        & $komorebic move-to-monitor-workspace 0 1 *> $null
        Start-Sleep -Milliseconds 500
        & $komorebic focus-monitor-workspace 0 0 *> $null
        break
    }
    Start-Sleep -Milliseconds 500
}

# 3. Start Menu shortcuts for installed Steam games (see steam-shortcuts.ps1).
& "$PSScriptRoot\mico-steam-shortcuts.ps1" *> $null
