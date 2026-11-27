# unregister_task.ps1
# Unregisters the cdp-sup login scheduled task

$ErrorActionPreference = "Stop"
$taskName = "cdp-sup"

$existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($existing) {
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    Write-Host "Successfully removed scheduled task '$taskName'." -ForegroundColor Green
} else {
    Write-Host "Scheduled task '$taskName' is not registered." -ForegroundColor Yellow
}
