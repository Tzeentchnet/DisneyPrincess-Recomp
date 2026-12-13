<#
.SYNOPSIS
Run a build command under a free-memory floor.

.DESCRIPTION
Starts the command, then checks free physical memory every second. If it
falls below -MinFreeGB, the whole process tree (cmake, ninja and every
compiler under them) is killed and the script fails. Peak use is reported
either way.

Translated VU1 microprograms (PS2X_VU1_AOT_DIR) compile as a few very large
functions; one cc1plus can take several GB, so parallel jobs can exhaust a
32 GB machine. Use this, with a modest -j, for any build that compiles them.

    .\scripts\watched-build.ps1 -- cmake --build build\framework-tests --target ps2x_vu1_replay -j 4
    .\scripts\watched-build.ps1 -MinFreeGB 8 -- cmake --build --preset pc-release -j 6
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [double]$MinFreeGB = 6,
    [Parameter(Mandatory = $true, ValueFromRemainingArguments = $true)]
    [string[]]$Command
)

$ErrorActionPreference = "Stop"
if ($Command[0] -eq "--") { $Command = $Command[1..($Command.Count - 1)] }

function Get-FreeGB {
    (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB
}

$exe = $Command[0]
$arguments = if ($Command.Count -gt 1) { $Command[1..($Command.Count - 1)] } else { @() }
$quoted = $arguments | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }
$process = Start-Process -FilePath $exe -ArgumentList $quoted -NoNewWindow -PassThru
$lowest = Get-FreeGB
$started = Get-Date

while (-not $process.HasExited) {
    $free = Get-FreeGB
    if ($free -lt $lowest) { $lowest = $free }
    if ($free -lt $MinFreeGB) {
        & taskkill /T /F /PID $process.Id | Out-Null
        throw ("Free memory fell to {0:N1} GB (floor {1} GB); killed the build tree." -f $free, $MinFreeGB)
    }
    Start-Sleep -Milliseconds 1000
}

$elapsed = (Get-Date) - $started
"Build exited with code {0} after {1:N0} s; lowest free memory {2:N1} GB." -f $process.ExitCode, $elapsed.TotalSeconds, $lowest
exit $process.ExitCode
