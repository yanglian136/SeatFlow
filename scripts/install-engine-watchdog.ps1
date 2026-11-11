# Install (or remove) the per-user watchdog that rescues the Docker engine after a resume.
#
# Why a scheduled task and not a Run key: both engine deaths on this machine were RESUME from
# sleep/hibernate, and resume does not run sign-in Run keys. A session-unlock trigger fires exactly
# when the user comes back, which is the moment the stale WSL2 VM / dead backend needs rescuing.
# A logon trigger covers cold boots as well.
#
# The task runs scripts/ensure-engine.sh as the logged-on user (Docker Desktop is a per-user GUI
# app, so it must not run as SYSTEM or hidden). ensure-engine itself is a no-op when the engine
# already answers, and never restarts a live engine.
#
# Usage (plain PowerShell, no admin needed for a per-user interactive task):
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-engine-watchdog.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-engine-watchdog.ps1 -Remove
#
# ASCII only on purpose: PowerShell 5.1 reads .ps1 as GBK on this zh-CN host. The repo path is
# derived from $PSScriptRoot at runtime so no Chinese literal ever lands in this file.
param([switch]$Remove)

$ErrorActionPreference = 'Stop'
$name = 'SeatFlow engine watchdog'

if ($Remove) {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
        Write-Output "removed scheduled task: $name"
    } else {
        Write-Output "no scheduled task named $name"
    }
    exit 0
}

$repo = Split-Path -Parent $PSScriptRoot
$bash = 'D:\Program Files\Git\bin\bash.exe'
if (-not (Test-Path $bash)) { $bash = (Get-Command bash -ErrorAction SilentlyContinue).Source }
if (-not $bash) { throw 'Git Bash not found' }
$log = Join-Path $env:TEMP 'seatflow-engine-watchdog.log'

# The task action only SPAWNS the worker detached (engine-watchdog-task.ps1) and exits 0, so a
# console teardown or the task's own lifetime cannot cut a rescue short (2026-11-11: the unlock
# trigger fired but the in-task process died with 0xC000013A mid-rescue). The timestamped log is
# the source of truth, not LastTaskResult.
$taskScript = Join-Path $repo 'scripts\engine-watchdog-task.ps1'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument ('-NoProfile -ExecutionPolicy Bypass -File "' + $taskScript + '"') -WorkingDirectory $repo

$logon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
# SessionUnlock = 8 in TASK_SESSION_STATE_CHANGE_TYPE; PowerShell has no -AtUnlock switch, so the
# trigger is built from its CIM class. The 30s delay lets the desktop and network settle first.
$cimClass = Get-CimClass -ClassName MSFT_TaskSessionStateChangeTrigger -Namespace 'Root/Microsoft/Windows/TaskScheduler'
$unlock = New-CimInstance -CimClass $cimClass -ClientOnly -Property @{ StateChange = 8; Delay = 'PT30S' }

$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

Register-ScheduledTask -TaskName $name -Action $action -Trigger @($logon, $unlock) `
    -Principal $principal -Settings $settings -Force `
    -Description 'Rescue the Docker engine after sleep/hibernate resume or logon (SeatFlow ensure-engine.sh).' | Out-Null

Write-Output "registered scheduled task: $name"
Write-Output "  triggers: logon($env:USERNAME) + session unlock (+30s)"
Write-Output "  action:   powershell -File scripts\engine-watchdog-task.ps1 (spawns detached worker, exits 0)"
Write-Output "  log:      $log"
Write-Output "  remove:   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-engine-watchdog.ps1 -Remove"
