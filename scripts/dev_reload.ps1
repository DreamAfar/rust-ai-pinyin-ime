# dev_reload.ps1 - fast local reload of the IME, no 49MB setup.exe / installer wizard.
#
# Typical loop while debugging the candidate window:
#   powershell -ExecutionPolicy Bypass -File scripts\dev_reload.ps1 -Build -Tail
#   powershell -ExecutionPolicy Bypass -File scripts\dev_reload.ps1 -Component Dll -TargetProcess notepad -Tail
#   powershell -ExecutionPolicy Bypass -File scripts\dev_reload.ps1 -Component Service -Tail
#
# -Build calls build_installer.ps1 with -NoZip -NoSetup, so it only compiles and
#        re-assembles the stage directory (lexicon is reused, no archiving, no Inno Setup).
# -Component Service  : kill + replace + restart the central service exe (no admin needed).
# -Component Dll      : replace the in-proc TSF DLL (admin required) and restart only the
#                       process named by -TargetProcess. Default is notepad, a safe test host.
# -Component All      : both.
# -Tail               : tail the caret debug log after reload (Ctrl+C to stop).
#
# NOTE: a DLL already loaded by a process cannot be swapped in place. The service exe can be
# reloaded freely, but for the in-proc candidate window you MUST restart a host process so it
# loads the new DLL. This script restarts only the one you name; other holders keep the old DLL
# until they are restarted too. Use `tasklist /m ime_tsf_win.dll` to see all holders.

param(
    [ValidateSet('Service', 'Dll', 'All')]
    [string]$Component = 'All',
    [string]$TargetDir = 'C:\rust-build\rust-ai-pinyin-ime-dist',
    [string]$Version = '0.2.7',
    [string]$TestHost = 'notepad',
    [string]$TargetProcess = '',
    [switch]$Build,
    [switch]$SkipTestHost,
    [switch]$Tail
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$RootDir = Split-Path -Parent $PSScriptRoot
$Stage = Join-Path $RootDir "release\RustAI-Pinyin-IME-v$Version-windows-x64"

function Write-Step([string]$msg) {
    Write-Host "`n===== $msg =====" -ForegroundColor Cyan
}

if ($Build) {
    Write-Step 'Compile + assemble stage (no zip, no setup.exe)'
    & (Join-Path $PSScriptRoot 'build_installer.ps1') -Version $Version -TargetDir $TargetDir -SkipLexiconDownload -NoZip -NoSetup
    if ($LASTEXITCODE -ne 0) { throw "build_installer.ps1 failed (exit $LASTEXITCODE)" }
}

if (-not (Test-Path $Stage)) { throw "Stage directory not found: $Stage (run with -Build first)" }

# Stage file names contain Chinese characters. Locate them by pattern/size instead of
# hardcoding non-ASCII literals, so this script stays safe under any console code page.
$stageExe = Get-ChildItem $Stage -Filter 'RustAI*.exe' | Sort-Object Length -Descending | Select-Object -First 1
$stageDll = Join-Path $Stage 'ime_tsf_win.dll'
$stageDllX86 = Join-Path $Stage 'ime_tsf_win_x86.dll'
if (-not $stageExe) { throw "Service exe not found under $Stage" }
if (-not (Test-Path $stageDll)) { throw "TSF DLL not found: $stageDll" }

# ---- Service: kill, replace, restart -------------------------------------------------------
if ($Component -eq 'Service' -or $Component -eq 'All') {
    Write-Step 'Reload central service'
    $appDir = Get-ChildItem $env:ProgramFiles -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'RustAI*' } | Select-Object -First 1
    if (-not $appDir) { throw "Install directory not found under $env:ProgramFiles" }
    $appExe = Get-ChildItem $appDir.FullName -Filter 'RustAI*.exe' |
        Sort-Object Length -Descending | Select-Object -First 1
    if (-not $appExe) { throw "Installed service exe not found under $($appDir.FullName)" }

    Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessName -like 'RustAI*' -or $_.ProcessName -like 'ime-global-service*' } |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 400

    Copy-Item $stageExe.FullName $appExe.FullName -Force
    Write-Host "Replaced: $($appExe.FullName)" -ForegroundColor Green
    Start-Process $appExe.FullName
    Write-Host 'Service restarted.' -ForegroundColor Green
}

# ---- DLL: replace + restart one host -------------------------------------------------------
if ($Component -eq 'Dll' -or $Component -eq 'All') {
    Write-Step 'Reload in-proc TSF DLL'
    $principal = New-Object Security.Principal.WindowsPrincipal(
        [Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Replacing the TSF DLL requires an elevated PowerShell (Run as Administrator).'
    }

    Write-Host 'Current holders of ime_tsf_win.dll:' -ForegroundColor Yellow
    & tasklist /m ime_tsf_win.dll 2>$null | Select-Object -First 30

    $sysIme = Join-Path $env:SystemRoot 'System32\IME\RustAIPinyin'
    if (-not (Test-Path $sysIme)) { throw "TSF install directory not found: $sysIme" }

    # Stop only the requested host. Stopping explorer.exe / SearchHost.exe is disruptive,
    # so this is deliberately opt-in via -TargetProcess.
    $victim = if ($TargetProcess) { $TargetProcess } else { $TestHost }
    if (-not $SkipTestHost) {
        Get-Process -Name $victim -ErrorAction SilentlyContinue |
            Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 300
    }

    # A DLL loaded by any process cannot be overwritten in place (Copy-Item throws
    # "file is in use"). Windows DOES allow renaming a loaded DLL, so move the old one
    # to a .old-* name (the installer already cleans those up) and drop in the new file.
    # Processes still holding the renamed DLL keep running the old code until restarted.
    function Replace-LockedDll([string]$Src, [string]$Dst) {
        if (-not (Test-Path $Dst)) {
            Copy-Item $Src $Dst -Force
            Write-Host "Installed: $Dst" -ForegroundColor Green
            return
        }
        $old = "$Dst.old-$(Get-Date -Format yyyyMMdd-HHmmss)"
        Move-Item -LiteralPath $Dst -Destination $old -Force
        try {
            Copy-Item $Src $Dst -Force
            Write-Host "Replaced: $Dst (old kept as $(Split-Path $old -Leaf))" -ForegroundColor Green
        } catch {
            # roll back so we never leave the IME with no DLL
            Move-Item -LiteralPath $old -Destination $Dst -Force
            throw
        }
    }

    $dst = Join-Path $sysIme 'ime_tsf_win.dll'
    Replace-LockedDll $stageDll $dst
    if (Test-Path $stageDllX86) {
        $dstX86 = Join-Path $env:SystemRoot 'SysWOW64\IME\RustAIPinyin\ime_tsf_win.dll'
        if (Test-Path (Split-Path $dstX86)) {
            Replace-LockedDll $stageDllX86 $dstX86
        }
    }

    if (-not $SkipTestHost) {
        Start-Process $TestHost
        Write-Host "Restarted test host: $TestHost" -ForegroundColor Green
    }
    Write-Host 'Other processes still holding the old DLL must be restarted separately.' -ForegroundColor Yellow
}

if ($Tail) {
    Write-Step 'Tail logs (Ctrl+C to stop)'
    $caretLog = Join-Path $env:TEMP 'ime_caret_debug.log'
    $inprocLog = Join-Path $env:TEMP 'ime_inproc_debug.log'
    Write-Host "  service log: $caretLog" -ForegroundColor Yellow
    Write-Host "  in-proc log: $inprocLog" -ForegroundColor Yellow
    Write-Host 'Type a few pinyin letters in the test host now, then check the in-proc log for'
    Write-Host '  "enter update_overlay" and "CreateWindowEx owner=... -> hwnd=... err=...".' -ForegroundColor Yellow
    if (Test-Path $inprocLog) { Get-Content $inprocLog -Wait -Tail 20 }
    elseif (Test-Path $caretLog) { Get-Content $caretLog -Wait -Tail 20 }
    else { Write-Host 'No log yet - type something in the test host.' }
}
