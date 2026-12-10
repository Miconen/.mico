# Add a program to the Start menu (so Flow and Windows search find it): pick its .exe
# args: [path to .exe] [name]
# run: background
# top: yes
#
# Writes a shortcut to your own Start menu folder
# (%APPDATA%\Microsoft\Windows\Start Menu\Programs), named after the exe's
# description ("Visual Studio Code"), else its file name, then opens that
# folder with it selected (F2 renames, Delete removes).
param([string]$Exe, [string]$Name)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms

function Toast($msg) {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    $xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
    $t = $xml.GetElementsByTagName('text')
    $t.Item(0).AppendChild($xml.CreateTextNode('mico')) | Out-Null
    $t.Item(1).AppendChild($xml.CreateTextNode($msg)) | Out-Null
    $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
    $toast.ExpirationTime = [DateTimeOffset]::Now.AddSeconds(8)
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe').Show($toast)
}

if (-not $Exe) {
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Add to Start menu'
    $dialog.Filter = 'Programs (*.exe)|*.exe|All files (*.*)|*.*'
    $dialog.InitialDirectory = $env:ProgramFiles
    # A hidden topmost owner, so the dialog opens in front of everything
    # instead of behind the window that had focus.
    $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false }
    if ($dialog.ShowDialog($owner) -ne 'OK') { exit 0 }
    $Exe = $dialog.FileName
}
$Exe = (Resolve-Path $Exe).Path

if (-not $Name) {
    $info = (Get-Item $Exe).VersionInfo
    $Name = @($info.FileDescription, $info.ProductName, [IO.Path]::GetFileNameWithoutExtension($Exe)) |
        Where-Object { $_ -and $_.Trim() } | Select-Object -First 1
    $Name = $Name.Trim()
}
# Characters a file name can't hold.
$Name = $Name -replace '[\\/:*?"<>|]', ''

$dir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$lnk = Join-Path $dir "$Name.lnk"
$shell = New-Object -ComObject WScript.Shell
$s = $shell.CreateShortcut($lnk)
$s.TargetPath = $Exe
$s.WorkingDirectory = Split-Path $Exe
$s.Save()

Toast "Added '$Name' to the Start menu."
Write-Output "added $lnk"
# Show it in its folder, selected, to rename or delete right away.
Start-Process explorer.exe "/select,`"$lnk`""
