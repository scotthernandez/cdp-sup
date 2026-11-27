# register_task.ps1
# Registers cdp-sup to start automatically upon user login via Windows Task Scheduler

param(
    [switch]$StartNow
)

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectRoot = Split-Path -Parent $scriptDir
$exePath = Join-Path $projectRoot "zig-out\bin\cdp-sup.exe"

$logPath = Join-Path $projectRoot "data\cdp-sup.log"

if (-not (Test-Path $exePath)) {
    Write-Error "cdp-sup executable not found at: $exePath"
}

$taskName = "cdp-sup"

# 1. Action: Execute cdp-sup in hidden window from project root with log redirection
$psArgs = "-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -Command `"Set-Location '$projectRoot'; & '$exePath' *>> '$logPath'`""
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $psArgs -WorkingDirectory $projectRoot

# 2. Trigger: At user logon
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME

# 3. Settings: Always run, don't stop on battery, ignore new if running
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Days 3650) `
    -MultipleInstances IgnoreNew

# 4. Principal: Interactive user session
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive

# 5. Register Task
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
Write-Host "Successfully registered scheduled task '$taskName' (Trigger: AtLogon, User: $env:USERNAME)" -ForegroundColor Green

if ($StartNow) {
    Write-Host "Starting task '$taskName' now..." -ForegroundColor Cyan
    Start-ScheduledTask -TaskName $taskName
    Start-Sleep -Seconds 2
    $state = (Get-ScheduledTask -TaskName $taskName).State
    Write-Host "Task '$taskName' state: $state" -ForegroundColor Green
}
