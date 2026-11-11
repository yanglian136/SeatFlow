# The scheduled task's action: spawn the real watchdog DETACHED and exit immediately.
#
# Why: on 2026-11-11 the unlock trigger fired correctly after a resume, but the task's own process
# was killed mid-rescue (LastTaskResult 0xC000013A = console closed) and a second trigger launched a
# duplicate run. If the task exits right away and the worker lives in its own hidden console,
# neither the console teardown nor the task's lifetime can cut the rescue short. The timestamped
# log (engine-watchdog-run.sh) is the source of truth, not LastTaskResult.
#
# ASCII only on purpose: PowerShell 5.1 reads .ps1 as GBK on this zh-CN host; the repo path is
# derived from $PSScriptRoot so no Chinese literal lands in this file.
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$repoFwd = $repo -replace '\\', '/'
$bash = 'D:\Program Files\Git\bin\bash.exe'
if (-not (Test-Path $bash)) { $bash = (Get-Command bash -ErrorAction Stop).Source }
Start-Process -WindowStyle Hidden -FilePath $bash `
    -ArgumentList ('-c "cd ''' + $repoFwd + ''' && bash scripts/engine-watchdog-run.sh"')
exit 0
