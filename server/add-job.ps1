# Schedules a saved prompt to run daily.
# Usage: add-job.ps1 -Name news -At 08:00
# Remove: Unregister-ScheduledTask -TaskName "Local Codex - news"
param([Parameter(Mandatory)][ValidatePattern('^[\w-]+$')][string]$Name, [Parameter(Mandatory)][string]$At)
if (-not (Test-Path "$HOME\codex-workspace\jobs\$Name.txt")) { throw "Write the prompt in codex-workspace\jobs\$Name.txt first." }
$action = New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSScriptRoot\run-job.ps1`" -Name $Name"
Register-ScheduledTask -TaskName "Local Codex - $Name" -Action $action -Trigger (New-ScheduledTaskTrigger -Daily -At $At) `
    -Settings (New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1))
