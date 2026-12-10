#!/usr/bin/env bash
# Show or hide the Windows desktop icons (instantly, like View > Show desktop icons)
# run: background
set -euo pipefail

# The desktop's list view lives in a SHELLDLL_DefView under Progman, or under a
# WorkerW once a wallpaper engine or Win+Tab has run. Its command 0x7402 is the
# menu's toggle; Explorer also remembers the new state (HideIcons).
# shellcheck disable=SC2016 # PowerShell variables, not bash ones
/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -Command '
Add-Type -Namespace W -Name U -MemberDefinition @"
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern System.IntPtr FindWindowEx(System.IntPtr p, System.IntPtr a, string c, string w);
[DllImport("user32.dll")] public static extern System.IntPtr SendMessage(System.IntPtr h, uint m, System.IntPtr w, System.IntPtr l);
"@
# PowerShell turns $null into "" for string parameters (FindWindowEx would then
# look for an empty title); [NullString]::Value is a real null.
$z = [System.IntPtr]::Zero
$view = [W.U]::FindWindowEx([W.U]::FindWindowEx($z, $z, "Progman", [NullString]::Value), $z, "SHELLDLL_DefView", [NullString]::Value)
$w = $z
while ($view -eq $z) {
  $w = [W.U]::FindWindowEx($z, $w, "WorkerW", [NullString]::Value)
  if ($w -eq $z) { break }
  $view = [W.U]::FindWindowEx($w, $z, "SHELLDLL_DefView", [NullString]::Value)
}
if ($view -eq $z) { Write-Error "desktop view not found"; exit 1 }
[void][W.U]::SendMessage($view, 0x111, [System.IntPtr]0x7402, $z)
' </dev/null
