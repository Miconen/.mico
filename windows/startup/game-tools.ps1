# Installs what windows/game-tools.tsv lists and isn't there yet (see its header).
# Run by `mico windows` and `m games --sync`.
param([Parameter(Mandatory)][string]$List, [switch]$DryRun)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is slow with it
$tmp = Join-Path $env:TEMP 'mico-game-tools'

foreach ($line in Get-Content -LiteralPath $List -Encoding UTF8) {
    if ($line -match '^\s*(#|$)') { continue }
    $path, $url = ($line -split "`t") | ForEach-Object { $_.Trim() }
    if (Test-Path -LiteralPath $path) { continue }
    $drive = Split-Path -Qualifier $path
    if (-not (Test-Path "$drive\")) { Write-Output "  ! $path`: drive $drive missing, skipped"; continue }
    Write-Output "  + $path"
    if ($DryRun) { continue }
    try {
        New-Item -ItemType Directory -Force $tmp | Out-Null
        $file = Join-Path $tmp ([IO.Path]::GetFileName(([uri]$url).AbsolutePath))
        Invoke-WebRequest -UseBasicParsing $url -OutFile $file
        switch -Regex ($file) {
            '\.zip$' {
                $x = Join-Path $tmp 'x'
                Remove-Item -Recurse -Force -LiteralPath $x -ErrorAction SilentlyContinue
                Expand-Archive -LiteralPath $file -DestinationPath $x
                $top = @(Get-ChildItem -LiteralPath $x)
                $src = if ($top.Count -eq 1 -and $top[0].PSIsContainer) { $top[0].FullName } else { $x }
                New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
                Move-Item -LiteralPath $src -Destination $path
                Remove-Item -Recurse -Force -LiteralPath $x -ErrorAction SilentlyContinue
            }
            '\.exe$' {
                # Inno Setup installers (Archipelago's): silent, into $path.
                $p = Start-Process $file -Wait -PassThru -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/DIR=`"$path`""
                if ($p.ExitCode) { throw "installer exited with $($p.ExitCode)" }
            }
            default {
                New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
                Move-Item -LiteralPath $file -Destination $path
            }
        }
    } catch {
        Write-Output "  ! $path`: $($_.Exception.Message)"
    } finally {
        if ($file -and (Test-Path -LiteralPath $file)) { Remove-Item -LiteralPath $file }
    }
}
