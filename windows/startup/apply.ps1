# Switches sign-in programs on or off to match allow.txt; run by `mico windows`.
# Prints "+" for a change, "-" when nothing changed.
#
# Windows keeps each startup entry's on/off switch (what Settings > Apps >
# Startup shows) in a StartupApproved key beside its source: 12 bytes, the first
# 02 when on, 03 when off; no value means on. Entries from HKLM have their
# switch in HKLM, so changing one takes an admin prompt.
param([Parameter(Mandatory)][string]$Allow)
$ErrorActionPreference = 'Stop'

$patterns = Get-Content $Allow | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
function Allowed($name) { foreach ($p in $patterns) { if ($name -like $p) { return $true } }; $false }

$approved = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
$run = 'Software\Microsoft\Windows\CurrentVersion\Run'
$entries = @()
foreach ($hive in 'HKCU', 'HKLM') {
    $k = Get-Item "${hive}:\$run" -ErrorAction SilentlyContinue
    if ($k) { $entries += $k.GetValueNames() | Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ Hive = $hive; Key = "$approved\Run"; Name = $_ } } }
}
$folders = @{ HKCU = [Environment]::GetFolderPath('Startup'); HKLM = [Environment]::GetFolderPath('CommonStartup') }
foreach ($hive in $folders.Keys) {
    Get-ChildItem $folders[$hive] -File -ErrorAction SilentlyContinue | Where-Object Name -ne 'desktop.ini' |
        ForEach-Object { $entries += [pscustomobject]@{ Hive = $hive; Key = "$approved\StartupFolder"; Name = $_.Name } }
}

$elevated = @()
$changed = $false
foreach ($e in $entries) {
    $bytes = (Get-ItemProperty "$($e.Hive):\$($e.Key)" -Name $e.Name -ErrorAction SilentlyContinue).($e.Name)
    $on = -not $bytes -or ($bytes[0] % 2 -eq 0)
    $want = Allowed $e.Name
    if ($on -eq $want) { continue }
    $changed = $true
    $hex = if ($want) { '020000000000000000000000' } else { '030000000000000000000000' }
    Write-Output "  + $(if ($want) { 'on ' } else { 'off' })  $($e.Name)"
    if ($e.Hive -eq 'HKCU') {
        $k = "HKCU:\$($e.Key)"
        if (-not (Test-Path $k)) { New-Item $k -Force | Out-Null }
        $data = [byte[]] -split ($hex -replace '..', '0x$& ')
        New-ItemProperty $k -Name $e.Name -PropertyType Binary -Value $data -Force | Out-Null
    } else {
        $elevated += "reg add `"HKLM\$($e.Key)`" /v `"$($e.Name)`" /t REG_BINARY /d $hex /f"
    }
}
if ($elevated) {
    Write-Output '  + (machine-wide entries: approve the admin prompt)'
    Start-Process cmd.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '/d', '/c', ($elevated -join ' & ')
}
if (-not $changed) { Write-Output '  - startup programs match allow.txt' }
