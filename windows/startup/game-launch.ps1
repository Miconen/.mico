# Starts a game together with a helper program (an Archipelago client), for
# the shortcuts game-shortcuts.ps1 makes. The client starts first; once its
# window is visible it's focused and handed to komorebi (its SDL window isn't
# picked up on its own), then the game starts and tiles next to it.
# While the game runs, it's put back in its tile whenever it resizes itself
# (BizHawk 2.9.1 does on every resolution change and can't be told not to):
# a size change with komorebi's layout unchanged and no mouse button held
# (dragging a border) was the game's own.
param([string]$Also, [string]$AlsoArgs, [string]$Exe, [string]$ExeArgs)

Add-Type @"
using System; using System.Runtime.InteropServices;
public class MicoWin {
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte b, byte s, uint f, UIntPtr e);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int k);
    public struct RECT { public int L, T, R, B; }
}
"@

$p = @{ FilePath = $Also; WorkingDirectory = (Split-Path $Also); PassThru = $true }
if ($AlsoArgs) { $p.ArgumentList = $AlsoArgs }
$c = Start-Process @p
for ($i = 0; $i -lt 120; $i++) {
    $c.Refresh()
    if ($c.MainWindowHandle -ne 0 -and [MicoWin]::IsWindowVisible($c.MainWindowHandle) -and $c.MainWindowTitle) { break }
    Start-Sleep -Milliseconds 250
}
if ($c.MainWindowHandle -ne 0) {
    Start-Sleep -Milliseconds 300
    # A tapped Alt lets a background process take the foreground.
    [MicoWin]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
    [MicoWin]::SetForegroundWindow($c.MainWindowHandle) | Out-Null
    [MicoWin]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 300
    & 'C:\Program Files\komorebi\bin\komorebic.exe' manage *> $null
}
$p = @{ FilePath = $Exe; WorkingDirectory = (Split-Path $Exe); PassThru = $true }
if ($ExeArgs) { $p.ArgumentList = $ExeArgs }
$g = Start-Process @p

function Rect($h) {
    $r = New-Object MicoWin+RECT
    if ($h -eq 0 -or [MicoWin]::IsIconic($h) -or -not [MicoWin]::GetWindowRect($h, [ref]$r)) { return $null }
    "$($r.L),$($r.T),$($r.R),$($r.B)"
}
$komorebic = 'C:\Program Files\komorebi\bin\komorebic.exe'
function Layout {
    $raw = (& $komorebic state 2>$null) -join ''
    ([regex]::Matches($raw, '"latest_layout":\s*\[[^\]]*\]') | ForEach-Object Value) -join ''
}
function MouseDown { ([MicoWin]::GetAsyncKeyState(1) -band 0x8000) -or ([MicoWin]::GetAsyncKeyState(2) -band 0x8000) }
$last = $null
$layout = Layout
while (-not $g.HasExited) {
    Start-Sleep -Milliseconds 500
    $g.Refresh()
    $now = Rect $g.MainWindowHandle
    if (-not $now -or (MouseDown)) { continue }
    if ($last -and $now -ne $last) {
        Start-Sleep -Milliseconds 200
        $l = Layout
        if ($l -eq $layout) {
            & $komorebic retile *> $null
            Start-Sleep -Milliseconds 300
            $now = Rect $g.MainWindowHandle
            $l = Layout
        }
        $layout = $l
    }
    $last = $now
}
