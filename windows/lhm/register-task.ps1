# Run elevated by `mico windows`, once: starts LibreHardwareMonitor at sign-in
# with admin rights, which it needs to read CPU sensors. Its web server
# (127.0.0.1:8085) feeds the status bar's CPU temperature via mico-stats.
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$User)
$action = New-ScheduledTaskAction -Execute $Exe
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $User
$principal = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
Register-ScheduledTask -TaskPath '\mico\' -TaskName 'librehardwaremonitor' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskPath '\mico\' -TaskName 'librehardwaremonitor'
