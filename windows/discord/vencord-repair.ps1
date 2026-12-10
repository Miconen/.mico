# Keeps Vencord installed across Discord updates. Run by the scheduled task
# "mico\vencord-repair" (at sign-in and every 15 minutes); `mico windows`
# installs both.
#
# Vencord patches app-<version>\resources\app.asar and keeps the original as
# _app.asar. Each Discord update unpacks a fresh app-<newer version> without
# it, so: newest app-* has no _app.asar -> repair. The installer closes Discord,
# patches it and reopens it; otherwise this does nothing.

param([switch]$Now)  # -Now: skip the wait (manual and first runs)

$ErrorActionPreference = 'Stop'
$log = Join-Path $env:LOCALAPPDATA 'mico\vencord.log'
$cli = Join-Path $env:LOCALAPPDATA 'mico\bin\VencordInstallerCli.exe'
$discord = Join-Path $env:LOCALAPPDATA 'Discord'

function Log($msg) {
    "$(Get-Date -Format s) $msg" | Add-Content -Path $log
}

if (-not (Test-Path $discord)) { exit 0 }

$newest = Get-ChildItem $discord -Directory -Filter 'app-*' |
    Sort-Object { [version]($_.Name -replace '^app-', '') } |
    Select-Object -Last 1
if (-not $newest) { exit 0 }

if (Test-Path (Join-Path $newest.FullName 'resources\_app.asar')) { exit 0 }

# Discord unpacks the update before restarting into it; give it a moment so
# the installer patches a finished folder.
if (-not $Now) { Start-Sleep -Seconds 20 }

Log "$($newest.Name) is not patched, repairing"
if (-not (Test-Path $cli)) {
    Log "missing $cli - run 'mico windows'"
    exit 1
}
# Through cmd: Windows PowerShell 5.1 turns a native program's stderr into
# terminating errors under 'Stop', and the installer logs to stderr.
cmd.exe /d /c "`"$cli`" -install -branch stable >> `"$log`" 2>&1"
Log "installer exited $LASTEXITCODE"

# Keep the log short.
$lines = Get-Content $log -Tail 200
Set-Content -Path $log -Value $lines
