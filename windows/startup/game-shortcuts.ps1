# Keeps "Start Menu\Programs\Games" in sync with windows/games.tsv, so the
# launcher (Flow's Program plugin) finds emulated and other non-Steam games.
# - One .lnk per line: program + arguments, icon from the program.
# - A line with "also" starts that program too (hidden PowerShell starts both).
# - The folder is owned by this script: shortcuts not in the list are removed.
# - A line whose program is missing (drive unplugged) keeps its old shortcut.
# - -Check only lists each game with what it's missing (program, files named
#   in its arguments, "needs" folder empty); changes nothing.
# Run by `mico windows` and `m games`.
param([Parameter(Mandatory)][string]$List, [switch]$DryRun, [switch]$Check)

$ErrorActionPreference = 'Stop'
$ours = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Games'
$shell = New-Object -ComObject WScript.Shell
$ps = Join-Path $PSHOME 'powershell.exe'

function Quote($s) { "'" + ($s -replace "'", "''") + "'" }

function Missing($f) {
    $paths = @($f[1])
    if ($f.Count -gt 2) { $paths += [regex]::Matches($f[2], '[A-Za-z]:\\[^"]*') | ForEach-Object { $_.Value.Trim() } }
    if ($f.Count -gt 3 -and $f[3].Trim()) { $paths += $f[3] }
    $out = @($paths | ForEach-Object { $_.Trim() } | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($f.Count -gt 4 -and $f[4].Trim()) {
        $n = $f[4].Trim()
        if (-not (Get-ChildItem -LiteralPath $n -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1)) { $out += "$n (empty)" }
    }
    $out
}

if ($Check) {
    foreach ($line in Get-Content -LiteralPath $List -Encoding UTF8) {
        if ($line -match '^\s*(#|$)') { continue }
        $f = $line -split "`t"
        $miss = @(Missing $f)
        if ($miss) { Write-Output "$($f[0].Trim())`tmissing: $($miss -join ', ')" }
        else { Write-Output "$($f[0].Trim())`tok" }
    }
    return
}

if (-not $DryRun) { New-Item -ItemType Directory -Force $ours | Out-Null }
$keep = @{}
foreach ($line in Get-Content -LiteralPath $List -Encoding UTF8) {
    if ($line -match '^\s*(#|$)') { continue }
    $f = $line -split "`t"
    $name = $f[0].Trim(); $exe = $f[1].Trim()
    $args_ = if ($f.Count -gt 2) { $f[2].Trim() } else { '' }
    $also = if ($f.Count -gt 3) { $f[3].Trim() } else { '' }
    $file = ($name.Split([IO.Path]::GetInvalidFileNameChars()) -join '') + '.lnk'
    $path = Join-Path $ours $file
    $keep[$file] = $true
    if (-not (Test-Path -LiteralPath $exe) -or ($also -and -not (Test-Path -LiteralPath $also))) {
        Write-Output "  ! $name`: $(if (Test-Path -LiteralPath $exe) { $also } else { $exe }) not found, skipped"
        continue
    }
    if ($also) {
        $cmd = "Start-Process $(Quote $also) -WorkingDirectory $(Quote (Split-Path $also)); " +
               "Start-Process $(Quote $exe) -WorkingDirectory $(Quote (Split-Path $exe))" +
               $(if ($args_) { " -ArgumentList $(Quote $args_)" } else { '' })
        $target = $ps
        $targs = "-NoProfile -WindowStyle Hidden -Command `"$($cmd -replace '"', '\"')`""
    } else {
        $target = $exe; $targs = $args_
    }
    $want = "$target|$targs|$(Split-Path $exe)|$exe,0"
    if (Test-Path -LiteralPath $path) {
        $s = $shell.CreateShortcut($path)
        if ("$($s.TargetPath)|$($s.Arguments)|$($s.WorkingDirectory)|$($s.IconLocation)" -eq $want) { continue }
    }
    Write-Output "  + $name"
    if ($DryRun) { continue }
    $s = $shell.CreateShortcut($path)
    $s.TargetPath = $target
    $s.Arguments = $targs
    $s.WorkingDirectory = Split-Path $exe
    $s.IconLocation = "$exe,0"
    if ($also) { $s.WindowStyle = 7 }  # minimized: no console flash
    $s.Save()
}

if (Test-Path -LiteralPath $ours) {
    foreach ($f in Get-ChildItem -LiteralPath $ours) {
        if ($keep[$f.Name]) { continue }
        Write-Output "  - removing $($f.Name) (not in games.tsv)"
        if (-not $DryRun) { Remove-Item -LiteralPath $f.FullName }
    }
}
