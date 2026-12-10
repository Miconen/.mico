# Keeps Spicetify (Catppuccin) applied across Spotify updates. Run by the
# scheduled task "mico\spicetify-repair" (sign-in + every 15 minutes);
# `mico windows` installs both.
#
# Spicetify unpacks Apps\xpui.spa into Apps\xpui\. A Spotify update brings a
# fresh xpui.spa back, so: xpui.spa present -> re-apply. Applying restarts
# Spotify; otherwise this does nothing.

param([switch]$Now)  # -Now: skip the wait (manual and first runs)

$ErrorActionPreference = 'Stop'
$log = Join-Path $env:LOCALAPPDATA 'mico\spicetify.log'
$spa = Join-Path $env:APPDATA 'Spotify\Apps\xpui.spa'

function Log($msg) {
    "$(Get-Date -Format s) $msg" | Add-Content -Path $log
}

if (-not (Test-Path $spa)) { exit 0 }

# winget's portable install: package folder, else a Links\ shim, else PATH.
$sp = @(
    Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages') -Directory -Filter 'Spicetify.Spicetify_*' -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName 'spicetify.exe' }
    Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\spicetify.exe'
    (Get-Command spicetify -ErrorAction SilentlyContinue).Source
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $sp) { Log "spicetify not found - run 'mico windows'"; exit 1 }

# Let Spotify finish updating before touching its files.
if (-not $Now) { Start-Sleep -Seconds 20 }

Log "xpui.spa present (new or updated Spotify), applying"
# Through cmd: Windows PowerShell 5.1 turns a native program's stderr into
# terminating errors under 'Stop'.
cmd.exe /d /c "`"$sp`" backup apply >> `"$log`" 2>&1"
if ($LASTEXITCODE -ne 0) {
    # A backup from an older Spotify version has to be replaced first.
    Log "backup apply exited $LASTEXITCODE, retrying with restore"
    cmd.exe /d /c "`"$sp`" restore backup apply >> `"$log`" 2>&1"
}
Log "spicetify exited $LASTEXITCODE"

$lines = Get-Content $log -Tail 200
Set-Content -Path $log -Value $lines
