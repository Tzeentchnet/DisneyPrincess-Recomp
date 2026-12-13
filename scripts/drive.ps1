# Helpers for scripted retail test runs. Dot-source, then call the functions:
#
#   . .\scripts\drive.ps1
#   Start-Run -Name bel1 -ExtraEnv @{ DPRE_START_WORLD = "Beauty Beast - Chapter 1" }
#   Press Start; Press Cross; Stick -Lx 255 -Seconds 5; Shot hall; Status
#   Stop-Run
#
# Each PowerShell process forgets the run; resume it with Use-Run <name>.
# Input goes through PS2X_INPUT_FILE, so the window never needs focus. Runs,
# logs, captures and a private copy of the saves are written under
# .work\smoke\drive-runs\<name>; the saves in .work\saves are never touched.
$ErrorActionPreference = "Stop"
$script:Root = Split-Path -Parent $PSScriptRoot
$script:Runs = Join-Path $script:Root ".work\smoke\drive-runs"

$script:Buttons = @{
    Select = 0x0001; L3 = 0x0002; R3 = 0x0004; Start = 0x0008
    Up = 0x0010; Right = 0x0020; Down = 0x0040; Left = 0x0080
    L2 = 0x0100; R2 = 0x0200; L1 = 0x0400; R1 = 0x0800
    Triangle = 0x1000; Circle = 0x2000; Cross = 0x4000; Square = 0x8000
}

if (-not ("DriveWin" -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class DriveWin {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    public delegate bool EnumProc(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr p);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    public static IntPtr FindGameWindow(uint pid) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, p) => {
            uint owner; GetWindowThreadProcessId(h, out owner);
            if (owner != pid || !IsWindowVisible(h)) return true;
            var text = new StringBuilder(256); GetWindowText(h, text, 256);
            if (text.ToString().StartsWith("PS2-Recomp")) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
"@
}
Add-Type -AssemblyName System.Drawing
[void][DriveWin]::SetProcessDPIAware()

function Save-WindowPng([IntPtr]$Handle, [string]$Path) {
    # Vulkan output is invisible to PrintWindow, so copy the screen. The
    # window is raised without activation, so keyboard focus stays put.
    $r = New-Object DriveWin+RECT
    [void][DriveWin]::GetClientRect($Handle, [ref]$r)
    $origin = New-Object DriveWin+POINT
    [void][DriveWin]::ClientToScreen($Handle, [ref]$origin)
    $flags = 0x0001 -bor 0x0002 -bor 0x0010 # NOSIZE | NOMOVE | NOACTIVATE
    [void][DriveWin]::SetWindowPos($Handle, [IntPtr]::new(-1), 0, 0, 0, 0, $flags)
    Start-Sleep -Milliseconds 150
    $bmp = [System.Drawing.Bitmap]::new([Math]::Max(1, $r.R - $r.L), [Math]::Max(1, $r.B - $r.T))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($origin.X, $origin.Y, 0, 0, $bmp.Size)
    $g.Dispose()
    [void][DriveWin]::SetWindowPos($Handle, [IntPtr]::new(-2), 0, 0, 0, 0, $flags)
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

function Use-Run([string]$Name) {
    $script:RunDir = Join-Path $script:Runs $Name
    $script:InputFile = Join-Path $script:RunDir "input-port1.txt"
    $pidFile = Join-Path $script:RunDir "pid.txt"
    if (Test-Path $pidFile) { $script:GamePid = [int](Get-Content $pidFile) }
}

function Set-Input([int]$Mask = 0, [int]$Lx = 128, [int]$Ly = 128, [int]$Rx = 128, [int]$Ry = 128) {
    $line = "{0:X4} {1} {2} {3} {4}" -f $Mask, $Lx, $Ly, $Rx, $Ry
    # Write, then rename, so the runtime never reads a partial line.
    $tmp = "$script:InputFile.tmp"
    [IO.File]::WriteAllText($tmp, $line + "`n")
    # The runtime may hold the file open for a moment while reading it.
    for ($try = 1; ; $try++) {
        try { Move-Item -Force $tmp $script:InputFile; break }
        catch { if ($try -ge 20) { throw }; Start-Sleep -Milliseconds 10 }
    }
    Add-Content (Join-Path $script:RunDir "route.log") ("{0:HH:mm:ss.fff} {1}" -f (Get-Date), $line)
}

# -SaveFrom copies the memory card of an earlier run instead of .work\saves.
function Start-Run([string]$Name, [hashtable]$ExtraEnv = @{}, [string]$SaveFrom) {
    Use-Run $Name
    New-Item -ItemType Directory -Force $script:RunDir | Out-Null
    Set-Input
    Set-Content (Join-Path $script:RunDir "input-port2.txt") "0000 128 128 128 128"
    $saves = Join-Path $script:RunDir "saves"
    if (-not (Test-Path $saves)) {
        $source = if ($SaveFrom) { Join-Path $script:Runs "$SaveFrom\saves\mc0" } else { Join-Path $script:Root ".work\saves\mc0" }
        New-Item -ItemType Directory -Force $saves | Out-Null
        Copy-Item -Recurse $source (Join-Path $saves "mc0")
    }
    $env:DPRE_CD_IMAGE = ([IO.File]::ReadAllText((Join-Path $script:Root ".work\disc-image.path"))).Trim()
    $env:DPRE_MC_ROOT = Join-Path $saves "mc0"
    $env:PS2X_INPUT_FILE = $script:InputFile
    $env:PS2X_INPUT_FILE_2 = Join-Path $script:RunDir "input-port2.txt"
    $env:PS2X_PROFILE_PRESENT = "1"
    foreach ($k in $ExtraEnv.Keys) { Set-Item "env:$k" $ExtraEnv[$k] }
    $exe = Join-Path $script:Root "build\pc-release\PS2Recomp\ps2xRuntime\DisneyPrincessRecomp.exe"
    $p = Start-Process -FilePath $exe -ArgumentList (Join-Path $script:Root ".work\disc\SLUS_216.60") `
        -WorkingDirectory $script:Root -PassThru `
        -RedirectStandardOutput (Join-Path $script:RunDir "stdout.log") `
        -RedirectStandardError (Join-Path $script:RunDir "stderr.log")
    $script:GamePid = $p.Id
    Set-Content (Join-Path $script:RunDir "pid.txt") $p.Id
    "started pid $($p.Id) in $script:RunDir"
}

function Press([string[]]$Names, [int]$HoldMs = 200, [int]$Count = 1, [int]$GapMs = 600) {
    $mask = 0
    foreach ($n in $Names) {
        if (-not $script:Buttons.ContainsKey($n)) { throw "unknown button '$n'" }
        $mask = $mask -bor $script:Buttons[$n]
    }
    for ($i = 0; $i -lt $Count; $i++) {
        Set-Input -Mask $mask; Start-Sleep -Milliseconds $HoldMs
        Set-Input; Start-Sleep -Milliseconds $GapMs
    }
}

# Left stick, 0..255 per axis with 128 centred; Ly 0 is up.
function Stick([int]$Lx = 128, [int]$Ly = 128, [double]$Seconds = 1) {
    Set-Input -Lx $Lx -Ly $Ly
    Start-Sleep -Milliseconds ([int]($Seconds * 1000))
    Set-Input
}

function Shot([string]$Name) {
    if (-not (Get-Process -Id $script:GamePid -ErrorAction SilentlyContinue)) {
        return "process $script:GamePid is not running"
    }
    $h = [DriveWin]::FindGameWindow([uint32]$script:GamePid)
    if ($h -eq [IntPtr]::Zero) { return "no game window for process $script:GamePid" }
    $path = Join-Path $script:RunDir ("{0:HHmmss}-{1}.png" -f (Get-Date), $Name)
    Save-WindowPng $h $path
    $path
}

function Status([int]$Lines = 3) {
    "alive=$([bool](Get-Process -Id $script:GamePid -ErrorAction SilentlyContinue))"
    Get-Content (Join-Path $script:RunDir "stderr.log") -ErrorAction SilentlyContinue |
        Select-String "present-profile" | Select-Object -Last $Lines | ForEach-Object { $_.Line }
}

function Stop-Run { Stop-Process -Id $script:GamePid -ErrorAction SilentlyContinue }
