# Remove Windows ads, nags and preinstalled apps (Win11Debloat; pick in its window)
# args: [Win11Debloat options, e.g. -RunDefaultsLite]
# run: background
# top: yes
#
# Runs the current Win11Debloat (github.com/Raphire/Win11Debloat) through its
# official one-liner, elevated, in its own window: always the latest version,
# so it keeps up with whatever new things Windows adds. No options opens its
# window to choose from; it remembers your last choices
# (-RunSavedSettings repeats them). Run it after big Windows updates.
$opts = ($args | ForEach-Object { $_ }) -join ' '
$cmd = "& ([scriptblock]::Create((irm 'https://debloat.raphi.re/'))) $opts"
Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd
