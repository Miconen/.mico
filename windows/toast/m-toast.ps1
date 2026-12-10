# Run an `m` command in WSL without a window and show its output as a Windows
# notification. For keyboard shortcuts with no other place to answer, e.g.
# whkdrc: m-toast.ps1 "spotify like".
param([Parameter(Mandatory)][string]$Command)

$out = (& wsl.exe --cd ~ --exec zsh -lc "~/.mico/scripts/m $Command" 2>&1 | Out-String).Trim()
if (-not $out) { $out = 'Done.' }
$out = $out -replace '^m \w+: ', ''

[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
$xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
$texts = $xml.GetElementsByTagName('text')
$texts.Item(0).AppendChild($xml.CreateTextNode('mico')) | Out-Null
$texts.Item(1).AppendChild($xml.CreateTextNode($out)) | Out-Null
$toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
$toast.ExpirationTime = [DateTimeOffset]::Now.AddSeconds(8)
# PowerShell's own app id, so no registration is needed.
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe').Show($toast)
