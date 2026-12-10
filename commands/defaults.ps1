# Check default apps against windows/defaults/defaults.tsv; open Settings to fix the wrong ones
# run: background
#
# Windows 11 protects defaults from tools, so `mico windows` can only register
# the apps; picking them takes a click in Settings. This lists which types are
# wrong and opens each app's page in Settings > Default apps, where you click
# the types (or "Set default" when Windows shows it).
$tsv = Join-Path $PSScriptRoot '..\windows\defaults\defaults.tsv'
$rows = Get-Content $tsv | Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object {
    $progid, $app, $exts = $_ -split "`t"
    [pscustomobject]@{ ProgId = $progid; App = $app; Exts = $exts -split ' ' | Where-Object { $_ -like '.*' } }
}
$fileExts = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts'
$wrong = @{}
foreach ($r in $rows) {
    foreach ($e in $r.Exts) {
        # Windows 11 26H2 keeps the choice in UserChoiceLatest, older ones in UserChoice.
        $now = (Get-ItemProperty "$fileExts\$e\UserChoiceLatest\ProgId" -ErrorAction SilentlyContinue).ProgId
        if (-not $now) { $now = (Get-ItemProperty "$fileExts\$e\UserChoice" -ErrorAction SilentlyContinue).ProgId }
        if ($now -ne $r.ProgId) { $wrong[$r.App] = @($wrong[$r.App]) + $e | Where-Object { $_ } }
    }
}
if (-not $wrong.Count) { Write-Output 'All default apps match defaults.tsv.'; exit 0 }
foreach ($app in $wrong.Keys) {
    Write-Output "$app is not the default for: $($wrong[$app] -join ' ')"
    $name = if ($app -eq 'Firefox') { 'Firefox-308046B0AF4A39CB' } else { "$app (mico)" }
    Start-Process "ms-settings:defaultapps?registeredAppUser=$([uri]::EscapeDataString($name))"
}
