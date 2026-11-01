# Register (or remove) the daily SeatFlow MySQL backup task for the current user.
#
# This script is NOT run automatically: it changes your machine's Task Scheduler, so it stays
# your call. ASCII only - Windows PowerShell 5.1 reads a non-BOM UTF-8 file as GBK, so any
# non-ASCII character here would corrupt parsing (and the repo path contains non-ASCII, which
# is why it is derived at runtime instead of hard-coded below).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-backup-task.ps1
#   powershell ... -File scripts\install-backup-task.ps1 -CopyTo "E:\" -Time "03:30"
#   powershell ... -File scripts\install-backup-task.ps1 -Uninstall
param(
    [string]$Time = "03:30",
    [string]$CopyTo = "",
    [string]$BashPath = "D:\Program Files\Git\bin\bash.exe",
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$TaskName = "SeatFlow-MySQL-Backup"

if ($Uninstall) {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Output "removed task: $TaskName"
    } else {
        Write-Output "no task named $TaskName found"
    }
    exit 0
}

if (-not (Test-Path $BashPath)) {
    Write-Error "bash not found at $BashPath - pass -BashPath"
}

$RepoRoot = Split-Path -Parent $PSScriptRoot
$BackupScript = Join-Path $RepoRoot "scripts\backup-mysql.sh"
if (-not (Test-Path $BackupScript)) {
    Write-Error "backup script not found: $BackupScript"
}

# POSIX form for bash; the drive letter stays, the separators flip.
$PosixRoot = ($RepoRoot -replace "\\", "/")
$PosixRoot = $PosixRoot -replace "^([A-Za-z]:)", '/$1'

$LogPath = Join-Path $RepoRoot "logs\backup-task.log"
New-Item -ItemType Directory -Force -Path (Split-Path $LogPath) | Out-Null
$PosixLog = ($LogPath -replace "\\", "/")
$PosixLog = $PosixLog -replace "^([A-Za-z]:)", '/$1'

if ($CopyTo -ne "") {
    $Inner = "BACKUP_COPY_TO='$CopyTo' bash scripts/backup-mysql.sh"
} else {
    $Inner = "bash scripts/backup-mysql.sh"
}

$Argument = "-lc ""cd '$PosixRoot' && $Inner >> '$PosixLog' 2>&1"""

$action = New-ScheduledTaskAction -Execute $BashPath -Argument $Argument
$trigger = New-ScheduledTaskTrigger -Daily -At $Time
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
    -Description "Daily SeatFlow mysqldump with integrity self-check" | Out-Null

Write-Output "registered: $TaskName daily at $Time"
Write-Output "log file:   $LogPath"
Write-Output "command:    $Argument"
if ($CopyTo -eq "") {
    Write-Output "WARNING: no -CopyTo target was given. This machine has a single physical disk,"
    Write-Output "         so the dump stays on the same disk as the database it protects."
    Write-Output "         Pass -CopyTo E:\ (or a UNC share) once you have off-disk media."
}
Write-Output "remove with: powershell -File scripts\install-backup-task.ps1 -Uninstall"
