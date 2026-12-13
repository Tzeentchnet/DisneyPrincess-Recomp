# Ten-minute gameplay soak for a drive.ps1 run that is already in control of
# the player. Moves, turns the camera, uses the action buttons, pauses and
# unpauses every two minutes, and takes a capture each minute. The run must
# have been started with PS2X_PERF_LOG=1 for Get-SoakSummary to have data.
#
#   . .\scripts\drive.ps1; . .\scripts\soak.ps1
#   Use-Run cin1; Invoke-Soak -Minutes 10; Get-SoakSummary cin1
param()

function Invoke-Soak([double]$Minutes = 10) {
    $end = (Get-Date).AddMinutes($Minutes)
    $nextShot = Get-Date
    $nextPause = (Get-Date).AddMinutes(2)
    $moves = @(@(255, 128), @(128, 0), @(0, 128), @(128, 255), @(255, 0), @(0, 255))
    $i = 0
    while ((Get-Date) -lt $end) {
        if (-not (Get-Process -Id $script:GamePid -ErrorAction SilentlyContinue)) {
            "process exited at $(Get-Date -Format HH:mm:ss)"; return
        }
        $m = $moves[$i % $moves.Count]
        Stick -Lx $m[0] -Ly $m[1] -Seconds 3
        Set-Input -Rx 255; Start-Sleep -Milliseconds 800; Set-Input
        Press Cross
        if ($i % 3 -eq 0) { Press Square }
        if ((Get-Date) -ge $nextPause) {
            Press Start; Start-Sleep 3; Shot paused | Out-Null; Press Start
            $nextPause = (Get-Date).AddMinutes(2)
        }
        if ((Get-Date) -ge $nextShot) {
            Shot ("soak{0:D2}" -f $i) | Out-Null
            $nextShot = (Get-Date).AddMinutes(1)
        }
        $i++
    }
    "soak finished at $(Get-Date -Format HH:mm:ss), alive=$([bool](Get-Process -Id $script:GamePid -ErrorAction SilentlyContinue))"
}

# Summarizes the [perf] lines of a run: guest vblanks/s, host frames/s, and
# host audio underruns and latency drops, over the given window of the log.
function Get-SoakSummary([string]$Name, [int]$SkipLines = 0) {
    $log = Join-Path $script:Runs "$Name\stderr.log"
    $rows = Select-String -Path $log -Pattern '^\[perf\] vsync=(\d+) guest_vps=([\d.]+) host_fps=([\d.]+) black_frames=(\d+).* audio_rate=(\d+) audio_underruns=\+(\d+) audio_dropped_frames=\+(\d+)' |
        Select-Object -Skip $SkipLines | ForEach-Object {
            $g = $_.Matches[0].Groups
            [pscustomobject]@{
                Vsync = [long]$g[1].Value; Vps = [double]$g[2].Value; Fps = [double]$g[3].Value
                Black = [int]$g[4].Value; Rate = [double]$g[5].Value
                Underruns = [int]$g[6].Value; Dropped = [int]$g[7].Value
            }
        }
    if (-not $rows) { return "no [perf] lines in $log" }
    [pscustomobject]@{
        Windows = $rows.Count
        Seconds = $rows.Count * 5
        VpsMin = ($rows | Measure-Object Vps -Minimum).Minimum
        VpsAvg = [math]::Round(($rows | Measure-Object Vps -Average).Average, 2)
        WindowsBelow59Vps = @($rows | Where-Object Vps -lt 59).Count
        BlackFrames = ($rows | Measure-Object Black -Sum).Sum
        AudioRateAvg = [math]::Round(($rows | Measure-Object Rate -Average).Average)
        Underruns = ($rows | Measure-Object Underruns -Sum).Sum
        WindowsWithUnderruns = @($rows | Where-Object Underruns -gt 0).Count
        DroppedFrames = ($rows | Measure-Object Dropped -Sum).Sum
    }
}
