# Remove Windows ads, nags and preinstalled apps (Win11Debloat; pick in its window)
# args: [saved | Win11Debloat options, e.g. -RunDefaultsLite]
# run: background
# top: yes
#
# Runs the current Win11Debloat (github.com/Raphire/Win11Debloat) through its
# official one-liner, elevated, in its own window: always the latest version,
# so it keeps up with whatever new things Windows adds. No options opens its
# window to choose from; it remembers your last choices
# (-RunSavedSettings repeats them). Run it after big Windows updates.
#
# `m debloat saved` loads windows/debloat.json instead: what was picked on
# this PC (both runs of 2026-12-10 combined), in Win11Debloat's own format.
$opts = ($args | ForEach-Object { $_ }) -join ' '
if ($args[0] -eq 'saved') {
    $opts = "-Config `"$((Resolve-Path (Join-Path $PSScriptRoot '..\windows\debloat.json')).ProviderPath)`""
}
$cmd = "& ([scriptblock]::Create((irm 'https://debloat.raphi.re/'))) $opts"
Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd
