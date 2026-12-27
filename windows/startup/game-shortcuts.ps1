# Keeps "Start Menu\Programs\Games" in sync, so the launcher (Flow's Program
# plugin) finds emulated and other non-Steam games. Two sources:
# - games.tsv: one shortcut per line (program, arguments, "also" program
#   started with it, e.g. an Archipelago client; it may carry arguments
#   after its .exe).
# - game-systems.tsv: every ROM in a system's folder gets a shortcut opening
#   it in that system's emulator. Layout: ROMs\<system>\<game>\<rom> (named
#   after the game folder; one ROM per folder, updates and DLC skipped), or
#   a loose ROMs\<system>\<rom> (named after the file minus (USA)/[...]).
#   A games.tsv line with the same name wins.
# Names get the platform appended ("Ape Escape <dot> PS1"), so searching
# the platform lists its games.
# Icons: the system's logo (game-systems.tsv) for anything opening a ROM
# from a system folder, else the program's own icon.
# The folder is owned by this script: shortcuts not produced are removed.
# A game whose program is missing (drive unplugged) keeps its old shortcut.
# -Check only lists each game with what it's missing (program, files in its
# arguments, BIOS folder empty); changes nothing.
# Run by `mico windows` and `m games`.
param([Parameter(Mandatory)][string]$List, [switch]$DryRun, [switch]$Check)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ours = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Games'
$iconDir = Join-Path $env:LOCALAPPDATA 'mico\icons'
$ps = Join-Path $PSHOME 'powershell.exe'

function Quote($s) { "'" + ($s -replace "'", "''") + "'" }
# One command-line argument for powershell -File: quotes inside escaped
# as \" (CommandLineToArgvW).
function Quote-Arg($s) { '"' + ($s -replace '"', '\"') + '"' }
function Rows($file) {
    if (-not (Test-Path -LiteralPath $file)) { return }
    foreach ($line in Get-Content -LiteralPath $file -Encoding UTF8) {
        if ($line -match '^\s*(#|$)') { continue }
        $f = @($line -split "`t" | ForEach-Object { $_.Trim() })
        while ($f.Count -lt 9) { $f += '' }
        , $f
    }
}
# "C:\x\a.exe" "arg" -> exe, args
function Split-Exe($s) {
    if ($s -match '^"?(.+?\.exe)"?\s*(.*)$') { $Matches[1], $Matches[2] } else { $s, '' }
}
# "Legend of Zelda, The - Ocarina of Time (USA) [!]" -> "The Legend of Zelda - Ocarina of Time"
function Clean-Name($base) {
    $n = ($base -replace '\([^)]*\)|\[[^\]]*\]', '' -replace '\s+', ' ').Trim(' ', '-', '_')
    if ($n -match '^(.+?), (The|A|An)( - .*)?$') { $n = "$($Matches[2]) $($Matches[1])$($Matches[3])" }
    $n
}

# Systems: folder, label, emulator, extensions, BIOS folder, logo URL, crop, tint.
$systems = @(Rows (Join-Path (Split-Path $List) 'game-systems.tsv') | ForEach-Object {
    [pscustomobject]@{ Folder = $_[0].TrimEnd('\'); Label = $_[1]; Exe = $_[2]
        Ext = @($_[3] -split ',' | ForEach-Object { '.' + $_.Trim().ToLower() }); Bios = $_[4]
        Logo = $_[5]; Crop = $_[6]; Tint = $_[7]
        Icon = '' }
})
# Icon file names carry a hash of what they're drawn from: Windows caches
# icons by path, so a changed logo needs a new name to show up.
function Short-Hash($text) {
    [BitConverter]::ToString([Security.Cryptography.MD5]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-', '').Substring(0, 8)
}
foreach ($s in $systems) { $s.Icon = Join-Path $iconDir "$($s.Label)-$(Short-Hash "$($s.Logo)|$($s.Crop)|$($s.Tint)|1").ico" }
function System-Of($text) {
    foreach ($s in $systems) { if ($text.ToLower().Contains($s.Folder.ToLower() + '\')) { return $s } }
}

# Games: name, program, arguments, also, needs.
$games = [ordered]@{}
foreach ($f in Rows $List) { $games[$f[0]] = $f[0..4] }
foreach ($s in $systems) {
    if (-not $s.Exe -or -not (Test-Path -LiteralPath $s.Folder)) { continue }
    $files = @(Get-ChildItem -LiteralPath $s.Folder -File) +
        @(Get-ChildItem -LiteralPath $s.Folder -Directory | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -File | Sort-Object Name })
    foreach ($file in $files) {
        if ($s.Ext -notcontains $file.Extension.ToLower()) { continue }
        if ($file.Name -match '\bUpdate\b|\bDLC\b') { continue }
        $dir = Split-Path $file.FullName
        $name = if ($dir -ne $s.Folder) { Split-Path $dir -Leaf } else { Clean-Name $file.BaseName }
        if (-not $name -or $games.Contains($name)) { continue }
        $games[$name] = @($name, $s.Exe, "`"$($file.FullName)`"", '', $s.Bios)
    }
}
# Platform in every name ("Ape Escape <dot> PS1"), so searching "ps1" lists them.
$tagged = [ordered]@{}
foreach ($g in $games.Values) {
    $sys = System-Of $g[2]
    if ($sys) { $g = @("$($g[0]) $([char]0x00B7) $(Split-Path $sys.Folder -Leaf)") + $g[1..4] }
    $tagged[$g[0]] = $g
}
$games = $tagged

function Missing($g) {
    $paths = @($g[1]) + @([regex]::Matches($g[2], '[A-Za-z]:\\[^"]*') | ForEach-Object { $_.Value.Trim() })
    if ($g[3]) { $paths += (Split-Exe $g[3])[0] }
    $out = @($paths | Where-Object { $_ -and -not (Test-Path -LiteralPath $_) })
    if ($g[4] -and -not (Get-ChildItem -LiteralPath $g[4] -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1)) {
        $out += "$($g[4]) (empty)"
    }
    $out
}

if ($Check) {
    foreach ($g in $games.Values) {
        $miss = @(Missing $g)
        Write-Output "$($g[0])`t$(if ($miss) { "missing: $($miss -join ', ')" } else { 'ok' })"
    }
    return
}

# PNG-in-ICO (256x256), written only when it changed.
function Save-Ico($bmp, $file) {
    $ms = New-Object IO.MemoryStream
    $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    $png = $ms.ToArray()
    $out = New-Object IO.MemoryStream; $bw = New-Object IO.BinaryWriter $out
    $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]1)                 # ICONDIR
    $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([byte]0)   # 256x256
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$png.Length); $bw.Write([uint32]22)
    $bw.Write($png); $bw.Flush()
    $bytes = $out.ToArray()
    New-Item -ItemType Directory -Force (Split-Path $file) | Out-Null
    if (-not (Test-Path -LiteralPath $file) -or
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -ne [Convert]::ToBase64String($bytes)) {
        [IO.File]::WriteAllBytes($file, $bytes)
    }
}

# System icons: the logo (downloaded once, cached by URL), cropped
# ("x,y,w,h" as fractions) and tinted (one colour, keeping its shape), fit
# into a transparent square. No logo or no network: a grey label badge.
$ProgressPreference = 'SilentlyContinue'
if (-not $DryRun -and $systems) {
    Add-Type -AssemblyName System.Drawing
    foreach ($s in $systems) {
        $n = 256
        $bmp = New-Object Drawing.Bitmap $n, $n
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.TextRenderingHint = 'AntiAliasGridFit'
        $img = $null
        if ($s.Logo) {
            $src = Join-Path $iconDir "src\$($s.Label)-$(Short-Hash $s.Logo).png"
            if (-not (Test-Path -LiteralPath $src)) {
                New-Item -ItemType Directory -Force (Split-Path $src) | Out-Null
                try { Invoke-WebRequest -UseBasicParsing -UserAgent 'mico-icons/1.0 (personal use)' $s.Logo -OutFile $src }
                catch { Write-Output "  ! $($s.Label) logo: $($_.Exception.Message)"; Remove-Item -LiteralPath $src -ErrorAction SilentlyContinue }
            }
            if (Test-Path -LiteralPath $src) { $img = [Drawing.Image]::FromFile($src) }
        }
        if ($img) {
            $c = if ($s.Crop) { [double[]]($s.Crop -split ',') } else { 0, 0, 1, 1 }
            $sr = New-Object Drawing.RectangleF ($c[0] * $img.Width), ($c[1] * $img.Height), ($c[2] * $img.Width), ($c[3] * $img.Height)
            $k = [Math]::Min(($n - 8) / $sr.Width, ($n - 8) / $sr.Height)
            $w = $sr.Width * $k; $h = $sr.Height * $k
            $attr = New-Object Drawing.Imaging.ImageAttributes
            if ($s.Tint) {
                $t = [Drawing.ColorTranslator]::FromHtml($s.Tint)
                $m = New-Object Drawing.Imaging.ColorMatrix
                $m.Matrix00 = 0; $m.Matrix11 = 0; $m.Matrix22 = 0
                $m.Matrix40 = $t.R / 255; $m.Matrix41 = $t.G / 255; $m.Matrix42 = $t.B / 255
                $attr.SetColorMatrix($m)
            }
            $dr = New-Object Drawing.Rectangle ([int](($n - $w) / 2)), ([int](($n - $h) / 2)), ([int]$w), ([int]$h)
            $g.DrawImage($img, $dr, $sr.X, $sr.Y, $sr.Width, $sr.Height, [Drawing.GraphicsUnit]::Pixel, $attr)
            $img.Dispose()
        } else {
            $r = 56
            $path = New-Object Drawing.Drawing2D.GraphicsPath
            $path.AddArc(8, 8, $r, $r, 180, 90); $path.AddArc($n - 8 - $r, 8, $r, $r, 270, 90)
            $path.AddArc($n - 8 - $r, $n - 8 - $r, $r, $r, 0, 90); $path.AddArc(8, $n - 8 - $r, $r, $r, 90, 90)
            $path.CloseFigure()
            $g.FillPath((New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml('#9399b2'))), $path)
            $size = 120
            do {
                $font = New-Object Drawing.Font 'Bahnschrift', $size, ([Drawing.FontStyle]::Bold), ([Drawing.GraphicsUnit]::Pixel)
                $w = $g.MeasureString($s.Label, $font).Width; $size -= 4
            } while ($w -gt $n - 48)
            $fmt = New-Object Drawing.StringFormat
            $fmt.Alignment = 'Center'; $fmt.LineAlignment = 'Center'
            $g.DrawString($s.Label, $font, (New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml('#1e1e2e'))),
                (New-Object Drawing.RectangleF 0, 6, $n, $n), $fmt)
        }
        $g.Dispose()
        Save-Ico $bmp $s.Icon; $bmp.Dispose()
        Get-ChildItem -LiteralPath $iconDir -Filter "$($s.Label)-*.ico" |
            Where-Object { $_.FullName -ne $s.Icon } | Remove-Item
    }
}

$shell = New-Object -ComObject WScript.Shell
# The launcher for games started with a helper program, in a fixed place.
$launcher = Join-Path $env:LOCALAPPDATA 'mico\bin\mico-game-launch.ps1'
if (-not $DryRun) {
    New-Item -ItemType Directory -Force (Split-Path $launcher) | Out-Null
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'game-launch.ps1') -Destination $launcher -Force
}
if (-not $DryRun) { New-Item -ItemType Directory -Force $ours | Out-Null }
$keep = @{}
foreach ($g in $games.Values) {
    $name, $exe, $args_, $also = $g[0..3]
    $file = ($name.Split([IO.Path]::GetInvalidFileNameChars()) -join '') + '.lnk'
    $path = Join-Path $ours $file
    $keep[$file] = $true
    $alsoExe, $alsoArgs = Split-Exe $also
    $gone = @($exe, $alsoExe) | Where-Object { $_ -and -not (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if ($gone) { Write-Output "  ! $name`: $gone not found, skipped"; continue }
    if ($also) {
        # game-launch.ps1 (copied to %LOCALAPPDATA%\mico\bin) starts both;
        # see there.
        # (Windows PowerShell drops empty arguments, so those are left out.)
        $targs = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $(Quote-Arg $launcher) " +
                 "-Also $(Quote-Arg $alsoExe) -Exe $(Quote-Arg $exe)" +
                 $(if ($alsoArgs) { " -AlsoArgs $(Quote-Arg $alsoArgs)" } else { '' }) +
                 $(if ($args_) { " -ExeArgs $(Quote-Arg $args_)" } else { '' })
        $target = $ps
    } else {
        $target = $exe; $targs = $args_
    }
    $sys = System-Of $args_
    $icon = if ($sys) { "$($sys.Icon),0" } else { "$exe,0" }
    $want = "$target|$targs|$(Split-Path $exe)|$icon"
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
    $s.IconLocation = $icon
    if ($also) { $s.WindowStyle = 7 }  # minimized: no console flash
    $s.Save()
}

if (Test-Path -LiteralPath $ours) {
    foreach ($f in Get-ChildItem -LiteralPath $ours) {
        if ($keep[$f.Name]) { continue }
        Write-Output "  - removing $($f.Name) (not a game anymore)"
        if (-not $DryRun) { Remove-Item -LiteralPath $f.FullName }
    }
}
