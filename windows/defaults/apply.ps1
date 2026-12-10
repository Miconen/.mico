# Applies windows/defaults/defaults.tsv; run by `mico windows`. Prints "+" for
# a change, "-" for already done, "!" for a problem.
#
# 1. Registers mico.nvim (Windows Terminal running nvim via
#    scripts/open-in-nvim); the other apps register themselves when installed.
# 2. Writes the defaults as a DefaultAssociations XML to ProgramData\mico.
# 3. Points the "default associations configuration" policy at it (admin
#    prompt, once). Windows applies the file at each sign-in.
param(
    [Parameter(Mandatory)][string]$Tsv,
    [Parameter(Mandatory)][string]$Distro,
    [Parameter(Mandatory)][string]$Opener  # Linux path of scripts/open-in-nvim
)
$ErrorActionPreference = 'Stop'
# Profile named after the distro: Windows Terminal's WSL profile, Catppuccin.
$NvimCommand = "`"%LOCALAPPDATA%\Microsoft\WindowsApps\wt.exe`" -w new -p $Distro wsl.exe -d $Distro -e $Opener `"%1`""

function Ok($m) { Write-Output "  + $m" }
function Skip($m) { Write-Output "  - $m" }
function Warn($m) { Write-Output "  ! $m" }

$rows = Get-Content $Tsv | Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object {
    $progid, $app, $exts = $_ -split "`t"
    [pscustomobject]@{ ProgId = $progid; App = $app; Exts = $exts -split ' ' | Where-Object { $_ } }
}

# --- mico.nvim ------------------------------------------------------------------
$cls = 'HKCU:\Software\Classes\mico.nvim'
$cmdKey = "$cls\shell\open\command"
# Raw value: reading it normally expands %LOCALAPPDATA% and never matches.
$have = if (Test-Path $cmdKey) { (Get-Item $cmdKey).GetValue('', $null, 'DoNotExpandEnvironmentNames') }
if ($have -eq $NvimCommand) {
    Skip 'mico.nvim registered'
} else {
    Ok 'registering mico.nvim'
    New-Item $cmdKey -Force | Out-Null
    Set-ItemProperty $cls -Name '(default)' -Value 'Text file (nvim)'
    New-ItemProperty $cmdKey -Name '(default)' -Value $NvimCommand -PropertyType ExpandString -Force | Out-Null
}
# Icon: Windows' text document (the .txt one), not the opener's exe.
$icon = '%SystemRoot%\System32\imageres.dll,-102'
$iconKey = "$cls\DefaultIcon"
$haveIcon = if (Test-Path $iconKey) { (Get-Item $iconKey).GetValue('', $null, 'DoNotExpandEnvironmentNames') }
if ($haveIcon -eq $icon) {
    Skip 'mico.nvim icon'
} else {
    Ok 'mico.nvim icon'
    New-Item $iconKey -Force | Out-Null
    New-ItemProperty $iconKey -Name '(default)' -Value $icon -PropertyType ExpandString -Force | Out-Null
    # Tell Explorer file types changed, so icons refresh without a restart.
    Add-Type -Namespace W -Name Shell -MemberDefinition '[DllImport("shell32.dll")] public static extern void SHChangeNotify(int e, uint f, System.IntPtr a, System.IntPtr b);'
    [W.Shell]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)
}
# Each type lists its default under "Open with" (Windows wants a default to
# be one of those; mpv's installer doesn't list itself for pictures).
foreach ($r in $rows) {
    if ($r.Exts[0] -notlike '.*') { continue }  # protocols (http) have no list
    foreach ($e in $r.Exts) {
        $k = "HKCU:\Software\Classes\$e\OpenWithProgids"
        if (-not (Test-Path $k)) { New-Item $k -Force | Out-Null }
        if ($null -eq (Get-ItemProperty $k -Name $r.ProgId -ErrorAction SilentlyContinue)) {
            New-ItemProperty $k -Name $r.ProgId -PropertyType None -Value ([byte[]]@()) | Out-Null
        }
    }
}

# --- app registrations ---------------------------------------------------------
# Each app gets a "Default apps" page in Settings listing all its types here
# (mpv's own registration has no pictures; nvim has none). Settings is the one
# place Windows 11 still lets defaults be set reliably: `m defaults` opens it.
foreach ($app in ($rows | Where-Object { $_.ProgId -notlike 'Firefox*' } | Group-Object App)) {
    $name = "$($app.Name) (mico)"
    $cap = "HKCU:\Software\mico\apps\$($app.Name)\Capabilities"
    $want = @{}
    foreach ($r in $app.Group) { foreach ($e in $r.Exts) { $want[$e] = $r.ProgId } }
    $have = Get-ItemProperty "$cap\FileAssociations" -ErrorAction SilentlyContinue
    $same = $have -and ($want.Keys | Where-Object { $have.$_ -ne $want[$_] }).Count -eq 0
    if ($same) {
        Skip "$name registered"
        continue
    }
    Ok "registering $name ($($want.Count) types)"
    New-Item "$cap\FileAssociations" -Force | Out-Null
    Set-ItemProperty $cap -Name ApplicationName -Value $name
    Set-ItemProperty $cap -Name ApplicationDescription -Value "$($app.Name), set up by mico"
    foreach ($e in $want.Keys) { Set-ItemProperty "$cap\FileAssociations" -Name $e -Value $want[$e] }
    Set-ItemProperty 'HKCU:\Software\RegisteredApplications' -Name $name -Value "Software\mico\apps\$($app.Name)\Capabilities"
}

# --- the XML --------------------------------------------------------------------
$lines = foreach ($r in $rows) {
    foreach ($e in $r.Exts) {
        $p = $r.ProgId
        "  <Association Identifier=`"$e`" ProgId=`"$p`" ApplicationName=`"$($r.App)`" />"
    }
}
$xml = "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<DefaultAssociations>`r`n" + ($lines -join "`r`n") + "`r`n</DefaultAssociations>`r`n"
$dir = Join-Path $env:ProgramData 'mico'
$file = Join-Path $dir 'default-associations.xml'
if ((Test-Path $file) -and ((Get-Content $file -Raw) -eq $xml)) {
    Skip "$file up to date"
} else {
    Ok "writing $file ($(@($lines).Count) types; applied at next sign-in)"
    New-Item $dir -ItemType Directory -Force | Out-Null
    [IO.File]::WriteAllText($file, $xml, [Text.UTF8Encoding]::new($false))
}

# --- the policy -----------------------------------------------------------------
$pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
if ((Get-ItemProperty $pol -ErrorAction SilentlyContinue).DefaultAssociationsConfiguration -eq $file) {
    Skip 'default associations policy set'
} else {
    Ok 'setting the default associations policy (approve the admin prompt)'
    Start-Process reg.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList "add `"HKLM\SOFTWARE\Policies\Microsoft\Windows\System`" /v DefaultAssociationsConfiguration /t REG_SZ /d `"$file`" /f"
}
